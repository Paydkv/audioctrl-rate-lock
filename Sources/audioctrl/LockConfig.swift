import Foundation

/// The saved locks. Devices are keyed by UID: object IDs change between
/// connections and get reused by other devices.
struct LockConfig: Codable, Equatable {
    struct Device: Codable, Equatable {
        var uid: String
        /// For display, and for picking a saved lock by name in `unlock`.
        /// Never used to find the device itself.
        var name: String
        var sampleRate: Double
    }

    static let currentVersion = 1

    var version = LockConfig.currentVersion
    var devices: [Device] = []

    /// Why this configuration cannot be used, if it cannot.
    var problem: String? {
        if version > Self.currentVersion { return "it is version \(version), written by a newer version" }
        if devices.contains(where: { $0.uid.isEmpty }) { return "a device has an empty uid" }
        if let bad = devices.first(where: { !($0.sampleRate.isFinite && $0.sampleRate > 0) }) {
            return "'\(bad.uid)' has an invalid sampleRate"
        }
        return nil
    }

    /// Adds a lock, or updates the rate and name of an existing one.
    mutating func setLock(uid: String, name: String, sampleRate: Double) {
        if let i = devices.firstIndex(where: { $0.uid == uid }) {
            devices[i].sampleRate = sampleRate
            if !name.isEmpty { devices[i].name = name }
        } else {
            devices.append(Device(uid: uid, name: name, sampleRate: sampleRate))
        }
    }

    @discardableResult
    mutating func removeLock(uid: String) -> Device? {
        guard let i = devices.firstIndex(where: { $0.uid == uid }) else { return nil }
        return devices.remove(at: i)
    }

    /// Saved locks matching a UID exactly or, failing that, a name substring.
    /// Lets a lock be removed while its device is disconnected.
    func locks(matching query: String) -> [Device] {
        let exact = devices.filter { $0.uid == query }
        if !exact.isEmpty { return exact }
        return devices.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }
}

enum LockConfigStore {
    private static var override: String? {
        ProcessInfo.processInfo.environment["AUDIOCTRL_CONFIG"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// False when `AUDIOCTRL_CONFIG` points somewhere else. The background
    /// helper only ever reads the default file, so it is not managed then.
    static var isDefaultLocation: Bool { override == nil }

    /// `~/Library/Application Support/audioctrl-rate-lock/config.json`, or the path in
    /// `AUDIOCTRL_CONFIG` when set (for trying things out by hand).
    static var defaultURL: URL {
        if let override { return URL(fileURLWithPath: override) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(toolName)/config.json")
    }

    /// A missing file is an empty configuration, not an error.
    static func load(from url: URL = defaultURL) throws -> LockConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { return LockConfig() }
        let config: LockConfig
        do {
            config = try JSONDecoder().decode(LockConfig.self, from: Data(contentsOf: url))
        } catch {
            throw AudioCtrlError.invalidConfig("Could not read \(url.path): \(error.localizedDescription)")
        }
        if let problem = config.problem {
            throw AudioCtrlError.invalidConfig("\(url.path) cannot be used: \(problem).")
        }
        return config
    }

    /// An empty configuration is stored as no file at all, so removing the
    /// last lock leaves nothing behind.
    static func save(_ config: LockConfig, to url: URL = defaultURL) throws {
        let directory = url.deletingLastPathComponent()
        guard !config.devices.isEmpty else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            rmdir(directory.path)  // only succeeds if nothing else is in it
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: url, options: .atomic)
    }
}
