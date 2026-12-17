import Foundation
import MachO

/// A per-user launchd job: the background helper that holds the saved locks.
///
/// It is a LaunchAgent, not a LaunchDaemon: it has to live in the user's login
/// session to see that user's audio devices, and it needs no root.
struct LaunchAgent {
    var label: String
    var plistURL: URL
    var programArguments: [String]

    /// The helper for the current user, running this very executable.
    static var standard: LaunchAgent {
        LaunchAgent(
            label: agentLabel,
            plistURL: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist"),
            programArguments: [currentExecutablePath(), "agent"]
        )
    }

    /// The path this process was launched from. When it was found through
    /// `PATH` or given as a clean absolute path, a symlink in it is kept, which
    /// matters for Homebrew: its `bin` symlink survives upgrades, the versioned
    /// Cellar path behind it does not. A path containing ".." gets resolved.
    static func currentExecutablePath() -> String {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return CommandLine.arguments[0] }
        return URL(fileURLWithPath: String(cString: buffer)).standardizedFileURL.path
    }

    private var domain: String { "gui/\(getuid())" }
    private var serviceTarget: String { "\(domain)/\(label)" }

    var plist: [String: Any] {
        [
            "Label": label,
            "ProgramArguments": programArguments,
            "RunAtLoad": true,
            // Restart after a crash, but not after a clean exit.
            "KeepAlive": ["SuccessfulExit": false],
            // Not "Background": that is throttled under CPU load, which may be
            // exactly when the rate needs fixing.
            "ProcessType": "Interactive",
        ]
    }

    var isInstalled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    /// Known to launchd, whether or not it is running at this moment.
    var isLoaded: Bool { launchctl("print", serviceTarget).status == 0 }

    /// The process ID of the running job; nil when it is not running.
    var pid: Int32? {
        let result = launchctl("print", serviceTarget)
        return result.status == 0 ? Self.parsePID(fromPrintOutput: result.output) : nil
    }

    static func parsePID(fromPrintOutput output: String) -> Int32? {
        for line in output.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).components(separatedBy: " = ")
            if parts.count == 2, parts[0] == "pid", let pid = Int32(parts[1]) { return pid }
        }
        return nil
    }

    /// Writes the job description and (re)starts the job, so it also picks up
    /// a changed configuration or a moved executable.
    func install() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try unload()
        try FileManager.default.createDirectory(
            at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: plistURL, options: .atomic)
        try load()
    }

    /// Stops the job and removes its description.
    func uninstall() throws {
        try unload()
        if isInstalled { try FileManager.default.removeItem(at: plistURL) }
    }

    // launchctl's exit status is unreliable around load and unload (it can
    // report "in progress" for an operation that succeeds), so both judge by
    // whether launchd knows the job afterwards, and allow it a moment.

    private func load() throws {
        var result = launchctl("bootstrap", domain, plistURL.path)
        var attempts = 1
        while result.status != 0, !isLoaded {
            guard attempts < 10 else { throw failure("bootstrap", result) }
            Thread.sleep(forTimeInterval: 0.3)
            result = launchctl("bootstrap", domain, plistURL.path)
            attempts += 1
        }
    }

    private func unload() throws {
        guard isLoaded else { return }
        let result = launchctl("bootout", serviceTarget)
        var checks = 0
        while isLoaded {
            guard checks < 20 else { throw failure("bootout", result) }
            Thread.sleep(forTimeInterval: 0.15)
            checks += 1
        }
    }

    private typealias LaunchctlResult = (status: Int32, output: String)

    private func failure(_ verb: String, _ result: LaunchctlResult) -> AudioCtrlError {
        .helperFailed("launchctl \(verb) returned \(result.status)\(result.output.isEmpty ? "" : ": \(result.output)")")
    }

    private func launchctl(_ arguments: String...) -> LaunchctlResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, output)
    }
}

// MARK: - Keeping the helper in step with the saved locks

enum HelperChange: Equatable {
    case installed   // for the first time
    case restarted   // to pick up changed locks
    case removed     // because no locks remain
    case none        // no locks and no helper
    case unmanaged   // a custom configuration file is in use
}

/// Makes the background helper match the saved locks: running while there are
/// any, gone when there are none. Call after every change to the configuration.
@discardableResult
func syncBackgroundHelper(with config: LockConfig) throws -> HelperChange {
    guard LockConfigStore.isDefaultLocation else { return .unmanaged }
    let helper = LaunchAgent.standard
    let wasInstalled = helper.isInstalled

    if config.devices.isEmpty {
        guard wasInstalled || helper.isLoaded else { return .none }
        try helper.uninstall()
        return .removed
    }
    try helper.install()
    return wasInstalled ? .restarted : .installed
}
