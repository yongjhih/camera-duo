import XCTest
@testable import CameraDuoCore

final class ThermalAndL10nTests: XCTestCase {
    func testAllL10nKeysHaveNonEmptyTranslationsInAllFourLanguages() {
        let concreteLanguages: [CameraDuoLanguage] = [.zhHant, .en, .ja, .ko]
        for lang in concreteLanguages {
            XCTAssertFalse(lang.nativeDisplayName.isEmpty)
            for key in L10nKey.allCases {
                let value = CameraDuoL10n.string(key, language: lang)
                XCTAssertFalse(value.isEmpty, "Missing translation for \(key.rawValue) in \(lang.rawValue)")
            }
        }

        // Verify system locale resolution for CJK + English + fallback
        XCTAssertEqual(CameraDuoLanguage.resolve(preferredLanguages: ["zh-Hant-TW", "en-US"]), .zhHant)
        XCTAssertEqual(CameraDuoLanguage.resolve(preferredLanguages: ["zh-Hans-CN"]), .zhHant)
        XCTAssertEqual(CameraDuoLanguage.resolve(preferredLanguages: ["ja-JP"]), .ja)
        XCTAssertEqual(CameraDuoLanguage.resolve(preferredLanguages: ["ko-KR"]), .ko)
        XCTAssertEqual(CameraDuoLanguage.resolve(preferredLanguages: ["fr-FR"]), .en)

        XCTAssertEqual(CameraDuoLanguage.fromCode("zh-tw"), .zhHant)
        XCTAssertEqual(CameraDuoLanguage.fromCode("ja"), .ja)
        XCTAssertEqual(CameraDuoLanguage.fromCode("ko"), .ko)
        XCTAssertEqual(CameraDuoLanguage.fromCode("en"), .en)
        XCTAssertEqual(CameraDuoLanguage.fromCode("auto"), .system)
        XCTAssertNil(CameraDuoLanguage.fromCode("unknown"))
    }

    func testThermalEndurancePredictorScalesByProfileTorchThermalStateAndStorage() {
        let plentyStorage: UInt64 = 128_000_000_000 // 128 GB

        let fourKHDR = ThermalEndurancePredictor.predict(
            profile: .routeB4K30HDR,
            thermalLevel: .nominal,
            availableStorageBytes: plentyStorage
        )
        let routeA = ThermalEndurancePredictor.predict(
            profile: .routeANative1080p30,
            thermalLevel: .nominal,
            availableStorageBytes: plentyStorage
        )
        let withTorch = ThermalEndurancePredictor.predict(
            profile: .routeB4K30HDR,
            thermalLevel: .nominal,
            availableStorageBytes: plentyStorage,
            isTorchOn: true
        )

        XCTAssertEqual(fourKHDR.limitingFactor, .thermal)
        XCTAssertEqual(fourKHDR.riskLevel, .comfortable)
        XCTAssertGreaterThan(routeA.estimatedSecondsUntilHot, fourKHDR.estimatedSecondsUntilHot * 2.0)
        XCTAssertLessThan(withTorch.estimatedSecondsUntilHot, fourKHDR.estimatedSecondsUntilHot)

        // Warm -> Hot -> Critical progression
        let warm = ThermalEndurancePredictor.predict(
            profile: .routeB4K30HDR,
            thermalLevel: .fair,
            availableStorageBytes: plentyStorage
        )
        let hot = ThermalEndurancePredictor.predict(
            profile: .routeB4K30HDR,
            thermalLevel: .serious,
            availableStorageBytes: plentyStorage
        )
        let critical = ThermalEndurancePredictor.predict(
            profile: .routeB4K30HDR,
            thermalLevel: .critical,
            availableStorageBytes: plentyStorage
        )
        XCTAssertEqual(warm.riskLevel, .approachingHot)
        XCTAssertLessThan(warm.estimatedSecondsUntilHot, fourKHDR.estimatedSecondsUntilHot)
        XCTAssertEqual(hot.estimatedSecondsUntilHot, 0)
        XCTAssertEqual(hot.riskLevel, .hotSoon)
        XCTAssertGreaterThan(hot.remainingRecordableSeconds, 0)
        XCTAssertEqual(critical.remainingRecordableSeconds, 0)
        XCTAssertEqual(critical.riskLevel, .critical)

        // Low storage bottleneck overrides thermal headroom
        let tightStorage = ThermalEndurancePredictor.predict(
            profile: .routeB4K30HDR,
            thermalLevel: .nominal,
            availableStorageBytes: 600_000_000 // ~600 MB (~1.6 min at 50 Mbps)
        )
        XCTAssertEqual(tightStorage.limitingFactor, .storage)
        XCTAssertLessThan(tightStorage.remainingRecordableSeconds, 180)
    }

    func testThermalEnduranceDynamicAmbientCalibrationAndLocalizedFormatting() {
        let plentyStorage: UInt64 = 128_000_000_000
        // Observed rapid heat-up (Nominal -> Fair in 150s instead of 300s baseline -> 0.5x ambient factor)
        let hotDayHistory = [
            ThermalTransitionSample(timestamp: 1000, level: .nominal),
            ThermalTransitionSample(timestamp: 1150, level: .fair)
        ]
        let normalFair = ThermalEndurancePredictor.predict(
            profile: .routeB4K30HDR,
            thermalLevel: .fair,
            availableStorageBytes: plentyStorage
        )
        let hotDayFair = ThermalEndurancePredictor.predict(
            profile: .routeB4K30HDR,
            thermalLevel: .fair,
            availableStorageBytes: plentyStorage,
            thermalHistory: hotDayHistory
        )
        XCTAssertLessThan(hotDayFair.estimatedSecondsUntilHot, normalFair.estimatedSecondsUntilHot * 0.65)

        // Localized badges & countdowns in all 4 languages
        for lang in [CameraDuoLanguage.zhHant, .en, .ja, .ko] {
            XCTAssertFalse(normalFair.compactRemainingBadge(language: lang).isEmpty)
            XCTAssertFalse(normalFair.hotCountdownText(language: lang).isEmpty)
            XCTAssertFalse(normalFair.remainingRecordingText(language: lang).isEmpty)
            XCTAssertFalse(ThermalLevel.serious.localizedLabel(in: lang).isEmpty)
            XCTAssertFalse(RecordingGuardrailWarning.thermalWarning.localizedMessage(in: lang).isEmpty)
            for tier in ThermalPowerTier.allCases {
                XCTAssertFalse(tier.localizedLabel(in: lang).isEmpty)
            }
        }

        // Verify 3×2 (4K | 60fps | Standard) × (HDR | !HDR) matrix -> High / Balanced / Cool power tiers
        XCTAssertEqual(SpatialCaptureProfile.allMatrixPresets.count, 6)
        XCTAssertEqual(SpatialCaptureProfile.forTier(.uhd4K, hdr: true).qualityTier, .uhd4K)
        XCTAssertEqual(SpatialCaptureProfile.forTier(.smooth60fps, hdr: false).qualityTier, .smooth60fps)
        XCTAssertEqual(SpatialCaptureProfile.forTier(.standard, hdr: true).qualityTier, .standard)
        XCTAssertEqual(SpatialCaptureProfile.forTier(.standard, hdr: false), .routeANative1080p30)

        let f4kHDR = ThermalEndurancePredictor.predict(profile: .forTier(.uhd4K, hdr: true), thermalLevel: .nominal, availableStorageBytes: plentyStorage)
        let f60HDR = ThermalEndurancePredictor.predict(profile: .forTier(.smooth60fps, hdr: true), thermalLevel: .nominal, availableStorageBytes: plentyStorage)
        let f4kSDR = ThermalEndurancePredictor.predict(profile: .forTier(.uhd4K, hdr: false), thermalLevel: .nominal, availableStorageBytes: plentyStorage)
        let f60SDR = ThermalEndurancePredictor.predict(profile: .forTier(.smooth60fps, hdr: false), thermalLevel: .nominal, availableStorageBytes: plentyStorage)
        let fStdHDR = ThermalEndurancePredictor.predict(profile: .forTier(.standard, hdr: true), thermalLevel: .nominal, availableStorageBytes: plentyStorage)
        let fStdSDR = ThermalEndurancePredictor.predict(profile: .forTier(.standard, hdr: false), thermalLevel: .nominal, availableStorageBytes: plentyStorage)

        XCTAssertEqual(f4kHDR.powerTier, .highPower)
        XCTAssertEqual(f4kHDR.compactRangeBadge, "9-12m")
        XCTAssertEqual(f60HDR.powerTier, .highPower)
        XCTAssertEqual(f4kSDR.powerTier, .balanced)
        XCTAssertEqual(f60SDR.powerTier, .balanced)
        XCTAssertEqual(fStdHDR.powerTier, .balanced)
        XCTAssertEqual(fStdSDR.powerTier, .coolConservative)
        XCTAssertEqual(fStdSDR.compactRangeBadge, "24-32m")
    }

    func testSmartAutoCapturePolicyLightAndThermalStepDown() {
        // Bright daylight (ISO 50, 1/500s -> high EV100) -> .bright
        let bright = AmbientLightLevel.classify(iso: 50, exposureSeconds: 1.0 / 500.0, previous: .moderateOrLow)
        XCTAssertEqual(bright, .bright)

        // Indoor / low light (ISO 640, 1/30s -> low EV100) -> .moderateOrLow
        let dim = AmbientLightLevel.classify(iso: 640, exposureSeconds: 1.0 / 30.0, previous: .bright)
        XCTAssertEqual(dim, .moderateOrLow)

        // Undocked handheld default -> Apple Native 1080p 30fps SDR guardrail (zero binocular rivalry, 30m endurance)
        let dHandheld = SmartAutoCapturePolicy.resolve(ambientLight: .moderateOrLow, thermalLevel: .nominal, isDocked: false)
        XCTAssertEqual(dHandheld.profile.id, SpatialCaptureProfile.routeANative1080p30.id)
        XCTAssertFalse(dHandheld.profile.hdrMode.isHDR)
        XCTAssertEqual(dHandheld.reason, .nativeHandheldGuardrail)
        XCTAssertFalse(dHandheld.reason.localizedSummary(in: .zhHant).isEmpty)
        XCTAssertFalse(dHandheld.reason.localizedSummary(in: .en).isEmpty)

        // Docked + bright light -> 1080p 60fps HDR (cool sweet-spot 34 Mbps)
        let dBright = SmartAutoCapturePolicy.resolve(ambientLight: .bright, thermalLevel: .nominal, isDocked: true)
        XCTAssertEqual(dBright.profile.id, SpatialCaptureProfile.routeB1080p60HDR.id)
        XCTAssertEqual(dBright.profile.targetBitrateMbps, 34.0, accuracy: 0.1)
        XCTAssertEqual(dBright.reason, .brightLightHighFPS)
        XCTAssertTrue(dBright.profile.hdrMode.isHDR)

        // Nominal + moderate/low light -> 4K 30fps HDR (cool sweet-spot 45 Mbps)
        let dIndoor = SmartAutoCapturePolicy.resolve(ambientLight: .moderateOrLow, thermalLevel: .nominal)
        XCTAssertEqual(dIndoor.profile.id, SpatialCaptureProfile.routeB4K30HDR.id)
        XCTAssertEqual(dIndoor.profile.targetBitrateMbps, 45.0, accuracy: 0.1)
        XCTAssertEqual(dIndoor.reason, .standardOrLowLight4K)
        XCTAssertTrue(dIndoor.profile.hdrMode.isHDR)

        // Warm (`.fair`) -> preserves 4K 30fps HDR while stepping down bitrate to 35 Mbps first!
        let dWarm = SmartAutoCapturePolicy.resolve(ambientLight: .moderateOrLow, thermalLevel: .fair, elapsedInCurrentStateSeconds: 180)
        XCTAssertEqual(dWarm.profile.id, SpatialCaptureProfile.routeB4K30HDR.id)
        XCTAssertEqual(dWarm.profile.targetBitrateMbps, 35.0, accuracy: 0.1)
        XCTAssertEqual(dWarm.reason, .warmThermalStepDown)
        XCTAssertTrue(dWarm.profile.hdrMode.isHDR)

        // Serious / Critical ("熱到不行") -> 1K 30fps Standard HDR (routeB1080p30HDR)
        let dHot = SmartAutoCapturePolicy.resolve(ambientLight: .bright, thermalLevel: .serious)
        XCTAssertEqual(dHot.profile.id, SpatialCaptureProfile.routeB1080p30HDR.id)
        XCTAssertEqual(dHot.reason, .hotThermal1KHDR)
        XCTAssertTrue(dHot.profile.hdrMode.isHDR)

        // Verify ThermalCoolingPolicy EIS auto-disable & endurance boost
        XCTAssertFalse(ThermalCoolingPolicy.shouldDisableEIS(isDocked: false, isFocusLocked: false, thermalLevel: .nominal))
        XCTAssertTrue(ThermalCoolingPolicy.shouldDisableEIS(isDocked: true, isFocusLocked: false, thermalLevel: .nominal))
        XCTAssertTrue(ThermalCoolingPolicy.shouldDisableEIS(isDocked: false, isFocusLocked: true, thermalLevel: .nominal))
        XCTAssertTrue(ThermalCoolingPolicy.shouldDisableEIS(isDocked: false, isFocusLocked: false, thermalLevel: .fair))
        XCTAssertFalse(ThermalCoolingPolicy.shouldDisableEIS(isDocked: true, isFocusLocked: true, thermalLevel: .serious, autoDisableEnabled: false))

        let coolingFactor = ThermalCoolingPolicy.effectiveCoolingFactor(
            autoDimEnabled: true,
            eisDisabled: true,
            bitrateMbps: 45.0,
            baselineBitrateMbps: 60.0
        )
        XCTAssertLessThan(coolingFactor, 0.80)
        let uncooled = ThermalEndurancePredictor.predict(profile: .routeB4K30HDR, thermalLevel: .nominal, availableStorageBytes: 128_000_000_000, coolingFactor: 1.0)
        let cooled = ThermalEndurancePredictor.predict(profile: .routeB4K30HDR, thermalLevel: .nominal, availableStorageBytes: 128_000_000_000, coolingFactor: coolingFactor)
        XCTAssertGreaterThan(cooled.remainingRecordableSeconds, uncooled.remainingRecordableSeconds * 1.2)

        for lang in [CameraDuoLanguage.zhHant, .en, .ja, .ko] {
            XCTAssertFalse(dBright.reason.localizedSummary(in: lang).isEmpty)
            XCTAssertFalse(dHot.reason.localizedSummary(in: lang).isEmpty)
        }

        // Verify 5-stop Quality <-> Low-Heat seekbar ladder monotonicity (Cool -> Max 4K HDR)
        XCTAssertEqual(SpatialCaptureProfile.qualityHeatLadder.count, 5)
        XCTAssertEqual(SpatialCaptureProfile.forQualityLadderIndex(-1), .routeANative1080p30)
        XCTAssertEqual(SpatialCaptureProfile.forQualityLadderIndex(0), .routeANative1080p30)
        XCTAssertEqual(SpatialCaptureProfile.forQualityLadderIndex(1), .routeB1080p30HDR)
        XCTAssertEqual(SpatialCaptureProfile.forQualityLadderIndex(3), .routeB1080p60HDR)
        XCTAssertEqual(SpatialCaptureProfile.forQualityLadderIndex(4), .routeB4K30HDR)
        XCTAssertEqual(SpatialCaptureProfile.forQualityLadderIndex(99), .routeB4K30HDR)
        XCTAssertEqual(SpatialCaptureProfile.routeB4K30HDR.qualityLadderIndex, 4)
        XCTAssertEqual(SpatialCaptureProfile.routeANative1080p30.qualityLadderIndex, 0)
    }
}
