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
        var engine: Bool? = nil     // no master games here: Stockfish's line
        var unchecked: Bool? = nil  // Stockfish's line for now: master data hasn't arrived yet
        var bookMove: Cand? { cands.first { $0.book } }
        var fromMasters: Bool { games == 0 }   // past your own games: master theory only
        var likelyReply: Cand? { cands.max { ($0.mine, $0.masters ?? 0, $0.eval ?? -99999) < ($1.mine, $1.masters ?? 0, $1.eval ?? -99999) } }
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

    static let currentVersion = 6

    let username: String
    let built: Date
    var starter: Bool? = nil     // the general book that comes with the app
    var version: Int? = nil      // 3+: built with move lines, so it can be extended
    var extended: Bool? = nil    // lines followed past your games with master theory
    var extendedTo: Int? = nil   // the position budget it was extended with (more budget: extend again)
    var nodes: [String: Node]    // key: colour + epd
    var fixes: [Fix]
    var openings: [Opening]
    var mastersCovered: Int

    /// Popular openings to move 15, the same for everyone.
    static func starterBook(for username: String) -> OpeningBook? {
        struct Pack: Decodable { let nodes: [String: Node]; let openings: [Opening] }
        guard let url = Bundle.main.url(forResource: "starter-book", withExtension: "json"), let d = try? Data(contentsOf: url),
              let p = try? JSONDecoder().decode(Pack.self, from: d) else { return nil }
        return OpeningBook(username: username, built: .distantPast, starter: true, nodes: p.nodes, fixes: [], openings: p.openings, mastersCovered: 0)
    }

    static func key(_ white: Bool, _ epd: String) -> String { (white ? "w " : "b ") + epd }
    func node(_ white: Bool, _ epd: String) -> Node? { nodes[Self.key(white, epd)] }

    /// The first of your moves in a game that differs from the book.
    func deviation(in r: GameReport) -> (ply: Int, played: String, book: String, epd: String)? {
        guard starter != true else { return nil }
        var p = Position(fen: r.startFEN) ?? .start
        for (i, m) in r.moves.prefix(24).enumerated() {
            guard let n = node(r.playedWhite, p.epd), n.engine != true else { return nil }   // past theory: nothing to deviate from
            let near = n.cands.first { $0.uci == m.uci }?.eval.map { (n.bookMove?.eval ?? $0) - $0 < 35 } ?? false   // about as good
            if m.mine, let b = n.bookMove, b.uci != m.uci, !near {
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
    static let mainPly = 30          // each opening's main line runs to move 15
    static let bookPly = 24          // side lines run to move 12
    static let maxExtra = 900        // positions added from master theory
    static let minMasterGames = 40   // stop a line when masters rarely reach it

    private struct Visit { var count = 0; var points = 0.0; var moves: [String: (count: Int, points: Double, san: String)] = [:]; var line: [String] = []; var sanLine: [String] = []; var myTurn = false }

    static func build(username: String, games: [ChessCom.Game], progress: @escaping (Double) -> Void) async -> OpeningBook {
        var tree: [String: Visit] = [:]
        var openings: [String: OpeningBook.Opening] = [:]

        // 1. Walk every game's first moves.
        for (gi, g) in games.enumerated() {
            if gi % 100 == 0 { progress(0.3 * Double(gi) / Double(games.count)) }
            guard let pgn = g.pgn else { continue }
            let pg = ParsedGame(pgn: pgn, limit: maxPly)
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
                progress(0.3 + 0.7 * Double(done) / Double(max(1, myKeys.count)))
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

    /// Follow your book past your own games. First every opening's main line to move 15 (master theory, then
    /// Stockfish where master games run out), then the common side replies to move 12.
    /// Saves partial results as it goes: master data is slow to fetch.
    static func extend(_ book: OpeningBook, sides: Bool = true, progress: @escaping (Double) -> Void, partial: @escaping (OpeningBook) -> Void) async -> OpeningBook {
        var nodes = book.nodes
        func snapshot(_ n: [String: OpeningBook.Node]) -> OpeningBook { var b = book; b.nodes = n; return b }

        // Your own positions that never got a book move: give them one, or the line stops there.
        for (k, n) in nodes where n.myTurn && n.bookMove == nil {
            if let fixed = await scored(n) { nodes[k] = fixed }
        }

        await walkMainLines(book.openings, &nodes) { progress(0.4 * $0); partial(snapshot($1)) }
        // Swap the stand-ins for master moves as the data arrives, from the first moves down: a new move changes the rest of the line.
        while true {
            let waiting = uncheckedOnMainLines(book.openings, nodes)
            if waiting.isEmpty { break }
            let batch = Array(waiting.prefix(12))
            let info = await Backend.book(batch.map(\.epd), maxRounds: 40)
            if info.isEmpty { return snapshot(nodes) }   // offline or refused: carry on next time
            var changed = false
            for n in batch {
                guard let mi = info[n.epd] else { continue }
                let k = OpeningBook.key(n.white, n.epd)
                if mi.total >= minMasterGames, let pos = Position(fen: n.epd + " 0 1"),
                   let t = await theoryNode(mi, pos, white: n.white, line: n.line ?? []) { nodes[k] = t; changed = true }
                else { nodes[k]?.unchecked = nil }
            }
            if changed { await walkMainLines(book.openings, &nodes) { _, _ in } }
            progress(0.4 + 0.3 / (1 + Double(waiting.count) / 40))
            partial(snapshot(nodes))
        }

        if !sides { return snapshot(nodes) }

        // 3. Go past your games: follow the book move and the main replies masters play, until move 12
        //    or until masters rarely reach the position.
        //    Most-travelled lines go first, so your main lines reach move 12 before side branches get filled.
        func next(_ k: String, weight: Double) -> [(key: String, line: [String], weight: Double)] {
            guard let n = nodes[k], n.engine != true, let l = n.line, l.count + 1 < bookPly, let pos = Position(fen: n.epd + " 0 1") else { return [] }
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
        var extra = nodes.values.filter { $0.fromMasters && $0.engine != true }.count   // resumes where an earlier pass stopped
        while !queue.isEmpty && extra < maxExtra {
            queue.sort { $0.weight > $1.weight }
            let batch = Array(queue.prefix(min(12, maxExtra - extra))); queue.removeFirst(batch.count)
            let info = await Backend.book(batch.map { String($0.key.dropFirst(2)) })
            if info.isEmpty { return snapshot(nodes) }   // offline or refused: carry on next time
            for item in batch {
                let epd = String(item.key.dropFirst(2))
                guard let mi = info[epd], mi.total >= minMasterGames, let pos = Position(fen: epd + " 0 1"),
                      let n = await theoryNode(mi, pos, white: item.key.hasPrefix("w "), line: item.line) else { continue }
                nodes[item.key] = n
                extra += 1
                progress(0.7 + 0.3 * min(1, Double(extra) / Double(maxExtra)))
                if extra % 20 == 0 { partial(snapshot(nodes)) }
                push(next(item.key, weight: item.weight))
            }
        }

        var b = snapshot(nodes); b.extended = true; b.extendedTo = maxExtra; b.mastersCovered = max(book.mastersCovered, extra)
        return b
    }

    /// Carries every opening's main line on to move 15, one move at a time across all of them.
    private static func walkMainLines(_ openings: [OpeningBook.Opening], _ nodes: inout [String: OpeningBook.Node],
                                      step: (Double, [String: OpeningBook.Node]) -> Void) async {
        struct Walk { let white: Bool; var line: [String]; var pos: Position; var theory = true }
        var walks = openings.map { o in
            Walk(white: o.white, line: o.line, pos: o.line.compactMap { Move(uci: $0) }.reduce(Position.start) { $0.played($1) })
        }
        let started = walks.count
        while !walks.isEmpty {
            for i in walks.indices {   // step along what the book already has
                while walks[i].line.count < mainPly, let n = nodes[OpeningBook.key(walks[i].white, walks[i].pos.epd)],
                      let c = n.myTurn ? n.bookMove : n.likelyReply, let m = Move(uci: c.uci), walks[i].pos.isLegal(m) {
                    if n.engine == true && n.unchecked != true { walks[i].theory = false }
                    walks[i].line.append(c.uci); walks[i].pos = walks[i].pos.played(m)
                }
            }
            walks.removeAll { w in
                w.line.count >= mainPly || w.pos.legalMoves().isEmpty || nodes[OpeningBook.key(w.white, w.pos.epd)] != nil
            }
            var seen = Set<String>()
            walks = walks.filter { seen.insert(OpeningBook.key($0.white, $0.pos.epd)).inserted }   // lines that met
            if walks.isEmpty { break }
            let info = await Backend.book(walks.filter(\.theory).map(\.pos.epd), maxRounds: 6, patient: false)   // whatever is ready now
            for w in walks {
                let k = OpeningBook.key(w.white, w.pos.epd), mi = info[w.pos.epd]
                if let mi, mi.total >= minMasterGames, let n = await theoryNode(mi, w.pos, white: w.white, line: w.line) { nodes[k] = n }
                else if var n = await engineNode(w.pos, white: w.white, line: w.line) {
                    if w.theory && mi == nil { n.unchecked = true }
                    nodes[k] = n
                }
            }
            let reached = walks.map(\.line.count).reduce(0, +) + (started - walks.count) * mainPly
            step(Double(reached) / Double(max(1, started * mainPly)), nodes)
        }
    }

    /// Positions on the main lines still waiting for master data, first moves first.
    private static func uncheckedOnMainLines(_ openings: [OpeningBook.Opening], _ nodes: [String: OpeningBook.Node]) -> [OpeningBook.Node] {
        var out: [String: OpeningBook.Node] = [:]
        for o in openings {
            var pos = o.line.compactMap { Move(uci: $0) }.reduce(Position.start) { $0.played($1) }, ply = o.line.count
            while ply < mainPly, let n = nodes[OpeningBook.key(o.white, pos.epd)],
                  let c = n.myTurn ? n.bookMove : n.likelyReply, let m = Move(uci: c.uci), pos.isLegal(m) {
                if n.unchecked == true { out[OpeningBook.key(o.white, n.epd)] = n }
                pos = pos.played(m); ply += 1
            }
        }
        return out.values.sorted { ($0.line?.count ?? 0, $0.epd) < ($1.line?.count ?? 0, $1.epd) }
    }

    /// A position from the masters database: their moves, and on your turn the one Stockfish likes best.
    private static func theoryNode(_ mi: Backend.BookInfo, _ pos: Position, white: Bool, line: [String], urgent: Bool = false) async -> OpeningBook.Node? {
        let myTurn = pos.whiteToMove == white
        var cands: [String: OpeningBook.Cand] = [:]
        for mm in mi.moves {
            guard let mv = pos.move(san: mm.san) else { continue }
            let share = Double(mm.games) / Double(mi.total) * 100
            if share >= 1 { cands[mv.uci] = .init(uci: mv.uci, san: pos.san(mv), mine: 0, masters: share) }
        }
        guard !cands.isEmpty else { return nil }
        if myTurn {
            let r = await Stockfish.shared.search(fen: pos.fen, depth: 14, multiPV: 3, urgent: urgent)
            for l in r.lines { cands[l.move]?.eval = l.score }
            if !cands.values.contains(where: { $0.eval != nil && ($0.masters ?? 0) >= 5 }) {
                for c in cands.values.sorted(by: { ($0.masters ?? 0) > ($1.masters ?? 0) }).prefix(2) {
                    guard let mv = Move(uci: c.uci) else { continue }
                    let r2 = await Stockfish.shared.search(fen: pos.played(mv).fen, depth: 12, urgent: urgent)
                    cands[c.uci]?.eval = -(r2.best?.score ?? 0)
                }
            }
            guard let best = cands.values.filter({ $0.eval != nil && ($0.masters ?? 0) >= 5 }).max(by: { $0.eval! < $1.eval! }) else { return nil }
            cands[best.uci]?.book = true
        }
        return .init(epd: pos.epd, white: white, myTurn: myTurn, games: 0,
                     cands: cands.values.sorted { ($0.book ? 1 : 0, $0.masters ?? 0) > ($1.book ? 1 : 0, $1.masters ?? 0) }, line: line)
    }

    /// Past the masters database: Stockfish's best moves for whoever is to play.
    /// One position on demand, for a branch the book hasn't reached yet.
    static func node(at pos: Position, white: Bool, line: [String]) async -> OpeningBook.Node? {
        let mi = await Backend.book([pos.epd], maxRounds: 1, patient: false)[pos.epd]
        if let mi, mi.total >= minMasterGames, let n = await theoryNode(mi, pos, white: white, line: line, urgent: true) { return n }
        var n = await engineNode(pos, white: white, line: line, urgent: true)
        if mi == nil { n?.unchecked = true }
        return n
    }

    private static func engineNode(_ pos: Position, white: Bool, line: [String], urgent: Bool = false) async -> OpeningBook.Node? {
        let r = await Stockfish.shared.search(fen: pos.fen, depth: 15, multiPV: 3, urgent: urgent)
        let myTurn = pos.whiteToMove == white
        let cands = r.lines.enumerated().compactMap { i, l -> OpeningBook.Cand? in
            guard let mv = Move(uci: l.move), pos.isLegal(mv), i == 0 || r.lines[0].score - l.score < 60 else { return nil }
            return .init(uci: l.move, san: pos.san(mv), mine: 0, eval: l.score, book: myTurn && i == 0)
        }
        return cands.isEmpty ? nil : .init(epd: pos.epd, white: white, myTurn: myTurn, games: 0, cands: cands, line: line, engine: true)
    }

    /// Adds the book move to one of your own positions, by the same rules as `build`.
    static func scored(_ n: OpeningBook.Node, urgent: Bool = false) async -> OpeningBook.Node? {
        guard let pos = Position(fen: n.epd + " 0 1") else { return nil }
        var cands = Dictionary(n.cands.map { ($0.uci, $0) }, uniquingKeysWith: { a, _ in a })
        for l in await Stockfish.shared.search(fen: pos.fen, depth: 14, multiPV: 4, urgent: urgent).lines {
            guard let mv = Move(uci: l.move), pos.isLegal(mv) else { continue }
            var c = cands[l.move] ?? .init(uci: l.move, san: pos.san(mv), mine: 0)
            c.eval = l.score; cands[l.move] = c
        }
        let known = cands.values.contains { $0.masters != nil }
        let all = cands.values.filter { $0.eval != nil }
        let pool = known ? all.filter { ($0.masters ?? 0) >= 1 } : all
        guard let best = (pool.isEmpty ? all : pool).max(by: { $0.eval! < $1.eval! }) else { return nil }
        var pick = best.uci
        if let h = cands.values.max(by: { $0.mine < $1.mine }), h.mine >= 5, (h.myScore ?? 0) >= 45, let he = h.eval, best.eval! - he <= 35,
           !known || (h.masters ?? 0) >= 1 { pick = h.uci }
        cands[pick]?.book = true
        return .init(epd: n.epd, white: n.white, myTurn: true, games: n.games,
                     cands: cands.values.sorted { ($0.book ? 1 : 0, $0.mine, $0.masters ?? 0) > ($1.book ? 1 : 0, $1.mine, $1.masters ?? 0) }, line: n.line)
    }
}
