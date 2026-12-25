import XCTest
@testable import CheckEngine

final class OpeningTests: XCTestCase {
    func testEveryNamedOpeningIsPlayable() {
        XCTAssertGreaterThan(OpeningCatalog.names.count, 2000)
        for (i, n) in OpeningCatalog.names.enumerated() where i % 12 == 0 {   // a spread of about 200
            var p = Position.start
            for u in OpeningCatalog.line(n) {
                guard let m = Move(uci: u), p.isLegal(m) else { XCTFail("\(n): \(u)"); break }
                p = p.played(m)
            }
            XCTAssertEqual(OpeningNames.name(p), n)
        }
    }

    func testSearch() {
        XCTAssertEqual(OpeningCatalog.search("catalan").first, "Catalan Opening")
        XCTAssertTrue(OpeningCatalog.search("grunfeld").contains { $0.hasPrefix("Grünfeld") })
        XCTAssertTrue(OpeningCatalog.search("kings indian").contains { $0.hasPrefix("King's Indian Defense") })
        XCTAssertTrue(OpeningCatalog.search("").isEmpty)
    }

    /// The book new players start with: every line legal and followed from the first move to move 15.
    func testStarterBookReachesMove15() throws {
        let b = try XCTUnwrap(OpeningBook.starterBook(for: "x"))
        XCTAssertGreaterThanOrEqual(b.openings.filter(\.white).count, 8)
        XCTAssertGreaterThanOrEqual(b.openings.filter { !$0.white }.count, 8)
        let start = [true, false].map { OpeningBook.Opening(name: "Start", white: $0, line: [], games: 0, won: 0, lost: 0, drawn: 0) }
        for o in b.openings + start {
            var p = Position.start, ply = 0
            for u in o.line { let m = try XCTUnwrap(Move(uci: u)); XCTAssertTrue(p.isLegal(m)); XCTAssertNotNil(b.node(o.white, p.epd), "\(o.id) at \(ply)"); p = p.played(m); ply += 1 }
            while ply < OpeningBuilder.mainPly, let n = b.node(o.white, p.epd), let c = n.myTurn ? n.bookMove : n.likelyReply, let m = Move(uci: c.uci) {
                XCTAssertTrue(p.isLegal(m)); p = p.played(m); ply += 1
            }
            XCTAssertEqual(ply, OpeningBuilder.mainPly, o.id)
        }
        XCTAssertTrue(b.nodes.values.allSatisfy { $0.games == 0 && $0.cands.allSatisfy { $0.mine == 0 } }, "no one's own games in it")
    }

    /// Not a test: builds Data/starter-book.json. Set TEST_RUNNER_CE_STARTER_OUT to a file path and run just this one.
    func testBuildStarterBook() async throws {
        guard let out = ProcessInfo.processInfo.environment["CE_STARTER_OUT"] else { throw XCTSkip("only when rebuilding the starter book") }
        let white = ["Italian Game", "Ruy Lopez", "Scotch Game", "Vienna Game", "Queen's Gambit Declined", "Queen's Gambit Accepted", "Slav Defense", "London System",
                     "Catalan Opening", "English Opening", "Sicilian Defense: Open", "French Defense", "Caro-Kann Defense"]
        let black = ["Sicilian Defense", "Caro-Kann Defense", "French Defense", "Scandinavian Defense", "Italian Game: Two Knights Defense", "Ruy Lopez", "Petrov's Defense", "Pirc Defense",
                     "Queen's Gambit Declined", "Slav Defense", "King's Indian Defense", "Nimzo-Indian Defense", "Dutch Defense"]
        // The move order people actually play, where the names list has another one.
        let usual = ["London System": "d2d4 d7d5 g1f3 g8f6 c1f4", "Scotch Game": "e2e4 e7e5 g1f3 b8c6 d2d4", "Italian Game: Two Knights Defense": "e2e4 e7e5 g1f3 b8c6 f1c4 g8f6",
                     "Nimzo-Indian Defense": "d2d4 g8f6 c2c4 e7e6 b1c3 f8b4"].mapValues { $0.split(separator: " ").map(String.init) }
        var openings: [OpeningBook.Opening] = []
        for (w, names) in [(true, white), (false, black)] {
            for n in names {
                let l = usual[n] ?? OpeningCatalog.line(n)
                if l.isEmpty { print("STARTER no line for", n); continue }
                openings.append(.init(name: n, white: w, line: l, games: 0, won: 0, lost: 0, drawn: 0))
            }
        }
        var nodes: [String: OpeningBook.Node] = [:], chosen = Set<String>()
        for o in openings {   // the way in to each opening
            var p = Position.start
            for (i, u) in o.line.enumerated() {
                let k = OpeningBook.key(o.white, p.epd), m = Move(uci: u)!
                if nodes[k] == nil { nodes[k] = await OpeningBuilder.node(at: p, white: o.white, line: Array(o.line.prefix(i))) }
                if var n = nodes[k] {
                    if !n.cands.contains(where: { $0.uci == u }) { n.cands.append(.init(uci: u, san: p.san(m), mine: 0)) }
                    if n.myTurn, chosen.insert(k).inserted {   // the first opening listed decides
                        for j in n.cands.indices { n.cands[j].book = n.cands[j].uci == u }
                    }
                    n.unchecked = nil; nodes[k] = n
                }
                p = p.played(m)
            }
        }
        let start = [true, false].map { OpeningBook.Opening(name: "Start", white: $0, line: [], games: 0, won: 0, lost: 0, drawn: 0) }   // the line shown first
        var b = OpeningBook(username: "", built: Date(), version: OpeningBook.currentVersion, nodes: nodes, fixes: [], openings: openings + start, mastersCovered: 0)
        b = await OpeningBuilder.extend(b, sides: false, progress: { _ in }, partial: { p in print("STARTER", p.nodes.count, p.nodes.values.filter { $0.unchecked == true }.count) })
        struct Pack: Encodable { let nodes: [String: OpeningBook.Node]; let openings: [OpeningBook.Opening] }
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        try enc.encode(Pack(nodes: b.nodes, openings: openings)).write(to: URL(fileURLWithPath: out))
    }
}
