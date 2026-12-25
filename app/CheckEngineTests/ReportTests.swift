import XCTest
@testable import CheckEngine

/// The reason under a key moment, the game list's filters and the Train screen's suggestion.
@MainActor
final class ReportTests: XCTestCase {
    /// A one-mistake game from `fen`: your move, what was best, and Stockfish's line after yours.
    private func why(_ fen: String, _ uci: String, best: [String], before: Int, after: Int, reply: [String]) throws -> Why {
        let p = try XCTUnwrap(Position(fen: fen)), w = p.whiteToMove, m = try XCTUnwrap(Move(uci: uci)), b = try XCTUnwrap(Move(uci: best[0]))
        XCTAssertTrue(p.isLegal(m)); XCTAssertTrue(p.isLegal(b))
        let s = w ? 1 : -1   // evals below are from your side
        let r = MoveReview(san: p.san(m), uci: uci, mine: true, before: s * before, after: s * after, best: best[0], bestSan: p.san(b), bestLine: best, alt: nil, altClose: false, category: .blunder, clock: nil, threat: nil)
        let g = GameReport(id: "g", playedWhite: w, myRating: 1, oppRating: 1, oppName: "x", result: "loss", timeClass: "rapid", ended: Date(), startFEN: fen, moves: [r],
                           accuracy: 0, oppAccuracy: 0, opening: nil, keyPly: 0, brilliantPly: nil, lostFromBetter: false, clockUsed: nil)
        return Why.explain(g, ply: 0, line: reply)
    }

    func testMateAgainstYou() throws {
        let w = try why("4r1k1/8/8/8/8/8/5PPP/R5K1 w - - 0 1", "a1a7", best: ["g1f1"], before: 0, after: -9990, reply: ["e8e1"])
        XCTAssertEqual(w.reason, "Ra7 lets them play Re1#: checkmate."); XCTAssertEqual(w.reply, "e8e1")
    }
    func testMissedMate() throws {
        XCTAssertEqual(try why("6k1/5ppp/8/8/8/8/8/R5K1 w - - 0 1", "g1f1", best: ["a1a8"], before: 9990, after: 500, reply: ["g7g6"]).reason, "Ra8# was checkmate.")
    }
    func testLosesAPiece() throws {
        XCTAssertEqual(try why("4k3/8/8/3p4/8/8/4N3/4K3 w - - 0 1", "e2c3", best: ["e1d2"], before: 250, after: 100, reply: ["d5d4"]).reason, "After d4 your knight is under attack.")
        XCTAssertEqual(try why("4k3/8/8/3p4/8/8/4N3/4K3 w - - 0 1", "e2f4", best: ["e1d2"], before: 250, after: 200, reply: ["e8e7", "f4d5"]).reason, "After Ke7 you're still better, but by much less.")
        XCTAssertEqual(try why("4k3/8/8/3p4/8/8/4N3/4K3 w - - 0 1", "e2c3", best: ["e1d2"], before: 250, after: -200, reply: ["d5d4", "e1d2", "d4c3", "d2c3", "e8e7"]).reason, "After Nc3, d4 wins a knight for a pawn.")
    }
    /// Swapping queens isn't losing one.
    func testEvenTradeIsNotALoss() throws {
        let w = try why("3qk3/8/8/8/8/8/8/3QK3 w - - 0 1", "e1f2", best: ["d1d8"], before: 0, after: -200, reply: ["d8d1"])
        XCTAssertEqual(w.reason, "After Qxd1 they have the better position.", "a line that stops on a capture proves nothing")
    }
    func testFork() throws {
        // Black's knight lands on c2 hitting the king and the rook.
        let w = try why("4k3/8/8/8/1n6/8/7P/R3K3 w - - 0 1", "h2h3", best: ["e1d2"], before: 200, after: -300, reply: ["b4c2", "e1d2", "c2a1", "d2d3", "e8e7"])
        XCTAssertEqual(w.reason, "Nc2+ is a fork and wins a rook.")
    }
    func testMissedWin() throws {
        XCTAssertEqual(try why("4k3/8/8/3q4/8/2N5/8/4K3 w - - 0 1", "e1f2", best: ["c3d5", "e8d7", "e1d2"], before: 600, after: -50, reply: ["d5d4", "f2f3", "d4d6"]).reason, "You missed Nxd5, which wins a queen.")
    }
    /// Rxf8 did win the rook: what went wrong is the check that follows.
    func testWinsBackWhatYouTook() throws {
        XCTAssertEqual(try why("r4R2/4q1kp/2p3pb/p7/6b1/2N1P3/PPPQ2PP/2KR4 b - - 0 18", "a8f8", best: ["g7f8", "d2d4", "e7e6"], before: 557, after: -172,
                               reply: ["d2d4", "f8f6", "d4g4", "h6e3", "c1b1", "e7e6", "g4h4", "f6f5"]).reason, "After Rxf8, Qd4+ wins back a bishop for a pawn.")
    }
    func testNoLineStillSaysSomething() throws {
        let w = try why("4k3/8/8/8/8/8/4N3/4K3 w - - 0 1", "e2c3", best: ["e1d2"], before: 0, after: -400, reply: [])
        XCTAssertNil(w.reply); XCTAssertEqual(w.reason, "It leaves them with the better position.")
    }

    // MARK: game list

    private func game(_ id: String, _ result: String, speed: String = "rapid", at: Int = 1_766_000_000, rating: Int = 1400) -> ChessCom.Game {
        .init(url: id, end_time: at, time_class: speed, rated: true, rules: "chess", white: .init(username: "Me", rating: rating, result: result), black: .init(username: "x", rating: 1500, result: "win"), pgn: "", time_control: "600")
    }
    private func review(_ id: String, ahead: Bool, opening: String?) -> GameReport {
        GameReport(id: id, playedWhite: true, myRating: 1, oppRating: 1, oppName: "x", result: "loss", timeClass: "rapid", ended: Date(), startFEN: Position.startFEN, moves: [],
                   accuracy: 0, oppAccuracy: 0, opening: opening, keyPly: nil, brilliantPly: nil, lostFromBetter: ahead, clockUsed: nil)
    }
    func testFilters() {
        let g = game("a", "resigned"), r = review("a", ahead: true, opening: "Sicilian Defense: Alapin")
        func keeps(_ f: GameFilter, _ g: ChessCom.Game = g, _ r: GameReport? = r) -> Bool { f.keeps(g, r, username: "me") }
        XCTAssertTrue(keeps(GameFilter()))
        XCTAssertTrue(keeps(GameFilter(kind: .lost))); XCTAssertFalse(keeps(GameFilter(kind: .lost), game("b", "agreed"))); XCTAssertFalse(keeps(GameFilter(kind: .lost), game("b", "win")))
        XCTAssertTrue(keeps(GameFilter(kind: .ahead))); XCTAssertFalse(keeps(GameFilter(kind: .ahead), g, nil), "not reviewed, so nobody knows")
        XCTAssertTrue(keeps(GameFilter(opening: "Sicilian Defense"))); XCTAssertFalse(keeps(GameFilter(opening: "Italian Game")))
        XCTAssertFalse(keeps(GameFilter(speed: "blitz")))
        XCTAssertTrue(keeps(GameFilter(day: g.ended))); XCTAssertFalse(keeps(GameFilter(day: g.ended.addingTimeInterval(-86400 * 2))))
    }
    /// Filtering must not change a game's rating change: it's against the game before it, listed or not.
    func testRatingChangeSurvivesFiltering() {
        let all = [game("1", "win", at: 1, rating: 1400), game("2", "win", at: 2, rating: 1408), game("b", "win", speed: "blitz", at: 3, rating: 900), game("3", "resigned", at: 4, rating: 1399)]
        XCTAssertEqual(TodayModel.rows(all, username: "me") { $0.url == "3" }.map(\.diff), [-9])
        XCTAssertEqual(TodayModel.rows(all, username: "me") { _ in true }.map(\.id), ["3", "b", "2", "1"])
    }

    // MARK: train

    func testSuggestion() {
        XCTAssertEqual(TrainView.suggested(.converting), .closer); XCTAssertEqual(TrainView.suggested(.spotting), .critical)
        XCTAssertEqual(TrainView.suggested(.blunders), .threats); XCTAssertNil(TrainView.suggested(nil))
    }
    /// Progress saved before the last score was kept still opens.
    func testOldCriticalLogOpens() throws {
        let l = try JSONDecoder().decode(CriticalLog.self, from: Data(#"{"seen":["a"],"quiet":{"b":true}}"#.utf8))
        XCTAssertEqual(l.seen, ["a"]); XCTAssertNil(l.last)
    }
}
