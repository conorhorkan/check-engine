import Foundation
import Security

/// Small Keychain wrapper for the device secret and the optional Anthropic key.
enum Keychain {
    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "CheckEngine",
                                kSecAttrAccount as String: key, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func set(_ key: String, _ value: String?) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "CheckEngine", kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        guard let value else { return }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// The Check Engine backend (Supabase edge function). No sign-in: a device secret from `register`.
enum Backend {
    static let url = URL(string: "https://cuvbtdwezxzbepylhqkk.supabase.co/functions/v1/check-engine")!

    static var secret: String? { Keychain.get("deviceSecret") }

    static func call(_ action: String, _ body: [String: Any] = [:], auth: Bool = true, as other: String? = nil) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if auth, let s = other ?? secret { req.setValue("Bearer \(s)", forHTTPHeaderField: "Authorization") }
        var b = body; b["action"] = action
        req.httpBody = try JSONSerialization.data(withJSONObject: b)
        req.timeoutInterval = 30
        let (d, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "Backend", code: (resp as? HTTPURLResponse)?.statusCode ?? 0, userInfo: [NSLocalizedDescriptionKey: json["error"] as? String ?? "backend error"])
        }
        return json
    }

    /// Registers this phone (once) or updates the username, push token and notification switches.
    static func sync(username: String, apnsToken: String?, prefs: [String: Any]) async {
        var body: [String: Any] = ["username": username, "prefs": prefs]
        if let t = apnsToken {
            body["apnsToken"] = t
            #if DEBUG
            body["apnsEnv"] = "sandbox"
            #else
            body["apnsEnv"] = "production"
            #endif
        }
        if secret != nil {
            do { _ = try await call("update", body); return }
            catch let e as NSError where e.domain == "Backend" && e.code == 401 { Keychain.set("deviceSecret", nil) }   // the backend forgot us: register again
            catch { return }
        }
        if let s = (try? await call("register", body, auth: false))?["secret"] as? String { Keychain.set("deviceSecret", s) }
    }

    /// Registrations to delete that the server hasn't confirmed yet.
    private static var deleting: [String] {
        get { (Keychain.get("deleting") ?? "").split(separator: "\n").map(String.init) }
        set { Keychain.set("deleting", newValue.isEmpty ? nil : newValue.joined(separator: "\n")) }
    }
    /// False if the server couldn't be reached. The key is kept until it can, and `finishDeleting` tries again.
    static func deleteEverything() async -> Bool {
        if let s = secret { deleting.append(s); Keychain.set("deviceSecret", nil) }
        return await finishDeleting()
    }
    @discardableResult static func finishDeleting() async -> Bool {
        for s in deleting {
            do { _ = try await call("delete", as: s) }
            catch let e as NSError where e.domain == "Backend" && e.code == 401 {}   // already gone
            catch { continue }
            deleting.removeAll { $0 == s }
        }
        return deleting.isEmpty
    }

    struct MasterMove { let uci: String; let san: String; let games: Int; let whiteWin: Int; let draws: Int }
    struct BookInfo { let total: Int; let moves: [MasterMove] }

    /// Lichess masters statistics for positions (cached on the backend). Missing ones come back later.
    /// `patient`: when Lichess asks for a pause, wait it out instead of returning what there is.
    static func book(_ epds: [String], maxRounds: Int = 80, patient: Bool = true) async -> [String: BookInfo] {
        guard secret != nil else { return [:] }
        var out: [String: BookInfo] = [:]
        // The backend fetches a few uncached positions per call and returns the rest as pending, so keep asking
        // (in the order given: most important first) until everything is in or it stops making progress.
        var todo = epds
        var rounds = 0
        while !todo.isEmpty && rounds < maxRounds {
            rounds += 1
            let chunk = Array(todo.prefix(60))
            guard let r = try? await call("book", ["positions": chunk]), let pos = r["positions"] as? [String: Any] else { break }
            let pending = Set(r["pending"] as? [String] ?? [])
            let before = todo.count
            todo = Array(todo.dropFirst(chunk.count)) + chunk.filter { pending.contains($0) }
            for (epd, v) in pos {
                guard let v = v as? [String: Any], let m = v["masters"] as? [String: Any] else { continue }
                let total = (m["white"] as? Int ?? 0) + (m["draws"] as? Int ?? 0) + (m["black"] as? Int ?? 0)
                let moves = (m["moves"] as? [[String: Any]] ?? []).compactMap { x -> MasterMove? in
                    guard let u = x["uci"] as? String, let s = x["san"] as? String else { return nil }
                    let w = x["white"] as? Int ?? 0, d = x["draws"] as? Int ?? 0, b = x["black"] as? Int ?? 0
                    return MasterMove(uci: u, san: s, games: w + d + b, whiteWin: w, draws: d)
                }
                out[epd] = BookInfo(total: total, moves: moves)
            }
            if todo.isEmpty { break }
            if let wait = r["wait"] as? Int {
                guard patient else { break }
                try? await Task.sleep(for: .seconds(wait))
            } else if todo.count >= before { try? await Task.sleep(for: .seconds(2)) }
        }
        return out
    }
}
