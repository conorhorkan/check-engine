import XCTest
@testable import CheckEngine

/// Answers every request from the test itself, so nothing leaves the simulator.
final class FakeServer: URLProtocol {
    nonisolated(unsafe) static var answer: ((URLRequest) throws -> (Int, String))?
    nonisolated(unsafe) static var delay = 0.0
    nonisolated(unsafe) static var seen: [URLRequest] = []
    override class func canInit(with r: URLRequest) -> Bool { answer != nil }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func startLoading() {
        Self.seen.append(request)
        let reply = { [self] in
            do {
                let (code, body) = try Self.answer?(request) ?? (500, "")
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
            } catch { client?.urlProtocol(self, didFailWithError: error) }
        }
        if Self.delay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + Self.delay, execute: reply) } else { reply() }
    }
    override func stopLoading() {}
}

@MainActor
final class NetworkBugTests: XCTestCase {
    private var saved: [String: Any] = [:], secrets: [String: String] = [:]
    private var dir: URL!
    private let keys = ["username", "favoriteOpenings", "sessionDay", "lastLossSeen", "puzzlesTried", "puzzlesSolved"], names = ["deviceSecret", "deleting", "anthropicKey"]

    override func setUp() async throws {
        for k in keys { saved[k] = UserDefaults.standard.object(forKey: k) }
        for n in names { secrets[n] = Keychain.get(n); Keychain.set(n, nil) }
        UserDefaults.standard.set("me", forKey: "username")
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ce-" + UUID().uuidString)
        FakeServer.seen = []; FakeServer.delay = 0
        URLProtocol.registerClass(FakeServer.self)
    }
    override func tearDown() async throws {
        FakeServer.answer = nil
        URLProtocol.unregisterClass(FakeServer.self)
        for k in keys { UserDefaults.standard.set(saved[k], forKey: k) }
        for n in names { Keychain.set(n, secrets[n]) }
        try? FileManager.default.removeItem(at: dir)
    }

    private func auth() -> [String] { FakeServer.seen.map { $0.value(forHTTPHeaderField: "Authorization") ?? "none" } }
    private func path(_ r: URLRequest) -> String { r.url!.path }
    /// A month with one game that has no moves, so there's nothing to review.
    private func month(_ player: String, _ n: Int) -> String {
        "{\"games\":[{\"url\":\"\(player)\(n)\",\"end_time\":\(n),\"time_class\":\"rapid\",\"rated\":true,\"rules\":\"chess\",\"white\":{\"username\":\"\(player)\",\"rating\":1,\"result\":\"win\"},\"black\":{\"username\":\"x\",\"rating\":1,\"result\":\"resigned\"}}]}"
    }

    func testDeletingOfflineIsFinishedLater() async {
        Keychain.set("deviceSecret", "ce_old")
        FakeServer.answer = { _ in throw URLError(.notConnectedToInternet) }
        let now = await Backend.deleteEverything()
        XCTAssertFalse(now); XCTAssertNil(Backend.secret)
        FakeServer.answer = { _ in (200, "{\"ok\":true}") }
        FakeServer.seen = []
        let later = await Backend.finishDeleting()
        XCTAssertTrue(later); XCTAssertEqual(auth(), ["Bearer ce_old"])
        await Backend.finishDeleting()
        XCTAssertEqual(FakeServer.seen.count, 1, "only once")
    }

    func testAPhoneTheServerForgotRegistersAgain() async {
        Keychain.set("deviceSecret", "ce_old")
        FakeServer.answer = { r in r.value(forHTTPHeaderField: "Authorization") == nil ? (200, "{\"secret\":\"ce_new\"}") : (401, "{}") }
        await Backend.sync(username: "me", apnsToken: nil, prefs: [:])
        XCTAssertEqual(Backend.secret, "ce_new")
    }

    func testTwoSyncsAtOnceRegisterOnce() async {
        FakeServer.delay = 0.1
        FakeServer.answer = { r in r.value(forHTTPHeaderField: "Authorization") == nil ? (200, "{\"secret\":\"ce_new\"}") : (200, "{}") }
        async let a: Void = Notifications.inTurn { await Backend.sync(username: "me", apnsToken: nil, prefs: [:]) }
        async let b: Void = Notifications.inTurn { await Backend.sync(username: "me", apnsToken: nil, prefs: [:]) }
        _ = await (a, b)
        XCTAssertEqual(auth(), ["none", "Bearer ce_new"])
    }

    func testKeyCheckSaysWhatWentWrong() async {
        FakeServer.answer = { _ in throw URLError(.notConnectedToInternet) }
        let offline = await Claude.test("sk-ant-test")
        XCTAssertEqual(offline, "Couldn't reach Anthropic. Check your connection and try again."); XCTAssertNil(Claude.key)
        FakeServer.answer = { _ in (401, "{}") }
        let bad = await Claude.test("sk-ant-test")
        XCTAssertEqual(bad, "Anthropic didn't accept that key.")
        FakeServer.answer = { _ in (200, "{\"content\":[{\"type\":\"text\",\"text\":\"OK\"}]}") }
        let good = await Claude.test(" sk-ant-test\n")
        XCTAssertNil(good); XCTAssertEqual(Claude.key, "sk-ant-test")
    }

    func testChangingPlayerMidLoadKeepsNothingOfTheOldOne() async throws {
        FakeServer.delay = 0.3
        FakeServer.answer = { [self] r in
            let p = path(r), who = p.contains("/old/") ? "old" : "new"
            return p.hasSuffix("archives") ? (200, "{\"archives\":[\"https://api.chess.com/pub/player/\(who)/games/2026/11\"]}") : (200, month(who, 1))
        }
        UserDefaults.standard.set("old", forKey: "username")
        let s = AppStore(dir: dir)
        let first = Task { await s.refresh() }
        try await Task.sleep(for: .seconds(0.4))   // the old player's month is on its way
        s.reset(); UserDefaults.standard.set("new", forKey: "username")
        await s.refresh(); await first.value
        try await Task.sleep(for: .seconds(0.4))
        XCTAssertEqual(s.games.map(\.url), ["new1"]); XCTAssertFalse(s.loading)
    }

    func testAHalfLoadedMonthIsFinishedAfterAGap() async {
        let list = "{\"archives\":[\(["2025/01", "2025/02", "2025/03"].map { "\"https://api.chess.com/pub/player/me/games/\($0)\"" }.joined(separator: ","))]}"
        FakeServer.answer = { [self] r in path(r).hasSuffix("archives") ? (200, list) : (200, month("me", Int(path(r).suffix(2))!)) }
        // What an older build saved: January from before it was over, with no word on whether it's complete.
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Vault(dir: dir).writeNow(Vault.Games(username: "me", months: ["https://api.chess.com/pub/player/me/games/2025/01": []]), .games)
        let s = AppStore(dir: dir)
        await s.refresh()
        XCTAssertEqual(s.games.map(\.url), ["me1", "me2", "me3"])
        FakeServer.seen = []
        await s.refresh()
        XCTAssertEqual(FakeServer.seen.count, 1, "months that are over aren't fetched again")
    }

    func testLeavingAScreenDoesNotLookLikeBeingOffline() async throws {
        FakeServer.delay = 0.3
        FakeServer.answer = { [self] r in path(r).hasSuffix("archives") ? (200, "{\"archives\":[\"https://api.chess.com/pub/player/me/games/2025/01\"]}") : (200, month("me", 1)) }
        let s = AppStore(dir: dir)
        let t = Task { await s.refresh() }
        try await Task.sleep(for: .seconds(0.1)); t.cancel(); await t.value
        XCTAssertNil(s.loadError); XCTAssertEqual(s.games.count, 1)
    }
}
