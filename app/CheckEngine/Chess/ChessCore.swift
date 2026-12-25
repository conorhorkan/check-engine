import Foundation

// Chess rules: positions, legal moves, SAN, FEN, and PGN reading.
// Squares are 0...63 with a1 = 0, h1 = 7, a8 = 56.

typealias Square = Int

extension Square {
    var file: Int { self % 8 }
    var rank: Int { self / 8 }
    var name: String { "abcdefgh".map(String.init)[file] + String(rank + 1) }
    static func named(_ s: Substring) -> Square? {
        guard s.count == 2, let f = "abcdefgh".firstIndex(of: s.first!), let r = Int(String(s.last!)), (1...8).contains(r) else { return nil }
        return "abcdefgh".distance(from: "abcdefgh".startIndex, to: f) + (r - 1) * 8
    }
}

enum PieceKind: Character, Codable, CaseIterable {
    case pawn = "p", knight = "n", bishop = "b", rook = "r", queen = "q", king = "k"
    var value: Int {
        switch self { case .pawn: 1; case .knight, .bishop: 3; case .rook: 5; case .queen: 9; case .king: 0 }
    }
    var letter: String { self == .pawn ? "" : String(rawValue).uppercased() }
}

struct Piece: Hashable, Codable {
    let kind: PieceKind
    let white: Bool
    var fenChar: Character { white ? Character(String(kind.rawValue).uppercased()) : kind.rawValue }
    var asset: String { (white ? "w" : "b") + String(kind.rawValue).uppercased() }
    init(_ kind: PieceKind, white: Bool) { self.kind = kind; self.white = white }
    init?(fen c: Character) {
        guard let k = PieceKind(rawValue: Character(c.lowercased())) else { return nil }
        kind = k; white = c.isUppercase
    }
}

struct Move: Hashable, Codable {
    let from: Square
    let to: Square
    var promo: PieceKind? = nil
    var uci: String { from.name + to.name + (promo.map { String($0.rawValue) } ?? "") }
    init(from: Square, to: Square, promo: PieceKind? = nil) { self.from = from; self.to = to; self.promo = promo }
    init?(uci: String) {
        let c = Array(uci)
        guard c.count >= 4, let f = Square.named(Substring(String(c[0...1]))), let t = Square.named(Substring(String(c[2...3]))) else { return nil }
        from = f; to = t
        promo = c.count > 4 ? PieceKind(rawValue: c[4]) : nil
    }
}

struct Position: Hashable {
    var board: [Piece?] = Array(repeating: nil, count: 64)
    var whiteToMove = true
    var castling = "KQkq"
    var ep: Square?
    var halfmove = 0
    var fullmove = 1

    /// Neither side can mate: bare kings, or one minor piece.
    var isBare: Bool {
        let rest = board.compactMap { $0?.kind }.filter { $0 != .king }
        return rest.isEmpty || rest == [.knight] || rest == [.bishop]
    }

    static let startFEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
    static let start = Position(fen: startFEN)!

    init?(fen: String) {
        let p = fen.split(separator: " ")
        guard p.count >= 2 else { return nil }
        let rows = p[0].split(separator: "/")
        guard rows.count == 8 else { return nil }
        for (i, row) in rows.enumerated() {
            var f = 0
            for ch in row {
                if let n = ch.wholeNumberValue { f += n; continue }
                guard f < 8, let pc = Piece(fen: ch) else { return nil }
                board[(7 - i) * 8 + f] = pc; f += 1
            }
            guard f == 8 else { return nil }
        }
        whiteToMove = p[1] == "w"
        castling = p.count > 2 && p[2] != "-" ? String(p[2]) : ""
        ep = p.count > 3 ? Square.named(p[3]) : nil
        halfmove = p.count > 4 ? Int(p[4]) ?? 0 : 0
        fullmove = p.count > 5 ? Int(p[5]) ?? 1 : 1
    }

    var fen: String { epd + " \(halfmove) \(fullmove)" }
    /// FEN without the move counters; what opening books and caches key on.
    var epd: String {
        var rows: [String] = []
        for r in stride(from: 7, through: 0, by: -1) {
            var s = "", empty = 0
            for f in 0..<8 {
                if let pc = board[r * 8 + f] { if empty > 0 { s += String(empty); empty = 0 }; s.append(pc.fenChar) } else { empty += 1 }
            }
            if empty > 0 { s += String(empty) }
            rows.append(s)
        }
        return rows.joined(separator: "/") + (whiteToMove ? " w " : " b ") + (castling.isEmpty ? "-" : castling) + " " + (ep.map { $0.name } ?? "-")
    }
    var boardFEN: String { String(epd.split(separator: " ")[0]) }

    subscript(_ s: Square) -> Piece? { board[s] }

    func king(white: Bool) -> Square? { board.firstIndex { $0 == Piece(.king, white: white) } }

    private static let knightJumps = [(1, 2), (2, 1), (-1, 2), (-2, 1), (1, -2), (2, -1), (-1, -2), (-2, -1)]
    private static let kingSteps = [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)]
    private static let diagonals = [(1, 1), (1, -1), (-1, 1), (-1, -1)]
    private static let straights = [(1, 0), (-1, 0), (0, 1), (0, -1)]

    private static func step(_ s: Square, _ df: Int, _ dr: Int) -> Square? {
        let f = s.file + df, r = s.rank + dr
        return (0..<8).contains(f) && (0..<8).contains(r) ? r * 8 + f : nil
    }

    /// Squares of `byWhite`'s pieces that attack `s`.
    func attackers(of s: Square, byWhite: Bool) -> [Square] {
        var out: [Square] = []
        let pawnDir = byWhite ? -1 : 1   // a white pawn attacks upward, so it sits one rank below
        for df in [-1, 1] {
            if let q = Self.step(s, df, pawnDir), board[q] == Piece(.pawn, white: byWhite) { out.append(q) }
        }
        for (df, dr) in Self.knightJumps {
            if let q = Self.step(s, df, dr), board[q] == Piece(.knight, white: byWhite) { out.append(q) }
        }
        for (df, dr) in Self.kingSteps {
            if let q = Self.step(s, df, dr), board[q] == Piece(.king, white: byWhite) { out.append(q) }
        }
        for (dirs, kinds) in [(Self.diagonals, [PieceKind.bishop, .queen]), (Self.straights, [PieceKind.rook, .queen])] {
            for (df, dr) in dirs {
                var q = Self.step(s, df, dr)
                while let qq = q {
                    if let pc = board[qq] {
                        if pc.white == byWhite && kinds.contains(pc.kind) { out.append(qq) }
                        break
                    }
                    q = Self.step(qq, df, dr)
                }
            }
        }
        return out
    }
    func attacked(_ s: Square, byWhite: Bool) -> Bool { !attackers(of: s, byWhite: byWhite).isEmpty }

    var inCheck: Bool { king(white: whiteToMove).map { attacked($0, byWhite: !whiteToMove) } ?? false }

    private func pseudoMoves() -> [Move] {
        var out: [Move] = []
        let me = whiteToMove
        for s in 0..<64 {
            guard let pc = board[s], pc.white == me else { continue }
            switch pc.kind {
            case .pawn:
                let dir = me ? 1 : -1, startRank = me ? 1 : 6, lastRank = me ? 7 : 0
                func add(_ t: Square) {
                    if t.rank == lastRank { for k in [PieceKind.queen, .rook, .bishop, .knight] { out.append(Move(from: s, to: t, promo: k)) } }
                    else { out.append(Move(from: s, to: t)) }
                }
                if let t = Self.step(s, 0, dir), board[t] == nil {
                    add(t)
                    if s.rank == startRank, let t2 = Self.step(s, 0, 2 * dir), board[t2] == nil { out.append(Move(from: s, to: t2)) }
                }
                for df in [-1, 1] {
                    if let t = Self.step(s, df, dir) {
                        if let v = board[t], v.white != me { add(t) } else if t == ep { out.append(Move(from: s, to: t)) }
                    }
                }
            case .knight, .king:
                for (df, dr) in pc.kind == .knight ? Self.knightJumps : Self.kingSteps {
                    if let t = Self.step(s, df, dr), board[t]?.white != me { out.append(Move(from: s, to: t)) }
                }
                if pc.kind == .king { out += castles(from: s) }
            case .bishop, .rook, .queen:
                let dirs = pc.kind == .bishop ? Self.diagonals : pc.kind == .rook ? Self.straights : Self.diagonals + Self.straights
                for (df, dr) in dirs {
                    var t = Self.step(s, df, dr)
                    while let tt = t {
                        if let v = board[tt] { if v.white != me { out.append(Move(from: s, to: tt)) }; break }
                        out.append(Move(from: s, to: tt))
                        t = Self.step(tt, df, dr)
                    }
                }
            }
        }
        return out
    }

    private func castles(from s: Square) -> [Move] {
        let me = whiteToMove, home = me ? 4 : 60
        guard s == home, !attacked(s, byWhite: !me) else { return [] }
        var out: [Move] = []
        let (k, q): (Character, Character) = me ? ("K", "Q") : ("k", "q")
        if castling.contains(k), board[home + 3] == Piece(.rook, white: me), board[home + 1] == nil, board[home + 2] == nil,
           !attacked(home + 1, byWhite: !me), !attacked(home + 2, byWhite: !me) { out.append(Move(from: home, to: home + 2)) }
        if castling.contains(q), board[home - 4] == Piece(.rook, white: me), board[home - 1] == nil, board[home - 2] == nil, board[home - 3] == nil,
           !attacked(home - 1, byWhite: !me), !attacked(home - 2, byWhite: !me) { out.append(Move(from: home, to: home - 2)) }
        return out
    }

    func legalMoves() -> [Move] {
        pseudoMoves().filter { m in
            let n = playedUnchecked(m)
            guard let k = n.king(white: whiteToMove) else { return false }
            return !n.attacked(k, byWhite: !whiteToMove)
        }
    }
    func legalMoves(from s: Square) -> [Move] { legalMoves().filter { $0.from == s } }
    func isLegal(_ m: Move) -> Bool { legalMoves().contains(m) }

    private func playedUnchecked(_ m: Move) -> Position {
        var n = self
        guard let pc = board[m.from] else { return n }
        let captured = board[m.to]
        n.board[m.from] = nil
        if pc.kind == .pawn && m.to == ep && captured == nil { n.board[m.to + (pc.white ? -8 : 8)] = nil }
        if pc.kind == .king && abs(m.to - m.from) == 2 {
            let (rf, rt) = m.to > m.from ? (m.from + 3, m.from + 1) : (m.from - 4, m.from - 1)
            n.board[rt] = n.board[rf]; n.board[rf] = nil
        }
        n.board[m.to] = m.promo.map { Piece($0, white: pc.white) } ?? pc
        n.ep = pc.kind == .pawn && abs(m.to - m.from) == 16 ? (m.from + m.to) / 2 : nil
        for (sq, flags) in [(4, "KQ"), (60, "kq"), (0, "Q"), (7, "K"), (56, "q"), (63, "k")] where m.from == sq || m.to == sq {
            n.castling.removeAll { flags.contains($0) }
        }
        n.halfmove = pc.kind == .pawn || captured != nil ? 0 : halfmove + 1
        if !whiteToMove { n.fullmove += 1 }
        n.whiteToMove.toggle()
        return n
    }

    /// The position after a move. Promotions with no piece given become queens.
    func played(_ m: Move) -> Position {
        var m = m
        if m.promo == nil, board[m.from]?.kind == .pawn, m.to.rank == 0 || m.to.rank == 7 { m.promo = .queen }
        return playedUnchecked(m)
    }

    func isCapture(_ m: Move) -> Bool { board[m.to] != nil || (board[m.from]?.kind == .pawn && m.to == ep) }

    func san(_ m: Move) -> String {
        guard let pc = board[m.from] else { return m.uci }
        var s: String
        if pc.kind == .king && abs(m.to - m.from) == 2 {
            s = m.to > m.from ? "O-O" : "O-O-O"
        } else if pc.kind == .pawn {
            s = (isCapture(m) ? String(m.from.name.first!) + "x" : "") + m.to.name
            if let p = m.promo ?? ((m.to.rank == 0 || m.to.rank == 7) ? .queen : nil) { s += "=" + p.letter }
        } else {
            let rivals = legalMoves().filter { $0.to == m.to && $0.from != m.from && board[$0.from] == pc }
            var dis = ""
            if !rivals.isEmpty {
                if rivals.allSatisfy({ $0.from.file != m.from.file }) { dis = String(m.from.name.first!) }
                else if rivals.allSatisfy({ $0.from.rank != m.from.rank }) { dis = String(m.from.name.last!) }
                else { dis = m.from.name }
            }
            s = pc.kind.letter + dis + (isCapture(m) ? "x" : "") + m.to.name
        }
        let n = played(m)
        if n.inCheck { s += n.legalMoves().isEmpty ? "#" : "+" }
        return s
    }

    /// Reads a SAN move ("Nf3", "exd5", "O-O", "e8=Q+") in this position.
    func move(san raw: String) -> Move? {
        let strip: (String) -> String = { $0.replacingOccurrences(of: "0", with: "O").filter { !"+#!?x=-".contains($0) } }
        let want = strip(raw)
        let legal = legalMoves()
        if want.hasPrefix("OO") {
            let home = whiteToMove ? 4 : 60
            return legal.first { $0.from == home && $0.to == (want.hasPrefix("OOO") ? home - 2 : home + 2) && board[home]?.kind == .king }
        }
        guard want.count >= 2 else { return nil }
        let chars = Array(want)
        let kind = chars[0].isUppercase && chars[0] != "O" ? PieceKind(rawValue: Character(chars[0].lowercased())) ?? .pawn : .pawn
        var body = kind == .pawn ? want : String(want.dropFirst())
        var promo: PieceKind?
        if let last = body.last, last.isUppercase, let p = PieceKind(rawValue: Character(last.lowercased())) { promo = p; body.removeLast() }
        guard body.count >= 2, let to = Square.named(body.suffix(2)) else { return nil }
        let hint = String(body.dropLast(2))
        let found = legal.filter { m in
            board[m.from]?.kind == kind && m.to == to && (m.promo == nil || m.promo == (promo ?? .queen)) && hint.allSatisfy { m.from.name.contains($0) }
        }
        return found.count == 1 ? found[0] : legal.first { strip(san($0)) == want }
    }

    var isCheckmate: Bool { inCheck && legalMoves().isEmpty }
    var isStalemate: Bool { !inCheck && legalMoves().isEmpty }

    /// Same position with the other side to move (for "what does your opponent threaten?"). Nil if that is illegal.
    func passed() -> Position? {
        guard !inCheck else { return nil }
        var n = self; n.whiteToMove.toggle(); n.ep = nil
        return n.king(white: !n.whiteToMove).map { n.attacked($0, byWhite: n.whiteToMove) } == true ? nil : n
    }

    var material: (white: Int, black: Int) {
        board.compactMap { $0 }.reduce(into: (0, 0)) { t, p in if p.white { t.0 += p.kind.value } else { t.1 += p.kind.value } }
    }
}

/// A game read from PGN: the moves, every position, and the clocks if recorded.
struct ParsedGame {
    var moves: [Move] = []
    var sans: [String] = []
    var positions: [Position] = [Position.start]
    var clocks: [Double?] = []     // seconds left after each move
    var tags: [String: String] = [:]

    /// `limit` stops after that many moves, for when only the opening matters.
    init(pgn: String, limit: Int = .max) {
        var body = ""
        for line in pgn.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("["), t.hasSuffix("]"), let sp = t.firstIndex(of: " ") {
                let key = String(t[t.index(after: t.startIndex)..<sp])
                tags[key] = t[sp...].trimmingCharacters(in: CharacterSet(charactersIn: " \"]"))
            } else { body += t + " " }
        }
        if let fen = tags["FEN"], let p = Position(fen: fen) { positions = [p] }
        // Walk tokens, keeping comments (clock) attached to the move before them.
        var i = body.startIndex
        var pos = positions[0]
        while i < body.endIndex, moves.count < limit {
            let c = body[i]
            if c == "{" {
                let end = body[i...].firstIndex(of: "}") ?? body.endIndex
                let comment = body[i..<end]
                if let r = comment.range(of: "%clk "), !clocks.isEmpty {
                    let v = comment[r.upperBound...].prefix { "0123456789:.".contains($0) }
                    let parts = v.split(separator: ":").compactMap { Double($0) }
                    clocks[clocks.count - 1] = parts.reduce(0) { $0 * 60 + $1 }
                }
                i = end < body.endIndex ? body.index(after: end) : end
                continue
            }
            if c == "(" { // skip variations
                var depth = 0
                while i < body.endIndex { if body[i] == "(" { depth += 1 } else if body[i] == ")" { depth -= 1; if depth == 0 { break } }; i = body.index(after: i) }
                if i < body.endIndex { i = body.index(after: i) }
                continue
            }
            if c.isWhitespace { i = body.index(after: i); continue }
            let end = body[i...].firstIndex { $0.isWhitespace || $0 == "{" || $0 == "(" } ?? body.endIndex
            var tok = String(body[i..<end]); i = end
            if let dot = tok.lastIndex(of: ".") { tok = String(tok[tok.index(after: dot)...]) }
            if tok.isEmpty || ["1-0", "0-1", "1/2-1/2", "*"].contains(tok) || tok.hasPrefix("$") { continue }
            guard let m = pos.move(san: tok) else { break }
            sans.append(pos.san(m)); moves.append(m)
            pos = pos.played(m); positions.append(pos); clocks.append(nil)
        }
    }
}
