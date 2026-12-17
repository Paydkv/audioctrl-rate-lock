import CoreAudio
import Foundation

/// Holds one device at a fixed nominal sample rate.
///
/// CoreAudio has no public way to forbid other processes from changing a shared
/// device's rate, so this reacts instead: it listens for the change
/// notification and sets the rate back. The device is tracked by UID, because
/// object IDs change, and are reused for other devices, across reconnects.
///
/// All state is confined to `queue`: create, start and stop it there.
final class SampleRateLock {
    /// How long to let the device settle after a change before correcting.
    private static let settleDelay: TimeInterval = 0.25
    /// How long to wait for a requested rate to take effect; the write returns
    /// before the device has reconfigured.
    private static let verifyTimeout: TimeInterval = 2
    /// Consecutive failed corrections before giving up until the next change.
    private static let maxFailures = 6

    let uid: String
    let target: Double
    private let observeOnly: Bool
    private let queue: DispatchQueue
    /// Prefix for log lines, to tell several locks apart.
    private let tag: String?

    private var systemListeners: [PropertyListener] = []
    private var rateListener: PropertyListener?

    /// The device currently attached to; nil while it is disconnected.
    private(set) var deviceID: AudioObjectID?
    private var isBluetooth = false
    private var lastSeenRate: Double?

    private var limiter = CorrectionLimiter()
    private var driftNoticedAt: TimeInterval?
    private var failures = 0
    private var standingDown = false
    private var announcedSuspension: TimeInterval?

    // At most one delayed step (settle, verify, retry, or end of a suspension)
    // is outstanding. Bumping the token cancels it.
    private var pendingToken = 0
    private var hasPending = false

    init(uid: String, target: Double, observeOnly: Bool = false, queue: DispatchQueue, tag: String? = nil) {
        self.uid = uid
        self.target = target
        self.observeOnly = observeOnly
        self.queue = queue
        self.tag = tag
    }

    func start() {
        installSystemListeners()
        refreshDevice()
        if deviceID == nil { log("Device is not connected; waiting for it.") }
    }

    func stop() {
        detach()
        systemListeners.forEach { $0.remove() }
        systemListeners = []
        log("Stopped.")
    }

    // MARK: - Device tracking

    private func installSystemListeners() {
        systemListeners.forEach { $0.remove() }
        let system = AudioObjectID(kAudioObjectSystemObject)
        systemListeners = [
            PropertyListener(objectID: system, selector: kAudioHardwarePropertyDevices, queue: queue) { [weak self] in
                self?.refreshDevice()
            },
            // When coreaudiod restarts, every listener is silently dropped.
            PropertyListener(objectID: system, selector: kAudioHardwarePropertyServiceRestarted, queue: queue) { [weak self] in
                self?.serviceRestarted()
            },
        ]
        systemListeners.forEach { install($0) }
    }

    private func install(_ listener: PropertyListener) {
        let status = listener.install()
        if status != noErr { log("Could not register a listener: \(HALError(code: status)).") }
    }

    private func refreshDevice() {
        let found = AudioObjectID.device(withUID: uid)
        guard found != deviceID else { return }
        let wasAttached = deviceID != nil
        detach()
        if let found {
            attach(found)
        } else if wasAttached {
            log("Device disconnected; waiting for it to return.")
        }
    }

    private func attach(_ id: AudioObjectID) {
        deviceID = id
        isBluetooth = id.isBluetooth
        let listener = PropertyListener(objectID: id, selector: kAudioDevicePropertyNominalSampleRate, queue: queue) { [weak self] in
            self?.evaluate()
        }
        rateListener = listener
        log("Attached to \"\(id.deviceName)\" (id \(id)).")
        install(listener)
        evaluate()
    }

    private func detach() {
        cancelPending()
        rateListener?.remove()
        rateListener = nil
        deviceID = nil
        lastSeenRate = nil
        driftNoticedAt = nil
        failures = 0
        standingDown = false
    }

    private func serviceRestarted() {
        log("CoreAudio restarted; registering listeners again.")
        detach()
        installSystemListeners()
        refreshDevice()
    }

    // MARK: - Correction

    /// The attached device, its rate right now, and what to do about it.
    private func assess() -> (device: AudioObjectID, rate: Double, decision: CorrectionDecision)? {
        guard let device = deviceID, let rate = device.sampleRate else { return nil }
        return (device, rate, correctionDecision(current: rate, target: target, isBluetooth: isBluetooth))
    }

    /// Entry point for every rate notification, including the ones caused by
    /// our own writes: it always re-reads the rate and only acts on a mismatch.
    private func evaluate() {
        guard let (device, current, decision) = assess() else { return }
        noteRate(current, on: device)

        switch decision {
        case .inSync:
            cancelPending()
            if let noticed = driftNoticedAt {
                log("Restored \(hz(target)) \(Int((now() - noticed) * 1000)) ms after the change.")
            }
            driftNoticedAt = nil
            failures = 0
            standingDown = false

        case .standDown(let reason):
            cancelPending()
            driftNoticedAt = nil
            failures = 0
            if !standingDown {
                log("Not correcting: \(reason).")
                standingDown = true
            }

        case .correct:
            standingDown = false
            // If a step is already scheduled, it will re-read the rate itself.
            guard !observeOnly, !hasPending else { return }
            if driftNoticedAt == nil { driftNoticedAt = now() }
            schedule(after: Self.settleDelay) { $0.applyCorrection() }
        }
    }

    private func applyCorrection() {
        guard let (device, _, decision) = assess(), decision == .correct else {
            evaluate()
            return
        }

        if case .suspended(let until) = limiter.request(at: now()) {
            let wait = max(until - now(), 0)
            if announcedSuspension != until {
                announcedSuspension = until
                log("Something keeps changing the rate back. Pausing corrections for \(Int(wait.rounded())) s.")
            }
            driftNoticedAt = nil
            schedule(after: wait) { $0.applyCorrection() }
            return
        }

        do {
            try device.setScalarProperty(addr(kAudioDevicePropertyNominalSampleRate), target)
            log("Requested \(hz(target)).")
            schedule(after: Self.verifyTimeout) { $0.verify() }
        } catch {
            retry(because: "Could not set the rate (\(error))")
        }
    }

    /// Runs only if no notification confirmed the correction in time.
    private func verify() {
        guard let (_, current, decision) = assess() else { return }
        guard decision == .correct else {
            evaluate()
            return
        }
        retry(because: "Rate is still \(hz(current)) \(Int(Self.verifyTimeout)) s after the request")
    }

    private func retry(because reason: String) {
        failures += 1
        guard failures < Self.maxFailures else {
            log("\(reason). Giving up after \(failures) attempts until the rate changes again.")
            failures = 0
            driftNoticedAt = nil
            return
        }
        let delay = retryDelay(failures: failures)
        log("\(reason). Retrying in \(String(format: "%g", delay)) s.")
        schedule(after: delay) { $0.applyCorrection() }
    }

    // MARK: - Scheduling

    private func schedule(after delay: TimeInterval, _ step: @escaping (SampleRateLock) -> Void) {
        pendingToken += 1
        hasPending = true
        let token = pendingToken
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.hasPending, self.pendingToken == token else { return }
            self.hasPending = false
            step(self)
        }
    }

    private func cancelPending() {
        pendingToken += 1
        hasPending = false
    }

    // MARK: - Logging

    private func noteRate(_ current: Double, on device: AudioObjectID) {
        if let last = lastSeenRate, ratesMatch(last, current) { return }
        let change = lastSeenRate.map { "Rate changed: \(hz($0)) → \(hz(current))" } ?? "Current rate: \(hz(current))"
        log("\(change) (device lists: \(describeRates(device.availableSampleRates))).")
        lastSeenRate = current
    }

    private func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func log(_ message: String) {
        logLine(tag.map { "[\($0)] \(message)" } ?? message)
    }
}
