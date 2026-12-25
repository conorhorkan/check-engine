import SwiftUI

/// Move categories by how much win chance the move gave away (Lichess's open formula).
enum Category: String, Codable, CaseIterable {
    case book, brilliant, great, best, excellent, good, inaccuracy, mistake, blunder

    var label: String { rawValue.capitalized }
    var mark: String {
        switch self { case .brilliant: "!!"; case .great: "!"; case .inaccuracy: "?!"; case .mistake: "?"; case .blunder: "??"; default: "" }
    }
    var color: Color {
        switch self {
        case .book: Color(hex: 0xa88865)
        case .brilliant: Color(hex: 0x26c2a3)
        case .great: Color(hex: 0x5c8bb0)
        case .best, .excellent: Theme.green
        case .good: Color(hex: 0x95b776)
        case .inaccuracy: Color(hex: 0xf7c045)
        case .mistake: Color(hex: 0xe58f2a)
        case .blunder: Theme.red
        }
    }
}

struct MoveReview: Codable, Hashable {
    let san: String
    let uci: String
    let mine: Bool
    let before: Int          // eval before the move, White's view, centipawns
    let after: Int           // eval after the move
    let best: String         // engine's best move before this one (uci)
    let bestSan: String
    let bestLine: [String]   // uci
    let alt: String?         // second engine move, accepted in puzzles if nearly as good
    let altClose: Bool
    var category: Category
    let clock: Double?
    var threat: String?      // for your mistakes: what the opponent was threatening (uci)
}

struct GameReport: Codable, Identifiable {
    let id: String            // game URL
    let playedWhite: Bool
    let myRating: Int
    let oppRating: Int
    let oppName: String
    let result: String        // win, loss, draw
    let timeClass: String
    let ended: Date
    let startFEN: String
    var moves: [MoveReview]
    let accuracy: Double
    let oppAccuracy: Double
    let opening: String?
    let keyPly: Int?
    let brilliantPly: Int?
    let lostFromBetter: Bool
    let clockUsed: Double?    // 0...1 of the time available
    var version = 1

    func count(_ c: Category) -> Int { moves.filter { $0.mine && $0.category == c }.count }
    var blunders: Int { count(.blunder) }
    /// Before build 5 every named opening move was "Book", even one that threw the game away. Nil if there were none.
    var withBookMistakesNamed: GameReport? {
        var r = self
        for (i, m) in moves.enumerated() where m.category == .book && m.uci != m.best {
            let sign = ((Position(fen: startFEN)?.whiteToMove ?? true) == (i % 2 == 0)) ? 1 : -1
            let drop = WinChance.of(sign * m.before) - WinChance.of(sign * m.after)
            if drop >= Analyzer.bookLimit { r.moves[i].category = drop < 15 ? .mistake : .blunder }
        }
        return r.moves == moves ? nil : r
    }
    func position(before ply: Int) -> Position {
        var p = Position(fen: startFEN) ?? .start
        for m in moves.prefix(ply) { if let mv = Move(uci: m.uci) { p = p.played(mv) } }
        return p
    }
}

enum WinChance {
    /// Lichess: win % for the side whose centipawn score this is.
    static func of(_ cp: Int) -> Double {
        let c = Double(max(-1000, min(1000, cp)))
        return 50 + 50 * (2 / (1 + exp(-0.00368208 * c)) - 1)
    }
    static func moveAccuracy(drop: Double) -> Double {
        max(0, min(100, 103.1668 * exp(-0.04354 * max(0, drop)) - 3.1669))
    }
}

/// Opening names by position, from Lichess's chess-openings list (CC0).
enum OpeningNames {
    static let table: [String: [String]] = {
        guard let url = Bundle.main.url(forResource: "openings", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let t = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        return t
    }()
    static func key(_ p: Position) -> String { p.boardFEN + (p.whiteToMove ? " w" : " b") }
    static func name(_ p: Position) -> String? { table[key(p)]?.last }
    static func family(_ name: String) -> String { String(name.split(separator: ":").first ?? Substring(name)) }
}

enum Analyzer {
    static let depth = 12
    static let bookLimit = 10.0   // a named opening move that costs this much is a mistake, not book
    static let draws: Set<String> = ["agreed", "repetition", "stalemate", "insufficient", "50move", "timevsinsufficient"]

    /// Reviews every move of a game with Stockfish. `progress` gets 0...1.
    static func analyse(_ g: ChessCom.Game, username: String, progress: @escaping (Double) -> Void = { _ in }) async -> GameReport? {
        guard let pgn = g.pgn else { return nil }
        let game = ParsedGame(pgn: pgn)
        guard game.moves.count >= 2 else { return nil }
        let side = g.side(of: username)
        let mineWhite = side.white
        await Stockfish.shared.newGame()

        // 1. Evaluate every position (White's view) with the two best lines.
        var evalW: [Int] = [], lines: [[Stockfish.Line]] = []
        for (i, p) in game.positions.enumerated() {
            if p.legalMoves().isEmpty {
                evalW.append(p.inCheck ? (p.whiteToMove ? -10000 : 10000) : 0); lines.append([])
            } else {
                let r = await Stockfish.shared.search(fen: p.fen, depth: depth, multiPV: 2)
                let s = r.best?.score ?? 0
                evalW.append(p.whiteToMove ? s : -s); lines.append(r.lines)
            }
            progress(Double(i + 1) / Double(game.positions.count + 4))
        }

        // 2. Categorise each move.
        var reviews: [MoveReview] = []
        var lastBook = -1
        for i in 0..<game.moves.count {
            let inBook = i < 30 && i == lastBook + 1 && OpeningNames.name(game.positions[i + 1]) != nil
            if inBook { lastBook = i }
            reviews.append(review(game.moves[i], in: game.positions[i], mine: game.positions[i].whiteToMove == mineWhite, inBook: inBook,
                                  lines: lines[i], before: evalW[i], after: evalW[i + 1], clock: game.clocks[i]))
        }

        // 3. For your mistakes: what was the opponent threatening? (threat spotter puzzles)
        for i in reviews.indices where reviews[i].mine && [.mistake, .blunder].contains(reviews[i].category) {
            guard let passed = game.positions[i].passed() else { continue }
            let r = await Stockfish.shared.search(fen: passed.fen, depth: 10)
            let real = -(game.positions[i].whiteToMove ? evalW[i] : -evalW[i])   // opponent's view now
            if let b = r.best, b.score - real >= 150, Move(uci: b.move).map({ passed.isCapture($0) || passed.played($0).inCheck }) == true {
                reviews[i].threat = b.move
            }
        }
        progress(1)

        // 4. Accuracy, key moment, the rest.
        let mySign = mineWhite ? 1 : -1
        let drops = reviews.indices.filter { reviews[$0].mine }.map { i -> (Int, Double) in
            (i, WinChance.of(mySign * reviews[i].before) - WinChance.of(mySign * reviews[i].after))
        }
        let key = drops.filter { $0.1 >= 8 }.max { $0.1 < $1.1 }?.0
        var opening: String?
        for p in game.positions.prefix(30) { if let n = OpeningNames.name(p) { opening = n } }
        let result = side.me.result == "win" ? "win" : draws.contains(side.me.result) ? "draw" : "loss"

        var clockUsed: Double?
        if let tc = g.time_control, !tc.contains("/") {
            let parts = tc.split(separator: "+").compactMap { Double($0) }
            let mine = reviews.filter(\.mine)
            if let base = parts.first, let last = mine.last?.clock {
                let total = base + (parts.count > 1 ? parts[1] : 0) * Double(mine.count)
                clockUsed = max(0, min(1, (total - last) / total))
            }
        }

        return GameReport(
            id: g.url, playedWhite: mineWhite, myRating: side.me.rating, oppRating: side.them.rating, oppName: side.them.username,
            result: result, timeClass: g.time_class, ended: g.ended, startFEN: game.positions[0].fen, moves: reviews,
            accuracy: accuracy(reviews, evalW, mine: true, whiteFirst: game.positions[0].whiteToMove), oppAccuracy: accuracy(reviews, evalW, mine: false, whiteFirst: game.positions[0].whiteToMove), opening: opening, keyPly: key,
            brilliantPly: reviews.indices.first { reviews[$0].mine && reviews[$0].category == .brilliant },
            lostFromBetter: result != "win" && evalW.contains { mySign * $0 >= 150 }, clockUsed: clockUsed)
    }

    /// Lichess's game accuracy: volatility-weighted and harmonic means, averaged. `evalW` has one entry per position.
    static func accuracy(_ reviews: [MoveReview], _ evalW: [Int], mine: Bool, whiteFirst: Bool) -> Double {
        let idx = reviews.indices.filter { reviews[$0].mine == mine }
        guard !idx.isEmpty else { return 0 }
        let wins = evalW.map { WinChance.of($0) }
        let window = max(2, min(8, reviews.count / 10))
        var weighted = 0.0, weights = 0.0, harmonic = 0.0
        for i in idx {
            let sign = (i % 2 == 0) == whiteFirst ? 1 : -1
            let acc = WinChance.moveAccuracy(drop: WinChance.of(sign * evalW[i]) - WinChance.of(sign * evalW[i + 1]))
            let lo = max(0, i - window / 2), hi = min(wins.count, lo + window)
            let slice = wins[lo..<hi], mean = slice.reduce(0, +) / Double(slice.count)
            let sd = sqrt(slice.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(slice.count))
            let wt = max(0.5, min(12, sd))
            weighted += acc * wt; weights += wt
            harmonic += 1 / max(acc, 0.5)
        }
        return (weighted / weights + Double(idx.count) / harmonic) / 2
    }

    /// Rates one move from the engine's lines before it and the evals either side (White's view).
    static func review(_ m: Move, in p: Position, mine: Bool, inBook: Bool, lines: [Stockfish.Line],
                       before: Int, after: Int, clock: Double? = nil) -> MoveReview {
        let sign = p.whiteToMove ? 1 : -1
        let drop = WinChance.of(sign * before) - WinChance.of(sign * after)
        let best = lines.first?.move ?? m.uci
        let second = lines.count > 1 ? lines[1] : nil
        let gap = second.map { WinChance.of(lines[0].score) - WinChance.of($0.score) } ?? 0
        var cat: Category
        if inBook, drop < bookLimit { cat = .book }
        else if m.uci == best { cat = (second != nil && gap >= 20) ? .great : .best }
        else if drop < 2 { cat = .excellent }
        else if drop < 5 { cat = .good }
        else if drop < 10 { cat = .inaccuracy }
        else if drop < 15 { cat = .mistake }
        else { cat = .blunder }
        if cat != .book, drop < 2, isSacrifice(m, in: p, after: p.played(m)),
           (-250...600).contains(sign * before), sign * after >= -80 { cat = .brilliant }
        return MoveReview(
            san: p.san(m), uci: m.uci, mine: mine, before: before, after: after,
            best: best, bestSan: Move(uci: best).map { p.san($0) } ?? best,
            bestLine: Array((lines.first?.pv ?? []).prefix(8)),
            alt: second?.move, altClose: second != nil && gap < 3,
            category: cat, clock: clock, threat: nil)
    }

    /// Gives up at least two points: the moved piece (a minor or more) can be taken by
    /// something cheaper, or is simply left hanging, and it wasn't an even trade.
    static func isSacrifice(_ m: Move, in p: Position, after n: Position) -> Bool {
        guard let pc = p[m.from], pc.kind.value >= 3, pc.kind != .king else { return false }
        let gained = p[m.to]?.kind.value ?? 0
        guard gained + 2 <= pc.kind.value else { return false }
        let attackers = n.attackers(of: m.to, byWhite: !pc.white)
        guard !attackers.isEmpty else { return false }
        let cheaper = attackers.contains { (n[$0]?.kind.value ?? 99) < pc.kind.value && n[$0]?.kind != .king }
        let defended = n.attacked(m.to, byWhite: pc.white)
        return cheaper || !defended
    }
}
