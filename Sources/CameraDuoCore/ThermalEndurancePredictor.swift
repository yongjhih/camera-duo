import Foundation

/// Recorded thermal state transition sample used to dynamically calibrate remaining thermal headroom
/// to real-world ambient temperature (e.g., sunny outdoors vs. air-conditioned studio).
public struct ThermalTransitionSample: Equatable, Codable, Sendable {
    public let timestamp: TimeInterval
    public let level: ThermalLevel

    public init(timestamp: TimeInterval, level: ThermalLevel) {
        self.timestamp = timestamp
        self.level = level
    }
}

/// Primary bottleneck governing remaining continuous recording duration.
public enum RecordingLimitFactor: String, Equatable, Codable, Sendable {
    case thermal
    case storage
}

/// Risk tier for approaching thermal throttling or shutdown.
public enum ThermalRiskLevel: String, Equatable, Codable, Sendable {
    case comfortable
    case approachingHot
    case hotSoon
    case critical
}

/// Three-tier power & thermal posture evaluated automatically from `(4K | 60fps | Standard) × (HDR | !HDR)` + Torch:
/// - `highPower`: 高耗能 (4K HDR / 60fps HDR)
/// - `balanced`: 均衡 (4K !HDR / 60fps !HDR / Standard HDR)
/// - `coolConservative`: 保守低溫 (Standard !HDR / Native 1080p30)
public enum ThermalPowerTier: String, CaseIterable, Identifiable, Equatable, Codable, Sendable {
    case highPower
    case balanced
    case coolConservative

    public var id: String { rawValue }

    public static func classify(thermalLoadMultiplier: Double) -> ThermalPowerTier {
        if thermalLoadMultiplier >= 0.80 {
            return .highPower
        } else if thermalLoadMultiplier >= 0.55 {
            return .balanced
        } else {
            return .coolConservative
        }
    }

    public var recommendedProfile: SpatialCaptureProfile {
        switch self {
        case .highPower: return .routeB4K30HDR
        case .balanced: return .routeB4K30SDR
        case .coolConservative: return .routeANative1080p30
        }
    }

    public func localizedLabel(in language: CameraDuoLanguage) -> String {
        switch self {
        case .highPower: return language.string(.powerTierHigh)
        case .balanced: return language.string(.powerTierBalanced)
        case .coolConservative: return language.string(.powerTierCool)
        }
    }
}

/// Real-time prediction of how long until the device reaches high temperature (`.serious`)
/// and how much safe recording time remains before thermal shutdown or storage exhaustion.
public struct ThermalEnduranceForecast: Equatable, Codable, Sendable {
    public let thermalLevel: ThermalLevel
    /// Estimated seconds until device enters `.serious` (High Temp / throttling warning). `0` if already `.serious` or `.critical`.
    public let estimatedSecondsUntilHot: TimeInterval
    /// Estimated seconds until device reaches `.critical` (automatic thermal stop). `0` if already `.critical`.
    public let estimatedSecondsUntilThermalStop: TimeInterval
    /// Estimated seconds until free storage is exhausted at the active profile bitrate.
    public let storageLimitedSeconds: TimeInterval
    /// Effective safe remaining recording duration: `min(estimatedSecondsUntilThermalStop, storageLimitedSeconds)`.
    public let remainingRecordableSeconds: TimeInterval
    /// Whether heat or disk space will stop recording first.
    public let limitingFactor: RecordingLimitFactor
    /// High-level risk tier for HUD color & warning elevation.
    public let riskLevel: ThermalRiskLevel
    /// Evaluated 3-tier power/thermal workload class (`highPower`, `balanced`, `coolConservative`).
    public let powerTier: ThermalPowerTier
    /// Effective computational + torch thermal load multiplier (`1.0` = 4K 30fps 10-bit HDR dual-cam).
    public let thermalLoadMultiplier: Double

    public init(
        thermalLevel: ThermalLevel,
        estimatedSecondsUntilHot: TimeInterval,
        estimatedSecondsUntilThermalStop: TimeInterval,
        storageLimitedSeconds: TimeInterval,
        remainingRecordableSeconds: TimeInterval,
        limitingFactor: RecordingLimitFactor,
        riskLevel: ThermalRiskLevel,
        thermalLoadMultiplier: Double
    ) {
        self.thermalLevel = thermalLevel
        self.estimatedSecondsUntilHot = estimatedSecondsUntilHot
        self.estimatedSecondsUntilThermalStop = estimatedSecondsUntilThermalStop
        self.storageLimitedSeconds = storageLimitedSeconds
        self.remainingRecordableSeconds = remainingRecordableSeconds
        self.limitingFactor = limitingFactor
        self.riskLevel = riskLevel
        self.powerTier = ThermalPowerTier.classify(thermalLoadMultiplier: thermalLoadMultiplier)
        self.thermalLoadMultiplier = thermalLoadMultiplier
    }

    /// Ultra-compact `k-m` range badge for the top viewfinder pill:
    /// - e.g. `"9-12m"` = ~9 min until high temp, ~12 min total safe recording left
    /// - when already hot (`.serious`): `"3m"` (remaining minutes before thermal stop)
    /// - when storage is tighter than heat: `"18m"`
    /// - when critical: `"0m"`
    public var compactRangeBadge: String {
        if remainingRecordableSeconds <= 0 {
            return "0m"
        }
        let remMin = max(1, Int((remainingRecordableSeconds / 60.0).rounded()))
        let hotMin = max(0, Int((estimatedSecondsUntilHot / 60.0).rounded()))
        if thermalLevel >= .serious || limitingFactor == .storage || hotMin == 0 || hotMin >= remMin {
            return "\(remMin)m"
        }
        return "\(hotMin)-\(remMin)m"
    }

    /// Compact remaining recording time string for the top HUD pill (e.g., `~12m`, `~12分`, `~12분`).
    public func compactRemainingBadge(language: CameraDuoLanguage) -> String {
        if remainingRecordableSeconds <= 0 {
            return language.string(.thermalStopShort)
        }
        return "~\(Self.formatDuration(remainingRecordableSeconds, language: language, compact: true))"
    }

    /// Concise single-line countdown until high temperature (e.g. `預計 9 分後高溫` / `Hot in ~9m`).
    public func hotCountdownText(language: CameraDuoLanguage) -> String {
        switch thermalLevel {
        case .critical:
            return language.string(.thermalLimitReached)
        case .serious:
            return language.string(.thermalCurrentlyHot)
        case .nominal, .fair:
            let dur = Self.formatDuration(estimatedSecondsUntilHot, language: language, compact: false)
            return language.format(.thermalHotInFormat, dur)
        }
    }

    /// Concise single-line remaining safe recording time text (e.g. `剩餘可拍 ~12 分` / `~12m left`).
    public func remainingRecordingText(language: CameraDuoLanguage) -> String {
        if remainingRecordableSeconds <= 0 {
            return language.string(.thermalStopShort)
        }
        let dur = Self.formatDuration(remainingRecordableSeconds, language: language, compact: false)
        return language.format(.thermalRemainingFormat, dur)
    }

    /// Formats seconds cleanly in zh-Hant / en / ja / ko.
    public static func formatDuration(
        _ seconds: TimeInterval,
        language: CameraDuoLanguage,
        compact: Bool
    ) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 {
            let s = max(1, Int(clamped.rounded()))
            switch language.resolved {
            case .zhHant: return compact ? "\(s)秒" : "\(s) 秒"
            case .ja: return "\(s)秒"
            case .ko: return "\(s)초"
            case .en, .system: return "\(s)s"
            }
        }
        let minutes = Int((clamped / 60.0).rounded())
        if minutes >= 120 {
            let hours = Double(minutes) / 60.0
            let hStr = String(format: "%.1f", hours)
            switch language.resolved {
            case .zhHant: return compact ? "\(hStr)h" : "\(hStr) 小時"
            case .ja: return compact ? "\(hStr)h" : "\(hStr)時間"
            case .ko: return compact ? "\(hStr)h" : "\(hStr)시간"
            case .en, .system: return "\(hStr)h"
            }
        }
        switch language.resolved {
        case .zhHant: return compact ? "\(minutes)分" : "\(minutes) 分"
        case .ja: return "\(minutes)分"
        case .ko: return "\(minutes)분"
        case .en, .system: return "\(minutes)m"
        }
    }
}

/// Physics-inspired thermal endurance & remaining-recording predictor calibrated for iPhone 15 Pro+
/// dual-camera MV-HEVC encoding. Dynamically adapts its thermal slope when real hardware state
/// transitions (`.nominal -> .fair -> .serious`) are observed during a session.
public enum ThermalEndurancePredictor {
    /// Baseline segment durations (seconds) at 1.0x load (4K 30fps 10-bit HLG HDR dual-cam, room temp ~24°C).
    private static let baseNominalToFairSeconds: TimeInterval = 300   // 5.0 min
    private static let baseFairToSeriousSeconds: TimeInterval = 240   // 4.0 min (total 9m to Hot)
    private static let baseSeriousToCriticalSeconds: TimeInterval = 180 // 3.0 min (total 12m to Stop)

    /// Relative thermal power multiplier of a capture profile + torch state.
    public static func thermalLoadMultiplier(
        for profile: SpatialCaptureProfile,
        isTorchOn: Bool = false
    ) -> Double {
        var load: Double
        switch profile.route {
        case .routeANativeAPI:
            load = 0.38
        case .routeBCustomMultiCam:
            if profile.dimensions.width >= 3840 {
                load = profile.hdrMode.isHDR ? 1.00 : 0.72
            } else if profile.frameRate >= 60 {
                load = profile.hdrMode.isHDR ? 0.82 : 0.62
            } else {
                load = profile.hdrMode.isHDR ? 0.60 : 0.48
            }
        }
        if isTorchOn {
            load *= 1.18
        }
        return load
    }

    public static func predict(
        profile: SpatialCaptureProfile,
        thermalLevel: ThermalLevel,
        availableStorageBytes: UInt64,
        elapsedInCurrentStateSeconds: TimeInterval = 0,
        thermalHistory: [ThermalTransitionSample] = [],
        isTorchOn: Bool = false,
        coolingFactor: Double = 1.0
    ) -> ThermalEnduranceForecast {
        let baseLoad = thermalLoadMultiplier(for: profile, isTorchOn: isTorchOn)
        let load = baseLoad * max(0.65, min(1.0, coolingFactor))
        let ambientFactor = calibratedAmbientFactor(from: thermalHistory, load: load)

        let nomToFair = (baseNominalToFairSeconds / load) * ambientFactor
        let fairToSerious = (baseFairToSeriousSeconds / load) * ambientFactor
        let seriousToCritical = (baseSeriousToCriticalSeconds / load) * ambientFactor

        let elapsed = max(0, elapsedInCurrentStateSeconds)
        let untilHot: TimeInterval
        let untilStop: TimeInterval

        switch thermalLevel {
        case .nominal:
            let remNominal = max(30, nomToFair - elapsed)
            untilHot = remNominal + fairToSerious
            untilStop = untilHot + seriousToCritical
        case .fair:
            let remFair = max(30, fairToSerious - elapsed)
            untilHot = remFair
            untilStop = remFair + seriousToCritical
        case .serious:
            untilHot = 0
            untilStop = max(20, seriousToCritical - elapsed)
        case .critical:
            untilHot = 0
            untilStop = 0
        }

        let storageEstimate = StorageEstimator.estimate(
            profile: profile,
            durationSeconds: 0,
            availableStorageBytes: availableStorageBytes
        )
        let storageSeconds = max(0, storageEstimate.maxMinutesForAvailableStorage * 60.0)
        let remaining = min(untilStop, storageSeconds)
        let limiting: RecordingLimitFactor = storageSeconds < untilStop ? .storage : .thermal

        let risk: ThermalRiskLevel
        if thermalLevel == .critical || remaining <= 30 {
            risk = .critical
        } else if thermalLevel == .serious || untilHot <= 180 {
            risk = .hotSoon
        } else if thermalLevel == .fair || untilHot <= 360 {
            risk = .approachingHot
        } else {
            risk = .comfortable
        }

        return ThermalEnduranceForecast(
            thermalLevel: thermalLevel,
            estimatedSecondsUntilHot: untilHot,
            estimatedSecondsUntilThermalStop: untilStop,
            storageLimitedSeconds: storageSeconds,
            remainingRecordableSeconds: remaining,
            limitingFactor: limiting,
            riskLevel: risk,
            thermalLoadMultiplier: load
        )
    }

    /// If we observed a real upward thermal step (e.g. `.nominal` -> `.fair` in 180s instead of 300s),
    /// scale remaining predictions proportionally (clamped to `[0.45, 1.6]` to avoid noisy spikes).
    private static func calibratedAmbientFactor(
        from history: [ThermalTransitionSample],
        load: Double
    ) -> Double {
        guard history.count >= 2 else { return 1.0 }
        for idx in stride(from: history.count - 1, through: 1, by: -1) {
            let prev = history[idx - 1]
            let curr = history[idx]
            let dt = curr.timestamp - prev.timestamp
            guard dt >= 15 else { continue }
            if prev.level == .nominal && curr.level == .fair {
                let expected = baseNominalToFairSeconds / load
                return min(max(dt / expected, 0.45), 1.6)
            }
            if prev.level == .fair && curr.level == .serious {
                let expected = baseFairToSeriousSeconds / load
                return min(max(dt / expected, 0.45), 1.6)
            }
        }
        return 1.0
    }
}

/// Ambient scene illumination bucket estimated from the Wide camera's live ISO & exposure duration.
public enum AmbientLightLevel: String, Equatable, Codable, Sendable {
    /// Bright daylight or well-lit scene (`EV100 >= 8.5`) — Ultra-Wide f/2.2 has ample light for clean 60fps HDR.
    case bright
    /// Indoor, dusk, or low-light scene (`EV100 < 7.5`) — 30fps collects 2× light per frame for cleaner 4K HDR.
    case moderateOrLow

    /// Classifies live camera exposure into `.bright` vs `.moderateOrLow` with a 1.0 EV hysteresis band
    /// (`7.5...8.5`) so pointing near a bright edge never chatters rapidly between 60fps and 4K.
    public static func classify(
        iso: Double,
        exposureSeconds: Double,
        lensAperture: Double = 1.78,
        previous: AmbientLightLevel = .moderateOrLow
    ) -> AmbientLightLevel {
        guard iso > 0, exposureSeconds > 0, lensAperture > 0 else { return previous }
        let ev100 = log2((lensAperture * lensAperture) / exposureSeconds) - log2(iso / 100.0)
        if ev100 >= 8.5 { return .bright }
        if ev100 <= 7.5 { return .moderateOrLow }
        return previous
    }
}

/// Human-readable reason explaining the active Smart Auto HDR selection.
public enum SmartAutoReason: String, Equatable, Codable, Sendable {
    case brightLightHighFPS
    case standardOrLowLight4K
    case warmThermalStepDown
    case hotThermal1KHDR
    case nativeHandheldGuardrail

    public func localizedSummary(in language: CameraDuoLanguage) -> String {
        switch self {
        case .brightLightHighFPS: return language.string(.autoReasonBright60fps)
        case .standardOrLowLight4K: return language.string(.autoReasonLowLight4K)
        case .warmThermalStepDown: return language.string(.autoReasonWarmStepDown)
        case .hotThermal1KHDR: return language.string(.autoReasonHot1KHDR)
        case .nativeHandheldGuardrail:
            switch language.resolved {
            case .en: return "Handheld · Apple Native 1080p 30 SDR"
            case .ja: return "手持ち · Apple純正 1080p 30 SDR"
            case .ko: return "핸드헬드 · Apple 기본 1080p 30 SDR"
            default: return "手持模式 · Apple 原廠 1080p 30 SDR 防抖"
            }
        }
    }
}

/// Output of `SmartAutoCapturePolicy.resolve(...)`.
public struct SmartAutoDecision: Equatable, Codable, Sendable {
    public let profile: SpatialCaptureProfile
    public let reason: SmartAutoReason
    public let ambientLight: AmbientLightLevel

    public init(profile: SpatialCaptureProfile, reason: SmartAutoReason, ambientLight: AmbientLightLevel) {
        self.profile = profile
        self.reason = reason
        self.ambientLight = ambientLight
    }
}

/// Automatic optical & thermal capture policy:
/// - Bright light & cool -> **1080p 60fps HDR** (silky motion when photons are plentiful)
/// - Normal / low light & cool -> **4K 30fps HDR** (2× exposure per frame + crisp 4K detail)
/// - Getting warm -> gently step down load while **preserving 10-bit HDR**
/// - Very hot (`.serious` / `.critical`) -> **1K (1080p) 30fps Standard HDR** (`routeB1080p30HDR`)
public enum SmartAutoCapturePolicy {
    public static func resolve(
        ambientLight: AmbientLightLevel,
        thermalLevel: ThermalLevel,
        elapsedInCurrentStateSeconds: TimeInterval = 0,
        preferHDR: Bool = true,
        isDocked: Bool = true
    ) -> SmartAutoDecision {
        // 0. Undocked handheld default -> preserve Apple Native Spatial Camera guardrails
        //    (1080p 30fps SDR + Apple native gyro EIS, zero binocular rivalry, 30m endurance).
        //    4K 30fps 10-bit HLG HDR automatically unlocks once DockKit gimbal stability is detected
        //    (or whenever the user manually selects 4K).
        if !isDocked {
            return SmartAutoDecision(
                profile: .routeANative1080p30,
                reason: .nativeHandheldGuardrail,
                ambientLight: ambientLight
            )
        }

        // 1. Hot / critical -> always protect hardware by stepping down to 1K 30fps Standard HDR
        if thermalLevel >= .serious {
            return SmartAutoDecision(
                profile: SpatialCaptureProfile.forTier(.standard, hdr: preferHDR),
                reason: .hotThermal1KHDR,
                ambientLight: ambientLight
            )
        }

        // 2. Warm (`.fair`) -> preserve 4K 30fps HDR by stepping down bitrate (45 -> 35 Mbps) + EIS OFF first!
        if thermalLevel == .fair {
            if ambientLight == .bright {
                let p = SpatialCaptureProfile.forTier(.smooth60fps, hdr: preferHDR)
                let cooled = p.withBitrateMbps(ThermalCoolingPolicy.coolingOptimizedBitrateMbps(for: p, thermalLevel: .fair))
                return SmartAutoDecision(
                    profile: cooled,
                    reason: .warmThermalStepDown,
                    ambientLight: ambientLight
                )
            }
            let p4k = SpatialCaptureProfile.forTier(.uhd4K, hdr: preferHDR)
            let cooled4k = p4k.withBitrateMbps(ThermalCoolingPolicy.coolingOptimizedBitrateMbps(for: p4k, thermalLevel: .fair))
            return SmartAutoDecision(
                profile: cooled4k,
                reason: .warmThermalStepDown,
                ambientLight: ambientLight
            )
        }

        // 3. Nominal -> bright light unlocks 60fps HDR; indoor/low light selects 4K 30fps HDR at cool sweet-spot bitrate
        if ambientLight == .bright {
            let p = SpatialCaptureProfile.forTier(.smooth60fps, hdr: preferHDR)
            return SmartAutoDecision(
                profile: p.withBitrateMbps(ThermalCoolingPolicy.coolingOptimizedBitrateMbps(for: p, thermalLevel: .nominal)),
                reason: .brightLightHighFPS,
                ambientLight: ambientLight
            )
        }

        let p4k = SpatialCaptureProfile.forTier(.uhd4K, hdr: preferHDR)
        return SmartAutoDecision(
            profile: p4k.withBitrateMbps(ThermalCoolingPolicy.coolingOptimizedBitrateMbps(for: p4k, thermalLevel: .nominal)),
            reason: .standardOrLowLight4K,
            ambientLight: ambientLight
        )
    }
}

/// Active software thermal cooling strategy for sustained 4K 30fps HDR spatial recording on iPhone 15 Pro+:
/// 1. Sweet-spot MV-HEVC bitrate (45 Mbps nominal -> 35 Mbps when warm) cuts encoder & NAND heat with negligible quality loss.
/// 2. Automatically disables dual-camera EIS when docked on a gimbal (Flow 3 Pro), focus-locked on tripod, or warming up.
/// 3. Auto-dims OLED preview after 12s of recording to cut display heat by ~20%.
public enum ThermalCoolingPolicy {
    /// Returns true when dual-camera electronic image stabilization (EIS) should be disabled to cut ISP heat and sharpen edges.
    public static func shouldDisableEIS(
        isDocked: Bool,
        isFocusLocked: Bool,
        thermalLevel: ThermalLevel,
        autoDisableEnabled: Bool = true
    ) -> Bool {
        guard autoDisableEnabled else { return false }
        return isDocked || isFocusLocked || thermalLevel >= .fair
    }

    /// Thermal-optimized target bitrate (Mbps) balancing Vision Pro sharpness with lower encoder/NAND heat.
    public static func coolingOptimizedBitrateMbps(
        for profile: SpatialCaptureProfile,
        thermalLevel: ThermalLevel
    ) -> Double {
        let is4K = profile.dimensions.width >= 3840
        let is60 = profile.frameRate >= 60
        let isHDR = profile.hdrMode.isHDR

        switch (is4K, is60, isHDR, thermalLevel) {
        case (true, _, true, .nominal): return 45.0
        case (true, _, true, .fair): return 35.0
        case (true, _, false, .nominal): return 36.0
        case (true, _, false, .fair): return 28.0
        case (false, true, true, .nominal): return 34.0
        case (false, true, true, .fair): return 26.0
        case (false, true, false, .nominal): return 26.0
        case (false, true, false, .fair): return 20.0
        case (false, false, true, _): return thermalLevel >= .serious ? 22.0 : 26.0
        default: return profile.targetBitrateMbps
        }
    }

    /// Estimated thermal load reduction factor (`<= 1.0`) when software cooling measures are active.
    public static func effectiveCoolingFactor(
        autoDimEnabled: Bool,
        eisDisabled: Bool,
        bitrateMbps: Double,
        baselineBitrateMbps: Double
    ) -> Double {
        var factor = 1.0
        if autoDimEnabled { factor *= 0.88 }
        if eisDisabled { factor *= 0.92 }
        if baselineBitrateMbps > 0 && bitrateMbps < baselineBitrateMbps {
            let ratio = max(0.55, bitrateMbps / baselineBitrateMbps)
            // Bitrate accounts for ~25% of total thermal budget
            factor *= (0.75 + 0.25 * ratio)
        }
        return max(0.68, min(1.0, factor))
    }
}

