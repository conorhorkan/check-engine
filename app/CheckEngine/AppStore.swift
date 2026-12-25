import SwiftUI

/// Everything the app knows, kept on the phone in Application Support.
@MainActor
final class AppStore: ObservableObject {
    static let shared = AppStore()

    @Published var games: [ChessCom.Game] = []          // oldest first, all speeds, ~12 months
    @Published var reports: [String: GameReport] = [:] { didSet { dirty.insert(.reports) } }  // by game URL
    @Published var coached: [String: GameReport] = [:]  // finished games against Stockfish, newest 100
    @Published var coachGame: CoachGame?                // the game against Stockfish you haven't finished
    @Published var unread: Set<String> = []
    @Published var cards: [String: PuzzleCard] = [:]    // spaced-repetition state by puzzle id
    @Published var trainedOn: [String] = []             // yyyy-MM-dd days with a finished session
    @Published var book: OpeningBook? { didSet { dirty.insert(.book) } }
    @Published var loading = false
    @Published var loadError: String?
    @Published var analysing: (done: Int, total: Int, current: Double)?
    @Published var bookProgress: Double?
    @Published var deepening = false
    @Published var closer = Closer()
    @Published var critical = CriticalLog()
    @Published var loop = Loop()
    @Published private(set) var goalTargets: [String: GoalTargets] = [:]     // by speed
    @Published private(set) var unreviewable: Set<String> = []               // games too short to review

    @AppStorage("username") var username = ""
    @AppStorage("speed") var goalSpeed = "rapid"
    @AppStorage("puzzleSpeeds") var puzzleSpeeds = "rapid,blitz"
    @AppStorage("openingSpeeds") var openingSpeeds = "rapid,blitz,bullet,daily"
    @AppStorage("dailyPuzzles") var dailyPuzzles = 20
    @AppStorage("favoriteOpenings") private var favoriteList = ""   // "w Name" or "b Name", one a line
    @AppStorage("puzzleDay") private var puzzleDay = ""      // the two counts below are for this day
    @AppStorage("puzzlesTried") private var tried = 0
    @AppStorage("puzzlesSolved") private var solved = 0
    @AppStorage("analyseCount") var analyseCount = 30
    @AppStorage("visitSince") private var newSince = 0.0    // games that ended after this are new to you
    @AppStorage("visitLeft") private var lastLeft = 0.0

    private var dirty: Set<Vault.File> = []             // big files that changed since they were last written
    private var monthCache: [String: [ChessCom.Game]] = [:] { didSet { dirty.insert(.games) } }
    private var completeMonths: Set<String> = [] { didSet { if completeMonths != oldValue { dirty.insert(.games) } } }
    private var redo: Set<String> = []                  // reports to make again; the old one stays until then
    private var reviewNext: String?                     // the game an alert was about
    private var refreshing: (id: UUID, task: Task<Void, Never>)?
    private var queueRunning = false
    private var tending = false
    private let vault: Vault

    /// `dir` is for tests; the app uses `shared`.
    init(dir: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CheckEngine")) {
        vault = Vault(dir: dir)
        restore()
    }

    // MARK: persistence

    private struct SavedCoach: Codable { var username: String; var games: [GameReport]; var current: CoachGame? }

    private func restore() {
        vault.migrate()
        guard !username.isEmpty else { return }
        let p = vault.openProgress()
        if let p {
            guard p.username == username else { return }
            unread = p.unread; cards = p.cards; trainedOn = p.trainedOn; goalTargets = p.goals ?? [:]; redo = p.redo ?? []
            closer = p.closer ?? Closer(); critical = p.critical ?? CriticalLog(); loop = p.loop ?? Loop()
        }
        if let g = vault.open(.games, as: Vault.Games.self), g.username == username { monthCache = g.months; completeMonths = g.complete ?? []; games = Self.flatten(monthCache) }
        if let r = vault.open(.reports, as: Vault.Reports.self), r.username == username { reports = r.reports }
        if let b = vault.open(.book, as: OpeningBook.self), b.username == username { book = b }
        if let c = vault.open(.coach, as: SavedCoach.self), c.username == username {
            coached = Dictionary(c.games.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }); coachGame = c.current
        }
        dirty = []
        useStarterBook()
        addOpeningCards()
        for r in reports.values {
            if let fixed = r.withBookMistakesNamed { reports[r.id] = fixed; addPuzzles(from: fixed) }   // reviewed before build 5
            else if p == nil { addPuzzles(from: r) }   // your progress was lost: at least the puzzles come back
            addFinish(r)
        }
        settleGoals()
        nameThemes()
    }
    /// Writes your progress, plus whichever big files changed.
    func save() {
        if dirty.contains(.reports) { settleGoals() }
        vault.writeNow(Vault.Progress(username: username, unread: unread, cards: cards, trainedOn: trainedOn, goals: goalTargets, redo: redo,
                                      closer: closer, critical: critical, loop: loop), .progress)
        if dirty.contains(.games) { vault.write(Vault.Games(username: username, months: monthCache, complete: completeMonths), .games) }
        if dirty.contains(.reports) { vault.write(Vault.Reports(username: username, reports: reports), .reports) }
        if dirty.contains(.book), let book, book.starter != true { vault.write(book, .book) }
        dirty = []
    }
    func saveCoach() { vault.write(SavedCoach(username: username, games: Array(coached.values), current: coachGame), .coach) }

    /// Forget everything (change of player).
    func reset() {
        refreshing?.task.cancel(); refreshing = nil; loading = false; loadError = nil
        completeMonths = []; redo = []; reviewNext = nil; newSince = Date().timeIntervalSince1970; lastLeft = newSince; unreviewable = []; goalTargets = [:]; favoriteList = ""
        closer = Closer(); critical = CriticalLog(); loop = Loop()
        monthCache = [:]; games = []; reports = [:]; unread = []; cards = [:]; trainedOn = []; book = nil; coached = [:]; coachGame = nil; tried = 0; solved = 0
        dirty = []
        SessionFlow.shared.forget()
        Router.shared.todayPath = []; Router.shared.puzzlesPath = []; Router.shared.tab = .today
        Notifications.clearLocal()
        vault.removeAll()
    }

    private static func flatten(_ m: [String: [ChessCom.Game]]) -> [ChessCom.Game] {
        m.values.flatMap { $0 }.filter { $0.rules == "chess" }.sorted { $0.end_time < $1.end_time }
    }

    func report(_ id: String) -> GameReport? { reports[id] ?? coached[id] }

    // MARK: games

    /// Fetches the last `months` archives. Months that are over are fetched once more after they end, then kept.
    /// It runs as its own task, so leaving a screen doesn't stop it, and a second caller waits for the first.
    func refresh(months: Int = 12) async {
        guard !username.isEmpty else { return }
        if let r = refreshing { await r.task.value; return }
        let id = UUID(), task = Task { await load(months) }
        refreshing = (id, task)
        await task.value
        if refreshing?.id == id { refreshing = nil }
    }

    /// Changing player cancels this, so nothing from the old player is kept after any `await`.
    private func load(_ months: Int) async {
        useStarterBook()
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let urls = try await ChessCom.archives(username).suffix(months)
            // Newest first, so the recent games arrive quickly. A month that fails is skipped (and retried next time).
            var failed = 0
            for u in urls.reversed() where !completeMonths.contains(u) {
                let asked = Date()
                var month: [ChessCom.Game]?
                do { month = try await ChessCom.month(u) }
                catch ChessCom.Failure.offline { throw ChessCom.Failure.offline }
                catch {
                    try? await Task.sleep(for: .seconds(1))
                    month = try? await ChessCom.month(u)
                }
                guard !Task.isCancelled else { return }
                if let month {
                    if monthCache[u] != month { monthCache[u] = month }
                    if ChessCom.monthIsOver(u, at: asked) { completeMonths.insert(u) }
                } else { failed += 1 }
                games = Self.flatten(monthCache)
            }
            guard !Task.isCancelled else { return }
            if failed > 0 && games.isEmpty { throw ChessCom.Failure.unavailable }
            games = Self.flatten(monthCache)
            loadError = nil
            save()
            Notifications.scheduleLocal()
            startAnalysis()
        } catch {
            guard !Task.isCancelled else { return }
            loadError = switch error {
            case ChessCom.Failure.notFound: "Chess.com doesn't know \(username) any more."
            case ChessCom.Failure.unavailable: "Chess.com isn't answering right now. Showing what's saved."
            case ChessCom.Failure.offline: "You're offline. Showing what's saved."
            default: "Couldn't load games."
            }
        }
    }

    func games(speeds: String) -> [ChessCom.Game] {
        let s = Set(speeds.split(separator: ",").map(String.init))
        return games.filter { s.contains($0.time_class) }
    }

    // MARK: visits

    /// You opened the app. After a real break, only games played since you left keep their dot.
    func arrived(_ now: Date = Date()) {
        if newSince > 0, now.timeIntervalSince1970 - lastLeft < 30 * 60 { return }   // back within half an hour: the same visit
        newSince = lastLeft > 0 ? lastLeft : now.timeIntervalSince1970
        let new = unread.filter { (reports[$0]?.ended.timeIntervalSince1970 ?? 0) > newSince }
        if new != unread { unread = new; save() }
    }
    func left(_ now: Date = Date()) { lastLeft = now.timeIntervalSince1970 }

    /// An alert came in: fetch the game and review it before you tap. iOS allows about 30 seconds, so a long game
    /// may only be finished once you open the app. True if the report is ready.
    func reviewForAlert(_ game: String?, within limit: Double = 25) async -> Bool {
        guard !username.isEmpty else { return false }
        let stop = Date().addingTimeInterval(limit)
        if let game { reviewNext = game }
        await refresh()
        startAnalysis()
        while Date() < stop {
            if let game { if reports[game] != nil { return true } } else if !queueRunning { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    // MARK: analysis queue

    /// Games that should have reports: newest first among the speeds puzzles use, plus the goal speed.
    var wanted: [ChessCom.Game] {
        let speeds = Set((puzzleSpeeds + "," + goalSpeed).split(separator: ",").map(String.init))
        return Array(games.filter { speeds.contains($0.time_class) && $0.pgn != nil }.suffix(analyseCount).reversed())
    }

    /// What's left to review: the game you're waiting for, new games, then the ones to review again.
    private var toReview: [ChessCom.Game] {
        func new(_ g: ChessCom.Game) -> Bool { reports[g.url] == nil && !unreviewable.contains(g.url) }
        let first = games.last { $0.url == reviewNext && $0.pgn != nil && new($0) }
        return [first].compactMap { $0 } + wanted.filter { new($0) && $0.url != first?.url } + games.reversed().filter { redo.contains($0.url) }
    }

    /// Puts a game at the front of the queue, whatever its speed. An alert about it was tapped.
    func reviewFirst(_ id: String) {
        guard reports[id] == nil else { return }
        reviewNext = id; startAnalysis()
    }

    func startAnalysis() {
        guard !queueRunning else { return }
        queueRunning = true
        // If you leave mid-review, ask iOS for the half minute it gives to finish up.
        var extra = UIBackgroundTaskIdentifier.invalid
        func done() { if extra != .invalid { UIApplication.shared.endBackgroundTask(extra); extra = .invalid } }
        extra = UIApplication.shared.beginBackgroundTask { done() }
        Task {
            defer { queueRunning = false; analysing = nil; done(); tend() }
            var count = 0
            while case let todo = toReview, let g = todo.first {
                analysing = (count, count + todo.count, 0)
                let me = username
                let r = await Analyzer.analyse(g, username: me) { p in Task { @MainActor in self.analysing?.current = p } }
                guard username == me, games.contains(g) else { count = 0; continue }   // the player changed while Stockfish was thinking
                count += 1
                guard let r else { unreviewable.insert(g.url); redo.remove(g.url); continue }
                take(r)
                await preparePuzzles(game: r.id)
                save()
            }
        }
    }

    /// Files a finished review. When it replaces an older one, your puzzles from that game keep their place in the schedule.
    func take(_ r: GameReport) {
        let again = reports[r.id] != nil
        reports[r.id] = r; redo.remove(r.id)
        if again {
            let still = Set(mistakes(in: r).flatMap { [$0.id, $0.id + "t"] })
            cards = cards.filter { _, c in c.game != r.id || (c.kind == .finish ? c.ply == r.letSlip : still.contains(c.id)) }
        } else {
            if newSince > 0, r.ended.timeIntervalSince1970 > newSince { unread.insert(r.id) }
            Notifications.goalCheck(r)
        }
        addPuzzles(from: r); addFinish(r)
        save()
    }

    /// Slower work once the games are reviewed: puzzle solutions, then the openings book.
    /// Runs apart from the review queue, so a new game never waits for it.
    private func tend() {
        guard !tending, !username.isEmpty, UIApplication.shared.applicationState != .background else { return }   // it can wait until you open the app
        tending = true
        let user = username
        Task {
            defer { tending = false; if username != user { tend() } }   // the new player's turn
            await preparePuzzles(limit: 40)   // enough for several sessions; the rest wait for the book
            await prepareQuiet(want: 24)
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
        if b.openings.isEmpty, old?.starter == true { bookProgress = nil; return }   // no games yet: the starter book stays
        // Keep the lines already followed past your games, so a rebuild never makes the book shallower.
        if let old, old.username == user, old.starter != true { for (k, n) in old.nodes where n.fromMasters && (n.engine != true || old.version == b.version) && b.nodes[k] == nil { b.nodes[k] = n } }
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
        for (kind, most) in [("coach", 100), ("coach-slip", 200)] {   // moves you took back don't push out finished games
            for old in coached.values.filter({ $0.timeClass == kind }).sorted(by: { $0.ended > $1.ended }).dropFirst(most) {
                coached[old.id] = nil
                cards = cards.filter { $0.value.game != old.id }
            }
        }
        if only == nil { coachGame = nil }
        addPuzzles(from: r, only: only)
        saveCoach(); save()
        Task { await preparePuzzles(game: r.id) }
    }
    var coachHistory: [GameReport] { coached.values.filter { $0.timeClass == "coach" }.sorted { $0.ended > $1.ended } }

    /// Review every game again. Each old report stays until its new one is ready, and puzzles keep their progress.
    func reviewAgain() {
        redo = Set(games.filter { $0.pgn != nil && reports[$0.url] != nil }.map(\.url))
        save(); startAnalysis()
    }

    /// Your mistakes that make fair puzzles. Moves made in time trouble don't: the lesson there is the clock, not the position.
    private func mistakes(in r: GameReport, only: Int? = nil) -> [(id: String, ply: Int, move: MoveReview)] {
        r.moves.enumerated().filter { i, m in (only == nil || only == i) && m.mine && [.mistake, .blunder].contains(m.category) && (m.clock ?? 99) >= 10 }
            .map { (id: "\(r.id)#\($0.offset)", ply: $0.offset, move: $0.element) }
    }

    private func addPuzzles(from r: GameReport, only: Int? = nil) {
        let speeds = Set(puzzleSpeeds.split(separator: ","))
        guard speeds.contains(Substring(r.timeClass)) || r.timeClass.hasPrefix("coach") else { return }
        for (id, i, m) in mistakes(in: r, only: only) {
            if cards[id] == nil { cards[id] = PuzzleCard(id: id, game: r.id, ply: i, kind: .move) }
            if m.threat != nil, cards[id + "t"] == nil { cards[id + "t"] = PuzzleCard(id: id + "t", game: r.id, ply: i, kind: .threat) }
        }
    }

    /// Works out each puzzle's full solution with Stockfish (a few seconds each), in the order you'll get them.
    func preparePuzzles(game: String? = nil, limit: Int = .max) async {
        let user = username
        let todo = cards.values.filter { $0.kind == .move && ($0.line?.version ?? 0) < PuzzleLine.currentVersion && (game == nil || $0.game == game) }
        let first = PuzzleQueue.ordered(PuzzleQueue.capped(todo, report: report), report: report).map(\.id), early = Set(first)
        let ids = first + todo.filter { !early.contains($0.id) }.sorted { $0.due < $1.due }.map(\.id)
        let batch = ids.prefix(limit)
        for (i, id) in batch.enumerated() {
            guard username == user, let c = cards[id], let r = report(c.game), c.ply < r.moves.count else { continue }
            let line = await PuzzleMaker.make(r, ply: c.ply)
            guard username == user else { return }
            cards[id]?.line = line
            if i % 5 == 4 || i == batch.count - 1 { save() }
        }
    }

    /// Names the tactic in puzzles made before the app knew it. No engine needed.
    private func nameThemes() {
        let user = username
        let todo = cards.values.compactMap { c -> (PuzzleCard, GameReport)? in
            guard let l = c.line, !l.skip, l.version == PuzzleLine.currentVersion, l.named != Tactics.version, let r = report(c.game) else { return nil }
            return (c, r)
        }
        guard !todo.isEmpty else { return }
        Task {
            let named = await Task.detached(priority: .utility) {
                todo.map { c, r -> (String, PuzzleLine) in var l = c.line!; l.name(r, ply: c.ply); return (c.id, l) }
            }.value
            guard username == user else { return }
            var all = cards
            for (id, l) in named { all[id]?.line = l }
            cards = all; save()
        }
    }

    /// Puzzles where they had just gone wrong and you didn't make them pay.
    func isGift(_ c: PuzzleCard) -> Bool { c.kind == .move && report(c.game)?.missedGift(at: c.ply) == true }
    /// How many of your puzzles there are of each kind, most common first.
    var themeCounts: [(name: String, count: Int)] {
        let ready = cards.values.filter { $0.kind == .move && $0.line?.skip == false && report($0.game) != nil }
        return Dictionary(grouping: ready) { $0.line?.theme ?? "" }.filter { !$0.key.isEmpty }
            .map { (name: $0.key, count: $0.value.count) }.sorted { ($1.count, $0.name) < ($0.count, $1.name) }
    }
    var giftCount: Int { cards.values.filter { $0.line?.skip == false && isGift($0) }.count }

    // Won games that got away, to play again and finish.
    private func addFinish(_ r: GameReport) {
        let id = r.id + "#f"
        guard cards[id] == nil, let ply = r.letSlip else { return }
        cards[id] = PuzzleCard(id: id, game: r.id, ply: ply, kind: .finish)
    }
    var dueFinishes: [PuzzleCard] {
        cards.values.filter { $0.kind == .finish && $0.due <= Date() && reports[$0.game] != nil }
            .sorted { (reports[$0.game]!.ended, $0.id) > (reports[$1.game]!.ended, $1.id) }
    }

    /// The next ones to do, in order.
    var duePuzzles: [PuzzleCard] { due(.move) }
    var dueThreats: [PuzzleCard] { due(.threat) }
    private func due(_ kind: PuzzleCard.Kind) -> [PuzzleCard] {
        PuzzleQueue.ordered(PuzzleQueue.capped(cards.values.filter { $0.kind == kind }, report: report).filter { $0.due <= Date() }, report: report)
    }
    /// Every puzzle that's due, with a game's smaller mistakes too: for practicing one theme.
    var everyDuePuzzle: [PuzzleCard] {
        PuzzleQueue.ordered(cards.values.filter { $0.kind == .move && $0.line?.skip != true && $0.due <= Date() && report($0.game) != nil }, report: report)
    }
    func grade(_ id: String, solved ok: Bool) {
        guard var c = cards[id] else { return }
        c.record(solved: ok); cards[id] = c; save()
        if c.kind == .move {
            if puzzleDay != today { puzzleDay = today; tried = 0; solved = 0 }
            tried += 1; if ok { solved += 1 }
        }
    }
    static func day(_ d: Date = Date(), _ cal: Calendar = .current) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    private var today: String { Self.day() }
    var solvedToday: Int { puzzleDay == today ? solved : 0 }
    /// What's left of today's puzzles: everything due, up to the daily limit.
    var dueToday: Int { due(at: Date()) }
    /// How many puzzles will be waiting at a later time, for that day's reminder.
    func due(at t: Date) -> Int {
        let n = PuzzleQueue.capped(cards.values.filter { $0.kind == .move }, report: report).filter { $0.due <= t }.count
        return min(n, max(0, dailyPuzzles - (puzzleDay == Self.day(t) ? tried : 0)))
    }

    // Opening moves to review, on the same schedule as puzzles.
    static func openingID(_ white: Bool, _ epd: String) -> String { "o " + OpeningBook.key(white, epd) }
    /// Popular openings to look at while your own book is built.
    private func useStarterBook() {
        guard book == nil, !username.isEmpty, let b = OpeningBook.starterBook(for: username) else { return }
        book = b
    }
    /// Moves to fix come up for review by themselves; the rest are added when you miss them in practice.
    private func addOpeningCards() {
        guard book?.starter != true else { return }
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
    func favorites(white: Bool) -> [String] {
        favoriteList.split(separator: "\n").filter { $0.hasPrefix(white ? "w " : "b ") }.map { String($0.dropFirst(2)) }
    }
    func isFavorite(_ name: String, white: Bool) -> Bool { favorites(white: white).contains(name) }
    func toggleFavorite(_ name: String, white: Bool) {
        let id = (white ? "w " : "b ") + name
        var all = favoriteList.split(separator: "\n").map(String.init)
        if all.contains(id) { all.removeAll { $0 == id } } else { all.append(id) }
        objectWillChange.send(); favoriteList = all.joined(separator: "\n")
    }
    /// Works out a position the book hasn't reached. True if it added one.
    func fillBook(_ white: Bool, _ pos: Position, line: [String]) async -> Bool {
        let k = OpeningBook.key(white, pos.epd), user = username
        if let n = book?.nodes[k], n.myTurn, n.bookMove == nil {   // from your games, but no answer picked yet
            guard let fixed = await OpeningBuilder.scored(n, urgent: true), username == user else { return false }
            book?.nodes[k] = fixed
            return true
        }
        guard book != nil, book?.nodes[k] == nil, !pos.legalMoves().isEmpty,
              let n = await OpeningBuilder.node(at: pos, white: white, line: line), username == user, book?.nodes[k] == nil else { return false }
        book?.nodes[k] = n
        return true
    }
    var streak: Int { Self.streak(Set(trainedOn), now: Date()) }
    /// Days in a row, ending today or yesterday. Counts calendar days: one can be 23 or 25 hours long.
    static func streak(_ days: Set<String>, now: Date, _ cal: Calendar = .current) -> Int {
        var n = 0, d = cal.startOfDay(for: now)
        func back() { d = cal.startOfDay(for: cal.date(byAdding: .day, value: -1, to: d)!) }
        if !days.contains(day(d, cal)) { back() }
        while days.contains(day(d, cal)) { n += 1; back() }
        return n
    }
    var trainedToday: Bool { trainedOn.contains(today) }
    func markTrained() {
        if !trainedOn.contains(today) { trainedOn.append(today); save() }
        Notifications.rescheduleReminder()
    }

    /// Fixes your goals once there are enough games, and raises one a week after you reach it.
    private func settleGoals() {
        for speed in ["rapid", "blitz", "bullet"] {
            if let g = Goals.make(self, speed: speed), !g.provisional {
                let t = (goalTargets[speed] ?? g.targets).settled(g, now: Date())
                if t != goalTargets[speed] { goalTargets[speed] = t }
            }
        }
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
    enum Kind: String, Codable { case move, threat, opening, finish }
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
    /// Solving it before it's due is extra practice: it counts, but doesn't push the next review further away.
    mutating func record(solved: Bool, now: Date = Date()) {
        if solved && due > now { solves += 1 } else { grade(solved: solved) }
    }
    mutating func grade(solved: Bool) {
        if solved { solves += 1; box = min(box + 1, Self.gaps.count - 1) } else { misses += 1; box = 0 }
        due = Date().addingTimeInterval((solved ? Self.gaps[box] : 1) * 86400 - 3600)
    }
}
