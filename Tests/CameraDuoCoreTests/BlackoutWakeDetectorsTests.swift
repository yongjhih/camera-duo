import CameraDuoCore
import Foundation
import XCTest

final class BlackoutWakeDetectorsTests: XCTestCase {

    // MARK: - 1. Double-Knock ("叩叩") Accelerometer Wake Detector

    func testDoubleKnockTriggersOnTwoCrispKnocksAndRejectsSingleKnock() {
        var detector = DoubleKnockWakeDetector()
        var t = 0.0
        var triggered = false

        // 0.3s quiet baseline
        for _ in 0..<30 {
            XCTAssertFalse(detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0)))
            t += 0.01
        }

        // Knock #1 (crisp 30ms Z-axis spike on phone back)
        XCTAssertFalse(detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0.04, userAccelY: 0.03, userAccelZ: 0.45)))
        t += 0.01
        XCTAssertFalse(detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0.01, userAccelY: 0.01, userAccelZ: 0.12)))
        t += 0.01
        XCTAssertFalse(detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0.0, userAccelY: 0.0, userAccelZ: 0.02)))
        t += 0.01

        // 0.20s quiet gap between knocks (total gap ~0.23s)
        for _ in 0..<20 {
            XCTAssertFalse(detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0, userAccelY: 0, userAccelZ: 0)))
            t += 0.01
        }

        // Knock #2 -> should trigger as soon as impulse settles!
        _ = detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0.02, userAccelY: 0.02, userAccelZ: 0.48))
        t += 0.01
        if detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0.0, userAccelY: 0.0, userAccelZ: 0.10)) {
            triggered = true
        }
        t += 0.01
        if detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0.0, userAccelY: 0.0, userAccelZ: 0.01)) {
            triggered = true
        }

        XCTAssertTrue(triggered, "Two crisp knocks 230ms apart must trigger AOD wake!")
    }

    func testDoubleKnockTriggersOnGentleSideRailXAxisTap() {
        var detector = DoubleKnockWakeDetector()
        var t = 0.0
        var triggered = false

        for _ in 0..<25 {
            XCTAssertFalse(detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0, userAccelY: -1.0, userAccelZ: 0)))
            t += 0.01
        }

        // Light fingertip tap #1 on titanium side rail (0.12G on X-axis + 1.0G resting gravity on Y!)
        _ = detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0.12, userAccelY: -1.0, userAccelZ: 0.0))
        t += 0.01
        _ = detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0.01, userAccelY: -1.0, userAccelZ: 0.0))
        t += 0.01
        _ = detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0.0, userAccelY: -1.0, userAccelZ: 0.0))
        t += 0.01

        for _ in 0..<22 {
            XCTAssertFalse(detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0, userAccelY: -1.0, userAccelZ: 0)))
            t += 0.01
        }

        // Light fingertip tap #2 (0.115G on X-axis!)
        _ = detector.ingest(KnockMotionSample(timestamp: t, userAccelX: -0.115, userAccelY: -1.0, userAccelZ: 0.0))
        t += 0.01
        if detector.ingest(KnockMotionSample(timestamp: t, userAccelX: -0.01, userAccelY: -1.0, userAccelZ: 0.0)) { triggered = true }
        t += 0.01
        if detector.ingest(KnockMotionSample(timestamp: t, userAccelX: 0.0, userAccelY: -1.0, userAccelZ: 0.0)) { triggered = true }

        XCTAssertTrue(triggered, "Light titanium side-rail double knock (0.115G X-axis with 1G gravity) must wake AOD blackout!")
    }

    func testDoubleKnockRejectsWalkingSwayAndHeavyShaking() {
        var detector = DoubleKnockWakeDetector()
        var t = 0.0

        // 2 seconds of smooth handheld walking sway (~2 Hz sinusoidal motion)
        for _ in 0..<200 {
            let sway = 0.28 * sin(2.0 * .pi * 2.0 * t)
            let sample = KnockMotionSample(
                timestamp: t,
                userAccelX: sway * 0.5,
                userAccelY: sway,
                userAccelZ: sway * 0.4,
                angularSpeedRadPerSec: 0.65
            )
            XCTAssertFalse(detector.ingest(sample), "Smooth walking motion must NEVER false-trigger knock wake!")
            t += 0.01
        }

        // 2 seconds of handheld wrist wobble / tilt with sinusoidal angular-speed zero-crossings + gravity shift!
        for _ in 0..<200 {
            let angle = 0.28 * sin(2.0 * .pi * 1.8 * t) // ~16 deg tilt wobble
            let angRate = abs(0.28 * 2.0 * .pi * 1.8 * cos(2.0 * .pi * 1.8 * t)) // drops to 0 at turning points!
            let sample = KnockMotionSample(
                timestamp: t,
                userAccelX: sin(angle) + 0.09 * sin(2.0 * .pi * 3.6 * t),
                userAccelY: -cos(angle),
                userAccelZ: 0.06 * cos(2.0 * .pi * 1.8 * t),
                angularSpeedRadPerSec: angRate
            )
            XCTAssertFalse(detector.ingest(sample), "Handheld wrist wobble & tilt zero-crossings must NEVER false-trigger knock wake!")
            t += 0.01
        }

        // 1 second of low-angular-rate bumpy handheld jostling without calm inter-knock plateaus
        for i in 0..<100 {
            let bump = (i % 8 < 4) ? 0.14 : -0.12
            let sample = KnockMotionSample(
                timestamp: t,
                userAccelX: bump,
                userAccelY: -1.0 + bump * 0.4,
                userAccelZ: bump * 0.5,
                angularSpeedRadPerSec: 0.35
            )
            XCTAssertFalse(detector.ingest(sample), "Continuous bumpy handheld jostling must NEVER false-trigger knock wake!")
            t += 0.01
        }

        // 1 second of aggressive shaking with high angular rate
        for i in 0..<100 {
            let spike = (i % 5 == 0) ? 0.6 : -0.5
            let sample = KnockMotionSample(
                timestamp: t,
                userAccelX: spike,
                userAccelY: -spike,
                userAccelZ: spike,
                angularSpeedRadPerSec: 2.2
            )
            XCTAssertFalse(detector.ingest(sample), "Heavy shaking must NEVER false-trigger knock wake!")
            t += 0.01
        }
    }

    // MARK: - 2. 5-Gate Anti-Wind Double-Puff ("呼-呼") Audio Blow Detector

    private func makeToneBlock(frequencyHz: Double, amplitude: Double, sampleRate: Double = 48_000, count: Int = 1024, startPhase: Double = 0) -> [Float] {
        (0..<count).map { i in
            let t = Double(i) / sampleRate
            return Float(amplitude * sin(2.0 * .pi * frequencyHz * t + startPhase))
        }
    }

    func testBlowDetectorTriggersOnDoubleCloseRangePuffAndRejectsWindSpeechAndClaps() {
        var detector = BlowWakeDetector()
        let sr = 48_000.0
        let blockLen = 1024
        let dt = Double(blockLen) / sr
        var t = 0.0

        // 1) Quiet ambient room (-55 dBFS) for 0.5s
        let quiet = makeToneBlock(frequencyHz: 1000, amplitude: 0.0018, sampleRate: sr, count: blockLen)
        for _ in 0..<24 {
            XCTAssertFalse(detector.ingest(samples: quiet, sampleRate: sr, timestamp: t))
            t += dt
        }

        // 2) Normal ambient air / AC breeze (-26 dBFS low rumble for 1.0s) -> MUST reject!
        let breeze = makeToneBlock(frequencyHz: 90, amplitude: 0.05, sampleRate: sr, count: blockLen)
        for _ in 0..<48 {
            XCTAssertFalse(detector.ingest(samples: breeze, sampleRate: sr, timestamp: t), "Normal ambient air/breeze must NEVER wake screen!")
            t += dt
        }

        // 3) Loud human speech (900 Hz mid-band voice at -4 dBFS) -> MUST reject (lowBandRatio too low & ZCR too high)!
        let speech = makeToneBlock(frequencyHz: 900, amplitude: 0.70, sampleRate: sr, count: blockLen)
        for _ in 0..<20 {
            XCTAssertFalse(detector.ingest(samples: speech, sampleRate: sr, timestamp: t), "Loud human speech must NEVER wake screen!")
            t += dt
        }
        // Settle back to quiet room
        for _ in 0..<60 {
            XCTAssertFalse(detector.ingest(samples: quiet, sampleRate: sr, timestamp: t))
            t += dt
        }

        // 4) Sustained outdoor wind gust (1.3s continuous strong low-frequency pressure) -> MUST reject (> maxPuffDuration)!
        let closePuff = makeToneBlock(frequencyHz: 85, amplitude: 0.72, sampleRate: sr, count: blockLen)
        for _ in 0..<65 {
            XCTAssertFalse(detector.ingest(samples: closePuff, sampleRate: sr, timestamp: t), "Sustained outdoor wind gust must NEVER wake screen!")
            t += dt
        }
        // Settle quiet 2.5s so ambient floor recovers
        for _ in 0..<120 {
            XCTAssertFalse(detector.ingest(samples: quiet, sampleRate: sr, timestamp: t))
            t += dt
        }

        // 5) Brief clap (40ms) -> MUST reject (< minPuffDuration)!
        for _ in 0..<2 {
            XCTAssertFalse(detector.ingest(samples: closePuff, sampleRate: sr, timestamp: t))
            t += dt
        }
        for _ in 0..<10 {
            XCTAssertFalse(detector.ingest(samples: quiet, sampleRate: sr, timestamp: t))
            t += dt
        }

        // 6) Intentional close-range DOUBLE PUFF ("呼-呼": 250ms puff + 180ms gap + 250ms puff) -> MUST wake!
        var woke = false
        for _ in 0..<12 { // ~256ms puff #1
            XCTAssertFalse(detector.ingest(samples: closePuff, sampleRate: sr, timestamp: t))
            t += dt
        }
        for _ in 0..<9 { // ~192ms quiet gap
            XCTAssertFalse(detector.ingest(samples: quiet, sampleRate: sr, timestamp: t))
            t += dt
        }
        for _ in 0..<12 { // ~256ms puff #2
            if detector.ingest(samples: closePuff, sampleRate: sr, timestamp: t) { woke = true }
            t += dt
        }
        for _ in 0..<3 { // release edge completes puff #2
            if detector.ingest(samples: quiet, sampleRate: sr, timestamp: t) { woke = true }
            t += dt
        }
        XCTAssertTrue(woke, "Intentional close-range double puff ('呼-呼') must wake AOD blackout!")
    }

    // MARK: - 3. Locked Dark-Screen Mode (Slide-to-Unlock Policy)

    func testDarkScreenLockPolicyRequiresSlidePastThresholdAndBlocksAccidentalWakeSources() {
        XCTAssertFalse(DarkScreenLockPolicy.allowsWake(source: .singleTap, isLocked: true))
        XCTAssertFalse(DarkScreenLockPolicy.allowsWake(source: .doubleKnock, isLocked: true))
        XCTAssertFalse(DarkScreenLockPolicy.allowsWake(source: .blowPuff, isLocked: true))
        XCTAssertFalse(DarkScreenLockPolicy.allowsWake(source: .volumeButton, isLocked: true))
        XCTAssertTrue(DarkScreenLockPolicy.allowsWake(source: .slideToUnlock, isLocked: true))
        XCTAssertTrue(DarkScreenLockPolicy.allowsWake(source: .authenticatedMCP, isLocked: true))
        XCTAssertTrue(DarkScreenLockPolicy.allowsWake(source: .biometricPrompt, isLocked: true))

        XCTAssertTrue(DarkScreenLockPolicy.allowsWake(source: .singleTap, isLocked: false))
        XCTAssertTrue(DarkScreenLockPolicy.allowsWake(source: .doubleKnock, isLocked: false))
        XCTAssertTrue(DarkScreenLockPolicy.allowsWake(source: .volumeButton, isLocked: false))

        XCTAssertEqual(DarkScreenLockPolicy.normalizedProgress(translationX: -20, maxTravel: 200), 0.0, accuracy: 0.0001)
        XCTAssertEqual(DarkScreenLockPolicy.normalizedProgress(translationX: 100, maxTravel: 200), 0.5, accuracy: 0.0001)
        XCTAssertEqual(DarkScreenLockPolicy.normalizedProgress(translationX: 280, maxTravel: 200), 1.0, accuracy: 0.0001)
        XCTAssertFalse(DarkScreenLockPolicy.shouldUnlock(translationX: 160, maxTravel: 200), "80% partial drag must spring back and stay locked")
        XCTAssertTrue(DarkScreenLockPolicy.shouldUnlock(translationX: 164, maxTravel: 200), "82% full drag must release dark-screen lock")
        XCTAssertFalse(DarkScreenLockPolicy.shouldUnlock(translationX: .nan, maxTravel: 200))
    }

    // MARK: - 4. Always-On 5-Minute Brightness Backoff

    func testAlwaysOnBrightnessBackoffDimsProgressivelyOverFiveMinutesWithoutBrightening() {
        XCTAssertEqual(AlwaysOnBrightnessBackoff.totalBackoffSeconds, 300)

        // Full daylight base (1.0): starts readable (0.42) instead of immediately slamming to 0.02,
        // then steps monotonically down over 5 minutes to 0.03!
        let t0 = AlwaysOnBrightnessBackoff.targetBrightness(elapsedSeconds: 0, baseBrightness: 1.0)
        let t60 = AlwaysOnBrightnessBackoff.targetBrightness(elapsedSeconds: 60, baseBrightness: 1.0)
        let t150 = AlwaysOnBrightnessBackoff.targetBrightness(elapsedSeconds: 150, baseBrightness: 1.0)
        let t300 = AlwaysOnBrightnessBackoff.targetBrightness(elapsedSeconds: 300, baseBrightness: 1.0)
        XCTAssertEqual(t0, 0.42, accuracy: 0.001)
        XCTAssertEqual(t60, 0.28, accuracy: 0.001)
        XCTAssertEqual(t150, 0.14, accuracy: 0.001)
        XCTAssertEqual(t300, 0.03, accuracy: 0.001)
        XCTAssertGreaterThan(t0, t60)
        XCTAssertGreaterThan(t60, t150)
        XCTAssertGreaterThan(t150, t300)

        // Low dark-room base (0.20): NEVER brightens above 0.20, still dims to 0.14 at 2.5m and 0.03 at 5m!
        XCTAssertEqual(AlwaysOnBrightnessBackoff.targetBrightness(elapsedSeconds: 0, baseBrightness: 0.20), 0.20, accuracy: 0.001)
        XCTAssertEqual(AlwaysOnBrightnessBackoff.targetBrightness(elapsedSeconds: 60, baseBrightness: 0.20), 0.20, accuracy: 0.001)
        XCTAssertEqual(AlwaysOnBrightnessBackoff.targetBrightness(elapsedSeconds: 150, baseBrightness: 0.20), 0.14, accuracy: 0.001)
        XCTAssertEqual(AlwaysOnBrightnessBackoff.targetBrightness(elapsedSeconds: 300, baseBrightness: 0.20), 0.03, accuracy: 0.001)
    }
}
