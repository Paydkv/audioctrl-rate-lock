import CoreAudio
import Foundation
import Testing
@testable import audioctrl

// MARK: - correctionDecision

@Suite("correctionDecision") struct CorrectionDecisionTests {
    @Test func sameRateIsInSync() {
        #expect(correctionDecision(current: 44100, target: 44100, isBluetooth: true) == .inSync)
        #expect(correctionDecision(current: 44100.2, target: 44100, isBluetooth: false) == .inSync)
    }

    @Test func driftToAnotherMusicRateIsCorrected() {
        #expect(correctionDecision(current: 48000, target: 44100, isBluetooth: true) == .correct)
        #expect(correctionDecision(current: 44100, target: 48000, isBluetooth: true) == .correct)
        #expect(correctionDecision(current: 96000, target: 44100, isBluetooth: false) == .correct)
    }

    @Test(arguments: [8000.0, 16000.0, 24000.0, 32000.0])
    func bluetoothHeadsetModeIsLeftAlone(rate: Double) {
        guard case .standDown = correctionDecision(current: rate, target: 44100, isBluetooth: true) else {
            Issue.record("expected standDown at \(rate) Hz")
            return
        }
    }

    @Test func lowRateOnWiredDeviceIsCorrected() {
        #expect(correctionDecision(current: 16000, target: 44100, isBluetooth: false) == .correct)
    }

    @Test func lockingBluetoothToACallRateStillCorrects() {
        #expect(correctionDecision(current: 8000, target: 16000, isBluetooth: true) == .correct)
    }
}

// MARK: - retryDelay

@Suite("retryDelay") struct RetryDelayTests {
    @Test func doublesThenCaps() {
        #expect((1...7).map { retryDelay(failures: $0) } == [0.5, 1, 2, 4, 8, 8, 8])
    }

    @Test func neverBelowTheBaseDelay() {
        #expect(retryDelay(failures: 0) == 0.5)
    }
}

// MARK: - CorrectionLimiter

@Suite("CorrectionLimiter") struct CorrectionLimiterTests {
    private func limiter() -> CorrectionLimiter {
        CorrectionLimiter(maxCorrections: 3, window: 10, baseCooldown: 60, maxCooldown: 200, calmPeriod: 300)
    }

    @Test func allowsUpToTheLimitThenSuspends() {
        var l = limiter()
        #expect(l.request(at: 0) == .allowed)
        #expect(l.request(at: 1) == .allowed)
        #expect(l.request(at: 2) == .allowed)
        #expect(l.request(at: 3) == .suspended(until: 63))
    }

    @Test func staysSuspendedForTheWholeCooldown() {
        var l = limiter()
        for t in 0..<3 { _ = l.request(at: Double(t)) }
        #expect(l.request(at: 3) == .suspended(until: 63))
        #expect(l.request(at: 30) == .suspended(until: 63))
        #expect(l.request(at: 62.9) == .suspended(until: 63))
        #expect(l.request(at: 63) == .allowed)
    }

    @Test func correctionsSpreadOverTimeNeverSuspend() {
        var l = limiter()
        // One correction every 4 s: at most three fall inside any 10 s window.
        for i in 0..<50 {
            #expect(l.request(at: Double(i) * 4) == .allowed)
        }
    }

    @Test func oldCorrectionsFallOutOfTheWindow() {
        var l = limiter()
        for t in 0..<3 { _ = l.request(at: Double(t)) }
        // At t=10 the correction from t=0 has expired, leaving room for one.
        #expect(l.request(at: 10) == .allowed)
        #expect(l.request(at: 10.5) == .suspended(until: 70.5))
    }

    @Test func cooldownDoublesWhileTheConflictContinuesAndIsCapped() {
        var l = limiter()
        var t = 0.0
        var cooldowns: [Double] = []
        for _ in 0..<4 {
            while true {
                if case .suspended(let until) = l.request(at: t) {
                    cooldowns.append(until - t)
                    t = until
                    break
                }
                t += 1
            }
        }
        #expect(cooldowns == [60, 120, 200, 200])
    }

    @Test func cooldownResetsAfterACalmPeriod() {
        var l = limiter()
        for t in 0..<3 { _ = l.request(at: Double(t)) }
        #expect(l.request(at: 3) == .suspended(until: 63))

        // Suspension ended at 63; nothing happens for more than calmPeriod.
        let later = 63.0 + 300
        for i in 0..<3 { #expect(l.request(at: later + Double(i)) == .allowed) }
        #expect(l.request(at: later + 3) == .suspended(until: later + 3 + 60))
    }
}

// MARK: - describeRates

@Suite("describeRates") struct DescribeRatesTests {
    @Test func discreteRates() {
        let ranges = [
            AudioValueRange(mMinimum: 16000, mMaximum: 16000),
            AudioValueRange(mMinimum: 44100, mMaximum: 44100),
        ]
        #expect(describeRates(ranges) == "16000, 44100")
    }

    @Test func continuousRange() {
        #expect(describeRates([AudioValueRange(mMinimum: 8000, mMaximum: 96000)]) == "8000–96000")
    }

    @Test func empty() {
        #expect(describeRates([]) == "none")
    }
}

// MARK: - Device tracking

@Suite("SampleRateLock device tracking") struct SampleRateLockTrackingTests {
    /// A private aggregate device is visible to this process only, so it can
    /// stand in for a device that disconnects and reconnects without touching
    /// anything the user is listening to.
    private func connect(uid: String) -> AudioObjectID? {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "audioctrl test device",
            kAudioAggregateDeviceUIDKey: uid,
            kAudioAggregateDeviceIsPrivateKey: 1,
        ]
        var id: AudioObjectID = 0
        return AudioHardwareCreateAggregateDevice(description as CFDictionary, &id) == noErr ? id : nil
    }

    private func eventually(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return condition()
    }

    @Test func followsADeviceThroughRepeatedReconnects() {
        let uid = "audioctrl-test-\(UUID().uuidString)"
        guard var device = connect(uid: uid) else { return }  // no audio system here, e.g. on CI

        let queue = DispatchQueue(label: "audioctrl.test")
        let lock = SampleRateLock(uid: uid, target: 44100, observeOnly: true, queue: queue)
        queue.sync { lock.start() }
        #expect(queue.sync { lock.deviceID } == device)

        for _ in 0..<5 {
            AudioHardwareDestroyAggregateDevice(device)
            #expect(eventually { queue.sync { lock.deviceID } == nil })

            guard let again = connect(uid: uid) else { break }
            device = again
            #expect(eventually { queue.sync { lock.deviceID } == device })
        }

        queue.sync { lock.stop() }
        #expect(queue.sync { lock.deviceID } == nil)
        AudioHardwareDestroyAggregateDevice(device)
    }
}
