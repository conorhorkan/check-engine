import Foundation

/// Says in plain words why a move was bad, from Stockfish's line after it. Only claims what the line shows.
struct Why: Equatable {
    var reason: String
    var reply: String?      // their best answer (uci)
    var short = ""          // the same for a list, e.g. "Qd7 allowed mate in 2"

    /// `line`: Stockfish's line from the position after your move, their answer first.
    static func explain(_ r: GameReport, ply: Int, line: [String]) -> Why {
        let m = r.moves[ply], sign = r.playedWhite ? 1 : -1
        let start = r.position(before: ply), after = r.position(before: ply + 1)
        let was = sign * m.before, now = sign * m.after
        if after.isStalemate { return Why(reason: "\(m.san) is stalemate, so the game is a draw.", short: "\(m.san) was stalemate") }

        let first = line.first.flatMap { Move(uci: $0) }.flatMap { after.isLegal($0) ? $0 : nil }
        let san = first.map { after.san($0) }
        func out(_ s: String, _ short: String) -> Why { Why(reason: s, reply: first?.uci, short: short) }

        if now <= -9000 {
            let n = max(1, (10000 + now) / 10)
            guard let san else { return out("\(m.san) lets them force mate.", "\(m.san) allowed mate") }
            return out(n == 1 ? "\(m.san) lets them play \(san): checkmate." : "\(m.san) lets them force mate in \(n), starting with \(san).",
                       n == 1 ? "\(m.san) allowed checkmate" : "\(m.san) allowed mate in \(n)")
        }
        if was >= 9000, now < 9000 {
            let n = max(1, (10000 - was) / 10)
            return out(n == 1 ? "\(m.bestSan) was checkmate." : "You had mate in \(n), starting with \(m.bestSan).", n == 1 ? "Missed checkmate" : "Missed mate in \(n)")
        }

        let mine = r.playedWhite
        let kept = settled(m.bestLine, from: start).map { Swing(from: start, to: $0, mine: mine) }
        // What your move costs, counted from before it, so an even trade isn't called a loss.
        var cost: Swing?
        if let san, let end = settled(line, from: after) {
            var s = Swing(from: start, to: end, mine: mine)
            if s.promoted { s = Swing(lost: [], won: []) }   // too tangled to sum up in a phrase
            cost = s
            // A pawn or two aren't the story when the game is lost with them.
            if s.net <= -2, now > -500 || s.queened || s.lost.contains(where: { $0 != .pawn }), s.net - max(kept?.net ?? 0, 0) <= -2, was - now >= 150 {
                if s.queened { return out("\(san) lets them make a new queen.", "\(m.san) let them queen") }
                let how = switch Tactics.theme(solution: [line[0]], line: line, from: after, threat: nil) {
                case "Fork": "\(san) is a fork"
                case "Pin": "\(san) is a pin"
                case "Skewer": "\(san) is a skewer"
                case "Discovered attack": "\(san) is a discovered attack"
                case "Trapped piece": "\(san) traps a piece"
                default: ""
                }
                return out(how.isEmpty ? "After \(m.san), \(san) wins \(s.words)." : "\(how) and wins \(s.words).", "\(m.san) lost \(s.words)")
            }
            // Your move took something, and their answer takes a good part of it back.
            let back = Swing(from: after, to: end, mine: mine)
            if s.net >= 2, back.net <= -2, !back.promoted, !back.queened, was - now >= 150 { return out("After \(m.san), \(san) wins back \(back.words).", "\(m.san) gave back \(back.words)") }
        }
        if let k = kept, !k.promoted, k.net >= 2, (cost?.net ?? 0) < 2, was - now >= 150 { return out("You missed \(m.bestSan), which wins \(k.flipped.words).", "Missed \(k.flipped.words)") }

        // No piece won or lost: say what changes on the board. Only what the better move would have avoided.
        if let k = kept, k.promoted, cost?.promoted != true { return out("You missed \(m.bestSan), which gets you a new queen.", "Missed a new queen") }
        if let run = ownRunner(m.bestLine, from: start, mine: mine), ownRunner(line, from: after, mine: mine) == nil {
            return out("You missed \(m.bestSan): your \(Trouble.file(run))-pawn runs toward queening.", "Missed your \(Trouble.file(run))-pawn running")
        }
        let fine = Set(Trouble.all(m.bestLine, from: start, mine: mine).map(\.kind))
        let bad = san == nil ? [] : Trouble.all(line, from: after, mine: mine).filter { !fine.contains($0.kind) }
        if let san, let t = bad.first, t.kind != .tempo { return out("After \(san) \(t.text).", "\(m.san) \(t.short)") }
        if let san, let c = cost, !c.promoted, c.lost == [.pawn], c.won.isEmpty, (kept?.net ?? 0) >= 0 { return out("After \(m.san), \(san) wins a pawn.", "\(m.san) lost a pawn") }
        if let k = kept, !k.promoted, k.won == [.pawn], k.lost.isEmpty, (cost?.net ?? 0) <= 0 { return out("You missed \(m.bestSan), which wins a pawn.", "Missed a pawn") }
        if let san, let t = bad.first { return out("After \(san) \(t.text).", "\(m.san) \(t.short)") }

        let theirs = now <= -500 ? "a winning position" : "the better position"
        let brief = now <= -500 ? "\(m.san) lost the game" : was > 50 && now <= 50 ? "\(m.san) lost the advantage" : now < -50 ? "\(m.san) made it worse" : "\(m.san) gave up ground"
        guard let san else { return out(now < -50 ? "It leaves them with \(theirs)." : "It gives away most of your advantage.", brief) }
        if now < -50 { return out("After \(san) they have \(theirs).", brief) }
        return out(now <= 50 ? "After \(san) your advantage is gone." : "After \(san) you're still better, but by much less.", brief)
    }

    private static func ownRunner(_ line: [String], from p: Position, mine: Bool) -> Square? {
        var ps = [p], ms: [Move] = []
        for u in line.prefix(8) {
            guard let m = Move(uci: u), ps.last!.isLegal(m) else { break }
            ms.append(m); ps.append(ps.last!.played(m))
        }
        return Trouble.runner(ps, ms, white: mine)
    }

    // MARK: in a list

    @MainActor private static var known: [String: String] = [:]
    /// What decided the game, then the opening, e.g. "Qd7 allowed mate in 2" and "Sicilian Defense".
    @MainActor static func summary(_ r: GameReport) -> [String] {
        let family = r.opening.map(OpeningNames.family)
        guard let k = r.keyPly, k < r.moves.count else { return [family].compactMap { $0 } }
        let m = r.moves[k], id = "\(r.id) \(k) \(m.after)"
        if known[id] == nil { known[id] = explain(r, ply: k, line: r.answer(to: k)).short }
        return [known[id], family].compactMap { $0 }
    }

    /// The last calm position in a line: no check, and no capture just made or about to be.
    static func settled(_ line: [String], from p: Position) -> Position? {
        var q = p, calm: Position?, took = false
        for u in line.prefix(8) {
            guard let m = Move(uci: u), q.isLegal(m) else { return calm }
            let takes = q.isCapture(m)
            if !takes, !q.inCheck { calm = q }
            q = q.played(m); took = takes
        }
        return !took && !q.inCheck ? q : calm
    }

    /// Pieces that came off between two positions.
    struct Swing {
        var lost: [PieceKind] = [], won: [PieceKind] = []
        var queened = false     // they made a new queen
        var promoted = false    // you did
        var net: Int { won.map(\.value).reduce(0, +) - lost.map(\.value).reduce(0, +) - (queened ? 8 : 0) }
        var flipped: Swing { Swing(lost: won, won: lost) }

        init(lost: [PieceKind], won: [PieceKind]) { self.lost = lost; self.won = won }
        init(from a: Position, to b: Position, mine: Bool) {
            func n(_ p: Position, _ k: PieceKind, _ w: Bool) -> Int { p.board.filter { $0 == Piece(k, white: w) }.count }
            for k in [PieceKind.queen, .rook, .bishop, .knight, .pawn] {
                lost += Array(repeating: k, count: max(0, n(a, k, mine) - n(b, k, mine)))
                won += Array(repeating: k, count: max(0, n(a, k, !mine) - n(b, k, !mine)))
            }
            queened = n(b, .queen, !mine) > n(a, .queen, !mine)
            promoted = n(b, .queen, mine) > n(a, .queen, mine)
            // Even trades cancel out.
            for k in lost { if let i = won.firstIndex(of: k) { won.remove(at: i); lost.remove(at: lost.firstIndex(of: k)!) } }
            for k in lost where k.value == 3 { if let i = won.firstIndex(where: { $0.value == 3 }) { won.remove(at: i); lost.remove(at: lost.firstIndex(of: k)!) } }
        }
        /// What the side that comes out ahead wins, e.g. "a knight" or "a rook for a bishop".
        var words: String {
            func name(_ k: [PieceKind]) -> String? {
                switch k.count {
                case 1: return "a \(k[0])"
                case 2 where k[0] == k[1]: return "two \(k[0])s"
                case 2: return "a \(k[0]) and a \(k[1])"
                default: return nil
                }
            }
            if let l = name(lost) {
                if won.isEmpty { return l }
                if let w = name(won) { return "\(l) for \(w)" }
            }
            return net <= -5 ? "a lot of material" : "material"
        }
    }
}

extension GameReport {
    /// Stockfish's line after a move of yours, from the review. Empty if the game ended there.
    func answer(to ply: Int) -> [String] {
        guard ply + 1 < moves.count else { return [] }
        return moves[ply + 1].bestLine.isEmpty ? [moves[ply + 1].best] : moves[ply + 1].bestLine
    }
}
