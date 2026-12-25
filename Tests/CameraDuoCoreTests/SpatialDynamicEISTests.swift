import XCTest
@testable import CameraDuoCore

final class SpatialDynamicEISTests: XCTestCase {

    func testGyroQuaternionSLERPAndEulerRoundTrip() {
        let q0 = GyroQuaternion.identity
        let q1 = GyroQuaternion.fromEuler(roll: 0.2, pitch: -0.1, yaw: 0.15)
        let mid = q0.slerp(to: q1, t: 0.5)
        let euler = mid.toEulerRollPitchYaw()

        XCTAssertEqual(euler.roll, 0.1, accuracy: 0.015)
        XCTAssertEqual(euler.pitch, -0.05, accuracy: 0.015)
        XCTAssertEqual(euler.yaw, 0.075, accuracy: 0.015)

        // Hemisphere antipodal invariance: SLERP to -q1 must take the shortest path!
        let negated = GyroQuaternion(x: -q1.x, y: -q1.y, z: -q1.z, w: -q1.w)
        let midNeg = q0.slerp(to: negated, t: 0.5)
        let dot = abs(mid.x * midNeg.x + mid.y * midNeg.y + mid.z * midNeg.z + mid.w * midNeg.w)
        XCTAssertEqual(dot, 1.0, accuracy: 1e-6)
    }

    func testPTSSLERPInterpolationFrom100HzRingBuffer() {
        var controller = SpatialDynamicEISController()
        let qA = GyroQuaternion.fromEuler(roll: 0.0, pitch: 0.0, yaw: 0.0)
        let qB = GyroQuaternion.fromEuler(roll: 0.10, pitch: 0.0, yaw: 0.0)

        controller.ingest(GyroMotionSample(timestamp: 1.00, attitude: qA, rotationRateX: 0, rotationRateY: 0, rotationRateZ: 0))
        controller.ingest(GyroMotionSample(timestamp: 1.01, attitude: qB, rotationRateX: 0, rotationRateY: 0, rotationRateZ: 1.0))

        let interp = controller.interpolatedSample(atPTS: 1.005)
        XCTAssertNotNil(interp)
        XCTAssertEqual(interp!.attitude.toEulerRollPitchYaw().roll, 0.05, accuracy: 0.005)
        XCTAssertEqual(interp!.rotationRateZ, 0.5, accuracy: 1e-6)
    }

    func testDockedSteadyVsHandheldVsHeavyShakeHardCeiling14Percent() {
        var controller = SpatialDynamicEISController(initialScale: 1.03)
        var t = 0.0

        // 1. Docked steady -> remains near 3% (1.03x)
        var dockedOut = DynamicEISFrameOutput.neutral
        for _ in 0..<45 {
            t += 0.01
            controller.ingest(GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 0.01, rotationRateY: 0.01, rotationRateZ: 0.01))
            dockedOut = controller.evaluateFrame(pts: t, isDocked: true, dockKitCommandedSpeedDegPerSec: 4.0)
        }
        XCTAssertEqual(dockedOut.cropScale, 1.03, accuracy: 0.01)
        XCTAssertFalse(dockedOut.isHighShakeWarning)

        // 2. Handheld heavy shake -> attacks quickly toward <= 1.14x hard cap & raises shake notice
        var shakeOut = dockedOut
        for i in 0..<40 {
            t += 0.01
            let tremor = sin(Double(i) * 0.8) * 0.06
            let q = GyroQuaternion.fromEuler(roll: tremor, pitch: tremor * 0.5, yaw: -tremor * 0.5)
            controller.ingest(GyroMotionSample(timestamp: t, attitude: q, rotationRateX: 1.8, rotationRateY: 1.5, rotationRateZ: 1.2))
            shakeOut = controller.evaluateFrame(pts: t, isDocked: false)
        }
        XCTAssertGreaterThan(shakeOut.cropScale, 1.11, "Fast attack must expand crop rapidly under heavy tremor")
        XCTAssertLessThanOrEqual(shakeOut.cropScale, SpatialDynamicEISController.maxEISCropScale + 1e-9, "Must NEVER exceed 14% hard ceiling")
        XCTAssertTrue(shakeOut.isHighShakeWarning)

        // Zero-black-border guarantee: compensation shifts & roll strictly stay inside active crop margin
        let maxMargin = 1.0 - (1.0 / shakeOut.cropScale)
        XCTAssertLessThanOrEqual(abs(shakeOut.compShiftX), maxMargin)
        XCTAssertLessThanOrEqual(abs(shakeOut.compShiftY), maxMargin)
        XCTAssertLessThanOrEqual(abs(shakeOut.compRollRadians), 0.061)
    }

    func testAsymmetricFastAttackAndSlowAntiBreathingRelease() {
        var controller = SpatialDynamicEISController(initialScale: 1.03)
        var t = 0.0

        // Smooth S-curve attack over 0.35s of sudden shake
        for _ in 0..<35 {
            t += 0.01
            controller.ingest(GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 2.0, rotationRateY: 1.5, rotationRateZ: 1.0))
            _ = controller.evaluateFrame(pts: t, isDocked: false)
        }
        let peakScale = controller.evaluateFrame(pts: t, isDocked: false).cropScale
        XCTAssertGreaterThan(peakScale, 1.11)

        // Immediately stop shaking; check scale after 0.25s (must release SLOWLY to avoid Vision Pro 3D zoom-breathing!)
        var afterQuarterSec = peakScale
        for _ in 0..<25 {
            t += 0.01
            controller.ingest(GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 0, rotationRateY: 0, rotationRateZ: 0))
            afterQuarterSec = controller.evaluateFrame(pts: t, isDocked: true).cropScale
        }
        let dropIn250ms = peakScale - afterQuarterSec
        XCTAssertLessThan(dropIn250ms, 0.025, "Release must glide slowly (~2.0s tau) to prevent 3D zoom breathing")

        // After 5 seconds steady docked, should gracefully settle back toward 1.03x
        var settled = afterQuarterSec
        for _ in 0..<500 {
            t += 0.01
            controller.ingest(GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 0, rotationRateY: 0, rotationRateZ: 0))
            settled = controller.evaluateFrame(pts: t, isDocked: true).cropScale
        }
        XCTAssertEqual(settled, 1.03, accuracy: 0.015)
    }

    func testSharedSpatialCropBudgetPoolProtectsUltraWideRightEye() {
        // 1. Handheld default (.handheldSafe): Auto-Zoom is hard-locked to 1.0x!
        let handheldSafe = DynamicEISFrameOutput(
            policy: .handheldSafe,
            cropScale: 1.10,
            compRollRadians: 0,
            compShiftX: 0,
            compShiftY: 0,
            rmsAngularSpeedRadPerSec: 0.2,
            isHighShakeWarning: false
        )
        XCTAssertEqual(handheldSafe.remainingSpatialAutoZoomCap(is4KMode: true), 1.0, accuracy: 1e-9)
        XCTAssertEqual(handheldSafe.remainingSpatialAutoZoomCap(is4KMode: false), 1.0, accuracy: 1e-9)

        // 2. DockKit connected (.dockedPro): 4K capped <= 1.05x, 1080p capped <= 1.10x within 1.15x pool
        let dockedSteady = DynamicEISFrameOutput(
            policy: .dockedPro,
            cropScale: 1.03,
            compRollRadians: 0,
            compShiftX: 0,
            compShiftY: 0,
            rmsAngularSpeedRadPerSec: 0.02,
            isHighShakeWarning: false
        )
        XCTAssertEqual(dockedSteady.remainingSpatialAutoZoomCap(is4KMode: true), 1.05, accuracy: 1e-6)
        XCTAssertEqual(dockedSteady.remainingSpatialAutoZoomCap(is4KMode: false), 1.10, accuracy: 1e-6)

        // 3. Heavy EIS at 1.14x leaves virtually zero Auto-Zoom headroom (<= 1.01x)
        let heavyEIS = DynamicEISFrameOutput(
            policy: .dockedPro,
            cropScale: 1.14,
            compRollRadians: 0,
            compShiftX: 0,
            compShiftY: 0,
            rmsAngularSpeedRadPerSec: 1.3,
            isHighShakeWarning: false
        )
        XCTAssertLessThanOrEqual(heavyEIS.remainingSpatialAutoZoomCap(is4KMode: true), 1.01)
        XCTAssertLessThanOrEqual(heavyEIS.remainingSpatialAutoZoomCap(is4KMode: false), 1.01)
    }

    func testAutoTripodStillnessDetectionAndSmoothMidRecordingUndockTransition() {
        // Default undocked starts conservatively as .handheldSafe (10% margin, Auto-Zoom 1.0x)
        var controller = SpatialDynamicEISController()
        var t = 0.0
        var out = DynamicEISFrameOutput.neutral

        // Still for 1.0s (< 2.0s threshold) -> MUST remain .handheldSafe!
        for _ in 0..<100 {
            t += 0.01
            controller.ingest(GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 0.002, rotationRateY: 0.001, rotationRateZ: 0.002))
            out = controller.evaluateFrame(pts: t, isDocked: false)
        }
        XCTAssertEqual(out.policy, .handheldSafe)
        XCTAssertEqual(out.cropScale, 1.10, accuracy: 0.01)
        XCTAssertEqual(out.remainingSpatialAutoZoomCap(is4KMode: true), 1.0, accuracy: 1e-6)

        // Sustained stillness for another 1.5s (total 2.5s >= 2.0s) -> automatically detects .staticTripodDetected!
        for _ in 0..<150 {
            t += 0.01
            controller.ingest(GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 0.002, rotationRateY: 0.001, rotationRateZ: 0.002))
            out = controller.evaluateFrame(pts: t, isDocked: false)
        }
        XCTAssertEqual(out.policy, .staticTripodDetected)
        XCTAssertGreaterThan(out.remainingSpatialAutoZoomCap(is4KMode: true), 1.0)

        // Over the next 4s still on tripod, EIS crop glides slowly down toward 4% (1.04x)
        for _ in 0..<400 {
            t += 0.01
            controller.ingest(GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 0.001, rotationRateY: 0.001, rotationRateZ: 0.001))
            out = controller.evaluateFrame(pts: t, isDocked: false)
        }
        XCTAssertEqual(out.cropScale, 1.04, accuracy: 0.015)

        // Pick up phone off tripod -> immediately switches back to .handheldSafe & attacks smoothly toward 1.10x
        var maxStep = 0.0
        var prevScale = out.cropScale
        for _ in 0..<40 {
            t += 0.01
            controller.ingest(GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 0.25, rotationRateY: 0.20, rotationRateZ: 0.15))
            out = controller.evaluateFrame(pts: t, isDocked: false)
            maxStep = max(maxStep, abs(out.cropScale - prevScale))
            prevScale = out.cropScale
        }
        XCTAssertEqual(out.policy, .handheldSafe)
        XCTAssertGreaterThan(out.cropScale, 1.09)
        XCTAssertLessThan(maxStep, 0.008, "2nd-order S-curve transition from tripod/docked to handheld must glide smoothly without jumps!")

        // Mid-recording DockKit undock (1.03x -> 1.10x) must ALSO ramp smoothly over ~350ms with C1 continuous velocity!
        controller.reset(isDocked: true)
        t = 10.0
        controller.ingest(GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 0.01, rotationRateY: 0.01, rotationRateZ: 0.01))
        var dockedScale = controller.evaluateFrame(pts: t, isDocked: true).cropScale
        XCTAssertEqual(dockedScale, 1.03, accuracy: 0.005)

        var maxUndockStep = 0.0
        for _ in 0..<35 { // 350ms at 100Hz
            t += 0.01
            controller.ingest(GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 0.12, rotationRateY: 0.10, rotationRateZ: 0.08))
            let next = controller.evaluateFrame(pts: t, isDocked: false)
            maxUndockStep = max(maxUndockStep, abs(next.cropScale - dockedScale))
            dockedScale = next.cropScale
        }
        XCTAssertGreaterThan(dockedScale, 1.08, "Undock should smoothly reach conservative handheld margin within ~350ms")
        XCTAssertLessThan(maxUndockStep, 0.006, "Mid-recording undock must NOT jump discontinuously in Vision Pro")
    }

    func testManualZoomInRedundancyIsHarvestedForFreeStabilization() {
        // 1. At 1.0x handheld (needs 1.10x EIS): must auto-zoom-in to 1.10x
        let noManualZoom = SpatialZoomStabilizationSplit.resolve(userZoomFactor: 1.0, requiredEISScale: 1.10)
        XCTAssertEqual(noManualZoom.effectiveOutputZoom, 1.10, accuracy: 1e-6)
        XCTAssertEqual(noManualZoom.hardwareSensorZoom, 1.0, accuracy: 1e-6)
        XCTAssertEqual(noManualZoom.extraZoomAddedForEIS, 1.10, accuracy: 1e-6)
        XCTAssertEqual(noManualZoom.harvestedZoomMarginRatio, 0.0, accuracy: 1e-6)

        // 2. Partial manual zoom 1.05x handheld (needs 1.10x EIS): harvests 50% from user zoom first
        let partialZoom = SpatialZoomStabilizationSplit.resolve(userZoomFactor: 1.05, requiredEISScale: 1.10)
        XCTAssertEqual(partialZoom.effectiveOutputZoom, 1.10, accuracy: 1e-6)
        XCTAssertEqual(partialZoom.hardwareSensorZoom, 1.0, accuracy: 1e-6)
        XCTAssertEqual(partialZoom.harvestedZoomMarginRatio, 0.50, accuracy: 1e-4)

        // 3. Manual zoom 1.50x handheld (needs 1.10x EIS): 100% FREE EIS! Zero extra zoom-in beyond 1.50x!
        let zoomedIn = SpatialZoomStabilizationSplit.resolve(userZoomFactor: 1.50, requiredEISScale: 1.10)
        XCTAssertEqual(zoomedIn.effectiveOutputZoom, 1.50, accuracy: 1e-6)
        XCTAssertEqual(zoomedIn.hardwareSensorZoom, 1.50 / 1.10, accuracy: 1e-6)
        XCTAssertEqual(zoomedIn.extraZoomAddedForEIS, 1.0, accuracy: 1e-6)
        XCTAssertEqual(zoomedIn.harvestedZoomMarginRatio, 1.0, accuracy: 1e-6)

        // 4. Controller harvests manual 2.0x zoom under heavy handheld shake up to 1.18x EIS with ZERO extra crop!
        var controller = SpatialDynamicEISController()
        var t = 0.0
        var out = DynamicEISFrameOutput.neutral
        for _ in 0..<50 {
            t += 0.01
            controller.ingest(GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 2.2, rotationRateY: 1.8, rotationRateZ: 1.5))
            out = controller.evaluateFrame(pts: t, isDocked: false, userZoomFactor: 2.0)
        }
        XCTAssertTrue(out.isUsingHarvestedUserZoomMargin)
        XCTAssertGreaterThan(out.cropScale, 1.14, "Manual 2x zoom allows harvesting up to 18% margin under heavy shake")
        XCTAssertLessThanOrEqual(out.cropScale, 1.18 + 1e-9)
        XCTAssertEqual(out.zoomSplit.effectiveOutputZoom, 2.0, accuracy: 1e-6)
        XCTAssertEqual(out.zoomSplit.extraZoomAddedForEIS, 1.0, accuracy: 1e-6)
    }

    func testSpatialDockKitVelocityDamperCapsAccelerationAndBrakesInstantly() {
        var damper = SpatialDockKitVelocityDamper()
        // Spatial 3D caps acceleration at 95 deg/s^2 -> in 0.1s max step is 9.5 deg/s
        _ = damper.step(targetYawDegPerSec: 0, targetPitchDegPerSec: 0, isSpatial3D: true, timestamp: 1.0)
        let step3D = damper.step(targetYawDegPerSec: 58.0, targetPitchDegPerSec: -40.0, isSpatial3D: true, timestamp: 1.1)
        XCTAssertEqual(step3D.yawDegPerSec, 9.5, accuracy: 0.5)
        XCTAssertEqual(step3D.pitchDegPerSec, -9.5, accuracy: 0.5)

        // Instant 0ms brake on occlusion/drop
        damper.resetToZero()
        XCTAssertEqual(damper.currentYawDegPerSec, 0.0)
        XCTAssertEqual(damper.currentPitchDegPerSec, 0.0)

        // 2D mode allows faster 240 deg/s^2 ramp -> in 0.1s step is 24 deg/s
        _ = damper.step(targetYawDegPerSec: 0, targetPitchDegPerSec: 0, isSpatial3D: false, timestamp: 2.0)
        let step2D = damper.step(targetYawDegPerSec: 58.0, targetPitchDegPerSec: 0.0, isSpatial3D: false, timestamp: 2.1)
        XCTAssertEqual(step2D.yawDegPerSec, 24.0, accuracy: 0.5)
    }

    func testSpatialSafetyMonitorLowLightSustainCloseSubjectAnd2DSilence() {
        var monitor = SpatialSafetyMonitor()
        let calmEIS = DynamicEISFrameOutput.neutral

        // Ultra-Wide ISO > 1000 for < 2.0s must NOT trigger immediately (debounce noise)
        let alerts0 = monitor.evaluate(isSpatial3D: true, isHDR: true, ultraWideISO: 1250, trackedSubjectBox: nil, eisOutput: calmEIS, now: 10.0)
        XCTAssertTrue(alerts0.isEmpty)

        let alerts1 = monitor.evaluate(isSpatial3D: true, isHDR: true, ultraWideISO: 1300, trackedSubjectBox: nil, eisOutput: calmEIS, now: 11.5)
        XCTAssertTrue(alerts1.isEmpty)

        // Sustained >= 2.0s -> triggers low-light binocular rivalry notice
        let alerts2 = monitor.evaluate(isSpatial3D: true, isHDR: true, ultraWideISO: 1320, trackedSubjectBox: nil, eisOutput: calmEIS, now: 12.1)
        XCTAssertEqual(alerts2, [.lowLightBinocularRivalry(ultraWideISO: 1320)])
        XCTAssertFalse(alerts2[0].localizedBanner(for: .zhHant).isEmpty)
        XCTAssertFalse(alerts2[0].localizedBanner(for: .en).isEmpty)

        // Oversized tracked subject (< 0.8m) + heavy shake in Spatial 3D -> raises close & shake alerts
        let closeBox = NormalizedRect(x: 0.15, y: 0.10, width: 0.65, height: 0.78)
        let highShake = DynamicEISFrameOutput(cropScale: 1.12, compRollRadians: 0, compShiftX: 0, compShiftY: 0, rmsAngularSpeedRadPerSec: 1.1, isHighShakeWarning: true)
        let alerts3 = monitor.evaluate(isSpatial3D: true, isHDR: false, ultraWideISO: 1600, trackedSubjectBox: closeBox, eisOutput: highShake, now: 13.0)
        XCTAssertTrue(alerts3.contains(.subjectTooClose))
        XCTAssertTrue(alerts3.contains(.handheldHighShake(eisPercent: 12)))
        // SDR mode does not warn about HDR binocular rivalry
        XCTAssertFalse(alerts3.contains { if case .lowLightBinocularRivalry = $0 { return true }; return false })

        // Standard 2D Portrait mode -> silent
        let alerts2D = monitor.evaluate(isSpatial3D: false, isHDR: true, ultraWideISO: 2000, trackedSubjectBox: closeBox, eisOutput: highShake, now: 16.0)
        XCTAssertTrue(alerts2D.isEmpty)
    }

    func testThermalBitrateGuardPreserves4KResolutionWhileCuttingBitrate() {
        XCTAssertEqual(ThermalBitrateGuard.adjustedBitrateMbps(baseMbps: 60, thermalLevel: .nominal), 60)
        XCTAssertEqual(ThermalBitrateGuard.adjustedBitrateMbps(baseMbps: 60, thermalLevel: .fair), 60)
        XCTAssertEqual(ThermalBitrateGuard.adjustedBitrateMbps(baseMbps: 60, thermalLevel: .serious), 39)
        XCTAssertEqual(ThermalBitrateGuard.adjustedBitrateMbps(baseMbps: 60, thermalLevel: .critical), 30)
        // Minimum floor of 12 Mbps even from low base bitrate
        XCTAssertEqual(ThermalBitrateGuard.adjustedBitrateMbps(baseMbps: 16, thermalLevel: .critical), 12)
    }

    func testStereoRectifyUniformsCarryStereoLockedEISFields() {
        let eis = DynamicEISFrameOutput(
            cropScale: 1.08,
            compRollRadians: 0.02,
            compShiftX: -0.015,
            compShiftY: 0.01,
            rmsAngularSpeedRadPerSec: 0.4,
            isHighShakeWarning: false
        )
        let uniforms = StereoCalibrationProfile.iPhone15ProDefault.makeShaderUniforms(previewMode: .sideBySide, eisOutput: eis)
        XCTAssertEqual(uniforms.eisScale, 1.08, accuracy: 1e-5)
        XCTAssertEqual(uniforms.eisCosRoll, Float(cos(0.02)), accuracy: 1e-5)
        XCTAssertEqual(uniforms.eisSinRoll, Float(sin(0.02)), accuracy: 1e-5)
        XCTAssertEqual(uniforms.eisShiftX, -0.015, accuracy: 1e-5)
        XCTAssertEqual(uniforms.eisShiftY, 0.01, accuracy: 1e-5)

        // Manual zoom-in harvested 18% EIS must pass through unclipped (NOT clamped to 1.14!)
        let harvestedEIS = DynamicEISFrameOutput(
            policy: .handheldSafe,
            cropScale: 1.18,
            compRollRadians: 0.0,
            compShiftX: 0.0,
            compShiftY: 0.0,
            rmsAngularSpeedRadPerSec: 1.5,
            isHighShakeWarning: true
        )
        let harvestedUniforms = StereoCalibrationProfile.iPhone15ProDefault.makeShaderUniforms(eisOutput: harvestedEIS)
        XCTAssertEqual(harvestedUniforms.eisScale, 1.18, accuracy: 1e-5)
    }

    func testDockedProEISNeverExceeds5PercentCeiling() {
        var controller = SpatialDynamicEISController(initialScale: 1.03)
        var t = 0.0
        var out = DynamicEISFrameOutput.neutral
        for _ in 0..<80 {
            t += 0.01
            controller.ingest(GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 1.5, rotationRateY: 1.2, rotationRateZ: 0.8))
            out = controller.evaluateFrame(pts: t, isDocked: true, dockKitCommandedSpeedDegPerSec: 45.0)
        }
        XCTAssertEqual(out.policy, .dockedPro)
        XCTAssertLessThanOrEqual(out.cropScale, 1.05 + 1e-6, "DockKit Pro EIS must stay strictly <= 5% (1.05x) to preserve 4K pixels")
    }

    func testLandscapeGyroAxisMappingCancelsHorizontalAndVerticalShake() {
        // Pure horizontal pan in landscapeLeft == rotation around CoreMotion device X (pitch)
        let panEuler = (roll: 0.0, pitch: 0.04, yaw: 0.0)
        let leftMap = SpatialDynamicEISController.mapDeviceResidualToSensorAxes(euler: panEuler, orientation: .landscapeLeft)
        XCTAssertEqual(leftMap.sensorYaw, 0.04, accuracy: 1e-9)
        XCTAssertEqual(leftMap.sensorPitch, 0.0, accuracy: 1e-9)

        // LandscapeRight (180° rotated) flips X/Y signs while keeping Z roll invariant
        let rightMap = SpatialDynamicEISController.mapDeviceResidualToSensorAxes(euler: (roll: 0.03, pitch: 0.04, yaw: 0.02), orientation: .landscapeRight)
        XCTAssertEqual(rightMap.sensorYaw, -0.04, accuracy: 1e-9)
        XCTAssertEqual(rightMap.sensorPitch, 0.02, accuracy: 1e-9)
        XCTAssertEqual(rightMap.sensorRoll, 0.03, accuracy: 1e-9)

        // Verify evaluateFrame produces opposite-sign shift to cancel positive sensorYaw tremor
        var controller = SpatialDynamicEISController()
        controller.ingest(GyroMotionSample(timestamp: 0.0, attitude: .identity, rotationRateX: 0, rotationRateY: 0, rotationRateZ: 0))
        _ = controller.evaluateFrame(pts: 0.0, isDocked: false, orientation: .landscapeLeft)

        let shakenQ = GyroQuaternion.fromEuler(roll: 0.02, pitch: 0.05, yaw: -0.03)
        controller.ingest(GyroMotionSample(timestamp: 0.01, attitude: shakenQ, rotationRateX: 1.0, rotationRateY: 0.6, rotationRateZ: 0.4))
        let out = controller.evaluateFrame(pts: 0.01, isDocked: false, orientation: .landscapeLeft)
        XCTAssertLessThan(out.compShiftX, 0.0, "Positive landscapeLeft horizontal pan must produce negative compShiftX to cancel leftward scene shift")
        XCTAssertLessThan(out.compShiftY, 0.0, "Positive vertical tilt must produce negative compShiftY")
        XCTAssertLessThan(out.compRollRadians, 0.0, "Positive roll must produce negative compRollRadians")
    }

    func testGentleHandheldSwayProducesZeroCropTwitchAndSoftKneeBoundary() {
        var controller = SpatialDynamicEISController(initialScale: 1.10)
        var t = 0.0
        var prevScale = 1.10
        var maxScaleDelta = 0.0
        var maxShiftDelta = 0.0
        var prevShiftX = 0.0

        // Gentle handheld sway (~0.18 rad/s) for 2 seconds at 100Hz: cropScale must stay silky flat (zero twitch!)
        for i in 0..<200 {
            t += 0.01
            let sway = 0.018 * sin(Double(i) * 0.08)
            let rate = 0.14 * cos(Double(i) * 0.08)
            let q = GyroQuaternion.fromEuler(roll: sway * 0.4, pitch: sway, yaw: -sway * 0.5)
            controller.ingest(GyroMotionSample(timestamp: t, attitude: q, rotationRateX: rate, rotationRateY: rate * 0.5, rotationRateZ: rate * 0.3))
            let out = controller.evaluateFrame(pts: t, isDocked: false, orientation: .landscapeLeft)
            maxScaleDelta = max(maxScaleDelta, abs(out.cropScale - prevScale))
            if i > 0 {
                maxShiftDelta = max(maxShiftDelta, abs(out.compShiftX - prevShiftX))
            }
            prevScale = out.cropScale
            prevShiftX = out.compShiftX
        }
        XCTAssertLessThan(maxScaleDelta, 0.0005, "Gentle handheld sway must NEVER trigger momentary EIS crop twitches")
        XCTAssertLessThan(maxShiftDelta, 0.015, "Soft-knee tanh limiter must keep gentle compensation silky continuous")
    }
}
