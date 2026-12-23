import SwiftUI

/// Everything the app knows, kept on the phone in Application Support.
@MainActor
final class AppStore: ObservableObject {
    static let shared = AppStore()

    @Published var games: [ChessCom.Game] = []          // oldest first, all speeds, ~12 months
    @Published var reports: [String: GameReport] = [:]  // by game URL
    @Published var coached: [String: GameReport] = [:]  // finished games against Stockfish, newest 100
    @Published var coachGame: CoachGame?                // the game against Stockfish you haven't finished
    @Published var unread: Set<String> = []
    @Published var cards: [String: PuzzleCard] = [:]    // spaced-repetition state by puzzle id
    @Published var trainedOn: [String] = []             // yyyy-MM-dd days with a finished session
    @Published var book: OpeningBook?
    @Published var loading = false
    @Published var loadError: String?
    @Published var analysing: (done: Int, total: Int, current: Double)?
    @Published var bookProgress: Double?
    @Published var deepening = false

    @AppStorage("username") var username = ""
    @AppStorage("speed") var goalSpeed = "rapid"
    @AppStorage("puzzleSpeeds") var puzzleSpeeds = "rapid,blitz"
    @AppStorage("openingSpeeds") var openingSpeeds = "rapid,blitz,bullet,daily"
    @AppStorage("dailyPuzzles") var dailyPuzzles = 20
    @AppStorage("puzzleDay") private var puzzleDay = ""      // the two counts below are for this day
    @AppStorage("puzzlesTried") private var tried = 0
    @AppStorage("puzzlesSolved") private var solved = 0
    @AppStorage("analyseCount") var analyseCount = 30

    private var monthCache: [String: [ChessCom.Game]] = [:]
    private var queueRunning = false
    private var tending = false
    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CheckEngine")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private init() { restore() }

    // MARK: persistence

    private struct Saved: Codable {
        var username: String
        var months: [String: [ChessCom.Game]]
        var reports: [String: GameReport]
        var unread: Set<String>
        var cards: [String: PuzzleCard]
        var trainedOn: [String]
    }
    private var file: URL { dir.appendingPathComponent("state.json") }
    private var bookFile: URL { dir.appendingPathComponent("book.json") }
    private var coachFile: URL { dir.appendingPathComponent("coach.json") }
    private struct SavedCoach: Codable { var username: String; var games: [GameReport]; var current: CoachGame? }

    private func restore() {
        guard let d = try? Data(contentsOf: file), let s = try? decoder.decode(Saved.self, from: d), s.username == username else { return }
        monthCache = s.months; reports = s.reports; unread = s.unread; cards = s.cards; trainedOn = s.trainedOn
        games = Self.flatten(monthCache)
        if let b = try? Data(contentsOf: bookFile), let book = try? decoder.decode(OpeningBook.self, from: b), book.username == username { self.book = book }
        if let c = try? Data(contentsOf: coachFile), let c = try? decoder.decode(SavedCoach.self, from: c), c.username == username {
            coached = Dictionary(c.games.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }); coachGame = c.current
        }
        addOpeningCards()
    }
    func save() {
        let s = Saved(username: username, months: monthCache, reports: reports, unread: unread, cards: cards, trainedOn: trainedOn)
        if let d = try? encoder.encode(s) { try? d.write(to: file, options: .atomic) }
        if let book, let d = try? encoder.encode(book) { try? d.write(to: bookFile, options: .atomic) }
    }
    func saveCoach() {
        let s = SavedCoach(username: username, games: Array(coached.values), current: coachGame)
        if let d = try? encoder.encode(s) { try? d.write(to: coachFile, options: .atomic) }
    }
    private let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e }()
    private let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d }()

    /// Forget everything (change of player).
    func reset() {
        monthCache = [:]; games = []; reports = [:]; unread = []; cards = [:]; trainedOn = []; book = nil; coached = [:]; coachGame = nil; tried = 0; solved = 0
        try? FileManager.default.removeItem(at: coachFile)
        try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: bookFile)
    }

    private static func flatten(_ m: [String: [ChessCom.Game]]) -> [ChessCom.Game] {
        m.values.flatMap { $0 }.filter { $0.rules == "chess" }.sorted { $0.end_time < $1.end_time }
    }

    func report(_ id: String) -> GameReport? { reports[id] ?? coached[id] }

    // MARK: games

    /// Fetches the last `months` archives. Past months are kept; the current one is always refreshed.
    func refresh(months: Int = 12) async {
        guard !username.isEmpty, !loading else { return }
        loading = true; loadError = nil
        defer { loading = false }
        do {
            let urls = try await ChessCom.archives(username).suffix(months)
            let current = urls.last
            // Newest first, so the recent games arrive quickly. A month that fails is skipped (and retried next time).
            var failed = 0
            for u in urls.reversed() where monthCache[u] == nil || u == current || u == urls.dropLast().last {
                do { monthCache[u] = try await ChessCom.month(u) }
                catch ChessCom.Failure.offline { throw ChessCom.Failure.offline }
                catch {
                    try? await Task.sleep(for: .seconds(1))
                    if let g = try? await ChessCom.month(u) { monthCache[u] = g } else { failed += 1 }
                }
                games = Self.flatten(monthCache)
            }
            if failed > 0 && games.isEmpty { throw ChessCom.Failure.unavailable }
            games = Self.flatten(monthCache)
            save()
            startAnalysis()
        } catch let e as ChessCom.Failure {
            loadError = switch e {
            case .notFound: "Chess.com doesn't know \(username) any more."
            case .unavailable: "Chess.com isn't answering right now. Showing what's saved."
            case .offline: "You're offline. Showing what's saved."
            }
        } catch { loadError = "Couldn't load games." }
    }

    func games(speeds: String) -> [ChessCom.Game] {
        let s = Set(speeds.split(separator: ",").map(String.init))
        return games.filter { s.contains($0.time_class) }
    }

    // MARK: analysis queue

    /// Games that should have reports: newest first among the speeds puzzles use, plus the goal speed.
    var wanted: [ChessCom.Game] {
        let speeds = Set((puzzleSpeeds + "," + goalSpeed).split(separator: ",").map(String.init))
        return Array(games.filter { speeds.contains($0.time_class) && $0.pgn != nil }.suffix(analyseCount).reversed())
    }

    func startAnalysis() {
        guard !queueRunning else { return }
        queueRunning = true
        Task {
            defer { queueRunning = false; analysing = nil; tend() }
            var todo = wanted.filter { reports[$0.url] == nil }
            var done = 0
            while let g = todo.first {
                analysing = (done, done + todo.count, 0)
                let me = username
                let r = await Analyzer.analyse(g, username: me) { p in Task { @MainActor in self.analysing?.current = p } }
                if let r {
                    reports[g.url] = r
                    if g.ended > Date().addingTimeInterval(-3 * 86400) { unread.insert(g.url) }
                    addPuzzles(from: r)
                    await preparePuzzles(game: r.id)
                    Notifications.goalCheck(r)
                    save()
                }
                todo.removeFirst(); done += 1
                todo = wanted.filter { reports[$0.url] == nil }   // new games may have arrived
            }
        }
    }

    /// Slower work once the games are reviewed: puzzle solutions, then the openings book.
    /// Runs apart from the review queue, so a new game never waits for it.
    private func tend() {
        guard !tending, !username.isEmpty else { return }
        tending = true
        Task {
            defer { tending = false }
            await preparePuzzles(limit: 40)   // enough for several sessions; the rest wait for the book
            if book == nil || (book?.version ?? 1) < OpeningBook.currentVersion || (book?.built ?? .distantPast) < Date().addingTimeInterval(-3 * 86400) { await buildBook() }
            else if (book?.extendedTo ?? 0) < OpeningBuilder.maxExtra { await deepenBook() }
            await preparePuzzles()
        }
    }

    func buildBook() async {
        guard bookProgress == nil else { return }
        bookProgress = 0; deepening = false
        let user = username, old = book
        var b = await OpeningBuilder.build(username: username, games: games(speeds: openingSpeeds)) { p in
            Task { @MainActor in self.bookProgress = p }
        }
        guard username == user else { bookProgress = nil; return }
        // Keep the lines already followed past your games, so a rebuild never makes the book shallower.
        if let old, old.username == user { for (k, n) in old.nodes where n.fromMasters && (n.engine != true || old.version == b.version) && b.nodes[k] == nil { b.nodes[k] = n } }
        book = b; bookProgress = nil; addOpeningCards(); save()
        await deepenBook()
    }

    /// Second pass: lines past your own games, from master theory. Runs after the book is usable.
    func deepenBook() async {
        guard let b = book, (b.extendedTo ?? 0) < OpeningBuilder.maxExtra, bookProgress == nil else { return }
        bookProgress = 0; deepening = true
        let user = username
        let d = await OpeningBuilder.extend(b, progress: { p in Task { @MainActor in self.bookProgress = p } },
                                            partial: { p in Task { @MainActor in if self.username == user, self.deepening { self.adopt(p); self.save() } } })
        guard username == user else { bookProgress = nil; deepening = false; return }
        adopt(d); bookProgress = nil; deepening = false; save()
    }
    /// Takes the deepened book, keeping branches you opened while it was being worked on.
    private func adopt(_ b: OpeningBook) {
        var b = b
        b.nodes.merge(book?.nodes ?? [:]) { new, _ in new }
        book = b
    }

    // MARK: puzzles

    /// Keeps a game against Stockfish and makes puzzles from its mistakes. `only`: just that move, for one you took back.
    func addCoached(_ r: GameReport, only: Int? = nil) {
        coached[r.id] = r
        for old in coached.values.sorted(by: { $0.ended > $1.ended }).dropFirst(100) {
            coached[old.id] = nil
            cards = cards.filter { $0.value.game != old.id }
        }
        if only == nil { coachGame = nil }
        addPuzzles(from: r, only: only)
        saveCoach(); save()
        Task { await preparePuzzles(game: r.id) }
    }
    var coachHistory: [GameReport] { coached.values.filter { $0.timeClass == "coach" }.sorted { $0.ended > $1.ended } }

    /// Review every game again from scratch. Openings you're learning and games against Stockfish stay.
    func reviewAgain() {
        reports = [:]
        cards = cards.filter { $0.value.kind == .opening || coached[$0.value.game] != nil }
        save(); startAnalysis()
    }

    private func addPuzzles(from r: GameReport, only: Int? = nil) {
        let speeds = Set(puzzleSpeeds.split(separator: ","))
        guard speeds.contains(Substring(r.timeClass)) || r.timeClass.hasPrefix("coach") else { return }
        for (i, m) in r.moves.enumerated() where (only == nil || only == i) && m.mine && [.mistake, .blunder].contains(m.category) {
            // Skip moves made in time trouble: the lesson there is the clock, not the position.
            if let c = m.clock, c < 10 { continue }
            let id = "\(r.id)#\(i)"
            if cards[id] == nil { cards[id] = PuzzleCard(id: id, game: r.id, ply: i, kind: .move) }
            if m.threat != nil, cards[id + "t"] == nil { cards[id + "t"] = PuzzleCard(id: id + "t", game: r.id, ply: i, kind: .threat) }
        }
    }

    /// Works out each puzzle's full solution with Stockfish (a few seconds each), soonest due first.
    func preparePuzzles(game: String? = nil, limit: Int = .max) async {
        let user = username
        let todo = cards.values.filter { $0.kind == .move && ($0.line?.version ?? 0) < PuzzleLine.currentVersion && (game == nil || $0.game == game) }
            .sorted { $0.due < $1.due }.map(\.id)
        let batch = todo.prefix(limit)
        for (i, id) in batch.enumerated() {
            guard username == user, let c = cards[id], let r = report(c.game), c.ply < r.moves.count else { continue }
            let line = await PuzzleMaker.make(r, ply: c.ply)
            guard username == user else { return }
            cards[id]?.line = line
            if i % 5 == 4 || i == batch.count - 1 { save() }
        }
    }

    var duePuzzles: [PuzzleCard] {
        cards.values.filter { $0.kind == .move && $0.line?.skip != true && $0.due <= Date() && report($0.game) != nil }.sorted { $0.due < $1.due }
    }
    var dueThreats: [PuzzleCard] {
        cards.values.filter { $0.kind == .threat && $0.due <= Date() && report($0.game) != nil }.sorted { $0.due < $1.due }
    }
    func grade(_ id: String, solved ok: Bool) {
        guard var c = cards[id] else { return }
        c.grade(solved: ok); cards[id] = c; save()
        if c.kind == .move {
            if puzzleDay != today { puzzleDay = today; tried = 0; solved = 0 }
            tried += 1; if ok { solved += 1 }
        }
    }
    private var today: String { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: Date()) }
    var solvedToday: Int { puzzleDay == today ? solved : 0 }
    /// What's left of today's puzzles: everything due, up to the daily limit.
    var dueToday: Int { min(duePuzzles.count, max(0, dailyPuzzles - (puzzleDay == today ? tried : 0))) }

    // Opening moves to review, on the same schedule as puzzles.
    static func openingID(_ white: Bool, _ epd: String) -> String { "o " + OpeningBook.key(white, epd) }
    /// Moves to fix come up for review by themselves; the rest are added when you miss them in practice.
    private func addOpeningCards() {
        for f in book?.fixes ?? [] {
            let id = Self.openingID(f.white, f.epd)
            if cards[id] == nil { cards[id] = PuzzleCard(id: id, game: "", ply: f.line.count, kind: .opening) }
        }
    }
    func openingNode(_ c: PuzzleCard) -> OpeningBook.Node? {
        guard let n = book?.nodes[String(c.id.dropFirst(2))], n.bookMove != nil, n.line != nil else { return nil }
        return n
    }
    var dueOpenings: [PuzzleCard] {
        cards.values.filter { $0.kind == .opening && $0.due <= Date() && openingNode($0) != nil }.sorted { ($0.due, $0.id) < ($1.due, $1.id) }
    }
    /// A book move found or missed in practice.
    func practised(_ n: OpeningBook.Node, found: Bool) {
        let id = Self.openingID(n.white, n.epd)
        if let c = cards[id] { if !found || c.due <= Date() { grade(id, solved: found) } }
        else if !found { cards[id] = PuzzleCard(id: id, game: "", ply: n.line?.count ?? 0, kind: .opening); grade(id, solved: false) }
    }
    /// Works out a position the book hasn't reached. True if it added one.
    func fillBook(_ white: Bool, _ pos: Position, line: [String]) async -> Bool {
        let k = OpeningBook.key(white, pos.epd), user = username
        guard book != nil, book?.nodes[k] == nil, !pos.legalMoves().isEmpty,
              let n = await OpeningBuilder.node(at: pos, white: white, line: line), username == user, book?.nodes[k] == nil else { return false }
        book?.nodes[k] = n
        return true
    }
    var streak: Int {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        var n = 0, d = Date()
        if !trainedOn.contains(f.string(from: d)) { d = d.addingTimeInterval(-86400) }
        while trainedOn.contains(f.string(from: d)) { n += 1; d = d.addingTimeInterval(-86400) }
        return n
    }
    var trainedToday: Bool {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return trainedOn.contains(f.string(from: Date()))
    }
    func markTrained() {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let k = f.string(from: Date())
        if !trainedOn.contains(k) { trainedOn.append(k); save() }
        Notifications.rescheduleReminder()
    }
}

/// A game against Stockfish in progress, so you can leave and come back.
struct CoachGame: Codable {
    let elo: Int
    let white: Bool
    let moves: [String]
    let evals: [Int?]
}

/// One puzzle's spaced-repetition state (Leitner boxes: 1, 3, 7, 16, 35 days).
struct PuzzleCard: Codable, Identifiable {
    enum Kind: String, Codable { case move, threat, opening }
    let id: String
    let game: String
    let ply: Int
    let kind: Kind
    var box = 0
    var due = Date()
    var solves = 0
    var misses = 0
    var line: PuzzleLine? = nil   // the checked solution, once Stockfish has worked it out

    static let gaps: [Double] = [1, 3, 7, 16, 35]
    mutating func grade(solved: Bool) {
        if solved { solves += 1; box = min(box + 1, Self.gaps.count - 1) } else { misses += 1; box = 0 }
        due = Date().addingTimeInterval((solved ? Self.gaps[box] : 1) * 86400 - 3600)
    }
}
