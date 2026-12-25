import XCTest
@testable import CheckEngine

/// The Loop, Closer and Critical or Not?
@MainActor
final class LoopTests: XCTestCase {
    private let keys = ["username", "speed", "puzzleSpeeds", "sessionDay", "lastLossSeen"]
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

    private func move(_ cat: CheckEngine.Category, before: Int = 0, after: Int = 0, close: Bool = false, clock: Double? = 300, uci: String = "e2e4") -> MoveReview {
        MoveReview(san: "e4", uci: uci, mine: true, before: before, after: after, best: "d2d4", bestSan: "d4", bestLine: ["d2d4"], alt: nil, altClose: close, category: cat, clock: clock, threat: nil)
    }
    private func report(_ id: String, _ moves: [MoveReview], result: String = "loss", ended: Date = Date(), key: Int? = nil) -> GameReport {
        GameReport(id: id, playedWhite: true, myRating: 1400, oppRating: 1400, oppName: "x", result: result, timeClass: "rapid", ended: ended,
                   startFEN: Position.startFEN, moves: moves, accuracy: 0, oppAccuracy: 0, opening: nil, keyPly: key, brilliantPly: nil, lostFromBetter: false, clockUsed: 0.3)
    }
    private func tally(_ hits: Int, of n: Int) -> Tally { Tally((0..<n).map { ($0 < hits ? 1 : 0, 1) }) }

    // MARK: verdicts

    func testVerdicts() {
        func v(_ b: (Int, Int), _ a: (Int, Int), days: Int = 14, trained: Int = 12) -> Verdict {
            .of(.converting, before: tally(b.0, of: b.1), after: tally(a.0, of: a.1), days: days, trained: trained)
        }
        XCTAssertEqual(v((27, 58), (17, 57)), .working)
        XCTAssertEqual(v((27, 58), (26, 56)), .nothing)
        XCTAssertEqual(v((27, 58), (35, 57)), .nothing, "worse is never progress")
        XCTAssertEqual(v((27, 58), (1, 9)), .early(.fewGames), "nine games prove nothing, however good")
        XCTAssertEqual(v((27, 58), (17, 57), trained: 3), .early(.fewDays), "no credit for training that didn't happen")
        XCTAssertEqual(v((27, 58), (21, 57)), .early(.leaning))
        XCTAssertEqual(v((27, 58), (21, 57), days: 28), .nothing, "it doesn't stay undecided for ever")
        XCTAssertEqual(v((27, 58), (0, 57)), .working)
    }

    /// If training changes nothing, "working" should come up about one time in ten, not more.
    func testNoEffectIsRarelyCalledWorking() {
        var g = SystemRandomNumberGenerator(), hits = 0
        for _ in 0..<4000 {
            let b = Tally((0..<58).map { _ in (Double.random(in: 0..<1, using: &g) < 0.47 ? 1 : 0, 1) })
            let a = Tally((0..<57).map { _ in (Double.random(in: 0..<1, using: &g) < 0.47 ? 1 : 0, 1) })
            if Verdict.of(.converting, before: b, after: a, days: 14, trained: 14) == .working { hits += 1 }
        }
        XCTAssertLessThan(Double(hits) / 4000, 0.13)
    }

    func testVarianceMatchesAPlainShare() {
        let t = tally(27, of: 58), p = 27.0 / 58
        XCTAssertEqual(t.variance, p * (1 - p) / 57, accuracy: 1e-9)
    }

    // MARK: the diagnosis

    func testEachDroppedPointHasOneCause() {
        let miss = move(.blunder, before: 0, after: -600), fine = move(.best)
        let rs = [report("a", [move(.best, after: 400), miss], key: 1),                  // was ahead
                  report("b", [fine, miss], key: 1),                                    // one move decided it
                  report("c", [fine, move(.blunder, after: -600, close: true)], key: 1), // several would have done
                  report("d", [move(.best, after: 400)], result: "draw"),
                  report("e", [miss], result: "win", key: 0)]
        let p = Loop.points(rs)
        XCTAssertEqual(p, [.converting: 1.5, .spotting: 1, .blunders: 1])
        XCTAssertEqual(Loop().ranked(p).first, .converting)
        XCTAssertEqual(Loop(past: [.init(habit: .converting, worked: false, ended: Date())]).ranked(p).last, .converting)
    }

    func testBeforeAndAfterSplitAtTheStart() {
        let s = AppStore(dir: dir), day = 86400.0
        for i in 0..<20 { s.reports["b\(i)"] = report("b\(i)", [move(.best, after: 400)], ended: Date(timeIntervalSinceNow: -20 * day - Double(i) * 3600)) }
        for i in 0..<5 { s.reports["a\(i)"] = report("a\(i)", [move(.best, after: 400)], result: "win", ended: Date(timeIntervalSinceNow: -10 * day - Double(i) * 3600)) }
        s.reports["late"] = report("late", [move(.best, after: 400)], ended: Date())     // after the two weeks: doesn't count
        let f = Loop.Focus(habit: .converting, speed: "rapid", started: Date(timeIntervalSinceNow: -15 * day))
        s.loop.focus = f
        XCTAssertTrue(f.isUp())
        XCTAssertEqual([s.before(f).hits, s.before(f).chances], [20, 20])
        XCTAssertEqual([s.after(f).hits, s.after(f).chances], [0, 5])
        s.extendFocus()
        XCTAssertFalse(s.loop.focus!.isUp())
        XCTAssertGreaterThanOrEqual(s.loop.focus!.days - s.loop.focus!.day(), 6)
    }

    func testDaysCountFromTheFirst() {
        let f = Loop.Focus(habit: .converting, speed: "rapid", started: Date())
        XCTAssertEqual(f.day(), 1)
        XCTAssertFalse(f.isUp(f.date(14)))
        XCTAssertTrue(f.isUp(f.date(15)))
    }

    func testAFocusShapesTheSessionAndComesBackWeekly() {
        let s = AppStore(dir: dir), flow = SessionFlow.shared
        s.reports["g"] = report("g", [move(.best, before: 400, after: 400)], result: "draw")
        s.cards["g#f"] = PuzzleCard(id: "g#f", game: "g", ply: 0, kind: .finish)
        XCTAssertEqual(flow.plan(s), [.finish])
        s.startFocus(.converting)
        XCTAssertEqual(flow.plan(s), [.closer])
        s.endFocus(worked: nil)
        XCTAssertTrue(s.loop.past.isEmpty, "stopping early isn't a result")
        s.loop.past = [.init(habit: .converting, worked: true, ended: Date(timeIntervalSinceNow: -7 * 86400))]
        XCTAssertEqual(flow.plan(s), [.finish, .closer])
        s.loop.past = [.init(habit: .converting, worked: true, ended: Date(timeIntervalSinceNow: -5 * 86400))]
        XCTAssertEqual(flow.plan(s), [.finish])
    }

    // MARK: Closer

    func testTheLadder() {
        var c = Closer(); c.base = Closer.base(rating: 1359)
        XCTAssertEqual((1...10).map(c.elo), Array(stride(from: 800, through: 1700, by: 100)))
        c.finish(won: false); XCTAssertEqual(c.rung, 1, "there's nothing below the first rung")
        for _ in 0..<4 { c.finish(won: true) }
        c.finish(won: false); XCTAssertEqual(c.rung, 4, "a loss drops one rung")
        while !c.done { c.finish(won: true) }
        XCTAssertEqual(c.rung, 11)
        c.startOver(rating: 1359); XCTAssertEqual([c.rung, c.base], [1, 900])
    }

    func testEasierPositionsComeFirstAndDontRepeat() {
        let pool = (0..<13).map { (id: "p\($0)", lead: 300 + $0 * 50) }
        XCTAssertEqual(Closer.pick(rung: 1, from: pool, recent: []), "p12")
        XCTAssertEqual(Closer.pick(rung: 10, from: pool, recent: []), "p0")
        var c = Closer(), seen: [String] = []
        for _ in 0..<10 { c.current = Closer.pick(rung: c.rung, from: pool, recent: c.recent); seen.append(c.current!); c.finish(won: true) }
        XCTAssertEqual(Set(seen).count, 10)
        XCTAssertEqual(Closer.pick(rung: 5, from: [(id: "only", lead: 400)], recent: ["only"]), "only")
        XCTAssertNil(Closer.pick(rung: 1, from: [], recent: []))
    }

    func testAGameInProgressSurvivesARestart() {
        let s = AppStore(dir: dir)
        s.reports["g"] = report("g", [move(.best, before: 400, after: 400)], result: "draw")
        s.cards["g#f"] = PuzzleCard(id: "g#f", game: "g", ply: 0, kind: .finish)
        s.readyCloser(); s.closer.moves = ["e2e4", "e7e5"]; s.closer.rung = 4
        s.critical.quiet["x"] = true; s.startFocus(.spotting)
        let t = AppStore(dir: dir)
        XCTAssertEqual(t.closer, s.closer); XCTAssertEqual(t.critical, s.critical)
        XCTAssertEqual(t.loop.focus?.habit, .spotting)
        t.reset()
        XCTAssertEqual(t.closer, Closer()); XCTAssertEqual(t.loop, Loop())
    }

    func testOldProgressStillOpens() throws {
        let v = Vault(dir: dir)
        try Data(#"{"username":"me","unread":[],"cards":{},"trainedOn":["2026-12-20"]}"#.utf8).write(to: v.url(.progress))
        let s = AppStore(dir: dir)
        XCTAssertEqual(s.trainedOn, ["2026-12-20"]); XCTAssertEqual(s.closer, Closer()); XCTAssertNil(s.loop.focus)
    }

    // MARK: Critical or Not?

    private func spots(_ n: Int, critical: Bool) -> [CriticalSpot] { (0..<n).map { .init(id: "\(critical)\($0)", game: "g", ply: $0, accept: critical ? ["e2e4"] : []) } }

    func testARoundMixesBothKinds() {
        for _ in 0..<50 {
            let r = CriticalRound.make(critical: spots(9, critical: true), quiet: spots(9, critical: false), seen: ["true0", "false0"])
            XCTAssertEqual(r.count, 6); XCTAssertEqual(Set(r.map(\.id)).count, 6)
            XCTAssertTrue((2...4).contains(r.filter(\.critical).count))
            XCTAssertFalse(r.contains { $0.id == "true0" || $0.id == "false0" }, "new positions first")
        }
        XCTAssertTrue(CriticalRound.make(critical: spots(9, critical: true), quiet: [], seen: []).isEmpty)
        XCTAssertEqual(CriticalRound.make(critical: spots(9, critical: true), quiet: spots(2, critical: false), seen: [], count: 2).count, 6)
    }

    func testTheClockAllowsRightAnswersButNotStoppingEveryTime() {
        for n in 2...4 {
            var g = CriticalRound(spots: spots(n, critical: true) + spots(6 - n, critical: false))
            while let s = g.spot { g.decide(stop: s.critical); g.index += 1 }
            XCTAssertFalse(g.flagged); XCTAssertEqual([g.caught, g.wasted, g.calls.count], [n, 0, 6])
        }
        var g = CriticalRound(spots: spots(6, critical: true))
        while g.spot != nil, !g.over { g.decide(stop: true); if g.over { break }; g.index += 1 }
        XCTAssertTrue(g.flagged); XCTAssertEqual(g.calls.count, 4)
    }

    func testTimeSpentAndTimeTrouble() {
        let r = report("g", [move(.best, clock: 300), move(.blunder, clock: 295), move(.blunder, clock: 5)])
        XCTAssertNil(r.seconds(at: 0, increment: 0))
        XCTAssertEqual(r.seconds(at: 1, increment: 2), 7)
        XCTAssertTrue(r.isCritical(1)); XCTAssertFalse(r.isCritical(2), "that was the clock")
    }
}
