import XCTest
@testable import CheckEngine

final class TrainingTests: XCTestCase {
    // MARK: tactics

    private func theme(_ fen: String, _ solution: [String], _ rest: [String] = [], threat: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let p = try XCTUnwrap(Position(fen: fen))
        var q = p
        for u in solution + rest {   // the test position itself has to make sense
            let m = try XCTUnwrap(Move(uci: u)); XCTAssertTrue(q.isLegal(m), "\(u) isn't legal", file: file, line: line); q = q.played(m)
        }
        return Tactics.theme(solution: solution, line: solution + rest, from: p, threat: threat)
    }

    func testThemes() throws {
        XCTAssertEqual(try theme("6k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1", ["a1a8"]), "Back-rank mate")
        XCTAssertEqual(try theme("7k/8/5KQ1/8/8/8/8/8 w - - 0 1", ["g6g7"]), "Checkmate")
        XCTAssertEqual(try theme("r3k3/8/8/1N6/8/8/8/4K3 w - - 0 1", ["b5c7"], ["e8d7", "c7a8"]), "Fork")
        XCTAssertEqual(try theme("4k3/8/2n5/8/8/8/4B3/4K3 w - - 0 1", ["e2b5"], ["e8d7", "b5c6"]), "Pin")
        XCTAssertEqual(try theme("q7/8/8/3k4/8/8/6B1/4K2B b - - 0 1", ["d5c5"]), "King safety")
        XCTAssertEqual(try theme("4q3/8/8/4k3/8/8/8/R5K1 w - - 0 1", ["a1e1"], ["e5d6", "e1e8"]), "Skewer")
        XCTAssertEqual(try theme("3qk3/8/8/8/8/3N4/8/3RK3 w - - 0 1", ["d3b4"], ["e8e7", "d1d8"]), "Discovered attack")
        XCTAssertEqual(try theme("4k3/8/8/3n4/8/8/8/3RK3 w - - 0 1", ["d1d5"]), "Free piece")
    }

    /// A pin or fork that wins nothing isn't the point of the puzzle.
    func testTacticHasToPayOff() throws {
        XCTAssertNotEqual(try theme("4k3/8/2n5/8/8/8/4B3/4K3 w - - 0 1", ["e2b5"], ["e8d7", "e1d1"]), "Pin")
    }

    // MARK: what a game report says

    private func report(_ result: String, _ moves: [(mine: Bool, before: Int, after: Int, cat: CheckEngine.Category)]) -> GameReport {
        GameReport(id: "g", playedWhite: true, myRating: 1400, oppRating: 1400, oppName: "x", result: result, timeClass: "rapid", ended: Date(),
                   startFEN: Position.startFEN,
                   moves: moves.map { MoveReview(san: "e4", uci: "e2e4", mine: $0.mine, before: $0.before, after: $0.after, best: "e2e4", bestSan: "e4", bestLine: [], alt: nil, altClose: false, category: $0.cat, clock: nil, threat: nil) },
                   accuracy: 0, oppAccuracy: 0, opening: nil, keyPly: nil, brilliantPly: nil, lostFromBetter: false, clockUsed: nil)
    }

    func testWonGameThatGotAway() {
        let slip = report("loss", [(true, 20, 20, .best), (false, 20, 400, .blunder), (true, 400, 350, .good), (false, 350, 350, .best), (true, 350, -500, .blunder)])
        XCTAssertEqual(slip.letSlip, 4)
        XCTAssertNil(report("win", [(true, 400, 400, .best)]).letSlip)
        XCTAssertNil(report("loss", [(true, 200, -300, .blunder)]).letSlip)
    }

    func testStockfishResignsOnlyWhenItsWon() {
        XCTAssertTrue(FinishView.resigns(eval: 950, moves: 8))
        XCTAssertFalse(FinishView.resigns(eval: 950, moves: 7)); XCTAssertFalse(FinishView.resigns(eval: 500, moves: 20))
    }

    func testPunishIt() {
        let r = report("loss", [(true, 0, 0, .best), (false, 0, 400, .blunder), (true, 400, 0, .blunder), (false, 0, 300, .blunder), (true, 300, 290, .best)])
        XCTAssertTrue(r.missedGift(at: 2)); XCTAssertFalse(r.missedGift(at: 4)); XCTAssertFalse(r.missedGift(at: 0))
        let p = Phases([r])
        XCTAssertEqual(p.gifts, 2); XCTAssertEqual(p.giftsMissed, 1)
    }

    func testPhases() {
        let quiet = (mine: true, before: 0, after: 0, cat: CheckEngine.Category.best), bad = (mine: true, before: 0, after: -400, cat: CheckEngine.Category.blunder)
        let p = Phases([report("loss", Array(repeating: quiet, count: 20) + Array(repeating: quiet, count: 24) + Array(repeating: bad, count: 6)), report("loss", Array(repeating: quiet, count: 50))])
        XCTAssertEqual(p.phases.map(\.moves), [40, 60, 0, 0])
        XCTAssertEqual(p.phases[1].rate, 10, accuracy: 0.001)
        XCTAssertEqual(p.worst?.name, "11–25")
    }

    // MARK: schedule

    func testPuzzleSchedule() {
        var c = PuzzleCard(id: "a", game: "g", ply: 1, kind: .move)
        func days() -> Int { Int((c.due.timeIntervalSinceNow / 86400).rounded()) }
        var seen: [Int] = []
        for _ in 0..<5 { c.grade(solved: true); seen.append(days()) }
        XCTAssertEqual(seen, [3, 7, 16, 35, 35])
        c.grade(solved: false)
        XCTAssertEqual(days(), 1); XCTAssertEqual(c.box, 0)
    }

    // MARK: files

    private func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("ce-" + UUID().uuidString) }

    /// Updating from build 4 keeps every game, report, puzzle and streak.
    func testOldFileIsSplitWithoutLosingAnything() throws {
        struct Old: Encodable { let username: String, months: [String: [ChessCom.Game]], reports: [String: GameReport], unread: Set<String>, cards: [String: PuzzleCard], trainedOn: [String] }
        let v = Vault(dir: folder()); defer { try? FileManager.default.removeItem(at: v.dir) }
        let s = ChessCom.Side(username: "me", rating: 1, result: "win")
        let g = ChessCom.Game(url: "g", end_time: 5, time_class: "rapid", rated: true, rules: "chess", white: s, black: s, pgn: "1. e4", time_control: "600")
        var card = PuzzleCard(id: "g#1", game: "g", ply: 1, kind: .move); card.grade(solved: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        try enc.encode(Old(username: "me", months: ["m": [g]], reports: ["g": report("win", [(true, 0, 0, .best)])], unread: ["g"], cards: [card.id: card], trainedOn: ["2026-12-01"])).write(to: v.url(.state))
        v.migrate()
        XCTAssertFalse(FileManager.default.fileExists(atPath: v.url(.state).path))
        let p = try XCTUnwrap(v.read(.progress, as: Vault.Progress.self))
        XCTAssertEqual(p.username, "me"); XCTAssertEqual(p.unread, ["g"]); XCTAssertEqual(p.trainedOn, ["2026-12-01"])
        XCTAssertEqual(p.cards["g#1"]?.box, 1)
        XCTAssertEqual(v.read(.games, as: Vault.Games.self)?.months["m"]?.first?.pgn, "1. e4")
        XCTAssertEqual(v.read(.reports, as: Vault.Reports.self)?.reports["g"]?.moves.count, 1)
    }

    /// A damaged old file is left alone rather than deleted.
    func testDamagedOldFileIsKept() throws {
        let v = Vault(dir: folder()); defer { try? FileManager.default.removeItem(at: v.dir) }
        try Data("{oops".utf8).write(to: v.url(.state))
        v.migrate()
        XCTAssertTrue(FileManager.default.fileExists(atPath: v.url(.state).path))
    }
}
