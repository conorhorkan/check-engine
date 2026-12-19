import Foundation

/// Swift side of the engine: send UCI commands, wait for results.
final class Stockfish: @unchecked Sendable {
    static let shared = Stockfish()

    struct Analysis { let bestMove: String; let depth: Int; let cp: Int?; let mate: Int?; let seconds: Double }

    private let queue = DispatchQueue(label: "stockfish")
    private var listeners: [(String) -> Bool] = []   // return true to stop listening
    private var started = false
    private(set) var name = "Stockfish"

    private init() {}

    func start() {
        queue.sync {
            guard !started else { return }
            started = true
            StockfishEngine.shared.start(inDirectory: Bundle.main.resourcePath!) { [weak self] line in
                self?.receive(line)
            }
            listeners.append { [weak self] line in
                if line.hasPrefix("id name ") { self?.name = String(line.dropFirst(8)) }
                return line == "uciok"
            }
            StockfishEngine.shared.send("uci")
        }
    }

    private func receive(_ line: String) {
        queue.async { self.listeners.removeAll { $0(line) } }
    }

    /// Best move and score (from the side to move) for a position, searched to `depth`.
    func analyse(fen: String? = nil, depth: Int) async -> Analysis {
        start()
        let began = Date()
        return await withCheckedContinuation { done in
            queue.async {
                var d = 0, cp: Int?, mate: Int?
                self.listeners.append { line in
                    if line.hasPrefix("info "), line.contains(" score ") {
                        let t = line.split(separator: " ").map(String.init)
                        if let i = t.firstIndex(of: "depth"), i + 1 < t.count { d = Int(t[i + 1]) ?? d }
                        if let i = t.firstIndex(of: "cp"), i + 1 < t.count { cp = Int(t[i + 1]); mate = nil }
                        if let i = t.firstIndex(of: "mate"), i + 1 < t.count { mate = Int(t[i + 1]); cp = nil }
                    }
                    guard line.hasPrefix("bestmove") else { return false }
                    let move = line.split(separator: " ").dropFirst().first.map(String.init) ?? "(none)"
                    done.resume(returning: Analysis(bestMove: move, depth: d, cp: cp, mate: mate, seconds: Date().timeIntervalSince(began)))
                    return true
                }
                StockfishEngine.shared.send(fen.map { "position fen \($0)" } ?? "position startpos")
                StockfishEngine.shared.send("go depth \(depth)")
            }
        }
    }
}
