import ArgumentParser
import CoreAudio
import Foundation

/// `--name`, `--id` and `--uid`, for commands whose device may be disconnected.
struct DeviceFlags: ParsableArguments {
    @Option(name: [.customShort("n"), .long], help: "Select device by name (substring or UID).")
    var name: String?

    @Option(name: [.customShort("i"), .long], help: "Select device by numeric object ID.")
    var id: UInt32?

    @Option(name: [.customShort("u"), .long], help: "Select device by UID. It may be disconnected.")
    var uid: String?

    var isSet: Bool { name != nil || id != nil || uid != nil }

    func validate() throws {
        guard [name != nil, id != nil, uid != nil].filter({ $0 }).count <= 1 else {
            throw ValidationError("Use only one of --name, --id or --uid.")
        }
        if let uid, uid.isEmpty { throw ValidationError("--uid must not be empty.") }
    }
}

/// The UID of a connected device; locks are stored and tracked by it.
func trackableUID(of device: AudioObjectID) throws -> String {
    let uid = device.deviceUID
    guard !uid.isEmpty else { throw AudioCtrlError.missingUID(device.deviceName) }
    return uid
}

extension AudioCtrl {
    struct Lock: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "lock",
            abstract: "Keep a device at a fixed sample rate.",
            discussion: """
            Saves the lock and starts a small background helper that sets the
            sample rate back whenever something changes it. The helper starts
            again at login; `\(toolName) unlock` removes it with the last lock.

            Examples:
              \(toolName) lock --uid AA-BB-CC-DD-EE-FF:output sample-rate 44100
              \(toolName) lock --id 72 sample-rate 44100
              \(toolName) lock Speakers sample-rate 48000
              \(toolName) lock --id 72 sample-rate 44100 --foreground

            The device is remembered by its UID, so the lock survives
            reconnects and restarts. With --uid the device does not have to be
            connected. Find UIDs with `\(toolName) list --verbose`.

            With --foreground no lock is saved: it is held by this command
            until you press Ctrl-C, and every change is printed.

            A Bluetooth device that drops into headset (call) mode is left
            alone until it returns to a music rate. If something keeps changing
            the rate straight back, corrections pause instead of flip-flopping.
            """
        )

        @Argument(help: "Device (name/UID/ID), then `sample-rate` and the rate in Hz.")
        var positionals: [String] = []

        @OptionGroup var device: DeviceFlags

        @Flag(name: .long, help: "Hold the lock in this terminal instead of saving it.")
        var foreground = false

        @Flag(name: .long, help: "With --foreground: only log rate changes; do not correct them.")
        var observe = false

        mutating func run() throws {
            var arguments = positionals[...]
            let deviceUID: String
            if device.isSet {
                deviceUID = try device.uid ?? trackableUID(of: AudioObjectID.resolve(name: device.name, id: device.id))
            } else {
                guard let query = arguments.popFirst() else {
                    throw ValidationError("Expected <device> sample-rate <rate>.")
                }
                deviceUID = try trackableUID(of: AudioObjectID.findDevice(matching: query))
            }

            guard arguments.count == 2 else {
                throw ValidationError("Expected \(device.isSet ? "" : "<device> ")sample-rate <rate>.")
            }
            let property = arguments[arguments.startIndex]
            let value = arguments[arguments.startIndex + 1]
            guard property == "sample-rate" else {
                throw ValidationError("Only sample-rate can be locked, not '\(property)'.")
            }
            guard let rate = Double(value), rate.isFinite, rate > 0 else {
                throw ValidationError("'\(value)' is not a valid sample rate.")
            }
            guard foreground || !observe else {
                throw ValidationError("--observe only applies with --foreground.")
            }

            let connectedName = AudioObjectID.device(withUID: deviceUID)?.deviceName
            let label = connectedName.map { "\"\($0)\" " } ?? ""
            let rateText = hz(rate)

            if foreground {
                // Lines must reach a log file as they happen, not when a buffer fills.
                setlinebuf(stdout)
                print(observe
                    ? "Observing \(label)[\(deviceUID)] against \(rateText); not correcting. Press Ctrl-C to stop."
                    : "Locking \(label)[\(deviceUID)] at \(rateText). Press Ctrl-C to stop.")
                LockService().run(uid: deviceUID, target: rate, observeOnly: observe)
            }

            var config = try LockConfigStore.load()
            config.setLock(uid: deviceUID, name: connectedName ?? "", sampleRate: rate)
            try LockConfigStore.save(config)
            print("Locked \(label)[\(deviceUID)] at \(rateText).")
            if connectedName == nil {
                print("No connected device has this UID right now; the lock applies once one appears.")
            }

            switch try syncBackgroundHelper(with: config) {
            case .installed:
                print("A background helper now keeps it there and starts at login. `\(toolName) unlock` removes it.")
            case .unmanaged:
                print("AUDIOCTRL_CONFIG is set, so the background helper is not managed. Run `\(toolName) agent` yourself.")
            case .restarted, .removed, .none:
                break
            }
        }
    }
}
