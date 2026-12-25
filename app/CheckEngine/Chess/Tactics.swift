import Foundation

/// Names the idea behind a puzzle. A tactic only counts when it pays off: the line has to go on and take the piece it aimed at.
enum Tactics {
    static let version = 2
    static let punish = "Punish it"

    /// `solution`: the moves you have to find and their replies. `line`: the same, carried on by Stockfish.
    static func theme(solution: [String], line: [String], from start: Position, threat: String?) -> String {
        let full = line.starts(with: solution) ? line : solution
        var ps = [start], ms: [Move] = []
        for u in full {
            guard let m = Move(uci: u), ps.last!.isLegal(m) else { break }
            ms.append(m); ps.append(ps.last!.played(m))
        }
        guard let first = ms.first else { return "Best move" }
        let me = start.whiteToMove, n = min(solution.count, ms.count)

        if ps[n].isCheckmate { return backRank(ps[n], loser: !me) ? "Back-rank mate" : "Checkmate" }
        if let t = start[first.to], t.kind != .pawn, !start.attacked(first.to, byWhite: !me) { return "Free piece" }

        for i in stride(from: 0, to: n, by: 2) {
            let p = ps[i], q = ps[i + 1], m = ms[i]
            /// One of your next two moves takes the enemy piece that stood on `s`, wherever it went.
            func taken(_ s: Square) -> Bool {
                var at = s
                for j in (i + 1)..<min(i + 5, ms.count) {
                    if j % 2 == 1 { if ms[j].from == at { at = ms[j].to } }
                    else if ms[j].to == at { return true }
                }
                return false
            }
            if fork(m.to, in: q).contains(where: taken) { return "Fork" }
            for (front, back) in lines(from: m.to, in: q) {
                let f = q[front]!, b = q[back]!
                if f.kind != .king, b.kind == .king || b.kind.value > f.kind.value, taken(front) { return "Pin" }
                if f.kind == .king || f.kind.value > b.kind.value, taken(back) { return "Skewer" }
            }
            if uncovered(by: m, before: p, after: q).contains(where: taken) { return "Discovered attack" }
            if trapped(in: q).contains(where: taken) { return "Trapped piece" }
        }

        if let threat, let t = Move(uci: threat), let passed = start.passed(), passed.isLegal(t) {
            let after = passed.played(t)
            if after.isCheckmate { return "Stop the mate" }
            if !passed.isCapture(t), fork(t.to, in: after).count >= 2 { return "Stop a fork" }
            if let mine = passed[t.to], mine.kind != .pawn { return "Save your piece" }
            return "Stop the threat"
        }
        if ps[1].inCheck { return "Forcing check" }
        if start.isCapture(first) { return "Right capture" }
        switch start[first.from]?.kind {
        case .king: return "King safety"
        case .pawn: return "Pawn move"
        default: return "Better square"
        }
    }

    /// Mate along the king's home rank, boxed in by its own pieces.
    static func backRank(_ p: Position, loser: Bool) -> Bool {
        guard let k = p.king(white: loser), k.rank == (loser ? 0 : 7) else { return false }
        guard p.attackers(of: k, byWhite: !loser).contains(where: { $0.rank == k.rank && [.rook, .queen].contains(p[$0]!.kind) }) else { return false }
        let up = loser ? 8 : -8
        return (-1...1).allSatisfy { d in
            guard (0..<8).contains(k.file + d) else { return true }
            return p[k + up + d]?.white == loser
        }
    }

    /// Enemy pieces the one on `s` hits at once, when there are two or more worth hitting.
    static func fork(_ s: Square, in p: Position) -> [Square] {
        guard let me = p[s] else { return [] }
        let hit = (0..<64).filter { t in
            guard let x = p[t], x.white != me.white, x.kind != .pawn, p.attackers(of: t, byWhite: me.white).contains(s) else { return false }
            return x.kind == .king || x.kind.value > me.kind.value || !p.attacked(t, byWhite: x.white)
        }
        return hit.count >= 2 ? hit : []
    }

    /// Two enemy pieces in a row on a line from the bishop, rook or queen on `s`: (nearer, further). Pawns don't count.
    static func lines(from s: Square, in p: Position) -> [(Square, Square)] {
        guard let me = p[s], [.bishop, .rook, .queen].contains(me.kind) else { return [] }
        var dirs: [(Int, Int)] = []
        if me.kind != .rook { dirs += [(1, 1), (1, -1), (-1, 1), (-1, -1)] }
        if me.kind != .bishop { dirs += [(1, 0), (-1, 0), (0, 1), (0, -1)] }
        return dirs.compactMap { df, dr in
            var f = s.file + df, r = s.rank + dr, found: [Square] = []
            while (0..<8).contains(f), (0..<8).contains(r), found.count < 2 {
                let q = r * 8 + f
                if let x = p[q] { guard x.white != me.white, x.kind != .pawn else { return nil }; found.append(q) }
                f += df; r += dr
            }
            return found.count == 2 ? (found[0], found[1]) : nil
        }
    }

    /// Enemy pieces attacked by one of your line pieces only because `m` got out of the way.
    static func uncovered(by m: Move, before: Position, after: Position) -> [Square] {
        guard let me = after[m.to]?.white else { return [] }
        return (0..<64).filter { t in
            guard t != m.to, let x = after[t], x.white != me, x.kind != .pawn else { return false }
            let was = before.attackers(of: t, byWhite: me)
            return after.attackers(of: t, byWhite: me).contains { q in
                q != m.to && !was.contains(q) && (x.kind == .king || x.kind.value > after[q]!.kind.value || !after.attacked(t, byWhite: !me))
            }
        }
    }

    /// Pieces of the side to move that can be won where they stand and have nowhere safe to go.
    static func trapped(in p: Position) -> [Square] {
        let them = p.whiteToMove
        guard !p.inCheck else { return [] }
        let legal = p.legalMoves()
        func loses(_ s: Square, _ v: Int, in q: Position) -> Bool {
            let a = q.attackers(of: s, byWhite: !them)
            return a.contains { q[$0]!.kind != .king && q[$0]!.kind.value < v } || (!a.isEmpty && !q.attacked(s, byWhite: them))
        }
        return (0..<64).filter { s in
            guard let x = p[s], x.white == them, x.kind != .pawn, x.kind != .king, loses(s, x.kind.value, in: p) else { return false }
            return legal.filter { $0.from == s }.allSatisfy { m in
                (p[m.to]?.kind.value ?? 0) < x.kind.value && loses(m.to, x.kind.value, in: p.played(m))
            }
        }
    }
}

extension GameReport {
    /// The move before yours was their mistake, and yours gave a good part of it back.
    func missedGift(at ply: Int) -> Bool {
        guard ply > 0, ply < moves.count, moves[ply].mine, [.mistake, .blunder].contains(moves[ply - 1].category) else { return false }
        return drop(at: ply) >= 10
    }
    /// Winning chances a move of yours gave away.
    func drop(at ply: Int) -> Double {
        let s = playedWhite ? 1 : -1
        return WinChance.of(s * moves[ply].before) - WinChance.of(s * moves[ply].after)
    }
    /// A won game that got away: the last position, with you to move, where you were still three pawns up.
    var letSlip: Int? {
        guard result != "win" else { return nil }
        let s = playedWhite ? 1 : -1
        return moves.indices.last { moves[$0].mine && s * moves[$0].before >= 300 }
    }
}

/// Mistakes per 100 moves in each part of the game.
struct Phases {
    struct Phase: Identifiable, Equatable { let name: String; let moves: Int; let mistakes: Int
        var id: String { name }
        var rate: Double { moves == 0 ? 0 : Double(mistakes) / Double(moves) * 100 }
    }
    let phases: [Phase]
    let games: Int
    let gifts: Int          // their mistakes you had a move to punish
    let giftsMissed: Int

    init(_ reports: [GameReport]) {
        var n = [0, 0, 0, 0], bad = [0, 0, 0, 0], g = 0, gm = 0
        for r in reports {
            for (i, m) in r.moves.enumerated() where m.mine {
                let k = i < 20 ? 0 : i < 50 ? 1 : i < 80 ? 2 : 3
                n[k] += 1
                if [.mistake, .blunder].contains(m.category) { bad[k] += 1 }
                if i > 0, [.mistake, .blunder].contains(r.moves[i - 1].category) { g += 1; if r.missedGift(at: i) { gm += 1 } }
            }
        }
        phases = zip(["1–10", "11–25", "26–40", "41+"], zip(n, bad)).map { Phase(name: $0, moves: $1.0, mistakes: $1.1) }
        games = reports.count; gifts = g; giftsMissed = gm
    }
    /// The weakest part with enough moves to judge.
    var worst: Phase? { phases.filter { $0.moves >= 40 && $0.mistakes > 0 }.max { $0.rate < $1.rate } }
    var takeaway: String {
        guard let w = worst else { return "Not enough moves yet to say where you go wrong." }
        let tip = switch w.name {
        case "1–10": "Practice your book lines."
        case "11–25": "That's where the opening ends and you're on your own. Before each move, check what they can take."
        case "26–40": "Slow down once pieces start coming off."
        default: "Practice finishing games off."
        }
        return "You slip most on moves \(w.name): \(Int(w.rate.rounded())) mistakes in every 100. \(tip)"
    }
}
