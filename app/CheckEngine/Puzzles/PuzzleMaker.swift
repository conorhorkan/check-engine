import Foundation

/// The checked solution to one puzzle: your move, their best reply, your next move, ...
/// It carries on while one or two moves stand clearly above the rest, and always ends on a move of yours.
struct PuzzleLine: Codable, Hashable {
    static let currentVersion = 2
    var version = PuzzleLine.currentVersion
    var moves: [String] = []        // uci, alternating, starting with yours
    var accept: [[String]] = []     // for each of your moves: the moves that count as right
    var theme = ""
    var skip = false                // not a fair puzzle (several good answers, hopeless or already won)
    var named: Int? = nil           // the version of Tactics that chose `theme`
    var length: Int { accept.count }

    mutating func name(_ r: GameReport, ply: Int) {
        theme = Tactics.theme(solution: moves, line: r.moves[ply].bestLine, from: r.position(before: ply), threat: r.moves[ply].threat)
        named = Tactics.version
    }
}

enum PuzzleMaker {
    static let depth = 16
    static let maxMoves = 5

    static func make(_ r: GameReport, ply: Int) async -> PuzzleLine {
        let start = r.position(before: ply)
        let m = r.moves[ply]
        var line = PuzzleLine()
        var pos = start
        var pendingReply: String?

        for step in 0..<maxMoves {
            let res = await Stockfish.shared.search(fen: pos.fen, depth: depth, multiPV: 4)
            guard let best = res.best, let mv = Move(uci: best.move), pos.isLegal(mv) else { break }
            let top = WinChance.of(best.score)
            if step == 0 {
                // Is it still a mistake when Stockfish looks deeper, and is there something to find?
                guard let played = Move(uci: m.uci), pos.isLegal(played) else { line.skip = true; return line }
                let after = pos.played(played)
                let reply = after.legalMoves().isEmpty ? nil : await Stockfish.shared.search(fen: after.fen, depth: depth - 1).best
                let mine = after.isCheckmate ? 100 : WinChance.of(-(reply?.score ?? 0))
                let good = res.lines.filter { top - WinChance.of($0.score) < 4 }.map(\.move)
                if top - mine < 8 || top < 12 || mine > 80 || good.count > 2 || good.contains(m.uci) { line.skip = true; return line }
                line.accept.append(good)
            } else {
                // Go on only if every sound move can be accepted and the rest are clearly worse,
                // or the puzzle would mark good moves wrong.
                let mating = (best.mate ?? 0) > 0
                let good = res.lines.filter { mating ? ($0.mate ?? 0) > 0 : top - WinChance.of($0.score) < 4 }
                let next = res.lines.first { l in !good.contains { $0.move == l.move } }
                guard good.count <= 2, next == nil || mating || top - WinChance.of(next!.score) >= 7 else { break }
                line.moves.append(pendingReply!)
                line.accept.append(good.map(\.move))
            }
            line.moves.append(best.move)
            pos = pos.played(mv)
            guard step + 1 < maxMoves, !pos.legalMoves().isEmpty,
                  let reply = await Stockfish.shared.search(fen: pos.fen, depth: depth - 1).best,
                  let rm = Move(uci: reply.move), pos.isLegal(rm) else { break }
            pendingReply = reply.move
            pos = pos.played(rm)
            if pos.legalMoves().isEmpty { break }
        }
        if line.accept.isEmpty { line.skip = true } else { line.name(r, ply: ply) }
        return line
    }
}
