import Foundation
import os

private let systemLog = Logger(subsystem: agentLabel, category: "lock")

private let timestampFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

/// Writes a timestamped line to stdout and to the unified log. The helper has
/// no terminal, so the unified log is where its history is read back from
/// (`locks --log`); it also needs no rotation.
func logLine(_ message: String) {
    print("\(timestampFormatter.string(from: Date()))  \(message)")
    systemLog.notice("\(message, privacy: .public)")
}
