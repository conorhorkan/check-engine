import Foundation

/// The Loop: find the habit that costs you the most, train it for two weeks, then check your real games.
enum Habit: String, Codable, CaseIterable {
    case converting, spotting, blunders

    var title: String {
        switch self { case .converting: "Winning when ahead"; case .spotting: "Spotting the big moments"; case .blunders: "Fewer blunders" }
    }
    var leak: String {
        switch self { case .converting: "You're ahead, then you don't win"; case .spotting: "You miss the moment that decides it"; case .blunders: "Blunders decide your games" }
    }
    var rule: String {
        switch self {
        case .converting: "When you're ahead, trade pieces before you attack."
        case .spotting: "When there's a check, a capture or a threat on the board, stop."
        case .blunders: "Before you let go of a piece, look at what it leaves behind."
        }
    }
    var drills: [SessionFlow.Step] {
        switch self {
        case .converting: [.closer, .critical, .puzzles]
        case .spotting: [.critical, .puzzles, .threats]
        case .blunders: [.puzzles, .threats, .critical]
        }
    }
    /// How often it went wrong in one game, out of how many chances.
    func count(_ r: GameReport) -> (hits: Int, chances: Int) {
        switch self {
        case .converting: return r.wasAhead ? (r.result == "win" ? 0 : 1, 1) : (0, 0)
        case .spotting:
            let c = r.moves.indices.filter(r.isCritical)
            return (c.filter { r.moves[$0].category != .great }.count, c.count)
        case .blunders: return (r.blunders, 1)
        }
    }
    func show(_ rate: Double) -> String { self == .blunders ? String(format: "%.1f", rate) : "\(Int((rate * 100).rounded()))%" }
    /// e.g. "27 of 58 not won"
    func basis(_ t: Tally) -> String {
        switch self {
        case .converting: "\(t.hits) of \(t.chances) not won"
        case .spotting: "\(t.hits) of \(t.chances) missed"
        case .blunders: "a game, over \(t.chances) game\(t.chances == 1 ? "" : "s")"
        }
    }
    /// Chances needed after you start before anything can be said.
    var enough: Int { self == .blunders ? 20 : 40 }
}

extension GameReport {
    var wasAhead: Bool { moves.contains { (playedWhite ? $0.after : -$0.after) >= 150 } }
}

/// One habit counted over some games.
struct Tally: Equatable {
    var games: [(hits: Int, chances: Int)] = []
    static func == (a: Tally, b: Tally) -> Bool { a.games.map(\.hits) == b.games.map(\.hits) && a.games.map(\.chances) == b.games.map(\.chances) }
    init(_ games: [(hits: Int, chances: Int)]) { self.games = games.filter { $0.chances > 0 } }
    init(_ h: Habit, _ rs: [GameReport]) { self.init(rs.map(h.count)) }

    var hits: Int { games.map(\.hits).reduce(0, +) }
    var chances: Int { games.map(\.chances).reduce(0, +) }
    var rate: Double { chances == 0 ? 0 : Double(hits) / Double(chances) }
    /// How far off the rate could be. Counted by game, because mistakes come in bunches.
    var variance: Double {
        let n = Double(games.count)
        guard n > 1 else { return 1 }
        let s = games.map { pow(Double($0.hits) - rate * Double($0.chances), 2) }.reduce(0, +)
        return s * n / (n - 1) / pow(Double(chances), 2)
    }
}

enum Verdict: Equatable {
    case working, nothing, early(Reason)
    enum Reason: Equatable { case fewGames, fewDays, leaning }

    /// `days`: how long it has run. `trained`: how many of those days you trained.
    static func of(_ h: Habit, before: Tally, after: Tally, days: Int, trained: Int) -> Verdict {
        guard after.chances >= h.enough, before.chances >= h.enough / 2 else { return .early(.fewGames) }
        guard trained >= 7 else { return .early(.fewDays) }
        let gain = before.rate - after.rate, error = max(sqrt(before.variance + after.variance), 0.0001)
        if gain / error >= 1.28 { return .working }                 // luck alone would do this about one time in ten
        if gain / error >= 0.5, days < 28 { return .early(.leaning) }
        return .nothing
    }
}

struct Loop: Codable, Equatable {
    struct Focus: Codable, Equatable {
        let habit: Habit
        let speed: String
        let started: Date
        var days = 14
        func day(_ now: Date = Date(), _ cal: Calendar = .current) -> Int {
            (cal.dateComponents([.day], from: cal.startOfDay(for: started), to: cal.startOfDay(for: now)).day ?? 0) + 1
        }
        func isUp(_ now: Date = Date()) -> Bool { day(now) > days }
        /// The calendar day `n`, counted from 1.
        func date(_ n: Int, _ cal: Calendar = .current) -> Date { cal.date(byAdding: .day, value: n - 1, to: cal.startOfDay(for: started)) ?? started }
    }
    struct Past: Codable, Equatable { let habit: Habit; let worked: Bool; let ended: Date }

    var focus: Focus? = nil
    var past: [Past] = []

    /// Points dropped in games you didn't win, each counted once: you were ahead, or you missed the one move that decided it, or it was some other mistake.
    static func points(_ rs: [GameReport]) -> [Habit: Double] {
        var p: [Habit: Double] = [:]
        for r in rs where r.result != "win" {
            let cause: Habit = r.wasAhead ? .converting : r.keyPly.map(r.isCritical) == true ? .spotting : .blunders
            p[cause, default: 0] += r.result == "draw" ? 0.5 : 1
        }
        return p
    }
    /// Costliest first. Ones that training did nothing for in the last two months go to the back.
    func ranked(_ points: [Habit: Double], now: Date = Date()) -> [Habit] {
        func stale(_ h: Habit) -> Int { past.contains { $0.habit == h && !$0.worked && now.timeIntervalSince($0.ended) < 60 * 86400 } ? 1 : 0 }
        let order = Habit.allCases
        return order.sorted { a, b in
            (stale(a), -(points[a] ?? 0), order.firstIndex(of: a)!) < (stale(b), -(points[b] ?? 0), order.firstIndex(of: b)!)
        }
    }
    /// A habit that worked comes back once a week, so it doesn't fade.
    func refresher(now: Date = Date(), _ cal: Calendar = .current) -> Habit? {
        past.last { p in
            let d = cal.dateComponents([.day], from: cal.startOfDay(for: p.ended), to: cal.startOfDay(for: now)).day ?? 0
            return p.worked && p.habit != focus?.habit && d > 0 && d % 7 == 0
        }?.habit
    }
}

extension AppStore {
    static let baseline = 60     // games the "before" number comes from, at most

    private func reviewed(_ speed: String) -> [GameReport] { reports.values.filter { $0.timeClass == speed }.sorted { $0.ended < $1.ended } }
    var recentReviewed: [GameReport] { Array(reviewed(goalSpeed).suffix(Self.baseline)) }

    /// The habits with their cost, or nothing until there are ten reviewed games.
    var leaks: (order: [Habit], points: [Habit: Double], games: [GameReport])? {
        let rs = recentReviewed, p = Loop.points(rs)
        guard rs.count >= 10, !p.isEmpty else { return nil }
        return (loop.ranked(p), p, rs)
    }
    func before(_ f: Loop.Focus) -> Tally { Tally(f.habit, Array(reviewed(f.speed).filter { $0.ended < f.started }.suffix(Self.baseline))) }
    func after(_ f: Loop.Focus) -> Tally {
        let end = f.date(f.days + 1)
        return Tally(f.habit, reviewed(f.speed).filter { $0.ended >= f.started && $0.ended < end })
    }
    func trained(_ f: Loop.Focus) -> Int { (1...f.days).filter { trainedOn.contains(Self.day(f.date($0))) }.count }
    func verdict(_ f: Loop.Focus) -> Verdict { .of(f.habit, before: before(f), after: after(f), days: f.days, trained: trained(f)) }
    /// The Stats goal where there is one, so the two never disagree.
    func goal(_ h: Habit, speed: String, from t: Tally) -> Double {
        let set = goalTargets[speed]
        switch h {
        case .converting: return set.map { $0.lostFromBetter.goal / 100 } ?? t.rate * 0.5
        case .blunders: return set?.blunders.goal ?? GoalTargets.blunders(from: t.rate)
        case .spotting: return t.rate * 0.7
        }
    }

    func startFocus(_ h: Habit) { loop.focus = .init(habit: h, speed: goalSpeed, started: Date()); save() }
    func extendFocus() {
        guard let f = loop.focus else { return }
        loop.focus?.days = max(f.days, f.day() - 1) + 7     // from today, even if you come back late
        save()
    }
    /// Closes the focus. `worked` is nil when you stopped it yourself, which says nothing about the training.
    func endFocus(worked: Bool?) {
        guard let f = loop.focus else { return }
        if let worked { loop.past.append(.init(habit: f.habit, worked: worked, ended: Date())) }
        loop.focus = nil; save()
    }
}
