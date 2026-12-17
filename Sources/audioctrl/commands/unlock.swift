import ArgumentParser
import CoreAudio
import Foundation

extension AudioCtrl {
    struct Unlock: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "unlock",
            abstract: "Stop keeping a device at a fixed sample rate.",
            discussion: """
            Removes a saved lock. The device does not have to be connected:
            it is matched against the saved locks by UID or name first. When
            the last lock is removed, the background helper is removed too.

            Examples:
              \(toolName) unlock --uid AA-BB-CC-DD-EE-FF:output
              \(toolName) unlock Headphones
              \(toolName) unlock --id 72 sample-rate
            """
        )

        @Argument(help: "Device (name/UID/ID), optionally followed by `sample-rate`.")
        var positionals: [String] = []

        @OptionGroup var device: DeviceFlags

        mutating func run() throws {
            var arguments = positionals[...]
            var config = try LockConfigStore.load()

            let uid: String
            if let given = device.uid {
                uid = given
            } else if let id = device.id {
                uid = try trackableUID(of: AudioObjectID.findDeviceByID(AudioObjectID(id)))
            } else {
                guard let query = device.name ?? arguments.popFirst() else {
                    throw ValidationError("Expected <device>. See saved locks with `\(toolName) locks`.")
                }
                uid = try Self.uid(matching: query, in: config, allowNumericID: device.name == nil)
            }

            // `sample-rate` is accepted for symmetry with `lock`; it is the only lockable property.
            guard arguments.isEmpty || Array(arguments) == ["sample-rate"] else {
                throw ValidationError("Unexpected arguments: \(arguments.joined(separator: " ")).")
            }

            guard let removed = config.removeLock(uid: uid) else {
                throw AudioCtrlError.noSuchLock(uid)
            }
            try LockConfigStore.save(config)
            let label = removed.name.isEmpty ? "" : "\"\(removed.name)\" "
            print("Unlocked \(label)[\(removed.uid)].")

            if try syncBackgroundHelper(with: config) == .removed {
                print("No locks remain, so the background helper was removed.")
            }
        }

        /// Saved locks are searched first, so that a disconnected device can be
        /// unlocked; connected devices are the fallback.
        private static func uid(matching query: String, in config: LockConfig, allowNumericID: Bool) throws -> String {
            let saved = config.locks(matching: query)
            switch saved.count {
            case 1:
                return saved[0].uid
            case 0:
                do {
                    return try trackableUID(of: AudioObjectID.findDevice(matching: query, allowNumericID: allowNumericID))
                } catch AudioCtrlError.deviceNotFound {
                    throw AudioCtrlError.noSuchLock(query)
                }
            default:
                let names = saved.map { "\($0.name) [\($0.uid)]" }.joined(separator: ", ")
                throw AudioCtrlError.ambiguousLock(query, names)
            }
        }
    }
}
