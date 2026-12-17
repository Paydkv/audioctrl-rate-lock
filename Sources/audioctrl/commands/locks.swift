import ArgumentParser
import CoreAudio
import Foundation

extension AudioCtrl {
    struct Locks: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "locks",
            abstract: "List saved sample rate locks and whether the background helper is running.",
            discussion: """
            Examples:
              \(toolName) locks              What is locked, and each device's rate now
              \(toolName) locks --log 2h     What the locks did in the last 2 hours
            """
        )

        @Option(name: .long, help: "Show what the locks did over this period, e.g. 30m, 2h, 1d.")
        var log: String?

        mutating func run() throws {
            if let log {
                try Self.showHistory(last: log)
                return
            }

            let config = try LockConfigStore.load()
            guard !config.devices.isEmpty else {
                print("No locks saved. Add one with `\(toolName) lock <device> sample-rate <rate>`.")
                return
            }

            let rows = config.devices.map { device -> [String] in
                let now = AudioObjectID.device(withUID: device.uid)?.sampleRate
                return [
                    device.name.isEmpty ? "—" : device.name,
                    formatRate(device.sampleRate),
                    now.map(formatRate) ?? "not connected",
                    device.uid,
                ]
            }
            let header = ["Name", "Locked", "Now", "UID"]
            let widths = header.indices.map { i in ([header] + rows).map { $0[i].count }.max() ?? 0 }
            func line(_ cells: [String]) -> String {
                zip(cells, widths).map { ljust($0, $1) }.joined(separator: "  ")
                    .trimmingCharacters(in: .whitespaces)
            }

            print(line(header))
            print(String(repeating: "-", count: widths.reduce(0, +) + 2 * (widths.count - 1)))
            rows.forEach { print(line($0)) }
            print("")

            if !LockConfigStore.isDefaultLocation {
                print("AUDIOCTRL_CONFIG is set, so the background helper is not managed.")
            } else if LaunchAgent.standard.pid != nil {
                print("The background helper is running.")
            } else {
                print("The background helper is not running, so these locks are not enforced.")
                print("Save a lock again with `\(toolName) lock` to start it.")
            }
        }

        /// The helper has no terminal; its history lives in the system log,
        /// next to that of any `--foreground` runs. Filtering by this program's
        /// own name leaves out entries written by the test runner.
        private static func showHistory(last: String) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
            process.arguments = [
                "show", "--style", "compact", "--last", last,
                "--predicate", "subsystem == \"\(agentLabel)\" AND process == \"\(ProcessInfo.processInfo.processName)\"",
            ]
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 { throw ExitCode(process.terminationStatus) }
        }
    }
}
