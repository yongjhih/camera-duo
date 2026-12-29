import Foundation

/// Supported UI languages for Camera Duo (Traditional Chinese, English, Japanese, Korean + System Auto).
public enum CameraDuoLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case system = "system"
    case zhHant = "zh-Hant"
    case en = "en"
    case ja = "ja"
    case ko = "ko"

    public var id: String { rawValue }

    /// Native display name shown in the Language picker regardless of active locale.
    public var nativeDisplayName: String {
        switch self {
        case .system: return "Auto / 跟隨系統"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .ko: return "한국어"
        }
    }

    /// Concrete language (never `.system`), resolved from `Locale.preferredLanguages` when `.system`.
    public var resolved: CameraDuoLanguage {
        if self != .system { return self }
        return Self.resolve(preferredLanguages: Locale.preferredLanguages)
    }

    public static func resolve(preferredLanguages: [String]) -> CameraDuoLanguage {
        for raw in preferredLanguages {
            let code = raw.lowercased()
            if code.hasPrefix("zh") { return .zhHant }
            if code.hasPrefix("ja") { return .ja }
            if code.hasPrefix("ko") { return .ko }
            if code.hasPrefix("en") { return .en }
        }
        return .en
    }

    public static func fromCode(_ code: String) -> CameraDuoLanguage? {
        let normalized = code.lowercased()
        switch normalized {
        case "system", "auto": return .system
        case "zh", "zh-hant", "zh-tw", "zh-hk", "zh-hans", "zh-cn": return .zhHant
        case "en", "en-us", "en-gb": return .en
        case "ja", "ja-jp", "jp": return .ja
        case "ko", "ko-kr", "kr": return .ko
        default: return nil
        }
    }

    public func string(_ key: L10nKey) -> String {
        CameraDuoL10n.string(key, language: self)
    }

    public func format(_ key: L10nKey, _ args: CVarArg...) -> String {
        let template = CameraDuoL10n.string(key, language: self)
        return String(format: template, arguments: args)
    }
}

/// Complete localized string keys across Capture, Thermal Forecast, Library, AI Copilot, and Optics.
public enum L10nKey: String, CaseIterable, Sendable {
    // Tabs
    case tabCapture
    case tabLibrary
    case tabAIChat
    case tabOptics

    // Capture Studio HUD
    case modeSpatialVideo
    case modeSpatialPhoto
    case modeStandardVideo
    case modeStandardPhoto
    case hintPhotoQuickTake
    case hintPhotoQuickTake2D
    case hintTapFocusSlideEV
    case hintQuickTakeRelease
    case hintRecordingActive
    case hintRecordingActive2D
    case hintRecordingPaused
    case hintRecordingPaused2D
    case pausedBadgeLabel
    case toolFocus
    case toolMFLock
    case toolTorch
    case toolTimer
    case toolZebra
    case toolPeaking
    case doneButton
    case selectButton
    case previewEmptyStatus
    case previewVideoTitle
    case previewPhotoTitle
    case saveToPhotos
    case view3D
    case previewLoadFailed

    // Thermal & Remaining Endurance Prediction
    case thermalNominal
    case thermalWarm
    case thermalHot
    case thermalCritical
    case thermalHotInFormat
    case thermalRemainingFormat
    case thermalCurrentlyHot
    case thermalLimitReached
    case thermalStopShort
    case thermalForecastTitle
    case thermalLimitByHeat
    case thermalLimitByStorage
    case thermalCurrentStateLabel
    case thermalHotPredictionLabel
    case thermalRemainingLabel
    case thermalBottleneckLabel
    case thermalStorageRateLabel
    case qualityStandardShort
    case powerTierLabel
    case powerTierHigh
    case powerTierBalanced
    case powerTierCool
    case autoModeShort
    case autoReasonBright60fps
    case autoReasonLowLight4K
    case autoReasonWarmStepDown
    case autoReasonHot1KHDR
    case coolingAutoDimToggle
    case coolingAutoEISOffToggle
    case coolingDimTapToWake
    case pausedViewfinderDimmingHint
    case pausedViewfinderSleepingHint
    case blackoutPreviewButtonLabel
    case blackoutPreviewActiveHint
    case blackoutDoubleKnockWakeToggle
    case blackoutBlowWakeToggle
    case lockDarkScreenButtonLabel
    case darkScreenLockedTitle
    case slideToUnlockHint
    case tapLockedScreenFeedback
    case autoLockDarkScreenToggle
    case previewBrightnessLabel
    case previewBrightnessLockedHint
    case unlockAutoBrightnessAction

    // Library & 3D Export
    case libraryTitle
    case exportLayout
    case saveDestination
    case swapEyes
    case conversionSectionHeader
    case conversionSectionFooter
    case recordedClipsFormat
    case noClipsTitle
    case noClipsDescription
    case openCaptureStudio
    case selectedCountFormat
    case batchConvert

    // AI Chat Copilot
    case aiCopilotTitle
    case aiOnDeviceAssistant
    case aiDockKitReady
    case aiBackendButton
    case aiInputPlaceholder
    case aiQuickPrompt1
    case aiQuickPrompt2
    case aiQuickPrompt3
    case aiQuickPrompt4

    // Optics, MCP, DockKit & Language Settings
    case opticsTitle
    case languageSectionHeader
    case languagePickerLabel
    case languageSectionFooter
    case thermalSectionHeader
    case mcpSectionHeader
    case dockKitSectionHeader
    case calibrationSectionHeader
    case benchmarksSectionHeader

    // Guardrail Warnings
    case warnPortraitBlocked
    case warnThermalWarning
    case warnThermalCriticalStop
    case warnLowStorage
    case warnRouteAFallback
    case warnMVHEVCUnsupported
    case warnMultiCamUnsupported
}

/// Zero-dependency multi-language catalog supporting 繁體中文, English, 日本語, and 한국어.
public enum CameraDuoL10n {
    public static func string(_ key: L10nKey, language: CameraDuoLanguage) -> String {
        switch language.resolved {
        case .zhHant: return zhHantTable[key] ?? enTable[key] ?? key.rawValue
        case .ja: return jaTable[key] ?? enTable[key] ?? key.rawValue
        case .ko: return koTable[key] ?? enTable[key] ?? key.rawValue
        case .en, .system: return enTable[key] ?? key.rawValue
        }
    }

    private static let enTable: [L10nKey: String] = [
        .tabCapture: "Capture",
        .tabLibrary: "Library",
        .tabAIChat: "AI Chat",
        .tabOptics: "Optics",

        .modeSpatialVideo: "SPATIAL VIDEO",
        .modeSpatialPhoto: "SPATIAL PHOTO",
        .modeStandardVideo: "VIDEO",
        .modeStandardPhoto: "PHOTO",
        .hintPhotoQuickTake: "Tap for Spatial Photo · Hold for QuickTake Video",
        .hintPhotoQuickTake2D: "Tap for Photo · Hold for QuickTake Video",
        .hintTapFocusSlideEV: "Tap to focus · Slide up/down for EV",
        .hintQuickTakeRelease: "Release to finish QuickTake Spatial Video",
        .hintRecordingActive: "Recording · Pause left · Spatial Photo right",
        .hintRecordingActive2D: "Recording · Pause left · Photo right",
        .hintRecordingPaused: "Paused · Resume left · Spatial Photo right",
        .hintRecordingPaused2D: "Paused · Resume left · Photo right",
        .pausedBadgeLabel: "PAUSED",
        .toolFocus: "Focus",
        .toolMFLock: "MF",
        .toolTorch: "Torch",
        .toolTimer: "Timer",
        .toolZebra: "Zebra",
        .toolPeaking: "Peaking",
        .doneButton: "Done",
        .selectButton: "Select",
        .previewEmptyStatus: "No spatial photos or videos captured yet",
        .previewVideoTitle: "Spatial Video Preview",
        .previewPhotoTitle: "Spatial Photo Preview",
        .saveToPhotos: "Save to Photos",
        .view3D: "3D View",
        .previewLoadFailed: "Unable to load preview",

        .thermalNominal: "Nominal",
        .thermalWarm: "Warm",
        .thermalHot: "Hot",
        .thermalCritical: "Overheated",
        .thermalHotInFormat: "Hot in ~%@",
        .thermalRemainingFormat: "~%@ left",
        .thermalCurrentlyHot: "Device is hot — throttling soon",
        .thermalLimitReached: "Thermal limit reached",
        .thermalStopShort: "Cool down",
        .thermalForecastTitle: "Thermal & Recording Forecast",
        .thermalLimitByHeat: "Thermal Headroom",
        .thermalLimitByStorage: "Free Storage",
        .thermalCurrentStateLabel: "Thermal State",
        .thermalHotPredictionLabel: "Est. Time to High Temp",
        .thermalRemainingLabel: "Est. Safe Recording Left",
        .thermalBottleneckLabel: "Limiting Factor",
        .thermalStorageRateLabel: "Bitrate / Free Space",
        .qualityStandardShort: "STD",
        .powerTierLabel: "Power / Thermal Mode",
        .powerTierHigh: "High",
        .powerTierBalanced: "Balanced",
        .powerTierCool: "Cool",
        .autoModeShort: "AUTO",
        .autoReasonBright60fps: "Auto HDR · Bright light → 60fps HDR",
        .autoReasonLowLight4K: "Auto HDR · Low/indoor light → 4K 30fps HDR",
        .autoReasonWarmStepDown: "Auto HDR · Warm → 4K HDR @ 35 Mbps + EIS Off",
        .autoReasonHot1KHDR: "Auto HDR · Hot → 1K 30fps Standard HDR",
        .coolingAutoDimToggle: "Auto-Blackout Preview During Recording (12s)",
        .coolingAutoEISOffToggle: "Auto-Disable EIS on Gimbal / Tripod / Warm",
        .coolingDimTapToWake: "Preview Off (OLED Power Saver) · Tap to wake",
        .pausedViewfinderDimmingHint: "Closing viewfinder to cool down · Tap to keep awake",
        .pausedViewfinderSleepingHint: "Viewfinder Off (Cooling) · Tap to wake",
        .blackoutPreviewButtonLabel: "Turn off preview to save power",
        .blackoutPreviewActiveHint: "Preview Off (Power Saver) · Tap to wake",
        .blackoutDoubleKnockWakeToggle: "Double-Knock Side / Back / Gimbal to Wake (100Hz IMU)",
        .blackoutBlowWakeToggle: "Double-Puff Blow to Wake (Anti-Wind · Opt-In)",
        .lockDarkScreenButtonLabel: "Lock Dark Screen",
        .darkScreenLockedTitle: "Dark Screen Locked",
        .slideToUnlockHint: "Slide to unlock",
        .tapLockedScreenFeedback: "Locked · Slide below to unlock",
        .autoLockDarkScreenToggle: "Auto-Lock Dark Screen (Slide to Unlock)",
        .previewBrightnessLockedHint: "Brightness Locked · Tap lock to return to Auto",
        .unlockAutoBrightnessAction: "Auto",
        .previewBrightnessLabel: "Preview Brightness",

        .libraryTitle: "Spatial Library",
        .exportLayout: "Export Layout",
        .saveDestination: "Save Destination",
        .swapEyes: "Swap Left / Right Eyes",
        .conversionSectionHeader: "3D Conversion & Destination",
        .conversionSectionFooter: "Convert Apple MV-HEVC clips into Full/Half Side-by-Side or Over-Under MP4 for Meta Quest and YouTube 3D, or route recordings directly to Photos / USB-C external storage.",
        .recordedClipsFormat: "Recorded Clips (%d)",
        .noClipsTitle: "No Spatial Clips Yet",
        .noClipsDescription: "Record a 4K HDR or 1080p 60fps spatial video in Capture to preview in 3D or batch-export to SBS / Over-Under.",
        .openCaptureStudio: "Open Capture Studio",
        .selectedCountFormat: "%d Selected",
        .batchConvert: "Batch Convert",

        .aiCopilotTitle: "AI Copilot",
        .aiOnDeviceAssistant: "On-Device MCP Assistant",
        .aiDockKitReady: "DockKit Ready",
        .aiBackendButton: "Backend",
        .aiInputPlaceholder: "Ask AI to control camera, EV, DockKit…",
        .aiQuickPrompt1: "Switch to 4K 30fps HDR and enable Zebra",
        .aiQuickPrompt2: "Check thermal forecast and remaining recording time",
        .aiQuickPrompt3: "Start DockKit tracking on Flow 3 Pro",
        .aiQuickPrompt4: "Set exposure to -0.3 EV and lock focus",

        .opticsTitle: "Optics & Calibration",
        .languageSectionHeader: "Language (中 / EN / 日 / 한)",
        .languagePickerLabel: "App Language",
        .languageSectionFooter: "Switch instantly between Traditional Chinese, English, Japanese, and Korean, or follow iOS system language.",
        .thermalSectionHeader: "Thermal Overheat & Recording Endurance",
        .mcpSectionHeader: "AI Agent Control (MCP Service & MCP Pages)",
        .dockKitSectionHeader: "Apple DockKit Motorized Gimbal (Flow 3 Pro NFC)",
        .calibrationSectionHeader: "Stereo Optical Calibration",
        .benchmarksSectionHeader: "Storage & Hardware Benchmarks",

        .warnPortraitBlocked: "Rotate iPhone to landscape for horizontal stereo baseline.",
        .warnThermalWarning: "Device is hot. Keep 4K HDR clips brief to avoid thermal stop.",
        .warnThermalCriticalStop: "Device very hot — cooling mode active; short clips recommended.",
        .warnLowStorage: "Less than 2 minutes of recording storage remaining.",
        .warnRouteAFallback: "Route A requires iOS 18+. Switched automatically to Route B Multi-Cam.",
        .warnMVHEVCUnsupported: "Hardware MV-HEVC encoding is unavailable on this device.",
        .warnMultiCamUnsupported: "Simultaneous dual-camera capture is unavailable on this device."
    ]

    private static let zhHantTable: [L10nKey: String] = [
        .tabCapture: "拍攝",
        .tabLibrary: "圖庫",
        .tabAIChat: "AI 助手",
        .tabOptics: "光學設定",

        .modeSpatialVideo: "空間影片",
        .modeSpatialPhoto: "空間照片",
        .modeStandardVideo: "影片",
        .modeStandardPhoto: "照片",
        .hintPhotoQuickTake: "輕點拍空間照片 · 長按自動轉空間錄影",
        .hintPhotoQuickTake2D: "輕點拍照 · 長按自動轉錄影",
        .hintTapFocusSlideEV: "點擊對焦 · 上下滑動調曝光 EV",
        .hintQuickTakeRelease: "放開結束 QuickTake 空間錄影",
        .hintRecordingActive: "錄影中 · 左側暫停 · 右側拍空間照片",
        .hintRecordingActive2D: "錄影中 · 左側暫停 · 右側拍照",
        .hintRecordingPaused: "已暫停 · 左側繼續錄影 · 右側拍空間照片",
        .hintRecordingPaused2D: "已暫停 · 左側繼續錄影 · 右側拍照",
        .pausedBadgeLabel: "暫停中",
        .toolFocus: "對焦",
        .toolMFLock: "鎖焦",
        .toolTorch: "補光",
        .toolTimer: "計時",
        .toolZebra: "斑馬紋",
        .toolPeaking: "峰值",
        .doneButton: "完成",
        .selectButton: "選取",
        .previewEmptyStatus: "尚無已拍攝的空間照片或影片",
        .previewVideoTitle: "空間影片預覽",
        .previewPhotoTitle: "空間照片預覽",
        .saveToPhotos: "存入照片",
        .view3D: "3D 檢視",
        .previewLoadFailed: "無法載入預覽",

        .thermalNominal: "溫度正常",
        .thermalWarm: "機身微溫",
        .thermalHot: "機身高溫",
        .thermalCritical: "過熱保護",
        .thermalHotInFormat: "預計 %@後高溫",
        .thermalRemainingFormat: "剩餘可拍 ~%@",
        .thermalCurrentlyHot: "機身已達高溫，建議分段拍攝",
        .thermalLimitReached: "已達過熱上限，請先散熱",
        .thermalStopShort: "需散熱",
        .thermalForecastTitle: "高溫預測與剩餘拍攝時間",
        .thermalLimitByHeat: "機身散熱",
        .thermalLimitByStorage: "儲存空間",
        .thermalCurrentStateLabel: "目前機身溫度",
        .thermalHotPredictionLabel: "預測多久後高溫",
        .thermalRemainingLabel: "預估剩餘可拍攝",
        .thermalBottleneckLabel: "主要受限因素",
        .thermalStorageRateLabel: "碼率 / 可用容量",
        .qualityStandardShort: "標準",
        .powerTierLabel: "耗能與溫控評估",
        .powerTierHigh: "高耗能",
        .powerTierBalanced: "均衡",
        .powerTierCool: "保守低溫",
        .autoModeShort: "AUTO",
        .autoReasonBright60fps: "智慧自動 · 光源充足 → 60fps HDR",
        .autoReasonLowLight4K: "智慧自動 · 一般光源 → 4K 30fps HDR",
        .autoReasonWarmStepDown: "智慧自動 · 機身微溫 → 降碼率保 4K HDR + 關 EIS",
        .autoReasonHot1KHDR: "智慧自動 · 機身過熱 → 1K 30fps 標準 HDR",
        .coolingAutoDimToggle: "錄影 12 秒自動關閉觀景窗節能（純黑 OLED 降溫）",
        .coolingAutoEISOffToggle: "雲台／鎖焦／微溫自動關閉雙鏡 EIS",
        .coolingDimTapToWake: "觀景窗已關閉節能 · 輕點螢幕喚醒",
        .pausedViewfinderDimmingHint: "即將關閉觀景窗降溫 · 輕觸保持開啟",
        .pausedViewfinderSleepingHint: "觀景窗已關閉降溫 · 輕觸喚醒",
        .blackoutPreviewButtonLabel: "關閉觀景窗節能",
        .blackoutPreviewActiveHint: "觀景窗已關閉節能 · 輕觸喚醒",
        .blackoutDoubleKnockWakeToggle: "輕敲側面／機背／雲台兩下喚醒（100Hz 脈衝）",
        .blackoutBlowWakeToggle: "短吹氣兩下喚醒（呼-呼 · 抗風防誤觸）",
        .lockDarkScreenButtonLabel: "鎖定暗屏模式",
        .darkScreenLockedTitle: "暗屏已鎖定",
        .slideToUnlockHint: "向右滑動解鎖",
        .tapLockedScreenFeedback: "已鎖定防誤觸 · 請滑動下方滑桿解鎖",
        .autoLockDarkScreenToggle: "暗屏時自動鎖定（需滑動解鎖防誤觸）",
        .previewBrightnessLockedHint: "已鎖定手動亮度 · 輕觸鎖頭回到自動模式",
        .unlockAutoBrightnessAction: "自動",
        .previewBrightnessLabel: "觀景窗亮度",

        .libraryTitle: "空間圖庫",
        .exportLayout: "匯出 3D 版面",
        .saveDestination: "儲存目的地",
        .swapEyes: "交換左右眼",
        .conversionSectionHeader: "3D 轉檔與儲存位置",
        .conversionSectionFooter: "將 Apple MV-HEVC 空間影片轉為並排（Full/Half SBS）或上下 3D MP4 供 Meta Quest / YouTube 觀看，或直接存至照片 / USB-C 外接硬碟。",
        .recordedClipsFormat: "已拍攝片段（%d）",
        .noClipsTitle: "尚無空間影片",
        .noClipsDescription: "前往「拍攝」錄製 4K HDR 或 1080p 60fps 空間影片，即可在此 3D 預覽或批次轉檔。",
        .openCaptureStudio: "前往拍攝工作台",
        .selectedCountFormat: "已選取 %d 項",
        .batchConvert: "批次轉檔",

        .aiCopilotTitle: "AI 拍攝助手",
        .aiOnDeviceAssistant: "本機 MCP 智慧助手",
        .aiDockKitReady: "DockKit 就緒",
        .aiBackendButton: "模型設定",
        .aiInputPlaceholder: "輸入指令控制畫質、曝光 EV、雲台或查詢過熱…",
        .aiQuickPrompt1: "切到 4K 30fps HDR 並開啟過曝斑馬紋",
        .aiQuickPrompt2: "查詢目前高溫預測與剩餘可拍攝時間",
        .aiQuickPrompt3: "啟動 Flow 3 Pro 雲台主體追蹤",
        .aiQuickPrompt4: "把曝光 EV 調成 -0.3 並鎖定對焦",

        .opticsTitle: "光學與校正",
        .languageSectionHeader: "介面語言（中 / EN / 日 / 韓）",
        .languagePickerLabel: "App 語言",
        .languageSectionFooter: "支援繁體中文、English、日本語、한국어 即時切換，或自動跟隨 iOS 系統語言。",
        .thermalSectionHeader: "高溫預測與續航估算",
        .mcpSectionHeader: "AI Agent 控制（MCP Service 與 MCP Pages）",
        .dockKitSectionHeader: "Apple DockKit 電動雲台（Flow 3 Pro NFC）",
        .calibrationSectionHeader: "雙鏡頭立體光學校正",
        .benchmarksSectionHeader: "容量與硬體規格基準",

        .warnPortraitBlocked: "請將 iPhone 橫持以對齊左右雙鏡頭水平立體基線。",
        .warnThermalWarning: "機身溫度偏高，建議單段 4K HDR 錄影控制在數分鐘內。",
        .warnThermalCriticalStop: "機身過熱：已自動降負載散熱，仍可錄影，建議縮短單段時長。",
        .warnLowStorage: "剩餘儲存空間不足 2 分鐘錄影容量。",
        .warnRouteAFallback: "Route A 需 iOS 18+，已自動切換至 Route B 雙鏡頭管線。",
        .warnMVHEVCUnsupported: "此裝置不支援硬體 MV-HEVC 空間編碼。",
        .warnMultiCamUnsupported: "此裝置不支援雙鏡頭同步擷取。"
    ]

    private static let jaTable: [L10nKey: String] = [
        .tabCapture: "撮影",
        .tabLibrary: "ライブラリ",
        .tabAIChat: "AI チャット",
        .tabOptics: "光学設定",

        .modeSpatialVideo: "空間ビデオ",
        .modeSpatialPhoto: "空間写真",
        .modeStandardVideo: "ビデオ",
        .modeStandardPhoto: "写真",
        .hintPhotoQuickTake: "タップで空間写真 · 長押しで QuickTake 録画",
        .hintPhotoQuickTake2D: "タップで写真 · 長押しで QuickTake 録画",
        .hintTapFocusSlideEV: "タップでピント · 上下スライドで露出 EV",
        .hintQuickTakeRelease: "指を離すと QuickTake 録画を終了",
        .hintRecordingActive: "録画中 · 左で一時停止 · 右で空間写真",
        .hintRecordingActive2D: "録画中 · 左で一時停止 · 右で写真",
        .hintRecordingPaused: "一時停止中 · 左で再開 · 右で空間写真",
        .hintRecordingPaused2D: "一時停止中 · 左で再開 · 右で写真",
        .pausedBadgeLabel: "一時停止",
        .toolFocus: "ピント",
        .toolMFLock: "MF固定",
        .toolTorch: "ライト",
        .toolTimer: "タイマー",
        .toolZebra: "ゼブラ",
        .toolPeaking: "ピーキング",
        .doneButton: "完了",
        .selectButton: "選択",
        .previewEmptyStatus: "撮影済みの空間写真・ビデオがありません",
        .previewVideoTitle: "空間ビデオプレビュー",
        .previewPhotoTitle: "空間写真プレビュー",
        .saveToPhotos: "写真に保存",
        .view3D: "3D 表示",
        .previewLoadFailed: "プレビューを読み込めません",

        .thermalNominal: "正常",
        .thermalWarm: "やや高温",
        .thermalHot: "高温注意",
        .thermalCritical: "過熱停止",
        .thermalHotInFormat: "約%@で高温",
        .thermalRemainingFormat: "残り撮影 約%@",
        .thermalCurrentlyHot: "本体が高温です。短時間での撮影を推奨",
        .thermalLimitReached: "温度上限に到達しました。冷却してください",
        .thermalStopShort: "冷却中",
        .thermalForecastTitle: "高温予測と残り撮影時間",
        .thermalLimitByHeat: "本体発熱",
        .thermalLimitByStorage: "空き容量",
        .thermalCurrentStateLabel: "現在の温度状態",
        .thermalHotPredictionLabel: "高温までの予測",
        .thermalRemainingLabel: "残り撮影可能時間",
        .thermalBottleneckLabel: "制限要因",
        .thermalStorageRateLabel: "ビットレート / 空き容量",
        .qualityStandardShort: "標準",
        .powerTierLabel: "発熱・電力バランス",
        .powerTierHigh: "高負荷",
        .powerTierBalanced: "バランス",
        .powerTierCool: "低温省電",
        .autoModeShort: "AUTO",
        .autoReasonBright60fps: "自動 HDR · 明るい環境 → 60fps HDR",
        .autoReasonLowLight4K: "自動 HDR · 室内/暗所 → 4K 30fps HDR",
        .autoReasonWarmStepDown: "自動 HDR · 温度上昇 → 35Mbps で 4K HDR 維持 + EIS オフ",
        .autoReasonHot1KHDR: "自動 HDR · 高温保護 → 1K 30fps 標準 HDR",
        .coolingAutoDimToggle: "録画 12 秒後にプレビューを自動オフ（OLED 省電冷却）",
        .coolingAutoEISOffToggle: "ジンバル・固定・発熱時に EIS を自動オフ",
        .coolingDimTapToWake: "プレビュー停止中（省電） · タップで復帰",
        .pausedViewfinderDimmingHint: "冷却のためファインダーをまもなくオフ · タップで維持",
        .pausedViewfinderSleepingHint: "ファインダー休止中（冷却） · タップで復帰",
        .blackoutPreviewButtonLabel: "プレビューをオフにして省電",
        .blackoutPreviewActiveHint: "プレビュー停止中（省電） · タップで復帰",
        .blackoutDoubleKnockWakeToggle: "側面・背面・ジンバルを2回軽くノックして復帰",
        .blackoutBlowWakeToggle: "2回短く息を吹きかけて復帰（防風・任意）",
        .lockDarkScreenButtonLabel: "暗画面ロックモード",
        .darkScreenLockedTitle: "暗画面ロック中",
        .slideToUnlockHint: "スライドでロック解除",
        .tapLockedScreenFeedback: "ロック中 · 下のバーをスライドして解除",
        .autoLockDarkScreenToggle: "暗画面時に自動ロック（スライド解除）",
        .previewBrightnessLockedHint: "明るさロック中 · タップで自動モードへ",
        .unlockAutoBrightnessAction: "自動",
        .previewBrightnessLabel: "プレビュー輝度",

        .libraryTitle: "空間ライブラリ",
        .exportLayout: "3D 書き出し形式",
        .saveDestination: "保存先",
        .swapEyes: "左右の目を入れ替え",
        .conversionSectionHeader: "3D 変換と保存先",
        .conversionSectionFooter: "MV-HEVC 空間ビデオを Meta Quest / YouTube 3D 向けの SBS・上下 3D MP4 に変換、または写真 / USB-C 外部ストレージへ直接保存します。",
        .recordedClipsFormat: "録画済みクリップ（%d）",
        .noClipsTitle: "空間クリップがありません",
        .noClipsDescription: "「撮影」タブで 4K HDR または 1080p 60fps の空間ビデオを撮影すると、ここで 3D プレビューや一括変換ができます。",
        .openCaptureStudio: "撮影スタジオを開く",
        .selectedCountFormat: "%d 件を選択中",
        .batchConvert: "一括変換",

        .aiCopilotTitle: "AI コパイロット",
        .aiOnDeviceAssistant: "オンデバイス MCP アシスタント",
        .aiDockKitReady: "DockKit 待機中",
        .aiBackendButton: "バックエンド",
        .aiInputPlaceholder: "画質・EV・ジンバル操作や温度予測を指示…",
        .aiQuickPrompt1: "4K 30fps HDR に切替えてゼブラをオン",
        .aiQuickPrompt2: "高温予測と残り撮影可能時間を確認",
        .aiQuickPrompt3: "Flow 3 Pro の DockKit トラッキングを開始",
        .aiQuickPrompt4: "露出を -0.3 EV に設定してピント固定",

        .opticsTitle: "光学・キャリブレーション",
        .languageSectionHeader: "言語（中 / EN / 日 / 한）",
        .languagePickerLabel: "アプリ言語",
        .languageSectionFooter: "繁体字中国語・英語・日本語・韓国語を即座に切り替え、または iOS システム言語に従います。",
        .thermalSectionHeader: "高温予測と連続撮影可能時間",
        .mcpSectionHeader: "AI エージェント連携（MCP Service / MCP Pages）",
        .dockKitSectionHeader: "Apple DockKit 電動ジンバル（Flow 3 Pro NFC）",
        .calibrationSectionHeader: "ステレオ光学キャリブレーション",
        .benchmarksSectionHeader: "容量・ハードウェア基準",

        .warnPortraitBlocked: "水平ステレオ基線を合わせるため、iPhone を横向きにしてください。",
        .warnThermalWarning: "本体温度が上昇しています。4K HDR 録画は短めに区切ることを推奨します。",
        .warnThermalCriticalStop: "本体が高温です。冷却モードで録画継続中（短時間撮影を推奨）。",
        .warnLowStorage: "空き容量が残り 2 分未満です。",
        .warnRouteAFallback: "Route A には iOS 18 以降が必要です。Route B へ自動切替しました。",
        .warnMVHEVCUnsupported: "このデバイスではハードウェア MV-HEVC に対応していません。",
        .warnMultiCamUnsupported: "このデバイスではデュアルカメラ同時撮影に対応していません。"
    ]

    private static let koTable: [L10nKey: String] = [
        .tabCapture: "촬영",
        .tabLibrary: "보관함",
        .tabAIChat: "AI 챗",
        .tabOptics: "광학 설정",

        .modeSpatialVideo: "공간 비디오",
        .modeSpatialPhoto: "공간 사진",
        .modeStandardVideo: "비디오",
        .modeStandardPhoto: "사진",
        .hintPhotoQuickTake: "탭하여 공간 사진 · 길게 눌러 QuickTake 녹화",
        .hintPhotoQuickTake2D: "탭하여 사진 · 길게 눌러 QuickTake 녹화",
        .hintTapFocusSlideEV: "탭하여 초점 · 위아래 슬라이드로 노출 EV 조절",
        .hintQuickTakeRelease: "손을 떼면 QuickTake 공간 녹화를 종료합니다",
        .hintRecordingActive: "녹화 중 · 왼쪽 일시정지 · 오른쪽 공간 사진",
        .hintRecordingActive2D: "녹화 중 · 왼쪽 일시정지 · 오른쪽 사진",
        .hintRecordingPaused: "일시정지 · 왼쪽 재개 · 오른쪽 공간 사진",
        .hintRecordingPaused2D: "일시정지 · 왼쪽 재개 · 오른쪽 사진",
        .pausedBadgeLabel: "일시정지",
        .toolFocus: "초점",
        .toolMFLock: "초점고정",
        .toolTorch: "조명",
        .toolTimer: "타이머",
        .toolZebra: "지브라",
        .toolPeaking: "피킹",
        .doneButton: "완료",
        .selectButton: "선택",
        .previewEmptyStatus: "촬영된 공간 사진이나 비디오가 아직 없습니다",
        .previewVideoTitle: "공간 비디오 미리보기",
        .previewPhotoTitle: "공간 사진 미리보기",
        .saveToPhotos: "사진 앱에 저장",
        .view3D: "3D 보기",
        .previewLoadFailed: "미리보기를 불러올 수 없습니다",

        .thermalNominal: "정상",
        .thermalWarm: "약간 따뜻함",
        .thermalHot: "고온 주의",
        .thermalCritical: "과열 보호",
        .thermalHotInFormat: "약 %@ 후 고온",
        .thermalRemainingFormat: "남은 촬영 약 %@",
        .thermalCurrentlyHot: "기기가 뜨겁습니다. 짧은 클립 촬영을 권장합니다",
        .thermalLimitReached: "발열 한계 도달 — 식힌 후 다시 촬영하세요",
        .thermalStopShort: "냉각 필요",
        .thermalForecastTitle: "발열 예측 및 남은 촬영 시간",
        .thermalLimitByHeat: "기기 발열",
        .thermalLimitByStorage: "저장 공간",
        .thermalCurrentStateLabel: "현재 온도 상태",
        .thermalHotPredictionLabel: "고온 도달 예상",
        .thermalRemainingLabel: "남은 안전 촬영 시간",
        .thermalBottleneckLabel: "주요 제한 요인",
        .thermalStorageRateLabel: "비트레이트 / 여유 공간",
        .qualityStandardShort: "표준",
        .powerTierLabel: "전력·발열 평가",
        .powerTierHigh: "고전력",
        .powerTierBalanced: "균형",
        .powerTierCool: "저발열",
        .autoModeShort: "AUTO",
        .autoReasonBright60fps: "자동 HDR · 밝은 환경 → 60fps HDR",
        .autoReasonLowLight4K: "자동 HDR · 실내/저조도 → 4K 30fps HDR",
        .autoReasonWarmStepDown: "자동 HDR · 미열 → 35Mbps로 4K HDR 유지 + EIS 끔",
        .autoReasonHot1KHDR: "자동 HDR · 고온 보호 → 1K 30fps 표준 HDR",
        .coolingAutoDimToggle: "녹화 12초 후 뷰파인더 자동 끄기 (OLED 절전 냉각)",
        .coolingAutoEISOffToggle: "짐벌·초점고정·발열 시 EIS 자동 해제",
        .coolingDimTapToWake: "뷰파인더 꺼짐 (절전) · 탭하여 켜기",
        .pausedViewfinderDimmingHint: "냉각을 위해 뷰파인더가 곧 꺼집니다 · 탭하여 유지",
        .pausedViewfinderSleepingHint: "뷰파인더 꺼짐 (냉각 중) · 탭하여 켜기",
        .blackoutPreviewButtonLabel: "뷰파인더 끄기 (절전)",
        .blackoutPreviewActiveHint: "뷰파인더 꺼짐 (절전) · 탭하여 켜기",
        .blackoutDoubleKnockWakeToggle: "측면/후면/짐벌 가볍게 두 번 두드려 깨우기",
        .blackoutBlowWakeToggle: "두 번 짧게 불어 깨우기 (바람 오작동 방지·선택)",
        .lockDarkScreenButtonLabel: "다크 화면 잠금 모드",
        .darkScreenLockedTitle: "다크 화면 잠금됨",
        .slideToUnlockHint: "밀어서 잠금 해제",
        .tapLockedScreenFeedback: "잠금됨 · 아래 슬라이더를 밀어 해제",
        .autoLockDarkScreenToggle: "다크 화면 시 자동 잠금 (밀어서 해제)",
        .previewBrightnessLockedHint: "밝기 잠금됨 · 자물쇠를 탭하여 자동 복귀",
        .unlockAutoBrightnessAction: "자동",
        .previewBrightnessLabel: "뷰파인더 밝기",

        .libraryTitle: "공간 보관함",
        .exportLayout: "3D 내보내기 레이아웃",
        .saveDestination: "저장 위치",
        .swapEyes: "좌/우안 전환",
        .conversionSectionHeader: "3D 변환 및 저장 위치",
        .conversionSectionFooter: "MV-HEVC 공간 비디오를 Meta Quest / YouTube 3D용 Full/Half SBS 또는 상하 3D MP4로 변환하거나 사진 / USB-C 외장 스토리지에 직접 저장합니다.",
        .recordedClipsFormat: "녹화된 클립 (%d)",
        .noClipsTitle: "아직 공간 클립이 없습니다",
        .noClipsDescription: "촬영 탭에서 4K HDR 또는 1080p 60fps 공간 비디오를 녹화하면 3D 미리보기 및 일괄 변환을 사용할 수 있습니다.",
        .openCaptureStudio: "촬영 스튜디오 열기",
        .selectedCountFormat: "%d개 선택됨",
        .batchConvert: "일괄 변환",

        .aiCopilotTitle: "AI 코파일럿",
        .aiOnDeviceAssistant: "온디바이스 MCP 어시스턴트",
        .aiDockKitReady: "DockKit 준비됨",
        .aiBackendButton: "백엔드",
        .aiInputPlaceholder: "화질, 노출 EV, 짐벌 제어 또는 발열 예측 문의…",
        .aiQuickPrompt1: "4K 30fps HDR로 전환하고 지브라 켜기",
        .aiQuickPrompt2: "현재 발열 예측과 남은 촬영 시간 확인",
        .aiQuickPrompt3: "Flow 3 Pro DockKit 추적 시작",
        .aiQuickPrompt4: "노출을 -0.3 EV로 맞추고 초점 고정",

        .opticsTitle: "광학 및 캘리브레이션",
        .languageSectionHeader: "언어 (중 / EN / 일 / 한)",
        .languagePickerLabel: "앱 언어",
        .languageSectionFooter: "번체 중국어, 영어, 일본어, 한국어를 즉시 전환하거나 iOS 시스템 언어를 따릅니다.",
        .thermalSectionHeader: "고온 예측 및 촬영 가능 시간",
        .mcpSectionHeader: "AI 에이전트 제어 (MCP Service & MCP Pages)",
        .dockKitSectionHeader: "Apple DockKit 전동 짐벌 (Flow 3 Pro NFC)",
        .calibrationSectionHeader: "스테레오 광학 캘리브레이션",
        .benchmarksSectionHeader: "저장 용량 및 하드웨어 기준",

        .warnPortraitBlocked: "수평 스테레오 기준선을 맞추려면 iPhone을 가로로 돌리세요.",
        .warnThermalWarning: "기기가 뜨겁습니다. 4K HDR 녹화는 짧게 나누어 촬영하세요.",
        .warnThermalCriticalStop: "기기 과열 — 냉각 모드 활성화됨. 짧은 촬영을 권장합니다.",
        .warnLowStorage: "남은 저장 공간이 2분 미만입니다.",
        .warnRouteAFallback: "Route A는 iOS 18 이상이 필요합니다. Route B로 자동 전환되었습니다.",
        .warnMVHEVCUnsupported: "이 기기에서는 하드웨어 MV-HEVC 인코딩을 지원하지 않습니다.",
        .warnMultiCamUnsupported: "이 기기에서는 듀얼 카메라 동시 촬영을 지원하지 않습니다."
    ]
}

extension ThermalLevel {
    public func localizedLabel(in language: CameraDuoLanguage) -> String {
        switch self {
        case .nominal: return language.string(.thermalNominal)
        case .fair: return language.string(.thermalWarm)
        case .serious: return language.string(.thermalHot)
        case .critical: return language.string(.thermalCritical)
        }
    }
}

extension RecordingGuardrailWarning {
    public func localizedMessage(in language: CameraDuoLanguage) -> String {
        switch self {
        case .portraitOrientationBlocked: return language.string(.warnPortraitBlocked)
        case .thermalWarning: return language.string(.warnThermalWarning)
        case .thermalCriticalStop: return language.string(.warnThermalCriticalStop)
        case .lowStorageWarning: return language.string(.warnLowStorage)
        case .routeAFallbackToRouteB: return language.string(.warnRouteAFallback)
        case .mvhevcUnsupported: return language.string(.warnMVHEVCUnsupported)
        case .multiCamUnsupported: return language.string(.warnMultiCamUnsupported)
        }
    }
}
