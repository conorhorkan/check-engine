import Foundation

/// The rolling 7-day scoreboard, built from the player's Chess.com games.
@MainActor
final class TodayModel: ObservableObject {
    enum Phase: Equatable { case loading, ready, failed(String) }

    struct Day: Identifiable { let id: Int; let label: String; let net: Int? }

    struct Row: Identifiable {
        enum Result { case win, loss, draw }
        let id: String
        let result: Result
        let title: String
        let meta: String
        let diff: Int?
    }

    @Published var phase: Phase = .loading
    @Published var won = 0
    @Published var lost = 0
    @Published var drawn = 0
    @Published var rating: Int?
    @Published var days: [Day] = []
    @Published var recent: [Row] = []
    @Published var session = "Today: 15 minutes of puzzles from your games"

    private static let draws: Set<String> = ["agreed", "repetition", "stalemate", "insufficient", "50move", "timevsinsufficient"]

    func load(username: String, speed: String, now: Date = Date()) async {
        if case .failed = phase { phase = .loading }
        do {
            let games = try await ChessCom.recentGames(username)
            apply(games, username: username, speed: speed, now: now)
            phase = .ready
        } catch ChessCom.Failure.offline {
            phase = .failed("You're offline. Pull down to try again.")
        } catch ChessCom.Failure.notFound {
            phase = .failed("Chess.com can't find \(username). Check the name in Settings.")
        } catch {
            phase = .failed("Chess.com isn't answering right now. Pull down to try again.")
        }
    }

    private func result(_ s: ChessCom.Side) -> Row.Result {
        s.result == "win" ? .win : Self.draws.contains(s.result) ? .draw : .loss
    }

    func apply(_ games: [ChessCom.Game], username: String, speed: String, now: Date) {
        // Rating change per rated game, per speed.
        var last: [String: Int] = [:], diff: [String: Int] = [:]
        for g in games where g.rated ?? false {
            let me = g.side(of: username).me
            if let prev = last[g.time_class] { diff[g.url] = me.rating - prev }
            last[g.time_class] = me.rating
        }

        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: now))!
        let speedGames = games.filter { $0.time_class == speed }
        let week = speedGames.filter { $0.ended >= start }
        won = week.filter { result($0.side(of: username).me) == .win }.count
        lost = week.filter { result($0.side(of: username).me) == .loss }.count
        drawn = week.filter { result($0.side(of: username).me) == .draw }.count
        rating = last[speed]

        let dayName = DateFormatter(); dayName.dateFormat = "EEE"
        days = (0..<7).map { i in
            let d0 = cal.date(byAdding: .day, value: i, to: start)!, d1 = cal.date(byAdding: .day, value: 1, to: d0)!
            let those = week.filter { $0.ended >= d0 && $0.ended < d1 }
            let net = those.isEmpty ? nil : those.reduce(0) { $0 + (diff[$1.url] ?? 0) }
            return Day(id: i, label: String(dayName.string(from: d0).prefix(2)).uppercased(), net: net)
        }

        let when = DateFormatter(); when.dateFormat = "MMM d, h:mm a"
        recent = games.suffix(8).reversed().map { g in
            let s = g.side(of: username), r = result(s.me)
            let verb = r == .win ? "Beat" : r == .draw ? "Drew with" : "Lost to"
            return Row(id: g.url, result: r, title: "\(verb) \(Self.article(s.them.rating)) \(s.them.rating)",
                       meta: "\(when.string(from: g.ended)) · \(g.time_class.capitalized)\((g.rated ?? false) ? "" : " · unrated")",
                       diff: diff[g.url])
        }

        if let g = speedGames.last, g.ended >= cal.startOfDay(for: now) || g.ended >= start {
            let s = g.side(of: username)
            switch result(s.me) {
            case .loss where s.them.rating > s.me.rating: session = "Today: your loss to a stronger player, then puzzles"
            case .loss: session = "Today: your last loss, then puzzles"
            default: session = "Today: 15 minutes of puzzles from your games"
            }
        } else {
            session = "No \(speed) games this week. Warm up with 15 minutes of puzzles"
        }
    }

    /// "a 1328", "an 832", "an 1100".
    static func article(_ n: Int) -> String {
        String(n).first == "8" || (1100..<1200).contains(n) || (1800..<1900).contains(n) ? "an" : "a"
    }
}
