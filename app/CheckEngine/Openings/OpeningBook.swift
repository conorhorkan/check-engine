import Foundation

/// Your openings book: for each position you reach often, the move to play and why.
struct OpeningBook: Codable {
    struct Cand: Codable, Hashable {
        let uci: String
        let san: String
        var mine: Int            // your games with this move (or, on their turn, how often they played it)
        var myScore: Double?     // your score % after it
        var masters: Double?     // share of master games, %
        var eval: Int?           // centipawns for the side making the move, after it
        var book = false
    }
    struct Node: Codable {
        let epd: String
        let white: Bool          // repertoire colour (you are White in this tree)
        let myTurn: Bool
        let games: Int
        var cands: [Cand]
        var line: [String]? = nil   // uci moves from the start
        var bookMove: Cand? { cands.first { $0.book } }
        var fromMasters: Bool { games == 0 }   // past your own games: master theory only
        var likelyReply: Cand? { cands.max { ($0.mine, $0.masters ?? 0) < ($1.mine, $1.masters ?? 0) } }
    }
    struct Fix: Codable, Identifiable, Hashable {
        var id: String { epd }
        let epd: String
        let white: Bool
        let line: [String]       // uci moves from the start to this position
        let lineSan: [String]
        let played: String
        let book: String
        let games: Int
        let loss: Int            // centipawns your habit gives away
        let name: String?
    }
    struct Opening: Codable, Identifiable, Hashable {
        var id: String { (white ? "w " : "b ") + name }
        let name: String
        let white: Bool
        var line: [String]       // uci to the named position
        var games: Int
        var won: Int
        var lost: Int
        var drawn: Int
        var score: Double { games == 0 ? 0 : (Double(won) + Double(drawn) / 2) / Double(games) * 100 }
    }

    static let currentVersion = 4

    let username: String
    let built: Date
    var version: Int? = nil      // 3+: built with move lines, so it can be extended
    var extended: Bool? = nil    // lines followed past your games with master theory
    var extendedTo: Int? = nil   // the position budget it was extended with (more budget: extend again)
    var nodes: [String: Node]    // key: colour + epd
    var fixes: [Fix]
    var openings: [Opening]
    var mastersCovered: Int

    static func key(_ white: Bool, _ epd: String) -> String { (white ? "w " : "b ") + epd }
    func node(_ white: Bool, _ epd: String) -> Node? { nodes[Self.key(white, epd)] }

    /// The first of your moves in a game that differs from the book.
    func deviation(in r: GameReport) -> (ply: Int, played: String, book: String, epd: String)? {
        var p = Position(fen: r.startFEN) ?? .start
        for (i, m) in r.moves.prefix(24).enumerated() {
            guard let n = node(r.playedWhite, p.epd) else { return nil }
            if m.mine, let b = n.bookMove, b.uci != m.uci, !n.cands.contains(where: { $0.uci == m.uci && $0.book }) {
                return (i, m.san, b.san, p.epd)
            }
            guard let mv = Move(uci: m.uci) else { return nil }
            p = p.played(mv)
        }
        return nil
    }
}

enum OpeningBuilder {
    static let maxPly = 16
    static let minVisits = 3
    static let maxNodes = 70
    static let bookPly = 24          // lines run to move 12
    static let maxExtra = 600        // extra positions added from master theory
    static let minMasterGames = 40   // stop a line when masters rarely reach it

    private struct Visit { var count = 0; var points = 0.0; var moves: [String: (count: Int, points: Double, san: String)] = [:]; var line: [String] = []; var sanLine: [String] = []; var myTurn = false }

    static func build(username: String, games: [ChessCom.Game], progress: @escaping (Double) -> Void) async -> OpeningBook {
        var tree: [String: Visit] = [:]
        var openings: [String: OpeningBook.Opening] = [:]

        // 1. Walk every game's first moves.
        for g in games {
            guard let pgn = g.pgn else { continue }
            let pg = ParsedGame(pgn: pgn)
            guard pg.positions[0] == .start else { continue }
            let side = g.side(of: username)
            let pts = side.me.result == "win" ? 1.0 : Analyzer.draws.contains(side.me.result) ? 0.5 : 0
            var named: (String, Int)?
            for i in 0..<min(maxPly, pg.moves.count) {
                let p = pg.positions[i]
                let k = OpeningBook.key(side.white, p.epd)
                var v = tree[k] ?? Visit()
                if v.count == 0 { v.line = pg.moves.prefix(i).map(\.uci); v.sanLine = Array(pg.sans.prefix(i)); v.myTurn = p.whiteToMove == side.white }
                v.count += 1; v.points += pts
                let u = pg.moves[i].uci
                var mv = v.moves[u] ?? (0, 0, pg.sans[i])
                mv.count += 1; mv.points += pts
                v.moves[u] = mv
                tree[k] = v
                if let n = OpeningNames.name(pg.positions[i + 1]) { named = (n, i + 1) }
            }
            if let (n, ply) = named {
                let fam = OpeningNames.family(n)
                let id = (side.white ? "w " : "b ") + fam
                var o = openings[id] ?? OpeningBook.Opening(name: fam, white: side.white, line: pg.moves.prefix(ply).map(\.uci), games: 0, won: 0, lost: 0, drawn: 0)
                if ply < o.line.count { o.line = pg.moves.prefix(ply).map(\.uci) }   // the most direct way in
                o.games += 1
                if pts == 1 { o.won += 1 } else if pts == 0 { o.lost += 1 } else { o.drawn += 1 }
                openings[id] = o
            }
        }

        // 2. Positions worth a book entry: reached often enough.
        let keys = tree.filter { $0.value.count >= minVisits }.sorted { $0.value.count > $1.value.count }.prefix(maxNodes * 2).map(\.key)
        var seen = Set<String>()
        let epds = keys.map { String($0.dropFirst(2)) }.filter { seen.insert($0).inserted }   // most visited first
        let masters = await Backend.book(epds)

        var nodes: [String: OpeningBook.Node] = [:]
        var fixes: [OpeningBook.Fix] = []
        let myKeys = keys.filter { tree[$0]!.myTurn }.prefix(maxNodes)
        var done = 0
        for k in keys {
            let v = tree[k]!
            let white = k.hasPrefix("w ")
            let epd = String(k.dropFirst(2))
            guard let pos = Position(fen: epd + " 0 1") else { continue }
            let info = masters[epd]
            var cands: [String: OpeningBook.Cand] = [:]
            for (u, m) in v.moves {
                cands[u] = .init(uci: u, san: m.san, mine: m.count, myScore: m.points / Double(m.count) * 100)
            }
            if let info, info.total > 0 {
                for mm in info.moves {
                    guard let mv = pos.move(san: mm.san) else { continue }
                    let share = Double(mm.games) / Double(info.total) * 100
                    if share < 1 && cands[mv.uci] == nil { continue }
                    var c = cands[mv.uci] ?? .init(uci: mv.uci, san: pos.san(mv), mine: 0)
                    c.masters = share
                    cands[mv.uci] = c
                }
            }
            if v.myTurn && myKeys.contains(k) {
                // Score the candidates with Stockfish: its top lines, plus anything else you or masters play.
                let r = await Stockfish.shared.search(fen: pos.fen, depth: 14, multiPV: 4)
                for l in r.lines {
                    guard let mv = Move(uci: l.move), pos.isLegal(mv) else { continue }
                    var c = cands[l.move] ?? .init(uci: l.move, san: pos.san(mv), mine: 0)
                    c.eval = l.score
                    cands[l.move] = c
                }
                for (u, c) in cands where c.eval == nil && (c.mine > 0 || (c.masters ?? 0) >= 3) {
                    guard let mv = Move(uci: u) else { continue }
                    let after = pos.played(mv)
                    let r2 = await Stockfish.shared.search(fen: after.fen, depth: 12)
                    var c2 = c; c2.eval = -(r2.best?.score ?? 0); cands[u] = c2
                }
                // The book move: the best-scoring move masters play (or Stockfish's best if no master data).
                let pool = cands.values.filter { $0.eval != nil && (info == nil || ($0.masters ?? 0) >= 1) }
                let best = (pool.isEmpty ? cands.values.filter { $0.eval != nil } : pool).max { $0.eval! < $1.eval! }
                var bookUci = best?.uci
                if let best, let habit = cands.values.max(by: { $0.mine < $1.mine }), habit.mine >= 5,
                   (habit.myScore ?? 0) >= 45, let he = habit.eval, best.eval! - he <= 35, info == nil || (habit.masters ?? 0) >= 1 {
                    bookUci = habit.uci   // your habit is sound: keep it
                }
                if let b = bookUci { cands[b]?.book = true }
                if let b = bookUci.flatMap({ cands[$0] }), let habit = cands.values.max(by: { $0.mine < $1.mine }), habit.uci != b.uci,
                   habit.mine >= 2, let he = habit.eval, let be = b.eval, be - he >= 35 {
                    fixes.append(.init(epd: epd, white: white, line: v.line, lineSan: v.sanLine, played: habit.san, book: b.san,
                                       games: habit.mine, loss: be - he, name: OpeningNames.name(pos) ?? v.line.indices.reversed().lazy.compactMap { i -> String? in
                                           var p = Position.start; for u in v.line.prefix(i) { p = p.played(Move(uci: u)!) }; return OpeningNames.name(p) }.first))
                }
                done += 1
                progress(Double(done) / Double(max(1, myKeys.count)))
            }
            nodes[k] = .init(epd: epd, white: white, myTurn: v.myTurn, games: v.count,
                             cands: cands.values.sorted { ($0.book ? 1 : 0, $0.mine, $0.masters ?? 0) > ($1.book ? 1 : 0, $1.mine, $1.masters ?? 0) },
                             line: v.line)
        }
        fixes.sort { $0.games * min($0.loss, 300) > $1.games * min($1.loss, 300) }
        return OpeningBook(username: username, built: Date(), version: OpeningBook.currentVersion, nodes: nodes, fixes: Array(fixes.prefix(8)),
                           openings: openings.values.filter { $0.games >= 2 }.sorted { $0.games > $1.games },
                           mastersCovered: masters.count)
    }

    /// Follow your book past your own games with master theory, most-travelled lines first, until move 12
    /// or until masters rarely reach the position. Saves partial results as it goes (master data is slow to fetch).
    static func extend(_ book: OpeningBook, progress: @escaping (Double) -> Void, partial: @escaping (OpeningBook) -> Void) async -> OpeningBook {
        var nodes = book.nodes
        // 3. Go past your games: follow the book move and the main replies masters play, until move 12
        //    or until masters rarely reach the position.
        //    Most-travelled lines go first, so your main lines reach move 12 before side branches get filled.
        func next(_ k: String, weight: Double) -> [(key: String, line: [String], weight: Double)] {
            guard let n = nodes[k], let l = n.line, l.count + 1 < bookPly, let pos = Position(fen: n.epd + " 0 1") else { return [] }
            var picks: [(OpeningBook.Cand, Double)] = []
            if n.myTurn { if let b = n.bookMove { picks = [(b, 1)] } }
            else {
                let total = Double(n.cands.reduce(0) { $0 + $1.mine })
                func share(_ c: OpeningBook.Cand) -> Double { total > 0 ? Double(c.mine) / total : (c.masters ?? 0) / 100 }
                picks = n.cands.filter { ($0.masters ?? 0) >= (n.fromMasters ? 20 : 15) || share($0) >= 0.25 }
                    .sorted { ($0.mine, $0.masters ?? 0) > ($1.mine, $1.masters ?? 0) }.prefix(2).map { ($0, max(share($0), 0.15)) }
            }
            return picks.compactMap { c, w in
                guard let m = Move(uci: c.uci), pos.isLegal(m) else { return nil }
                let ck = OpeningBook.key(n.white, pos.played(m).epd)
                return nodes[ck] == nil ? (ck, l + [c.uci], weight * w) : nil
            }
        }
        var queue: [(key: String, line: [String], weight: Double)] = []
        var queued = Set<String>()
        func push(_ items: [(key: String, line: [String], weight: Double)]) {
            for i in items where queued.insert(i.key).inserted { queue.append(i) }
        }
        for (k, n) in nodes { push(next(k, weight: Double(n.games))) }
        var extra = nodes.values.filter(\.fromMasters).count   // resumes where an earlier pass stopped
        while !queue.isEmpty && extra < maxExtra {
            queue.sort { $0.weight > $1.weight }
            let batch = Array(queue.prefix(min(12, maxExtra - extra))); queue.removeFirst(batch.count)
            let info = await Backend.book(batch.map { String($0.key.dropFirst(2)) })
            for item in batch {
                let k = item.key
                let white = k.hasPrefix("w ")
                let epd = String(k.dropFirst(2))
                guard let mi = info[epd], mi.total >= minMasterGames, let pos = Position(fen: epd + " 0 1") else { continue }
                let myTurn = pos.whiteToMove == white
                var cands: [String: OpeningBook.Cand] = [:]
                for mm in mi.moves {
                    guard let mv = pos.move(san: mm.san) else { continue }
                    let share = Double(mm.games) / Double(mi.total) * 100
                    guard share >= 1 else { continue }
                    cands[mv.uci] = .init(uci: mv.uci, san: pos.san(mv), mine: 0, masters: share)
                }
                guard !cands.isEmpty else { continue }
                if myTurn {
                    let r = await Stockfish.shared.search(fen: pos.fen, depth: 14, multiPV: 3)
                    for line in r.lines { if var c = cands[line.move] { c.eval = line.score; cands[line.move] = c } }
                    if !cands.values.contains(where: { $0.eval != nil && ($0.masters ?? 0) >= 5 }) {
                        for c in cands.values.sorted(by: { ($0.masters ?? 0) > ($1.masters ?? 0) }).prefix(2) {
                            guard let mv = Move(uci: c.uci) else { continue }
                            let r2 = await Stockfish.shared.search(fen: pos.played(mv).fen, depth: 12)
                            cands[c.uci]?.eval = -(r2.best?.score ?? 0)
                        }
                    }
                    let pool = cands.values.filter { $0.eval != nil && ($0.masters ?? 0) >= 5 }
                    guard let best = pool.max(by: { $0.eval! < $1.eval! }) else { continue }
                    cands[best.uci]?.book = true
                }
                nodes[k] = .init(epd: epd, white: white, myTurn: myTurn, games: 0,
                                 cands: cands.values.sorted { ($0.book ? 1 : 0, $0.masters ?? 0) > ($1.book ? 1 : 0, $1.masters ?? 0) },
                                 line: item.line)
                extra += 1
                progress(Double(extra) / Double(maxExtra))
                if extra % 20 == 0 { var b = book; b.nodes = nodes; partial(b) }
                push(next(k, weight: item.weight))
            }
        }

        var b = book; b.nodes = nodes; b.extended = true; b.extendedTo = maxExtra; b.mastersCovered = book.mastersCovered + extra
        return b
    }
}
