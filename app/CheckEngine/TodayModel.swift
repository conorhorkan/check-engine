import Foundation

/// The rolling 7-day scoreboard, built from the player's Chess.com games.
@MainActor
final class TodayModel: ObservableObject {
    enum Phase: Equatable { case loading, ready, failed(String) }

    struct Day: Identifiable { let id: Int; let label: String; let net: Int?; let date: Date }

    struct Row: Identifiable {
        enum Result { case win, loss, draw }
        let id: String
        let result: Result
        let title: String
        let meta: String
        let diff: Int?
        let ended: Date
    }

    @Published var phase: Phase = .loading
    @Published var won = 0
    @Published var lost = 0
    @Published var drawn = 0
    @Published var rating: Int?
    @Published var days: [Day] = []
    @Published var recent: [Row] = []

    nonisolated private static let draws: Set<String> = ["agreed", "repetition", "stalemate", "insufficient", "50move", "timevsinsufficient"]

    func load(username: String, speed: String, now: Date = Date()) async {
        let store = AppStore.shared
        show(store.games, username: username, speed: speed, now: now)
        await store.refresh()
        if store.games.isEmpty {
            phase = .failed(store.loadError ?? "No games yet. Play one on Chess.com, then pull down.")
        } else { show(store.games, username: username, speed: speed) }
    }

    /// Puts these games on the scoreboard. Called whenever they change, and when you come back to the app.
    func show(_ games: [ChessCom.Game], username: String, speed: String, now: Date = Date()) {
        guard !games.isEmpty, !username.isEmpty else { return }
        apply(games, username: username, speed: speed, now: now); phase = .ready
    }

    nonisolated static func result(_ s: ChessCom.Side) -> Row.Result {
        s.result == "win" ? .win : draws.contains(s.result) ? .draw : .loss
    }

    func apply(_ games: [ChessCom.Game], username: String, speed: String, now: Date) {
        let diff = Self.changes(games, username)

        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: now))!
        let speedGames = games.filter { $0.time_class == speed }
        let week = speedGames.filter { $0.ended >= start }
        won = week.filter { Self.result($0.side(of: username).me) == .win }.count
        lost = week.filter { Self.result($0.side(of: username).me) == .loss }.count
        drawn = week.filter { Self.result($0.side(of: username).me) == .draw }.count
        rating = speedGames.last { $0.rated ?? false }?.side(of: username).me.rating

        let dayName = DateFormatter(); dayName.dateFormat = "EEE"
        days = (0..<7).map { i in
            let d0 = cal.date(byAdding: .day, value: i, to: start)!, d1 = cal.date(byAdding: .day, value: 1, to: d0)!
            let those = week.filter { $0.ended >= d0 && $0.ended < d1 }
            let net = those.isEmpty ? nil : those.reduce(0) { $0 + (diff[$1.url] ?? 0) }
            return Day(id: i, label: String(dayName.string(from: d0).prefix(2)).uppercased(), net: net, date: d0)
        }

        recent = Array(Self.rows(games.suffix(8), username: username, diff: diff))
    }

    /// Rating change per rated game, each speed on its own.
    static func changes(_ games: [ChessCom.Game], _ username: String) -> [String: Int] {
        var last: [String: Int] = [:], diff: [String: Int] = [:]
        for g in games where g.rated ?? false {
            let me = g.side(of: username).me
            if let prev = last[g.time_class] { diff[g.url] = me.rating - prev }
            last[g.time_class] = me.rating
        }
        return diff
    }

    /// Games as list rows, newest first. `games` is every game, so the rating changes come out right.
    static func rows(_ games: [ChessCom.Game], username: String, keep: (ChessCom.Game) -> Bool) -> [Row] {
        rows(games.filter(keep), username: username, diff: changes(games, username))
    }
    private static func rows(_ games: some BidirectionalCollection<ChessCom.Game>, username: String, diff: [String: Int]) -> [Row] {
        let when = DateFormatter(); when.dateFormat = "MMM d, h:mm a"
        return games.reversed().map { g in
            let s = g.side(of: username), r = result(s.me)
            let verb = r == .win ? "Beat" : r == .draw ? "Drew with" : "Lost to"
            return Row(id: g.url, result: r, title: "\(verb) \(article(s.them.rating)) \(s.them.rating)",
                       meta: "\(when.string(from: g.ended)) · \(g.time_class.capitalized)\((g.rated ?? false) ? "" : " · unrated")",
                       diff: diff[g.url], ended: g.ended)
        }
    }

    /// "a 1328", "an 832", "an 1100".
    nonisolated static func article(_ n: Int) -> String {
        String(n).first == "8" || (1100..<1200).contains(n) || (1800..<1900).contains(n) ? "an" : "a"
    }
}
