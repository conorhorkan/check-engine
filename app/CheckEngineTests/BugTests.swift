import XCTest
@testable import CheckEngine

/// One test for each bug found in the December 2026 scan. Each failed before its fix.
@MainActor
final class BugTests: XCTestCase {
    private let keys = ["username", "speed", "puzzleSpeeds", "favoriteOpenings", "puzzleDay", "puzzlesTried", "puzzlesSolved", "sessionDay", "lastLossSeen"]
    private var saved: [String: Any] = [:]
    private var dir: URL!

    override func setUp() async throws {
        for k in keys { saved[k] = UserDefaults.standard.object(forKey: k); UserDefaults.standard.removeObject(forKey: k) }
        UserDefaults.standard.set("me", forKey: "username")
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ce-" + UUID().uuidString)
    }
    override func tearDown() async throws {
        SessionFlow.shared.end()
        for k in keys { UserDefaults.standard.set(saved[k], forKey: k) }
        try? FileManager.default.removeItem(at: dir)
    }

    private func move(_ cat: CheckEngine.Category, before: Int = 0, after: Int = 0) -> MoveReview {
        MoveReview(san: "e4", uci: "e2e4", mine: true, before: before, after: after, best: "d2d4", bestSan: "d4", bestLine: ["d2d4"], alt: nil, altClose: false, category: cat, clock: nil, threat: nil)
    }
    private func report(_ id: String, _ moves: [MoveReview], result: String = "loss", type: String = "rapid", ended: Date = Date()) -> GameReport {
        GameReport(id: id, playedWhite: true, myRating: 1400, oppRating: 1400, oppName: "x", result: result, timeClass: type, ended: ended,
                   startFEN: Position.startFEN, moves: moves, accuracy: 0, oppAccuracy: 0, opening: nil, keyPly: nil, brilliantPly: nil, lostFromBetter: false, clockUsed: 0.3)
    }

    func testReviewingAgainKeepsReportsAndPuzzleProgress() {
        let s = AppStore(dir: dir)
        s.reports["g"] = report("g", [move(.blunder, after: -400)])
        var c = PuzzleCard(id: "g#0", game: "g", ply: 0, kind: .move); c.box = 3
        s.cards[c.id] = c
        s.reviewAgain()
        XCTAssertNotNil(s.reports["g"], "the old report stays until the new one replaces it")
        XCTAssertEqual(s.cards["g#0"]?.box, 3)
    }

    func testExtraPracticeDoesNotRetireAPuzzle() {
        let s = AppStore(dir: dir)
        s.cards["a"] = PuzzleCard(id: "a", game: "g", ply: 0, kind: .move)
        for _ in 0..<4 { s.grade("a", solved: true) }
        XCTAssertEqual(s.cards["a"]?.box, 1)
        XCTAssertEqual(s.cards["a"]?.solves, 4)
        s.grade("a", solved: false)
        XCTAssertEqual(s.cards["a"]?.box, 0, "a miss always counts")
    }

    func testANamedOpeningMoveCanStillBeAMistake() throws {
        let m = try XCTUnwrap(Move(uci: "e2e4"))
        let bad = Analyzer.review(m, in: .start, mine: true, inBook: true, lines: [.init(move: "d2d4", cp: 0, mate: nil, pv: ["d2d4"])], before: 0, after: -130)
        XCTAssertEqual(bad.category, .mistake)
        XCTAssertEqual(Analyzer.review(m, in: .start, mine: true, inBook: true, lines: [], before: 30, after: 0).category, .book)
    }

    func testGoalsStayPutWhileYouImprove() throws {
        let s = AppStore(dir: dir)
        let bad = move(.blunder, after: -400)
        for i in 0..<25 { s.reports["\(i)"] = report("\(i)", [bad, bad, bad], ended: Date(timeIntervalSinceNow: Double(i - 100) * 3600)) }
        let first = try XCTUnwrap(Goals.make(s, speed: "rapid"))
        s.save()
        for i in 25..<50 { s.reports["\(i)"] = report("\(i)", [bad, bad], ended: Date(timeIntervalSinceNow: Double(i - 100) * 3600)) }
        let later = try XCTUnwrap(Goals.make(s, speed: "rapid"))
        XCTAssertEqual(later.blunders.now, 2)
        XCTAssertEqual(later.blunders.goal, first.blunders.goal)
    }

    func testSkippingEveryPartIsNotTraining() {
        let s = AppStore(dir: dir), flow = SessionFlow.shared
        s.reports["g"] = report("g", [move(.blunder, after: -400)])
        s.cards["g#0"] = PuzzleCard(id: "g#0", game: "g", ply: 0, kind: .move)
        flow.start(s)
        XCTAssertEqual(flow.steps.count, 2)
        while flow.active { flow.advance() }
        XCTAssertFalse(flow.finishedToday)
        flow.start(s)
        while let step = flow.current { flow.finished(step); flow.advance() }
        XCTAssertTrue(flow.finishedToday)
    }

    func testDamagedProgressIsSetAsideNotOverwritten() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bytes = Data("{\"username\":\"me\",oops".utf8)
        try bytes.write(to: dir.appendingPathComponent("progress.json"))
        let s = AppStore(dir: dir)
        s.save()
        let kept = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).contains { (try? Data(contentsOf: $0)) == bytes }
        XCTAssertTrue(kept)
    }

    func testChangingPlayerClearsFavorites() {
        let s = AppStore(dir: dir)
        s.toggleFavorite("Catalan Opening", white: true)
        s.reset()
        XCTAssertEqual(s.favorites(white: true), [])
    }

    func testTakeBacksDoNotPushOutFinishedGames() {
        let s = AppStore(dir: dir)
        s.addCoached(report("game", [move(.best)], type: "coach", ended: Date(timeIntervalSinceNow: -9999)))
        for i in 0..<120 { s.addCoached(report("slip\(i)", [move(.best)], type: "coach-slip"), only: 0) }
        XCTAssertEqual(s.coachHistory.map(\.id), ["game"])
    }

    func testASecondReviewReplacesTheFirst() {
        let s = AppStore(dir: dir)
        s.take(report("g", [move(.blunder, after: -400), move(.blunder, after: -400)]))
        XCTAssertEqual(Set(s.cards.keys), ["g#0", "g#1"])
        s.cards["g#0"]!.box = 3; s.unread = []
        s.take(report("g", [move(.blunder, after: -400), move(.best), move(.mistake, after: -130)]))
        XCTAssertEqual(Set(s.cards.keys), ["g#0", "g#2"], "a move that's no longer a mistake is dropped, a new one is added")
        XCTAssertEqual(s.cards["g#0"]?.box, 3); XCTAssertEqual(s.unread, [])
    }

    func testOldReportsGetTheirBookMistakes() {
        let old = report("g", [move(.book, before: 0, after: -130), move(.book, before: 0, after: 130)])
        // Move 1 is White's and costs White; move 2 is Black's and costs Black.
        XCTAssertEqual(old.withBookMistakesNamed?.moves.map(\.category), [.mistake, .mistake])
        XCTAssertNil(report("g", [move(.book, before: 30, after: 20)]).withBookMistakesNamed)
    }

    func testAGoalStepsUpAWeekAfterYouReachIt() {
        func goals(_ blunders: Double, rating: Int = 1359) -> Goals {
            Goals(speed: "rapid", games: 25, rating: rating, target: 1400, blunders: .init(now: blunders, goal: 1.8), clock: .init(now: 25, goal: 50), lostFromBetter: .init(now: 47, goal: 24))
        }
        let start = Date(), day = 86400.0
        var t = goals(3).targets
        t = t.settled(goals(1.7), now: start)
        XCTAssertEqual(t.blunders.goal, 1.8); XCTAssertEqual(t.blunders.reached, start)
        t = t.settled(goals(1.7), now: start + 3 * day)
        XCTAssertEqual(t.blunders.goal, 1.8)
        t = t.settled(goals(1.5), now: start + 8 * day)
        XCTAssertEqual(t.blunders.goal, 0.9); XCTAssertNil(t.blunders.reached)
        XCTAssertEqual(t.settled(goals(3), now: start + 9 * day).blunders.goal, 0.9, "a bad week doesn't lower it")
        XCTAssertEqual(t.settled(goals(3, rating: 1390), now: start).rating, 1400); XCTAssertEqual(t.settled(goals(3, rating: 1401), now: start).rating, 1500)
    }

    func testStreakAcrossClockChanges() throws {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        func at(_ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: min))! }
        // November 1 has 25 hours, March 8 has 23.
        XCTAssertEqual(AppStore.streak(["2026-10-31", "2026-11-01", "2026-11-02"], now: at(11, 1, 23, 30), cal), 2)
        XCTAssertEqual(AppStore.streak(["2026-10-31", "2026-11-01"], now: at(11, 2, 23, 30), cal), 2)
        XCTAssertEqual(AppStore.streak(["2026-03-07", "2026-03-08", "2026-03-09"], now: at(3, 9, 0, 30), cal), 3)
        XCTAssertEqual(AppStore.streak(["2026-03-06"], now: at(3, 9, 0, 30), cal), 0)
    }

    func testWeeklySummaryNeverQuotesOldNumbers() throws {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        func at(_ d: Int, _ h: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h))! }
        func game(_ d: Int, _ rating: Int, _ result: String) -> ChessCom.Game {
            .init(url: "\(d)", end_time: Int(at(d, 9).timeIntervalSince1970), time_class: "rapid", rated: true, rules: "chess", white: .init(username: "me", rating: rating, result: result), black: .init(username: "x", rating: 1, result: "win"), pgn: nil, time_control: nil)
        }
        let games = [game(10, 1300, "win"), game(15, 1310, "win"), game(16, 1305, "resigned"), game(17, 1306, "agreed")]
        let sunday = at(20, 18)
        XCTAssertEqual(Notifications.weeklyText(games, username: "me", speed: "rapid", now: at(20, 10), fires: sunday, cal).title, "Your week: 1–1–1 in rapid")
        XCTAssertTrue(Notifications.weeklyText(games, username: "me", speed: "rapid", now: at(20, 10), fires: sunday, cal).body.hasPrefix("Rating 1306 (+6)"))
        XCTAssertEqual(Notifications.weeklyText(games, username: "me", speed: "rapid", now: at(18, 10), fires: sunday, cal).title, "Your week in rapid")
    }

    func testABackupBringsYourStreakBack() throws {
        let a = AppStore(dir: dir); a.trainedOn = ["2026-12-01"]; a.save()
        _ = AppStore(dir: dir)   // a normal launch makes the copy
        try Data("oops".utf8).write(to: dir.appendingPathComponent("progress.json"))
        XCTAssertEqual(AppStore(dir: dir).trainedOn, ["2026-12-01"])
    }

    func testReturningToTheAppUpdatesTheScoreboard() {
        let m = TodayModel(), s = { (r: String) in ChessCom.Side(username: "me", rating: 1400, result: r) }
        let g = ChessCom.Game(url: "g", end_time: Int(Date().timeIntervalSince1970) - 60, time_class: "rapid", rated: true, rules: "chess", white: s("win"), black: .init(username: "x", rating: 1, result: "resigned"), pgn: nil, time_control: nil)
        m.show([g], username: "me", speed: "rapid")
        XCTAssertEqual(m.won, 1); XCTAssertEqual(m.phase, .ready)
    }

    func testBareKingsAreADraw() throws {
        XCTAssertTrue(try XCTUnwrap(Position(fen: "8/8/4k3/8/8/3KN3/8/8 w - - 0 1")).isBare)
        XCTAssertFalse(try XCTUnwrap(Position(fen: "8/8/4k3/8/8/3KP3/8/8 w - - 0 1")).isBare)
    }

    /// A move at the board never waits for a deep background search to end by itself.
    func testBoardMovesDoNotWaitForBackgroundWork() async throws {
        let fen = "r1bqkbnr/pppp1ppp/2n5/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R b KQkq - 3 3"
        let background = Task { await Stockfish.shared.search(fen: fen, depth: 40, multiPV: 2) }
        try await Task.sleep(for: .seconds(1))
        let began = Date()
        let r = await Stockfish.shared.search(fen: Position.startFEN, depth: 6, urgent: true)
        XCTAssertLessThan(Date().timeIntervalSince(began), 1)
        XCTAssertTrue(Position.start.isLegal(try XCTUnwrap(Move(uci: r.bestMove))))
        let b = await background.value
        XCTAssertGreaterThan(b.depth, 10, "the background search still gets a full answer")
    }
}
