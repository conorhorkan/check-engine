import Foundation

/// Which of your mistakes to practice first. New ones go by what they cost and how recent they are, at most three a game;
/// ones you've already tried come back on their schedule. The two take turns, so neither holds the other up.
enum PuzzleQueue {
    static let perGame = 3
    static let halfLife = 10.0      // days until a mistake counts half as much

    static func worth(drop: Double, ended: Date, now: Date = Date()) -> Double {
        drop * pow(0.5, max(0, now.timeIntervalSince(ended) / 86400) / halfLife)
    }
    private static func tried(_ c: PuzzleCard) -> Bool { c.solves + c.misses > 0 }
    private static func cost(_ c: PuzzleCard, _ report: (String) -> GameReport?) -> Double {
        guard let r = report(c.game), c.ply < r.moves.count else { return 0 }
        return r.drop(at: c.ply)
    }

    /// Leaves out the smaller mistakes of a game. One you've tried always stays. `cards`: all of one kind, due or not.
    static func capped(_ cards: [PuzzleCard], report: (String) -> GameReport?) -> [PuzzleCard] {
        Dictionary(grouping: cards.filter { $0.line?.skip != true && report($0.game) != nil }, by: \.game).values.flatMap { g -> [PuzzleCard] in
            guard g.count > perGame else { return g }
            let top = Set(g.map { ($0, cost($0, report)) }.sorted { ($0.1, $1.0.ply) > ($1.1, $0.0.ply) }.prefix(perGame).map(\.0.id))
            return g.filter { top.contains($0.id) || tried($0) }
        }
    }

    static func ordered(_ due: [PuzzleCard], report: (String) -> GameReport?, now: Date = Date()) -> [PuzzleCard] {
        let back = due.filter(tried).sorted { ($0.due, $0.id) < ($1.due, $1.id) }
        let new = due.filter { !tried($0) }.map { ($0, worth(drop: cost($0, report), ended: report($0.game)?.ended ?? .distantPast, now: now)) }
            .sorted { ($0.1, $0.0.id) > ($1.1, $1.0.id) }.map(\.0)
        var out: [PuzzleCard] = []
        for i in 0..<max(new.count, back.count) {
            if i < new.count { out.append(new[i]) }
            if i < back.count { out.append(back[i]) }
        }
        return out
    }
}
