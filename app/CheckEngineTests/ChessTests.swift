import XCTest
@testable import CheckEngine

final class ChessTests: XCTestCase {
    private func perft(_ p: Position, _ d: Int) -> Int { d == 0 ? 1 : p.legalMoves().reduce(0) { $0 + perft(p.played($1), d - 1) } }

    /// Known move counts: any mistake in the rules shows up here.
    func testMoveCounts() throws {
        XCTAssertEqual(perft(.start, 3), 8902)
        let kiwi = try XCTUnwrap(Position(fen: "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1"))
        XCTAssertEqual(perft(kiwi, 2), 2039)   // castling, en passant, pins
        let ending = try XCTUnwrap(Position(fen: "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1"))
        XCTAssertEqual(perft(ending, 3), 2812)
        let promo = try XCTUnwrap(Position(fen: "n1n5/PPPk4/8/8/8/8/4Kppp/5N1N b - - 0 1"))
        XCTAssertEqual(perft(promo, 2), 496)
    }

    func testNotation() throws {
        let p = try XCTUnwrap(Position(fen: "r3k2r/8/8/8/8/8/4P3/R3K2R w KQkq - 0 1"))
        XCTAssertEqual(p.move(san: "O-O")?.uci, "e1g1")
        XCTAssertEqual(p.move(san: "O-O-O")?.uci, "e1c1")
        for m in p.legalMoves() { XCTAssertEqual(p.move(san: p.san(m)), m, p.san(m)) }
        XCTAssertEqual(Position(fen: p.fen)?.fen, p.fen)
    }

    func testReadsAGameWithClocks() {
        let g = ParsedGame(pgn: """
        [Event "Live Chess"]
        [Result "0-1"]

        1. f3 {[%clk 0:09:58.5]} 1... e5 {[%clk 0:09:59]} 2. g4 {[%clk 0:09:50]} (2. e4 Nf6) 2... Qh4# {[%clk 0:09:40]} 0-1
        """)
        XCTAssertEqual(g.sans, ["f3", "e5", "g4", "Qh4#"])
        XCTAssertEqual(g.clocks, [598.5, 599, 590, 580])
        XCTAssertTrue(g.positions.last!.isCheckmate)
    }

    func testReadsOnlyTheOpening() {
        let g = ParsedGame(pgn: "1. e4 e5 2. Nf3 Nc6 3. Bb5 a6", limit: 3)
        XCTAssertEqual(g.sans, ["e4", "e5", "Nf3"]); XCTAssertEqual(g.positions.count, 4)
    }

    func testStalemateIsNotMate() throws {
        let p = try XCTUnwrap(Position(fen: "7k/5Q2/6K1/8/8/8/8/8 b - - 0 1"))
        XCTAssertTrue(p.isStalemate); XCTAssertFalse(p.isCheckmate)
    }
}
