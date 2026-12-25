import Foundation

/// What goes wrong in a line when no piece is lost: checks that keep coming, a pawn that runs, a piece with nowhere to go.
/// Everything here is read off the board, and `Why` only uses what the better line would have avoided.
struct Trouble {
    enum Kind: Hashable { case checks, theirPawn, trapped, pinned, castling, invasion, attackers, outpost, tempo }
    let kind: Kind
    let text: String        // completes "After X …"
    let short: String       // completes "Your move …"

    /// `line` is played from `p`; most telling first.
    static func all(_ line: [String], from p: Position, mine: Bool) -> [Trouble] {
        var ps = [p], ms: [Move] = []
        for u in line.prefix(8) {
            guard let m = Move(uci: u), ps.last!.isLegal(m) else { break }
            ms.append(m); ps.append(ps.last!.played(m))
        }
        guard let end = ps.last, !ms.isEmpty else { return [] }
        var out: [Trouble] = []

        let checks = ps.dropFirst().filter { $0.whiteToMove == mine && $0.inCheck }.count
        if checks >= 2 { out.append(.init(kind: .checks, text: "they keep checking your king", short: "exposed your king")) }

        if let s = runner(ps, ms, white: !mine) { out.append(.init(kind: .theirPawn, text: "their \(file(s))-pawn runs toward queening", short: "let their \(file(s))-pawn run")) }

        // Your pieces, in the first two positions where it's your move.
        let yours = ps.dropFirst().filter { $0.whiteToMove == mine }.prefix(2)
        if let (q, s) = yours.lazy.compactMap({ q in Tactics.trapped(in: q).first { s in
            // Not trapped if you can just take what attacks it.
            let hits = q.attackers(of: s, byWhite: !mine)
            return !q.legalMoves().contains { hits.contains($0.to) }
        }.map { (q, $0) } }).first {
            out.append(.init(kind: .trapped, text: "your \(q[s]!.kind) on \(s.name) has no safe square", short: "left your \(q[s]!.kind) trapped"))
        }
        if let q = yours.first, let m = ms.first(where: { p[$0.from]?.white != mine }), let (f, b) = Tactics.lines(from: m.to, in: q).first(where: { f, b in
            q[f]!.kind != .king && q[f]!.kind.value >= 3 && !q.attackers(of: m.to, byWhite: mine).contains(f) && (q[b]!.kind == .king || q[b]!.kind.value > q[f]!.kind.value) }) {
            out.append(.init(kind: .pinned, text: "your \(q[f]!.kind) on \(f.name) is pinned to your \(q[b]!.kind)", short: "let them pin your \(q[f]!.kind)"))
        }

        let rights = mine ? "KQ" : "kq"
        if p.castling.contains(where: rights.contains), !end.castling.contains(where: rights.contains), end.board.contains(Piece(.queen, white: !mine)),
           !ms.contains(where: { p[$0.from] == Piece(.king, white: mine) && abs($0.from.file - $0.to.file) == 2 }) {
            out.append(.init(kind: .castling, text: "you lose the right to castle", short: "cost you castling"))
        }

        let second = mine ? 1 : 6
        if let s = (0..<64).first(where: { s in s.rank == second && [.rook, .queen].contains(end[s]?.kind) && end[s]?.white != mine && p[s] != end[s] }) {
            out.append(.init(kind: .invasion, text: "their \(end[s]!.kind) gets in on \(s.name)", short: "let their \(end[s]!.kind) in"))
        }
        let a = aimed(p, mine), b = aimed(end, mine)
        if b >= 3, b > a { out.append(.init(kind: .attackers, text: "\(["three", "four"][min(b, 4) - 3]) of their pieces aim at your king", short: "exposed your king")) }

        if let s = (0..<64).first(where: { s in
            guard let x = end[s], x.kind == .knight, x.white != mine, p[s] != x, (2...5).contains(s.file), mine ? (2...3).contains(s.rank) : (4...5).contains(s.rank) else { return false }
            return end.attackers(of: s, byWhite: !mine).contains { end[$0]!.kind == .pawn } && !canChase(end, s, white: mine)
        }) { out.append(.init(kind: .outpost, text: "their knight settles on \(s.name), where no pawn can chase it", short: "gave their knight \(s.name)")) }

        if let q = yours.first, let m = ms.first, p[m.from]?.white != mine, !p.isCapture(m), let hitter = q[m.to],
           let t = (0..<64).first(where: { t in q[t].map { $0.white == mine && $0.kind != .king && $0.kind.value > hitter.kind.value && $0.kind.value >= 3 } == true && q.attackers(of: t, byWhite: !mine).contains(m.to) }) {
            out.append(.init(kind: .tempo, text: "your \(q[t]!.kind) is under attack", short: "let them attack your \(q[t]!.kind)"))
        }
        return out
    }

    static func file(_ s: Square) -> String { String(s.name.first!) }

    /// A passed pawn that moves in this line and gets to its sixth rank or beyond, or queens.
    static func runner(_ ps: [Position], _ ms: [Move], white: Bool) -> Square? {
        for (i, m) in ms.enumerated() where ps[i][m.from] == Piece(.pawn, white: white) {
            let far = white ? m.to.rank : 7 - m.to.rank
            // Still there after the answer, if the line shows one.
            if far >= 5, passed(ps[i + 1], m.to, white: white) || far == 7, i + 2 >= ps.count || ps[i + 2][m.to]?.white == white { return m.to }
        }
        return nil
    }
    static func passed(_ p: Position, _ s: Square, white: Bool) -> Bool {
        !(0..<64).contains { t in p[t] == Piece(.pawn, white: !white) && abs(t.file - s.file) <= 1 && (white ? t.rank > s.rank : t.rank < s.rank) }
    }
    /// A pawn of `white`'s that could still come up to attack `s`.
    private static func canChase(_ p: Position, _ s: Square, white: Bool) -> Bool {
        (0..<64).contains { t in p[t] == Piece(.pawn, white: white) && abs(t.file - s.file) == 1 && (white ? t.rank < s.rank : t.rank > s.rank) }
    }
    /// Their pieces that reach a square next to your king.
    private static func aimed(_ p: Position, _ mine: Bool) -> Int {
        guard let k = p.king(white: mine) else { return 0 }
        let ring = (0..<64).filter { abs($0.file - k.file) <= 1 && abs($0.rank - k.rank) <= 1 }
        return Set(ring.flatMap { p.attackers(of: $0, byWhite: !mine) }).filter { ![.pawn, .king].contains(p[$0]!.kind) }.count
    }
}
