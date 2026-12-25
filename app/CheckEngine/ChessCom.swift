import Foundation

/// Chess.com's public API. No key or sign-in: games and ratings are public.
enum ChessCom {
    static let userAgent = "CheckEngine/0.1 (+https://github.com/conorhorkan/check-engine)"

    enum Failure: Error { case notFound, unavailable, offline }

    struct Player: Codable { let username: String; let avatar: String? }

    struct Side: Codable { let username: String; let rating: Int; let result: String }

    struct Game: Codable, Identifiable, Hashable {
        static func == (a: Game, b: Game) -> Bool { a.url == b.url }
        func hash(into h: inout Hasher) { h.combine(url) }
        let url: String
        let end_time: Int
        let time_class: String
        let rated: Bool?
        let rules: String
        let white: Side
        let black: Side
        let pgn: String?
        let time_control: String?
        var id: String { url }
        var ended: Date { Date(timeIntervalSince1970: TimeInterval(end_time)) }
        func side(of user: String) -> (me: Side, them: Side, white: Bool) {
            let w = white.username.lowercased() == user.lowercased()
            return w ? (white, black, true) : (black, white, false)
        }
    }

    private static func get(_ path: String) async throws -> Data {
        var req = URLRequest(url: URL(string: "https://api.chess.com/pub/" + path)!)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) } 
        catch { if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }; throw Failure.offline }
        switch (resp as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return data
        case 404, 410: throw Failure.notFound
        default: throw Failure.unavailable
        }
    }

    static func player(_ username: String) async throws -> Player {
        try JSONDecoder().decode(Player.self, from: try await get("player/\(username.lowercased())"))
    }

    /// Standard-chess games from the last `months` monthly archives, oldest first.
    static func recentGames(_ username: String, months: Int = 2) async throws -> [Game] {
        struct Archives: Decodable { let archives: [String] }
        struct Month: Decodable { let games: [Game] }
        let list = try JSONDecoder().decode(Archives.self, from: try await get("player/\(username.lowercased())/games/archives"))
        var games: [Game] = []
        for url in list.archives.suffix(months) {
            let path = url.replacingOccurrences(of: "https://api.chess.com/pub/", with: "")
            games += try JSONDecoder().decode(Month.self, from: try await get(path)).games
        }
        return games.filter { $0.rules == "chess" }.sorted { $0.end_time < $1.end_time }
    }

    /// Monthly archive URLs, oldest first.
    static func archives(_ username: String) async throws -> [String] {
        struct Archives: Decodable { let archives: [String] }
        return try JSONDecoder().decode(Archives.self, from: try await get("player/\(username.lowercased())/games/archives")).archives
    }

    /// Whether the month of an archive URL (…/2026/11) was over by `date`, with a day to spare for time zones.
    static func monthIsOver(_ url: String, at date: Date) -> Bool {
        let p = url.split(separator: "/").suffix(2).compactMap { Int($0) }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        guard p.count == 2, let end = cal.date(from: DateComponents(year: p[0], month: p[1] + 1, day: 2)) else { return false }
        return date >= end
    }

    /// One month's games (all rules; the caller filters).
    static func month(_ url: String) async throws -> [Game] {
        struct Month: Decodable { let games: [Game] }
        let path = url.replacingOccurrences(of: "https://api.chess.com/pub/", with: "")
        return try JSONDecoder().decode(Month.self, from: try await get(path)).games
    }
}
