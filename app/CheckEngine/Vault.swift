import Foundation

/// The app's files in Application Support. Games, reports and progress are kept apart, so solving a puzzle
/// rewrites a small file instead of a year of games. The big ones are written off the main thread, in order.
struct Vault {
    struct Progress: Codable {
        var username: String
        var unread: Set<String>
        var cards: [String: PuzzleCard]
        var trainedOn: [String]
        var goals: [String: GoalTargets]? = nil     // by speed
        var redo: Set<String>? = nil                // reports still to be made again
        var closer: Closer? = nil
        var critical: CriticalLog? = nil
        var loop: Loop? = nil
    }
    /// `complete`: months fetched after they ended, so there's nothing more to come.
    struct Games: Codable { var username: String; var months: [String: [ChessCom.Game]]; var complete: Set<String>? = nil }
    struct Reports: Codable { var username: String; var reports: [String: GameReport] }
    /// Builds 1 to 4 kept everything in one file.
    private struct Legacy: Codable {
        var username: String
        var months: [String: [ChessCom.Game]]
        var reports: [String: GameReport]
        var unread: Set<String>
        var cards: [String: PuzzleCard]
        var trainedOn: [String]
    }
    enum File: String, CaseIterable { case progress, games, reports, book, coach, state }

    let dir: URL
    private let queue = DispatchQueue(label: "vault", qos: .utility)

    init(dir: URL) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func url(_ f: File) -> URL { dir.appendingPathComponent(f.rawValue + ".json") }

    func read<T: Decodable>(_ f: File, as: T.Type = T.self) -> T? {
        guard let d = try? Data(contentsOf: url(f)) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(T.self, from: d)
    }

    /// Reads a file at launch. One that can't be read is set aside, never written over.
    func open<T: Decodable>(_ f: File, as: T.Type = T.self) -> T? {
        if let v = read(f, as: T.self) { return v }
        if FileManager.default.fileExists(atPath: url(f).path) {
            try? FileManager.default.moveItem(at: url(f), to: dir.appendingPathComponent("\(f.rawValue)-damaged-\(Int(Date().timeIntervalSince1970)).json"))
        }
        return nil
    }
    /// A second copy of your progress, made at launch from a file that was just read safely.
    private var backup: URL { dir.appendingPathComponent("progress-backup.json") }
    func openProgress() -> Progress? {
        if let p = open(.progress, as: Progress.self) {
            if let d = try? Data(contentsOf: url(.progress)) { try? d.write(to: backup, options: .atomic) }
            return p
        }
        guard let d = try? Data(contentsOf: backup) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(Progress.self, from: d)
    }

    @discardableResult private func put<T: Encodable>(_ v: T, _ f: File) -> Bool {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        guard let d = try? enc.encode(v) else { return false }
        return (try? d.write(to: url(f), options: .atomic)) != nil
    }
    func write<T: Encodable>(_ v: T, _ f: File) { queue.async { put(v, f) } }
    /// Small files that must be on disk before the app can be closed.
    func writeNow<T: Encodable>(_ v: T, _ f: File) { queue.sync { _ = put(v, f) } }
    func flush() { queue.sync {} }
    /// Everything, with the set-aside and backup copies.
    func removeAll() {
        queue.sync {
            for u in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where u.pathExtension == "json" && File.allCases.contains(where: { u.lastPathComponent.hasPrefix($0.rawValue) }) { try? FileManager.default.removeItem(at: u) }
        }
    }

    /// Splits an older single file into the new ones. The old file goes only once all three are safely written.
    func migrate() {
        guard let old = read(.state, as: Legacy.self) else { return }
        if FileManager.default.fileExists(atPath: url(.progress).path) { try? FileManager.default.removeItem(at: url(.state)); return }
        let ok = put(Games(username: old.username, months: old.months), .games)
            && put(Reports(username: old.username, reports: old.reports), .reports)
            && put(Progress(username: old.username, unread: old.unread, cards: old.cards, trainedOn: old.trainedOn), .progress)
        if ok { try? FileManager.default.removeItem(at: url(.state)) }
    }
}
