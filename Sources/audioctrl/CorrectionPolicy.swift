import Foundation

// Decision logic for the sample rate lock. Nothing here touches CoreAudio, so
// it can be tested without audio hardware.

/// What to do about a locked device given the rate it is currently running at.
enum CorrectionDecision: Equatable {
    /// The device is at the locked rate.
    case inSync
    /// The rate differs, but changing it would be wrong right now.
    case standDown(String)
    /// The rate differs and should be set back.
    case correct
}

/// Nominal rates are whole numbers stored as Float64; treat them as equal when
/// they differ by less than half a hertz.
func ratesMatch(_ a: Double, _ b: Double) -> Bool {
    abs(a - b) < 0.5
}

/// Below this a Bluetooth device is in its hands-free (call) profile, where the
/// microphone link dictates the rate (8, 16, 24 or 32 kHz). Forcing a music
/// rate there would fight the system for the duration of the call.
let bluetoothTelephonyCeiling: Double = 44_100

func correctionDecision(current: Double, target: Double, isBluetooth: Bool) -> CorrectionDecision {
    if ratesMatch(current, target) { return .inSync }
    if isBluetooth,
       current < bluetoothTelephonyCeiling - 0.5,
       target > bluetoothTelephonyCeiling - 0.5 {
        return .standDown("device is in headset (call) mode at \(Int(current)) Hz")
    }
    return .correct
}

/// Delay before retrying a correction that failed or did not take effect:
/// 0.5 s, doubling with each consecutive failure, capped at 8 s.
func retryDelay(failures: Int) -> TimeInterval {
    min(0.5 * pow(2, Double(max(failures, 1) - 1)), 8)
}

/// Stops the lock from flip-flopping forever against something that keeps
/// changing the rate back.
///
/// At most `maxCorrections` corrections are allowed per `window`. One more
/// suspends corrections for a cooldown that doubles each time it happens again,
/// and resets once `calmPeriod` passes without a new suspension.
///
/// Times are seconds on any monotonic clock.
struct CorrectionLimiter {
    enum Verdict: Equatable {
        case allowed
        case suspended(until: TimeInterval)
    }

    let maxCorrections: Int
    let window: TimeInterval
    let baseCooldown: TimeInterval
    let maxCooldown: TimeInterval
    let calmPeriod: TimeInterval

    private var recent: [TimeInterval] = []
    private var suspendedUntil: TimeInterval?
    private var lastSuspensionEnd: TimeInterval?
    private var consecutiveSuspensions = 0

    init(
        maxCorrections: Int = 6,
        window: TimeInterval = 10,
        baseCooldown: TimeInterval = 60,
        maxCooldown: TimeInterval = 900,
        calmPeriod: TimeInterval = 300
    ) {
        self.maxCorrections = maxCorrections
        self.window = window
        self.baseCooldown = baseCooldown
        self.maxCooldown = maxCooldown
        self.calmPeriod = calmPeriod
    }

    /// Ask permission to make one correction at time `now`.
    mutating func request(at now: TimeInterval) -> Verdict {
        if let until = suspendedUntil {
            if now < until { return .suspended(until: until) }
            suspendedUntil = nil
            lastSuspensionEnd = until
        }
        if let end = lastSuspensionEnd, now - end >= calmPeriod {
            consecutiveSuspensions = 0
            lastSuspensionEnd = nil
        }

        recent.removeAll { now - $0 >= window }
        guard recent.count < maxCorrections else {
            let cooldown = min(baseCooldown * pow(2, Double(consecutiveSuspensions)), maxCooldown)
            consecutiveSuspensions += 1
            recent.removeAll()
            let until = now + cooldown
            suspendedUntil = until
            return .suspended(until: until)
        }
        recent.append(now)
        return .allowed
    }
}
