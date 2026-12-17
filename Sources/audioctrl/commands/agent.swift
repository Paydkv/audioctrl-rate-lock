import ArgumentParser
import Foundation

extension AudioCtrl {
    /// What launchd runs. `lock` and `unlock` start and stop it; it is hidden
    /// from help because it is only typed when trying things out by hand.
    struct Agent: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "agent",
            abstract: "Hold every saved lock until stopped. Started automatically by `lock`.",
            shouldDisplay: false
        )

        mutating func run() throws {
            setlinebuf(stdout)
            let devices: [LockConfig.Device]
            do {
                devices = try LockConfigStore.load().devices
            } catch {
                // Exit cleanly: launchd restarts the helper only after a crash,
                // and restarting cannot fix a file that does not parse.
                logLine("\(error) Nothing is locked until it is fixed.")
                return
            }
            guard !devices.isEmpty else {
                logLine("No locks are saved; nothing to do.")
                return
            }
            logLine("Background helper started (pid \(getpid())).")
            LockService().run(devices: devices)
        }
    }
}
