import Foundation

/// One job at a time on the engine (there is only one Stockfish per app).
actor AsyncLock {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// `urgent` goes to the front: someone is waiting at the board while background work queues.
    /// `waiting` is called once it's in line, if it has to wait.
    func lock(urgent: Bool = false, waiting: @Sendable () -> Void = {}) async {
        if !busy { busy = true; return }
        await withCheckedContinuation {
            if urgent { waiters.insert($0, at: 0) } else { waiters.append($0) }
            waiting()
        }
    }
    func unlock() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

/// Swift side of the engine: UCI commands in, parsed results out.
final class Stockfish: @unchecked Sendable {
    static let shared = Stockfish()

    /// A principal variation. Scores are from the side to move's point of view.
    struct Line { let move: String; let cp: Int?; let mate: Int?; let pv: [String]
        /// Centipawns with mates mapped to ±(10000 − 10·n).
        var score: Int { if let m = mate { return m > 0 ? 10000 - 10 * m : -10000 - 10 * m }; return cp ?? 0 }
    }
    struct Result { let lines: [Line]; let depth: Int; let seconds: Double
        var best: Line? { lines.first }
        // Kept for the Settings engine check.
        var bestMove: String { best?.move ?? "(none)" }
        var cp: Int? { best?.cp }
        var mate: Int? { best?.mate }
    }

    private let queue = DispatchQueue(label: "stockfish")
    private var listeners: [(String) -> Bool] = []
    private var started = false
    private let lock = AsyncLock()
    private var options: [String: String] = [:]
    private var inBackground = false, cutShort = false   // about the search that's running; all three used on `queue`
    private var boardWaiting = 0
    private(set) var name = "Stockfish"

    private init() {}

    func start() {
        queue.sync {
            guard !started else { return }
            started = true
            StockfishEngine.shared.start(inDirectory: Bundle.main.resourcePath!) { [weak self] line in self?.receive(line) }
            listeners.append { [weak self] line in
                if line.hasPrefix("id name ") { self?.name = String(line.dropFirst(8)) }
                return line == "uciok"
            }
            StockfishEngine.shared.send("uci")
            let threads = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2))
            StockfishEngine.shared.send("setoption name Threads value \(threads)")
            StockfishEngine.shared.send("setoption name Hash value 64")
        }
    }

    private func receive(_ line: String) { queue.async { self.listeners.removeAll { $0(line) } } }

    private func set(_ name: String, _ value: String) {
        guard options[name] != value else { return }
        options[name] = value
        StockfishEngine.shared.send("setoption name \(name) value \(value)")
    }

    /// Search a position. `elo` limits strength (for playing against it); nil = full strength.
    func search(fen: String, depth: Int? = nil, movetime: Int? = nil, multiPV: Int = 1, elo: Int? = nil, urgent: Bool = false) async -> Result {
        start()
        while true {
            await lock.lock(urgent: urgent) { if urgent { self.makeWay() } }
            if urgent { arrived() }
            let (r, cut) = await run(fen: fen, depth: depth, movetime: movetime, multiPV: multiPV, elo: elo, urgent: urgent)
            await lock.unlock()
            if elo == nil, movetime == nil, let depth, r.depth < depth, r.seconds > 10 { continue }   // iOS paused the app mid-search, so its time ran out
            if !cut { return r }   // otherwise it was stopped for a move at the board: start over (what it learned is still in memory)
        }
    }

    /// Stops a background search so someone at the board doesn't wait for it.
    private func makeWay() {
        queue.async {
            self.boardWaiting += 1
            if self.inBackground, !self.cutShort { self.cutShort = true; StockfishEngine.shared.send("stop") }
        }
    }
    private func arrived() { queue.async { self.boardWaiting = 0 } }

    private func run(fen: String, depth: Int?, movetime: Int?, multiPV: Int, elo: Int?, urgent: Bool) async -> (Result, cut: Bool) {
        let began = Date()
        return await withCheckedContinuation { done in
            queue.async {
                self.inBackground = !urgent; self.cutShort = false
                self.set("MultiPV", String(multiPV))
                var depthLimit = depth
                if let elo {
                    self.set("UCI_LimitStrength", "true")
                    self.set("UCI_Elo", String(max(1320, min(3190, elo))))
                    // Below Stockfish's 1320 floor: weakest skill level and a shallow search.
                    self.set("Skill Level", elo < 1320 ? "0" : "20")
                    if elo < 1320 { depthLimit = max(1, min(depth ?? 99, (elo - 300) / 170)) }
                } else {
                    self.set("UCI_LimitStrength", "false")
                    self.set("Skill Level", "20")
                }
                var lines: [Int: Line] = [:], reached = 0
                self.listeners.append { line in
                    if line.hasPrefix("info "), line.contains(" pv ") {
                        let t = line.split(separator: " ").map(String.init)
                        func val(_ k: String) -> Int? { t.firstIndex(of: k).flatMap { $0 + 1 < t.count ? Int(t[$0 + 1]) : nil } }
                        let k = val("multipv") ?? 1
                        if let pvAt = t.firstIndex(of: "pv") {
                            let pv = Array(t[(pvAt + 1)...])
                            let isMate = t.contains("mate")
                            lines[k] = Line(move: pv.first ?? "", cp: isMate ? nil : val("cp"), mate: isMate ? val("mate") : nil, pv: pv)
                            if k == 1 { reached = val("depth") ?? reached }
                        }
                    }
                    guard line.hasPrefix("bestmove") else { return false }
                    var sorted = lines.keys.sorted().compactMap { lines[$0] }
                    let bm = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    if sorted.isEmpty, bm != "(none)", !bm.isEmpty { sorted = [Line(move: bm, cp: 0, mate: nil, pv: [bm])] }
                    if elo != nil, let first = sorted.first, first.move != bm {
                        // A strength-limited engine may pick a move other than its top line.
                        sorted.insert(Line(move: bm, cp: first.cp, mate: first.mate, pv: [bm]), at: 0)
                    }
                    let cut = self.cutShort
                    self.inBackground = false; self.cutShort = false
                    done.resume(returning: (Result(lines: sorted, depth: reached, seconds: Date().timeIntervalSince(began)), cut))
                    return true
                }
                StockfishEngine.shared.send("position fen \(fen)")
                if let movetime { StockfishEngine.shared.send("go movetime \(movetime)\(depthLimit.map { " depth \($0)" } ?? "")") }
                else { StockfishEngine.shared.send("go depth \(depthLimit ?? 12) movetime 6000") }   // a rare position can take minutes to reach its depth
                if self.inBackground, self.boardWaiting > 0 { self.cutShort = true; StockfishEngine.shared.send("stop") }   // someone got in line just before it began
            }
        }
    }

    /// Kept for the Settings check: full-strength search of a position (default: the start).
    func analyse(fen: String? = nil, depth: Int) async -> Result {
        await search(fen: fen ?? Position.startFEN, depth: depth)
    }

    /// Forgets earlier positions. Waits its turn: sent during a search, it would block until that search ends.
    func newGame(urgent: Bool = false) async {
        start()
        await lock.lock(urgent: urgent) { if urgent { self.makeWay() } }
        if urgent { arrived() }
        StockfishEngine.shared.send("ucinewgame")
        await lock.unlock()
    }
}
