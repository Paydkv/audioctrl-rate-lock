import Foundation

/// Holds a set of sample rate locks until the process is told to stop.
///
/// Everything runs on one serial queue, shared with the locks.
final class LockService {
    private let queue = DispatchQueue(label: "audioctrl.lock-service", qos: .userInitiated)
    private var locks: [SampleRateLock] = []
    private var signalSources: [DispatchSourceSignal] = []

    /// Holds a single lock in the foreground.
    func run(uid: String, target: Double, observeOnly: Bool) -> Never {
        run { [queue] in [SampleRateLock(uid: uid, target: target, observeOnly: observeOnly, queue: queue)] }
    }

    /// Holds every saved lock. This is the background helper.
    func run(devices: [LockConfig.Device]) -> Never {
        run { [queue] in
            let nameCounts = Dictionary(devices.map { ($0.name, 1) }, uniquingKeysWith: +)
            return devices.map { device in
                // The name alone is not enough when a headset's input and output share it.
                let tag = device.name.isEmpty || nameCounts[device.name, default: 0] > 1 ? device.uid : device.name
                logLine("[\(tag)] Locking [\(device.uid)] at \(hz(device.sampleRate)).")
                return SampleRateLock(uid: device.uid, target: device.sampleRate, queue: queue, tag: tag)
            }
        }
    }

    private func run(_ makeLocks: @escaping () -> [SampleRateLock]) -> Never {
        for sig in [SIGINT, SIGTERM] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler { [self] in
                if isatty(STDOUT_FILENO) != 0 { print("") }  // step past the "^C"
                locks.forEach { $0.stop() }
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
        queue.async { [self] in
            locks = makeLocks()
            locks.forEach { $0.start() }
        }
        dispatchMain()
    }
}
