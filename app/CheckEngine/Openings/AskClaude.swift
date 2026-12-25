import SwiftUI

/// Ask Claude, with the player's own Anthropic API key (kept in the Keychain).
enum Claude {
    static let model = "claude-sonnet-5-5"
    static let monthlyCap = 5.0   // dollars
    // Sonnet 5.5: $2 / $10 per million input / output tokens.
    static let inPrice = 2.0 / 1_000_000, outPrice = 10.0 / 1_000_000

    static var key: String? { Keychain.get("anthropicKey") }
    static func setKey(_ k: String?) { Keychain.set("anthropicKey", k?.trimmingCharacters(in: .whitespacesAndNewlines)) }

    private static var monthKey: String { "claudeSpend-" + Date().formatted(.iso8601.year().month()) }
    static var spent: Double { UserDefaults.standard.double(forKey: monthKey) }
    private static func add(_ dollars: Double) { UserDefaults.standard.set(spent + dollars, forKey: monthKey) }

    enum Failure: LocalizedError {
        case noKey, overCap, badKey, refused, offline, other(String)
        var errorDescription: String? {
            switch self {
            case .noKey: "Add your Anthropic API key in Settings to use Ask Claude."
            case .overCap: "You've reached this month's $\(Int(Claude.monthlyCap)) Ask Claude limit."
            case .badKey: "Anthropic didn't accept that key. Check it in Settings."
            case .offline: "Couldn't reach Anthropic. Check your connection and try again."
            case .refused: "Claude declined to answer that one."
            case .other(let m): m
            }
        }
    }

    /// `trying`: a key that's being checked. That costs a fraction of a cent, so it's allowed past the limit.
    static func ask(system: String, messages: [[String: String]], trying: String? = nil) async throws -> String {
        guard let key = trying ?? key else { throw Failure.noKey }
        guard trying != nil || spent < monthlyCap else { throw Failure.overCap }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        let body: [String: Any] = [
            "model": model, "max_tokens": 2000, "system": system, "messages": messages,
            "output_config": ["effort": "low"],
            "fallbacks": "default",
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let d: Data, resp: URLResponse
        do { (d, resp) = try await URLSession.shared.data(for: req) } catch { throw Failure.offline }
        let json = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw Failure.badKey }
        guard status == 200 else {
            throw Failure.other(((json["error"] as? [String: Any])?["message"] as? String) ?? "Claude isn't answering right now (\(status)).")
        }
        if let u = json["usage"] as? [String: Any] {
            add(Double(u["input_tokens"] as? Int ?? 0) * inPrice + Double(u["output_tokens"] as? Int ?? 0) * outPrice)
        }
        if json["stop_reason"] as? String == "refusal" { throw Failure.refused }
        let text = (json["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        return text.isEmpty ? "(No answer.)" : text
    }

    /// Checks a key with a one-word request and saves it if it works. Returns what went wrong, or nil.
    static func test(_ k: String) async -> String? {
        let k = k.trimmingCharacters(in: .whitespacesAndNewlines)
        do { _ = try await ask(system: "Reply with OK.", messages: [["role": "user", "content": "Hi"]], trying: k) }
        catch Failure.badKey { return "Anthropic didn't accept that key." }
        catch Failure.refused {}   // it answered, so the key works
        catch { return error.localizedDescription }
        setKey(k); return nil
    }
}

struct AskClaudeSheet: View {
    let position: Position
    let line: [Move]
    let opening: String?
    let node: OpeningBook.Node?
    let playingWhite: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var thread: [(q: String, a: String)] = []
    @State private var question = ""
    @State private var busy = false
    @State private var error: String?

    private var context: String {
        var p = Position.start
        let moves = line.enumerated().map { i, m -> String in defer { p = p.played(m) }; return (i % 2 == 0 ? "\(i / 2 + 1). " : "") + p.san(m) }.joined(separator: " ")
        var s = "The player is studying their opening repertoire as \(playingWhite ? "White" : "Black").\n"
        s += "Moves so far: \(moves.isEmpty ? "(start position)" : moves)\nFEN: \(position.fen)\n"
        if let opening { s += "Opening: \(opening)\n" }
        if let n = node {
            s += "Their book here: " + n.cands.prefix(5).map { c in
                "\(c.san)\(c.book ? " (book move)" : "")" + (c.masters.map { ", masters \(Int($0))%" } ?? "") + (c.mine > 0 ? ", they played it \(c.mine)× scoring \(Int(c.myScore ?? 0))%" : "") + (c.eval.map { ", Stockfish \(evalText($0))" } ?? "")
            }.joined(separator: "; ") + "\n"
        }
        return s
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if thread.isEmpty {
                        Text("Ask about the plans and ideas in this position.").font(.app(size: 15)).foregroundStyle(Theme.muted)
                        ForEach(["What's the plan here for me?", "Why is the book move better than what I usually play?", "What should I watch out for next?"], id: \.self) { s in
                            Button(s) { send(s) }.buttonStyle(SecondaryStyle()).disabled(busy)
                        }
                    }
                    ForEach(Array(thread.enumerated()), id: \.offset) { _, t in
                        Text(t.q).font(.app(size: 15, weight: .bold)).foregroundStyle(.white)
                        Text(LocalizedStringKey(t.a)).font(.app(size: 15)).foregroundStyle(Theme.muted).textSelection(.enabled)
                    }
                    if busy { ProgressView().tint(Theme.green) }
                    if let error { Text(error).font(.app(size: 14)).foregroundStyle(Theme.red) }
                    Text("Uses your Anthropic key · $\(String(format: "%.2f", Claude.spent)) of $\(Int(Claude.monthlyCap)) this month").font(.app(size: 11.5)).foregroundStyle(Theme.dim)
                }
                .padding(16)
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    TextField("Ask Claude", text: $question).textFieldStyle(.roundedBorder).submitLabel(.send).onSubmit { send(question) }
                    Button("Ask") { send(question) }.disabled(question.isEmpty || busy)
                }
                .padding(12).background(Theme.card)
            }
            .background(Theme.bg)
            .navigationTitle("Ask Claude").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func send(_ q: String) {
        let q = q.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !busy else { return }
        question = ""; busy = true; error = nil
        Task {
            var msgs: [[String: String]] = []
            for (i, t) in thread.enumerated() {
                msgs.append(["role": "user", "content": i == 0 ? context + "\n" + t.q : t.q])
                msgs.append(["role": "assistant", "content": t.a])
            }
            msgs.append(["role": "user", "content": thread.isEmpty ? context + "\n" + q : q])
            do {
                let a = try await Claude.ask(system: "You are a friendly chess coach for a club player (around 1000-1500 rating). Explain opening plans and ideas in plain words, with concrete moves in SAN. Keep answers under 150 words unless asked for more. Use the provided book and engine data; don't invent statistics.", messages: msgs)
                thread.append((q, a))
            } catch {
                self.error = error.localizedDescription
                if question.isEmpty { question = q }   // so you don't have to type it again
            }
            busy = false
        }
    }
}
