import Foundation

// MARK: - 1. 100Hz Accelerometer Double-Knock ("叩叩") Wake Detector (Default ON)

/// Single 100Hz IMU sample (`CMDeviceMotion.userAcceleration` in G + angular rate in rad/s).
public struct KnockMotionSample: Sendable {
    public let timestamp: TimeInterval
    public let userAccelX: Double
    public let userAccelY: Double
    public let userAccelZ: Double
    public let angularSpeedRadPerSec: Double

    public init(
        timestamp: TimeInterval,
        userAccelX: Double,
        userAccelY: Double,
        userAccelZ: Double,
        angularSpeedRadPerSec: Double = 0.0
    ) {
        self.timestamp = timestamp
        self.userAccelX = userAccelX
        self.userAccelY = userAccelY
        self.userAccelZ = userAccelZ
        self.angularSpeedRadPerSec = angularSpeedRadPerSec
    }

    public var accelMagnitude: Double {
        sqrt(userAccelX * userAccelX + userAccelY * userAccelY + userAccelZ * userAccelZ)
    }
}

/// Detects an intentional gentle double-knock ("叩叩") on ANY surface of the iPhone (back glass,
/// left/right titanium side rails, top/bottom edges) or DockKit gimbal arm from the existing 100Hz
/// 3-axis CoreMotion stream — zero audio noise, zero extra sensor power!
///
/// Anti-false-trigger gates:
/// 1. Calm angular-velocity envelope: tracks fast-attack / slow-decay `recentAngularSpeed` (~250ms decay)
///    so handheld sway, wrist tilting, and sinusoidal wobble turning points (`> 0.55 rad/s`) NEVER sneak through!
/// 2. Adaptive 3-axis impulse SNR gate: requires a crisp fingertip tap (`deltaAccel >= 0.105 G`,
///    `>= 4.5×` above slow ambient baseline jerk, `>= 0.075 G` from rest) along ANY axis (X/Y/Z).
/// 3. Crisp settling + elastic snap-back gate (`<= 75 ms`): knocks return near their pre-knock resting vector
///    within 75 ms, whereas tilting/swaying shifts gravity without snapping back.
/// 4. Calm inter-knock plateau: requires `>= 40 ms` (`>= 4` calm samples) between Knock #1 and Knock #2
///    so continuous walking/jostling can never masquerade as two distinct knocks.
/// 5. Double-knock cadence: two distinct crisp knocks separated by `100 ms ... 550 ms` + `0.9 s` cooldown.
public struct DoubleKnockWakeDetector: Sendable {
    public var minJerkThresholdG: Double = 0.105
    public var minSpikeToBaselineRatio: Double = 4.5
    public var minPeakDeltaFromRestG: Double = 0.075
    public var quietSettleJerkG: Double = 0.040
    public var maxImpulseDurationSeconds: TimeInterval = 0.075
    public var minQuietGapSamples: Int = 4
    public var minInterKnockGapSeconds: TimeInterval = 0.10
    public var maxInterKnockGapSeconds: TimeInterval = 0.55
    public var maxAllowedAngularSpeedRadPerSec: Double = 0.65
    public var maxRecentAngularSpeedRadPerSec: Double = 0.55
    public var maxBaselineJerkG: Double = 0.055
    public var cooldownSeconds: TimeInterval = 0.9

    private var prevAccel: (Double, Double, Double)?
    private var restAccelEMA: (Double, Double, Double)?
    private var prevTimestamp: TimeInterval?
    private var baselineJerkEMA: Double = 0.008
    private var recentAngularSpeedEnvelope: Double = 0.0
    private var inImpulse: Bool = false
    private var impulseStartTime: TimeInterval = 0
    private var preKnockAccel: (Double, Double, Double) = (0, 0, 0)
    private var impulsePeakDelta: Double = 0
    private var impulsePeakJerk: Double = 0
    private var firstKnockTime: TimeInterval?
    private var quietGapSampleCount: Int = 0
    private var lastTriggerTime: TimeInterval = -.infinity

    public init() {}

    public mutating func reset() {
        prevAccel = nil
        restAccelEMA = nil
        prevTimestamp = nil
        baselineJerkEMA = 0.008
        recentAngularSpeedEnvelope = 0.0
        inImpulse = false
        impulseStartTime = 0
        preKnockAccel = (0, 0, 0)
        impulsePeakDelta = 0
        impulsePeakJerk = 0
        firstKnockTime = nil
        quietGapSampleCount = 0
    }

    /// Feeds one 100Hz motion sample (either `userAcceleration` or raw total `gravity + userAcceleration`).
    /// Returns `true` strictly on the completion of a valid crisp double-knock while held relatively steady.
    @discardableResult
    public mutating func ingest(_ sample: KnockMotionSample) -> Bool {
        let t = sample.timestamp
        let dt = prevTimestamp.map { max(0.001, min(t - $0, 0.25)) } ?? 0.01

        // Fast-attack / slow-decay angular-rate envelope (tau ~ 220ms) catches wobble turning points!
        let decay = exp(-dt / 0.22)
        recentAngularSpeedEnvelope = max(sample.angularSpeedRadPerSec, recentAngularSpeedEnvelope * decay)

        if t - lastTriggerTime < cooldownSeconds {
            prevAccel = (sample.userAccelX, sample.userAccelY, sample.userAccelZ)
            prevTimestamp = t
            return false
        }

        // Expire stale first knock if gap exceeded
        if let first = firstKnockTime, t - first > maxInterKnockGapSeconds {
            firstKnockTime = nil
            quietGapSampleCount = 0
        }

        guard let prev = prevAccel, let rest = restAccelEMA else {
            let v = (sample.userAccelX, sample.userAccelY, sample.userAccelZ)
            prevAccel = v
            restAccelEMA = v
            prevTimestamp = t
            return false
        }

        let dx = sample.userAccelX - prev.0
        let dy = sample.userAccelY - prev.1
        let dz = sample.userAccelZ - prev.2
        let jerk = sqrt(dx * dx + dy * dy + dz * dz)

        // High-pass deviation from slow resting gravity/baseline vector (works for both raw total accel & userAcceleration!)
        let rx = sample.userAccelX - rest.0
        let ry = sample.userAccelY - rest.1
        let rz = sample.userAccelZ - rest.2
        let deltaFromRest = sqrt(rx * rx + ry * ry + rz * rz)

        prevAccel = (sample.userAccelX, sample.userAccelY, sample.userAccelZ)
        prevTimestamp = t

        // Reject handheld sway, wrist tilting, panning, and shaking (both instantaneous & recent envelope!)
        if sample.angularSpeedRadPerSec > maxAllowedAngularSpeedRadPerSec
            || recentAngularSpeedEnvelope > maxRecentAngularSpeedRadPerSec {
            inImpulse = false
            firstKnockTime = nil
            quietGapSampleCount = 0
            baselineJerkEMA = min(1.0, baselineJerkEMA * 0.85 + jerk * 0.15)
            restAccelEMA = (
                rest.0 * 0.82 + sample.userAccelX * 0.18,
                rest.1 * 0.82 + sample.userAccelY * 0.18,
                rest.2 * 0.82 + sample.userAccelZ * 0.18
            )
            return false
        }

        if !inImpulse {
            let preKnockBaseline = baselineJerkEMA
            let dynamicThreshold = max(minJerkThresholdG, preKnockBaseline * minSpikeToBaselineRatio)

            if preKnockBaseline <= maxBaselineJerkG,
               jerk >= dynamicThreshold,
               deltaFromRest >= minPeakDeltaFromRestG {
                // If awaiting knock #2, require a genuine calm plateau between knock #1 and knock #2!
                if firstKnockTime != nil && quietGapSampleCount < minQuietGapSamples {
                    firstKnockTime = nil
                    quietGapSampleCount = 0
                    baselineJerkEMA = min(1.0, baselineJerkEMA * 0.85 + jerk * 0.15)
                    return false
                }
                inImpulse = true
                impulseStartTime = t
                preKnockAccel = rest
                impulsePeakDelta = deltaFromRest
                impulsePeakJerk = jerk
                return false
            }

            if firstKnockTime != nil {
                if jerk <= quietSettleJerkG && deltaFromRest <= minPeakDeltaFromRestG * 0.75 {
                    quietGapSampleCount += 1
                } else {
                    quietGapSampleCount = 0
                }
            }

            // Update slow ambient baseline & resting vector only outside candidate impulses
            baselineJerkEMA = baselineJerkEMA * 0.90 + min(jerk, 0.25) * 0.10
            restAccelEMA = (
                rest.0 * 0.88 + sample.userAccelX * 0.12,
                rest.1 * 0.88 + sample.userAccelY * 0.12,
                rest.2 * 0.88 + sample.userAccelZ * 0.12
            )
            return false
        } else {
            impulsePeakDelta = max(impulsePeakDelta, deltaFromRest)
            impulsePeakJerk = max(impulsePeakJerk, jerk)
            let elapsed = t - impulseStartTime

            if elapsed > maxImpulseDurationSeconds {
                // Too long -> sustained push/shake/walk step, NOT a crisp knock!
                inImpulse = false
                firstKnockTime = nil
                quietGapSampleCount = 0
                return false
            }

            // Settle once the crisp knock impulse decays cleanly AND snaps back near pre-knock resting vector
            let settleThreshold = max(quietSettleJerkG, impulsePeakJerk * 0.40)
            let sx = sample.userAccelX - preKnockAccel.0
            let sy = sample.userAccelY - preKnockAccel.1
            let sz = sample.userAccelZ - preKnockAccel.2
            let snapBackResidual = sqrt(sx * sx + sy * sy + sz * sz)
            let maxAllowedResidual = max(0.045, impulsePeakDelta * 0.48)

            if jerk <= settleThreshold && elapsed >= 0.010 && snapBackResidual <= maxAllowedResidual {
                inImpulse = false
                if let first = firstKnockTime {
                    let gap = impulseStartTime - first
                    if gap >= minInterKnockGapSeconds && gap <= maxInterKnockGapSeconds {
                        firstKnockTime = nil
                        quietGapSampleCount = 0
                        lastTriggerTime = t
                        return true
                    } else if gap > maxInterKnockGapSeconds {
                        firstKnockTime = impulseStartTime
                        quietGapSampleCount = 0
                    }
                } else {
                    firstKnockTime = impulseStartTime
                    quietGapSampleCount = 0
                }
            }
            return false
        }
    }
}

// MARK: - 2. 5-Gate Anti-Wind Double-Puff ("呼-呼") Audio Blow Wake Detector (Default OFF / Opt-In)

/// Lightweight pure-Swift DSP detector for intentional close-range double-puff breath ("呼-呼")
/// into the iPhone microphone while rejecting normal ambient air, AC breeze, outdoor wind gusts,
/// human speech, music, and brief claps/bumps.
///
/// 5 Anti-False-Trigger Gates (ALL must pass):
/// 1. Adaptive 2s ambient noise floor EMA: requires sudden `+16 dB` SNR jump above ambient floor.
/// 2. Extreme close-range diaphragm pressure: `peak >= -6.5 dBFS` and `rms >= -19.0 dBFS`.
/// 3. Sub-250 Hz breath turbulence dominance (`lowBandEnergyRatio >= 0.70`) + low zero-crossing rate (`zcr <= 0.14`).
/// 4. Intentional puff duration window (`120 ms ... 850 ms`) — rejects claps (<120 ms) and sustained wind gusts (>850 ms).
/// 5. Double-puff cadence: TWO clean intentional puffs separated by a quiet gap (`60 ms ... 950 ms`).
public struct BlowWakeDetector: Sendable {
    public var minSNRDB: Double = 16.0
    public var minPeakDBFS: Double = -6.5
    public var minRMSDBFS: Double = -19.0
    public var minLowBandRatio: Double = 0.70
    public var maxZeroCrossingRate: Double = 0.14
    public var minPuffDurationSeconds: TimeInterval = 0.12
    public var maxPuffDurationSeconds: TimeInterval = 0.85
    public var minInterPuffGapSeconds: TimeInterval = 0.06
    public var maxInterPuffGapSeconds: TimeInterval = 0.95
    public var cooldownSeconds: TimeInterval = 1.5

    private var ambientFloorDB: Double = -55.0
    private var hasSeededFloor: Bool = false
    private var lpState: Double = 0.0
    private var inPuff: Bool = false
    private var puffStartTime: TimeInterval = 0
    private var puffLastActiveTime: TimeInterval = 0
    private var puffQualifyingDuration: TimeInterval = 0
    private var firstPuffEndTime: TimeInterval?
    private var lastTriggerTime: TimeInterval = -.infinity

    public init() {}

    public mutating func reset() {
        ambientFloorDB = -55.0
        hasSeededFloor = false
        lpState = 0.0
        inPuff = false
        puffStartTime = 0
        puffLastActiveTime = 0
        puffQualifyingDuration = 0
        firstPuffEndTime = nil
    }

    /// Analyzes one PCM mono audio buffer (`[-1, 1]` float samples).
    /// Returns `true` strictly when a verified close-range double-puff completes.
    @discardableResult
    public mutating func ingest(samples: [Float], sampleRate: Double, timestamp: TimeInterval) -> Bool {
        guard !samples.isEmpty, sampleRate > 1000 else { return false }
        let blockDuration = Double(samples.count) / sampleRate

        if timestamp - lastTriggerTime < cooldownSeconds {
            return false
        }

        if let firstEnd = firstPuffEndTime, timestamp - firstEnd > maxInterPuffGapSeconds {
            firstPuffEndTime = nil
        }

        // 1-pole IIR low-pass filter at 250 Hz to separate breath turbulence (<250 Hz) from speech/noise (>300 Hz)
        let rc = 1.0 / (2.0 * Double.pi * 250.0)
        let dt = 1.0 / sampleRate
        let alpha = dt / (rc + dt)

        var sumSq = 0.0
        var lowSumSq = 0.0
        var peakAbs = 0.0
        var zeroCrossings = 0
        var prevSign = samples[0] >= 0

        for i in 0..<samples.count {
            let x = Double(samples[i])
            let ax = abs(x)
            if ax > peakAbs { peakAbs = ax }
            sumSq += x * x
            lpState += alpha * (x - lpState)
            lowSumSq += lpState * lpState
            let sign = x >= 0
            if i > 0 && sign != prevSign {
                zeroCrossings += 1
            }
            prevSign = sign
        }

        let n = Double(samples.count)
        let rms = sqrt(sumSq / n)
        let rmsDB = 20.0 * log10(max(rms, 1e-6))
        let peakDB = 20.0 * log10(max(peakAbs, 1e-6))
        let lowBandRatio = sumSq > 1e-12 ? min(1.0, lowSumSq / sumSq) : 0.0
        let zcr = Double(zeroCrossings) / max(1.0, n - 1.0)

        if !hasSeededFloor {
            ambientFloorDB = min(rmsDB, -24.0)
            hasSeededFloor = true
        }

        let snrDB = rmsDB - ambientFloorDB
        let isBlowFrame =
            snrDB >= minSNRDB
            && peakDB >= minPeakDBFS
            && rmsDB >= minRMSDBFS
            && lowBandRatio >= minLowBandRatio
            && zcr <= maxZeroCrossingRate

        if isBlowFrame {
            if !inPuff {
                inPuff = true
                puffStartTime = timestamp
                puffQualifyingDuration = blockDuration
            } else {
                puffQualifyingDuration += blockDuration
            }
            puffLastActiveTime = timestamp

            // Sustained wind gust (> maxPuffDurationSeconds) -> abort candidate & absorb into ambient floor!
            if (timestamp - puffStartTime) + blockDuration > maxPuffDurationSeconds {
                inPuff = false
                firstPuffEndTime = nil
                ambientFloorDB = ambientFloorDB * 0.85 + rmsDB * 0.15
            }
            return false
        } else {
            // Update slow ~2s ambient noise floor when not actively blowing
            let floorAlpha = min(0.25, blockDuration / 2.0)
            ambientFloorDB = ambientFloorDB * (1.0 - floorAlpha) + rmsDB * floorAlpha

            if inPuff {
                let puffDuration = max(puffQualifyingDuration, puffLastActiveTime - puffStartTime)
                inPuff = false
                puffQualifyingDuration = 0

                if puffDuration >= minPuffDurationSeconds && puffDuration <= maxPuffDurationSeconds {
                    if let firstEnd = firstPuffEndTime {
                        let gap = puffStartTime - firstEnd
                        if gap >= minInterPuffGapSeconds && gap <= maxInterPuffGapSeconds {
                            firstPuffEndTime = nil
                            lastTriggerTime = timestamp
                            return true
                        } else {
                            firstPuffEndTime = timestamp
                        }
                    } else {
                        firstPuffEndTime = timestamp
                    }
                } else {
                    // Too short (clap/bump) or too long (wind) -> discard
                    if puffDuration > maxPuffDurationSeconds {
                        firstPuffEndTime = nil
                    }
                }
            }
            return false
        }
    }
}

// MARK: - 3. Locked Dark-Screen Mode Policy (Slide-to-Unlock Anti-Accidental Wake)

/// Pure state & gesture policy for Locked Dark-Screen Mode ("鎖定暗屏模式 · 滑動解鎖").
/// Prevents accidental wake or accidental stop-recording from palm brushes, pocket touches,
/// gimbal clamp pressure, walking double-knocks, or wind puffs while keeping OLED at pure `#000000` LTPO 1Hz.
public enum DarkScreenWakeSource: Equatable, Sendable {
    case singleTap
    case doubleKnock
    case blowPuff
    case volumeButton
    case slideToUnlock
    case authenticatedMCP
    case biometricPrompt
}

public struct DarkScreenLockPolicy: Equatable, Sendable {
    /// Minimum normalized horizontal slide fraction (`0.0...1.0`) required to release the screen lock.
    public static let unlockThreshold: Double = 0.82

    /// Clamps raw drag translation against maximum track travel into `[0.0, 1.0]`.
    public static func normalizedProgress(translationX: Double, maxTravel: Double) -> Double {
        guard maxTravel > 1.0, translationX.isFinite else { return 0.0 }
        return min(max(translationX / maxTravel, 0.0), 1.0)
    }

    /// Returns `true` strictly when the user slides past `unlockThreshold` (`>= 82%`).
    public static func shouldUnlock(translationX: Double, maxTravel: Double) -> Bool {
        normalizedProgress(translationX: translationX, maxTravel: maxTravel) >= unlockThreshold
    }

    /// Returns whether a given wake/input source is permitted while dark screen is locked.
    public static func allowsWake(source: DarkScreenWakeSource, isLocked: Bool) -> Bool {
        if !isLocked { return true }
        switch source {
        case .slideToUnlock, .authenticatedMCP, .biometricPrompt:
            return true
        case .singleTap, .doubleKnock, .blowPuff, .volumeButton:
            return false
        }
    }
}

/// 5-minute progressive Always-On OLED display brightness backoff.
/// Entering pure `#000000` OLED blackout immediately cuts ~95% pixel power while keeping the
/// recording timer & hairline controls clearly legible, then gradually dims over 5 minutes to `0.03`.
public struct AlwaysOnBrightnessBackoff: Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        public let elapsedSeconds: TimeInterval
        public let maxBrightness: Double
        public let fadeDurationSeconds: TimeInterval

        public init(elapsedSeconds: TimeInterval, maxBrightness: Double, fadeDurationSeconds: TimeInterval) {
            self.elapsedSeconds = elapsedSeconds
            self.maxBrightness = maxBrightness
            self.fadeDurationSeconds = fadeDurationSeconds
        }
    }

    public static let totalBackoffSeconds: TimeInterval = 300

    /// Monotonic 5-minute backoff stages (`0s -> 1m -> 2.5m -> 5m`).
    public static let steps: [Step] = [
        Step(elapsedSeconds: 0, maxBrightness: 0.42, fadeDurationSeconds: 0.6),
        Step(elapsedSeconds: 60, maxBrightness: 0.28, fadeDurationSeconds: 2.0),
        Step(elapsedSeconds: 150, maxBrightness: 0.14, fadeDurationSeconds: 2.0),
        Step(elapsedSeconds: 300, maxBrightness: 0.03, fadeDurationSeconds: 2.5)
    ]

    /// Computes target screen brightness at `elapsedSeconds` since entering Always-On,
    /// never brightening above `baseBrightness`.
    public static func targetBrightness(elapsedSeconds: TimeInterval, baseBrightness: Double) -> Double {
        let clampedBase = min(max(baseBrightness.isFinite ? baseBrightness : 0.5, 0.02), 1.0)
        let elapsed = max(0, elapsedSeconds.isFinite ? elapsedSeconds : 0)
        var cap = steps[0].maxBrightness
        for step in steps where elapsed >= step.elapsedSeconds {
            cap = step.maxBrightness
        }
        return min(clampedBase, cap)
    }
}
