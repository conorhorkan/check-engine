import XCTest
@testable import CheckEngine

/// The puzzle order, the reasons when no piece is lost, the "new" dots, reviews started by an alert, and text size.
@MainActor
final class PolishTests: XCTestCase {
    private let keys = ["username", "visitSince", "visitLeft"]
    private var saved: [String: Any] = [:]
    private var dir: URL!
    override func setUp() async throws {
        for k in keys { saved[k] = UserDefaults.standard.object(forKey: k); UserDefaults.standard.removeObject(forKey: k) }
        UserDefaults.standard.set("me", forKey: "username")
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ce-" + UUID().uuidString)
    }
    override func tearDown() async throws {
        FakeServer.answer = nil; URLProtocol.unregisterClass(FakeServer.self)
        for k in keys { UserDefaults.standard.set(saved[k], forKey: k) }
        try? FileManager.default.removeItem(at: dir)
    }

    private func move(_ after: Int, _ uci: String = "e2e4") -> MoveReview {
        .init(san: "e4", uci: uci, mine: true, before: 0, after: after, best: "d2d4", bestSan: "d4", bestLine: [], alt: nil, altClose: false, category: after <= -200 ? .blunder : .good, clock: nil, threat: nil)
    }
    private func report(_ id: String, _ after: [Int], daysAgo: Double = 0) -> GameReport {
        .init(id: id, playedWhite: true, myRating: 1, oppRating: 1, oppName: "x", result: "loss", timeClass: "rapid", ended: Date(timeIntervalSinceNow: -daysAgo * 86400), startFEN: Position.startFEN,
              moves: after.map { move($0) }, accuracy: 0, oppAccuracy: 0, opening: nil, keyPly: nil, brilliantPly: nil, lostFromBetter: false, clockUsed: nil)
    }

    // MARK: which puzzles come first

    func testCostliestAndNewestFirst() {
        let s = AppStore(dir: dir)
        s.take(report("old", [-900], daysAgo: 40)); s.take(report("small", [-250])); s.take(report("big", [-900]))
        XCTAssertEqual(s.duePuzzles.map(\.game), ["big", "small", "old"])
    }
    func testThreeAGame() {
        let s = AppStore(dir: dir)
        s.take(report("g", [-300, -900, -250, -500, -400]))
        XCTAssertEqual(s.duePuzzles.map(\.ply), [1, 3, 4]); XCTAssertEqual(s.dueToday, min(3, s.dailyPuzzles))
        XCTAssertEqual(s.everyDuePuzzle.count, 5, "the rest are still there to practice by theme")
        s.grade("g#1", solved: true)
        XCTAssertEqual(s.duePuzzles.map(\.ply), [3, 4], "solving one doesn't bring in a fourth")
        s.cards["g#2"]!.misses = 1
        XCTAssertEqual(Set(s.duePuzzles.map(\.ply)), [2, 3, 4], "one you've tried stays on its schedule")
    }
    func testAPuzzleThatDoesNotWorkMakesRoom() {
        let s = AppStore(dir: dir)
        s.take(report("g", [-300, -900, -250, -500]))
        s.cards["g#1"]!.line = PuzzleLine(moves: [], accept: [], skip: true)
        XCTAssertEqual(s.duePuzzles.map(\.ply), [3, 0, 2])
    }
    func testReviewsAndNewOnesTakeTurns() {
        let s = AppStore(dir: dir)
        for i in 0..<3 { s.take(report("n\(i)", [-900 + i * 200])); s.take(report("r\(i)", [-900])); s.cards["r\(i)#0"]!.misses = 1; s.cards["r\(i)#0"]!.due = Date(timeIntervalSinceNow: Double(i - 9) * 86400) }
        XCTAssertEqual(s.duePuzzles.map(\.game), ["n0", "r0", "n1", "r1", "n2", "r2"])
    }

    // MARK: reasons

    private func trouble(_ fen: String, _ line: [String], mine: Bool = true) throws -> [Trouble.Kind] {
        Trouble.all(line, from: try XCTUnwrap(Position(fen: fen)), mine: mine).map(\.kind)
    }
    func testChecksThatKeepComing() throws {
        XCTAssertEqual(try trouble("7k/8/8/8/8/3q4/8/6K1 b - - 0 1", ["d3d1", "g1g2", "d1d2", "g2g3"]).first, .checks)
        XCTAssertFalse(try trouble("7k/8/8/8/8/3q4/8/6K1 b - - 0 1", ["d3d1", "g1g2", "h8h7"]).contains(.checks), "one check is nothing")
    }
    func testRunningPawn() throws {
        XCTAssertTrue(try trouble("7k/8/8/8/p7/8/8/6K1 b - - 0 1", ["a4a3", "g1f1", "a3a2"]).contains(.theirPawn))
        XCTAssertFalse(try trouble("7k/8/8/8/p7/8/1P6/6K1 b - - 0 1", ["a4a3", "b2a3"]).contains(.theirPawn), "it was taken")
        XCTAssertFalse(try trouble("7k/8/8/p7/8/8/8/6K1 b - - 0 1", ["a5a4", "g1f1"]).contains(.theirPawn), "not far enough")
    }
    func testPin() throws {
        XCTAssertTrue(try trouble("4k3/8/8/8/8/2N5/8/4K2b b - - 0 1", ["e8e7"]).isEmpty)
        XCTAssertTrue(try trouble("4kb2/8/8/8/8/2N5/8/4K3 b - - 0 1", ["f8b4"]).contains(.pinned))
        XCTAssertFalse(try trouble("4kb2/8/8/8/8/2Q5/8/4K3 b - - 0 1", ["f8b4"]).contains(.pinned), "the queen just takes it")
    }
    /// What the better move allows too isn't your move's fault.
    func testOnlyBlamesWhatTheBetterMoveAvoids() throws {
        func reason(_ best: [String]) throws -> Why {
            let fen = "7k/8/8/8/p7/8/6P1/6K1 w - - 0 1", p = try XCTUnwrap(Position(fen: fen)), m = Move(uci: "g1h2")!
            let r = MoveReview(san: p.san(m), uci: "g1h2", mine: true, before: 0, after: -400, best: best[0], bestSan: p.san(Move(uci: best[0])!), bestLine: best, alt: nil, altClose: false, category: .blunder, clock: nil, threat: nil)
            let g = GameReport(id: "g", playedWhite: true, myRating: 1, oppRating: 1, oppName: "x", result: "loss", timeClass: "rapid", ended: Date(), startFEN: fen, moves: [r], accuracy: 0, oppAccuracy: 0, opening: "Sicilian Defense: Alapin", keyPly: 0, brilliantPly: nil, lostFromBetter: false, clockUsed: nil)
            return Why.explain(g, ply: 0, line: ["a4a3", "h2g3", "a3a2"])
        }
        let w = try reason(["g1f2", "h8g7", "f2e3"])
        XCTAssertEqual(w.reason, "After a3 their a-pawn runs toward queening."); XCTAssertEqual(w.short, "Kh2 let their a-pawn run")
        XCTAssertEqual(try reason(["g1f2", "a4a3", "f2e3", "a3a2"]).reason, "After a3 they have the better position.")
    }
    func testSummaryForTheList() {
        var r = report("s", [-9990]); XCTAssertEqual(Why.summary(r), [])
        r = GameReport(id: "s2", playedWhite: true, myRating: 1, oppRating: 1, oppName: "x", result: "loss", timeClass: "rapid", ended: Date(), startFEN: Position.startFEN, moves: [move(-9980)],
                       accuracy: 0, oppAccuracy: 0, opening: "Sicilian Defense: Alapin", keyPly: 0, brilliantPly: nil, lostFromBetter: false, clockUsed: nil)
        XCTAssertEqual(Why.summary(r), ["e4 allowed mate", "Sicilian Defense"])
    }

    // MARK: new dots

    func testOnlyGamesSinceYourLastVisitAreNew() {
        let s = AppStore(dir: dir), now = Date(), hour = 3600.0
        s.arrived(now.addingTimeInterval(-10 * hour))                      // the first time: nothing is new yet
        s.take(report("before", [0], daysAgo: 1)); XCTAssertEqual(s.unread, [])
        s.left(now.addingTimeInterval(-9 * hour))
        s.take(report("away", [0], daysAgo: 5 / 24)); XCTAssertEqual(s.unread, ["away"])   // reviewed by an alert
        s.arrived(now); XCTAssertEqual(s.unread, ["away"])
        s.left(now.addingTimeInterval(60)); s.arrived(now.addingTimeInterval(120)); XCTAssertEqual(s.unread, ["away"], "a quick look elsewhere keeps the dots")
        s.left(now.addingTimeInterval(200)); s.arrived(now.addingTimeInterval(5 * hour)); XCTAssertEqual(s.unread, [])
    }
    /// The dots every older build left behind go away.
    func testOldDotsAreCleared() {
        let s = AppStore(dir: dir)
        s.reports["g"] = report("g", [0], daysAgo: 1); s.unread = ["g"]
        s.arrived(); XCTAssertEqual(s.unread, [])
    }

    // MARK: alerts

    func testRouteNamesTheGame() {
        XCTAssertEqual(Router.game(in: "/report?game=https%3A%2F%2Fwww.chess.com%2Fgame%2Flive%2F1"), "https://www.chess.com/game/live/1")
        XCTAssertNil(Router.game(in: "/today")); XCTAssertNil(Router.game(in: "/stats"))
    }
    func testAnAlertGetsItsGameReviewed() async {
        let now = Int(Date().timeIntervalSince1970)
        URLProtocol.registerClass(FakeServer.self)
        let game = "{\"url\":\"g1\",\"end_time\":\(now),\"time_class\":\"rapid\",\"rated\":true,\"rules\":\"chess\",\"white\":{\"username\":\"x\",\"rating\":1,\"result\":\"win\"},\"black\":{\"username\":\"me\",\"rating\":1,\"result\":\"checkmated\"},\"pgn\":\"1. e4 e5 2. Qh5 Nc6 3. Bc4 Nf6 4. Qxf7# 1-0\"}"
        FakeServer.answer = { r in
            r.url!.path.hasSuffix("archives") ? (200, "{\"archives\":[\"https://api.chess.com/pub/player/me/games/2026/12\"]}")
                : r.url!.path.contains("/games/") ? (200, "{\"games\":[\(game)]}") : (404, "{}")
        }
        let s = AppStore(dir: dir)
        let ready = await s.reviewForAlert("g1")
        XCTAssertTrue(ready); XCTAssertEqual(s.reports["g1"].map(Why.summary)?.first, "Nf6 allowed checkmate")
        let late = await s.reviewForAlert("missing", within: 0.5)
        XCTAssertFalse(late, "a game Chess.com hasn't listed doesn't hold the app awake")
        s.reset()
    }

    /// iOS finds the alert handler by its exact name, so a typo there would fail without a sound.
    func testTheAppAnswersAlertsInTheBackground() {
        XCTAssertTrue(AppDelegate().responds(to: #selector(UIApplicationDelegate.application(_:didReceiveRemoteNotification:fetchCompletionHandler:))))
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String], ["remote-notification"])
    }

    // MARK: text size

    func testTextGrowsButOnlySoFar() {
        XCTAssertEqual(AppFont.scaled(15, .large), 15); XCTAssertEqual(AppFont.scaled(15, .xSmall), 15, "never smaller than designed")
        XCTAssertGreaterThan(AppFont.scaled(15, .xxxLarge), 18); XCTAssertEqual(AppFont.scaled(15, .accessibility5), AppFont.scaled(15, .xxxLarge))
        XCTAssertLessThan(AppFont.scaled(30, .xxxLarge) / 30, AppFont.scaled(12, .xxxLarge) / 12)
    }
}
