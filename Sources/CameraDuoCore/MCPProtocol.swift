import Foundation

/// Minimal HTTP/1.1 request parsed from a raw socket buffer.
public struct MCPHTTPRequest: Equatable, Sendable {
    public let method: String
    public let path: String
    public let query: [String: String]
    public let headers: [String: String]
    public let body: Data
    public let remoteAddress: String?

    public init(
        method: String,
        path: String,
        query: [String: String] = [:],
        headers: [String: String] = [:],
        body: Data = Data(),
        remoteAddress: String? = nil
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
        self.remoteAddress = remoteAddress
    }

    /// Parses a complete HTTP/1.1 request buffer. Returns `nil` if headers are incomplete.
    public static func parse(_ data: Data, remoteAddress: String? = nil) -> MCPHTTPRequest? {
        let separator = Data([13, 10, 13, 10]) // \r\n\r\n
        guard let sepRange = data.range(of: separator) else { return nil }
        let headerData = data.subdata(in: data.startIndex..<sepRange.lowerBound)
        guard let headerString = String(data: headerData, encoding: .utf8) else { return nil }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let targetParts = rawTarget.split(separator: "?", maxSplits: 1)
        let path = String(targetParts[0])

        var query: [String: String] = [:]
        if targetParts.count == 2 {
            for pair in targetParts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 {
                    let k = String(kv[0]).removingPercentEncoding ?? String(kv[0])
                    let v = String(kv[1]).removingPercentEncoding ?? String(kv[1])
                    query[k] = v
                }
            }
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        let body = data.subdata(in: sepRange.upperBound..<data.endIndex)
        if let lenStr = headers["content-length"], let expected = Int(lenStr), body.count < expected {
            return nil
        }

        return MCPHTTPRequest(method: method, path: path, query: query, headers: headers, body: body, remoteAddress: remoteAddress)
    }

    /// Human-readable caller identity shown in the iPhone Face ID / Touch ID authorization prompt.
    public func callerDisplayName(initializedClientName: String? = nil) -> String {
        let headerClient = headers["x-client-name"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let initClient = initializedClientName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let uaToken: String? = headers["user-agent"]?
            .split(separator: " ")
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let baseName: String
        if let headerClient, !headerClient.isEmpty {
            baseName = headerClient
        } else if let initClient, !initClient.isEmpty {
            baseName = initClient
        } else if let uaToken, !uaToken.isEmpty {
            baseName = uaToken
        } else {
            baseName = "AI Client"
        }

        if let addr = remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
           !addr.isEmpty, addr != "127.0.0.1", addr != "::1" {
            return "\(baseName) (\(addr))"
        }
        return baseName
    }

    public var bearerToken: String? {
        if let auth = headers["authorization"], auth.lowercased().hasPrefix("bearer ") {
            return String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        if let key = headers["x-mcp-key"], !key.isEmpty {
            return key
        }
        return nil
    }

    /// True when the TCP peer itself is loopback (`127.0.0.1`, `::1`, `::ffff:127.0.0.1`, `localhost`).
    public var isLoopbackRemoteAddress: Bool {
        guard let raw = remoteAddress?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return false
        }
        return raw == "127.0.0.1" || raw == "::1" || raw == "::ffff:127.0.0.1" || raw == "localhost"
    }

    /// True when the browser's `Origin` (or `Referer` fallback) is strictly a `localhost` / `127.0.0.1` / `::1` webapp.
    public var isLocalhostWebappOrigin: Bool {
        let candidates = [headers["origin"], headers["referer"]].compactMap { $0 }
        for raw in candidates {
            guard let url = URL(string: raw),
                  let host = url.host?.lowercased() else {
                continue
            }
            if host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]" {
                return true
            }
        }
        return false
    }

    /// True when the request comes from loopback or a `localhost` webapp.
    public var isLocalhostClient: Bool {
        isLoopbackRemoteAddress || isLocalhostWebappOrigin
    }
}

/// Minimal HTTP/1.1 response ready to send over `NWConnection`.
public struct MCPHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let reasonPhrase: String
    public let contentType: String
    public let body: Data
    public let extraHeaders: [String: String]

    public init(
        statusCode: Int,
        reasonPhrase: String,
        contentType: String = "application/json; charset=utf-8",
        body: Data = Data(),
        extraHeaders: [String: String] = [:]
    ) {
        self.statusCode = statusCode
        self.reasonPhrase = reasonPhrase
        self.contentType = contentType
        self.body = body
        self.extraHeaders = extraHeaders
    }

    public func serialize() -> Data {
        var head = "HTTP/1.1 \(statusCode) \(reasonPhrase)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        head += "Access-Control-Allow-Headers: Content-Type, Authorization, X-MCP-Key, Mcp-Session-Id\r\n"
        head += "Access-Control-Allow-Private-Network: true\r\n"
        for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            head += "\(k): \(v)\r\n"
        }
        head += "Connection: close\r\n\r\n"

        var output = Data(head.utf8)
        output.append(body)
        return output
    }
}

/// Lightweight JSON value representation for cross-platform MCP JSON-RPC 2.0 payloads.
public enum MCPJSONValue: Equatable, Codable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([MCPJSONValue])
    case object([String: MCPJSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([MCPJSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: MCPJSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .number(let n): try container.encode(n)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var doubleValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var intValue: Int? {
        if case .number(let n) = self { return Int(n.rounded()) }
        return nil
    }

    public var arrayValue: [MCPJSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var objectValue: [String: MCPJSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }
}

/// Snapshot of a recorded clip exposed through MCP tools/resources.
public struct MCPClipSummary: Equatable, Codable, Sendable {
    public let id: String
    public let filename: String
    public let profileId: String
    public let profileName: String
    public let durationSeconds: Double
    public let fileSizeBytes: UInt64

    public init(
        id: String,
        filename: String,
        profileId: String,
        profileName: String,
        durationSeconds: Double,
        fileSizeBytes: UInt64
    ) {
        self.id = id
        self.filename = filename
        self.profileId = profileId
        self.profileName = profileName
        self.durationSeconds = durationSeconds
        self.fileSizeBytes = fileSizeBytes
    }
}

/// Live app state snapshot returned by `get_camera_state` and `GET /state`.
public struct MCPAppStateSnapshot: Equatable, Codable, Sendable {
    public let activeProfileId: String
    public let activeProfileName: String
    public let route: String
    public let resolution: String
    public let frameRate: Int
    public let hdrMode: String
    public let bitrateMbps: Double
    public let isRecording: Bool
    public let isPaused: Bool
    public let canStartRecording: Bool
    public let orientation: String
    public let isLandscape: Bool
    public let isCapturingSpatial3D: Bool
    public let hudTiltDegrees: Double
    public let thermalLevel: String
    public let estimatedSecondsUntilHot: Double
    public let remainingRecordableSeconds: Double
    public let limitingFactor: String
    public let warnings: [String]
    public let mediaKind: String
    public let activeLens: String
    public let equivalentFocalLengthMm: Int
    public let focusMode: String
    public let liveLensPosition: Double
    public let meteringMode: String
    public let liveISO: Double?
    public let liveExposureDurationSeconds: Double?
    public let liveShutterSpeedFormatted: String?
    public let lensApertureFNumber: Double?
    public let ambientLightLevel: String
    public let cameraHardwareSuspended: Bool
    public let exposureBiasEV: Double
    public let isAEAFLocked: Bool
    public let isFocusLocked: Bool
    public let manualLensPosition: Double
    public let torchMode: String
    public let timerSeconds: Int
    public let showZebraOverexposure: Bool
    public let showFocusPeaking: Bool
    public let showHorizonGrid: Bool
    public let showHorizonLevel: Bool
    public let saveDestination: String
    public let previewMode: String
    public let clipCount: Int
    public let appleNativeGuardrailMode: Bool
    public let previewBrightness: Double
    public let isPreviewBrightnessLocked: Bool
    public let screenBrightness: Double
    public let viewfinderPowerSavePhase: String
    public let isPreviewBlackoutActive: Bool
    public let isBlackoutScreenLocked: Bool
    public let autoLockDarkScreenEnabled: Bool
    public let isIdleTimerDisabled: Bool
    public let autoDimScreenDuringRecording: Bool
    public let autoDisableEISForCooling: Bool
    public let doubleKnockToWakeEnabled: Bool
    public let blowToWakeEnabled: Bool
    public let autoSaveToPhotos: Bool
    public let isAutoQualityEnabled: Bool
    public let qualityLadderIndex: Int
    public let language: String
    public let batteryLevel: Double
    public let batteryState: String
    public let isLowPowerModeEnabled: Bool
    public let availableStorageGB: Double
    public let zoomFactor: Double
    public let supportsManualZoom: Bool
    public let supportsUltraWideZoom: Bool
    public let isRouteASpatialCaptureEnabled: Bool
    public let isRouteASpatialCaptureSupported: Bool
    public let isDocked: Bool
    public let dynamicEISMarginPercent: Int
    public let subjectTrackingEnabled: Bool
    public let isSubjectPinned: Bool
    public let activeTrackedSubject: String?
    public let mcpWriteUnlocked: Bool
    public let mcpWriteUnlockRemainingSeconds: Int

    public init(
        controller: RecordingSessionController,
        tools: ViewfinderToolsState,
        previewMode: StereoPreviewMode,
        clipCount: Int,
        appleNativeGuardrailMode: Bool = false,
        previewBrightness: Double = 1.0,
        isPreviewBrightnessLocked: Bool = false,
        screenBrightness: Double = 1.0,
        viewfinderPowerSavePhase: String = "awake",
        isPreviewBlackoutActive: Bool = false,
        isBlackoutScreenLocked: Bool = false,
        autoLockDarkScreenEnabled: Bool = false,
        isIdleTimerDisabled: Bool = false,
        autoDimScreenDuringRecording: Bool = true,
        autoDisableEISForCooling: Bool = true,
        doubleKnockToWakeEnabled: Bool = false,
        blowToWakeEnabled: Bool = false,
        autoSaveToPhotos: Bool = true,
        isAutoQualityEnabled: Bool = true,
        qualityLadderIndex: Int = 1,
        language: String = "system",
        batteryLevel: Double = -1.0,
        batteryState: String = "unknown",
        isLowPowerModeEnabled: Bool = false,
        supportsManualZoom: Bool = true,
        supportsUltraWideZoom: Bool = true,
        isRouteASpatialCaptureEnabled: Bool = false,
        isRouteASpatialCaptureSupported: Bool = false,
        isDocked: Bool = false,
        dynamicEISMarginPercent: Int = 0,
        subjectTrackingEnabled: Bool = false,
        isSubjectPinned: Bool = false,
        activeTrackedSubject: String? = nil,
        hudTiltDegrees: Double = 0.0,
        activeLens: String? = nil,
        focusMode: String = "continuous-af",
        liveLensPosition: Double? = nil,
        meteringMode: String = "center-weighted-continuous",
        liveISO: Double? = nil,
        liveExposureDurationSeconds: Double? = nil,
        lensApertureFNumber: Double? = nil,
        ambientLightLevel: String = "moderate-or-low",
        cameraHardwareSuspended: Bool = false,
        mcpWriteUnlocked: Bool = false,
        mcpWriteUnlockRemainingSeconds: Int = 0
    ) {
        self.activeProfileId = controller.activeProfile.id
        self.activeProfileName = controller.activeProfile.name
        self.route = controller.activeProfile.route.rawValue
        self.resolution = "\(controller.activeProfile.dimensions.width)x\(controller.activeProfile.dimensions.height)"
        self.frameRate = controller.activeProfile.frameRate
        self.hdrMode = controller.activeProfile.hdrMode.rawValue
        self.bitrateMbps = controller.activeProfile.targetBitrateMbps
        self.isRecording = controller.phase.isRecording
        self.isPaused = controller.phase.isPaused
        self.canStartRecording = controller.canStartRecording
        self.orientation = controller.orientation.rawValue
        self.isLandscape = controller.orientation.isHorizontalStereoAligned
        self.isCapturingSpatial3D = controller.isCapturingSpatial3D
        self.hudTiltDegrees = (hudTiltDegrees * 10.0).rounded() / 10.0
        self.thermalLevel = controller.thermalLevel.label
        let forecast = ThermalEndurancePredictor.predict(
            profile: controller.activeProfile,
            thermalLevel: controller.thermalLevel,
            availableStorageBytes: controller.capabilities.availableStorageBytes,
            isTorchOn: tools.torchMode != .off
        )
        self.estimatedSecondsUntilHot = forecast.estimatedSecondsUntilHot
        self.remainingRecordableSeconds = forecast.remainingRecordableSeconds
        self.limitingFactor = forecast.limitingFactor.rawValue
        self.warnings = controller.warnings.map(\.rawValue).sorted()
        self.mediaKind = tools.mediaKind.rawValue
        if let activeLens {
            self.activeLens = activeLens
        } else if controller.isCapturingSpatial3D && tools.zoomFactor >= 0.99 {
            self.activeLens = "dual-wide-spatial-3d"
        } else if tools.zoomFactor < 0.99 {
            self.activeLens = "ultra-wide-0.5x"
        } else if tools.zoomFactor >= 1.95 {
            self.activeLens = "wide-\(Int(tools.zoomFactor.rounded()))x-crop"
        } else {
            self.activeLens = "wide-1x"
        }
        self.equivalentFocalLengthMm = tools.zoomFactor < 0.75 ? 13 : Int((24.0 * tools.zoomFactor).rounded())
        self.focusMode = focusMode
        self.liveLensPosition = liveLensPosition ?? tools.manualLensPosition
        self.meteringMode = meteringMode
        self.liveISO = liveISO.map { ($0 * 10.0).rounded() / 10.0 }
        self.liveExposureDurationSeconds = liveExposureDurationSeconds
        if let sec = liveExposureDurationSeconds, sec > 0 {
            if sec >= 0.5 {
                self.liveShutterSpeedFormatted = String(format: "%.2fs", sec)
            } else {
                self.liveShutterSpeedFormatted = "1/\(max(1, Int((1.0 / sec).rounded())))s"
            }
        } else {
            self.liveShutterSpeedFormatted = nil
        }
        self.lensApertureFNumber = lensApertureFNumber.map { ($0 * 100.0).rounded() / 100.0 }
        self.ambientLightLevel = ambientLightLevel
        self.cameraHardwareSuspended = cameraHardwareSuspended
        self.exposureBiasEV = tools.exposureBiasEV
        self.isAEAFLocked = tools.isAEAFLocked
        self.isFocusLocked = tools.isFocusLocked
        self.manualLensPosition = tools.manualLensPosition
        self.torchMode = tools.torchMode.rawValue
        self.timerSeconds = tools.timerOption.rawValue
        self.showZebraOverexposure = tools.showZebraOverexposure
        self.showFocusPeaking = tools.showFocusPeaking
        self.showHorizonGrid = tools.showHorizonGrid
        self.showHorizonLevel = tools.showHorizonLevel
        self.saveDestination = tools.saveDestination.rawValue
        self.previewMode = previewMode.displayName
        self.clipCount = clipCount
        self.appleNativeGuardrailMode = appleNativeGuardrailMode
        self.previewBrightness = previewBrightness
        self.isPreviewBrightnessLocked = isPreviewBrightnessLocked
        self.screenBrightness = screenBrightness
        self.viewfinderPowerSavePhase = viewfinderPowerSavePhase
        self.isPreviewBlackoutActive = isPreviewBlackoutActive
        self.isBlackoutScreenLocked = isBlackoutScreenLocked
        self.autoLockDarkScreenEnabled = autoLockDarkScreenEnabled
        self.isIdleTimerDisabled = isIdleTimerDisabled
        self.autoDimScreenDuringRecording = autoDimScreenDuringRecording
        self.autoDisableEISForCooling = autoDisableEISForCooling
        self.doubleKnockToWakeEnabled = doubleKnockToWakeEnabled
        self.blowToWakeEnabled = blowToWakeEnabled
        self.autoSaveToPhotos = autoSaveToPhotos
        self.isAutoQualityEnabled = isAutoQualityEnabled
        self.qualityLadderIndex = qualityLadderIndex
        self.language = language
        self.batteryLevel = batteryLevel
        self.batteryState = batteryState
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.availableStorageGB = (Double(controller.capabilities.availableStorageBytes) / 1_000_000_000.0 * 100.0).rounded() / 100.0
        self.zoomFactor = tools.zoomFactor
        self.supportsManualZoom = supportsManualZoom
        self.supportsUltraWideZoom = supportsUltraWideZoom
        self.isRouteASpatialCaptureEnabled = isRouteASpatialCaptureEnabled
        self.isRouteASpatialCaptureSupported = isRouteASpatialCaptureSupported
        self.isDocked = isDocked
        self.dynamicEISMarginPercent = dynamicEISMarginPercent
        self.subjectTrackingEnabled = subjectTrackingEnabled
        self.isSubjectPinned = isSubjectPinned
        self.activeTrackedSubject = activeTrackedSubject
        self.mcpWriteUnlocked = mcpWriteUnlocked
        self.mcpWriteUnlockRemainingSeconds = mcpWriteUnlockRemainingSeconds
    }
}

/// Result returned by on-device biometric / passcode MCP write authorization (`request_write_unlock`).
public struct MCPWriteUnlockResult: Equatable, Codable, Sendable {
    public let unlocked: Bool
    public let expiresInSeconds: Int
    public let method: String
    public let message: String

    public init(unlocked: Bool, expiresInSeconds: Int, method: String, message: String) {
        self.unlocked = unlocked
        self.expiresInSeconds = expiresInSeconds
        self.method = method
        self.message = message
    }
}

/// Bridge protocol implemented by the live iOS ViewModel (or an in-memory test double).
public protocol CameraDuoMCPActionHandler: Sendable {
    func getAppState() async -> MCPAppStateSnapshot
    func getCalibration() async -> StereoCalibrationProfile
    func listClips() async -> [MCPClipSummary]
    func selectProfile(profileId: String, customBitrateMbps: Double?) async throws -> MCPAppStateSnapshot
    func updateViewfinderTools(_ patch: [String: MCPJSONValue]) async throws -> MCPAppStateSnapshot
    func configureAppSettings(_ patch: [String: MCPJSONValue]) async throws -> MCPAppStateSnapshot
    func updateCalibration(_ patch: [String: MCPJSONValue]) async throws -> StereoCalibrationProfile
    func startRecording() async throws -> MCPAppStateSnapshot
    func stopRecording() async throws -> MCPAppStateSnapshot
    func exportClip3D(clipId: String, format: StereoExportFormat, swapEyes: Bool) async throws -> String
    func getDockKitState() async -> DockKitGimbalState
    func configureDockKit(_ patch: [String: MCPJSONValue]) async throws -> DockKitGimbalState
    func controlDockKitGimbal(action: String, arguments: [String: MCPJSONValue]) async throws -> DockKitGimbalState
    func setZoomFactor(_ zoom: Double) async throws -> MCPAppStateSnapshot
    func getCinemaControls() async -> CinemaProControlsState
    func setCinemaControls(_ patch: [String: MCPJSONValue]) async throws -> CinemaProControlsState
    func getSubjectTrackerState() async -> SubjectTrackerState
    func configureSubjectTracker(_ patch: [String: MCPJSONValue]) async throws -> SubjectTrackerState
    func captureStillPhoto() async throws -> String
    func togglePauseRecording() async throws -> MCPAppStateSnapshot
    func latestPreviewJPEG() async -> Data?
    func isWriteAccessUnlocked() async -> Bool
    func requestWriteUnlock(reason: String, durationSeconds: TimeInterval) async -> MCPWriteUnlockResult
    func requestWriteUnlock(client: String, reason: String, durationSeconds: TimeInterval) async -> MCPWriteUnlockResult
}

public extension CameraDuoMCPActionHandler {
    func isWriteAccessUnlocked() async -> Bool { false }
    func requestWriteUnlock(reason: String, durationSeconds: TimeInterval) async -> MCPWriteUnlockResult {
        MCPWriteUnlockResult(
            unlocked: false,
            expiresInSeconds: 0,
            method: "unavailable",
            message: "Biometric unlock is not configured on this handler."
        )
    }
    func requestWriteUnlock(client: String, reason: String, durationSeconds: TimeInterval) async -> MCPWriteUnlockResult {
        await requestWriteUnlock(reason: "\(client): \(reason)", durationSeconds: durationSeconds)
    }

    func configureAppSettings(_ patch: [String: MCPJSONValue]) async throws -> MCPAppStateSnapshot {
        try await updateViewfinderTools(patch)
    }

    func setZoomFactor(_ zoom: Double) async throws -> MCPAppStateSnapshot {
        await getAppState()
    }

    func getCinemaControls() async -> CinemaProControlsState {
        CinemaProControlsState()
    }

    func setCinemaControls(_ patch: [String: MCPJSONValue]) async throws -> CinemaProControlsState {
        await getCinemaControls()
    }

    func getSubjectTrackerState() async -> SubjectTrackerState {
        SubjectTrackerState()
    }

    func configureSubjectTracker(_ patch: [String: MCPJSONValue]) async throws -> SubjectTrackerState {
        await getSubjectTrackerState()
    }

    func captureStillPhoto() async throws -> String {
        "captured"
    }

    func togglePauseRecording() async throws -> MCPAppStateSnapshot {
        await getAppState()
    }

    func latestPreviewJPEG() async -> Data? {
        nil
    }
}

/// Deep-link command parsed from `cameraduo://` URLs so Apple Shortcuts, Siri, and on-device
/// Phone AI apps can trigger Spatial capture, zoom, cinema settings, or subject tracking in 1 tap.
public struct CameraDuoDeepLink: Equatable, Sendable {
    public let host: String
    public let action: String?
    public let profileId: String?
    public let zoomFactor: Double?
    public let hdrEnabled: Bool?
    public let focusLocked: Bool?
    public let trackEnabled: Bool?
    public let trackCategories: [TrackableSubjectCategory]?
    public let autoFollowDockKit: Bool?
    public let enableMCP: Bool?
    public let cinemaShutterAngle: Int?
    public let cinemaISO: Double?
    public let cinemaKelvin: Double?
    public let cinemaAppleLog: Bool?
    public let cinemaFrameGuide: String?

    public static func parse(_ url: URL) -> CameraDuoDeepLink? {
        guard url.scheme?.lowercased() == "cameraduo" else { return nil }
        let host = (url.host ?? "capture").lowercased()
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var params: [String: String] = [:]
        for item in components?.queryItems ?? [] {
            if let v = item.value {
                params[item.name.lowercased()] = v
            }
        }
        let boolParam: (String) -> Bool? = { key in
            guard let raw = params[key]?.lowercased() else { return nil }
            if ["1", "true", "yes", "on"].contains(raw) { return true }
            if ["0", "false", "no", "off"].contains(raw) { return false }
            return nil
        }
        let parsedCategories: [TrackableSubjectCategory]? = params["categories"]
            .or(params["track"])
            .map { raw in
                raw.split(separator: ",")
                    .compactMap { TrackableSubjectCategory(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) }
            }
        return CameraDuoDeepLink(
            host: host,
            action: params["action"]?.lowercased(),
            profileId: params["profile"],
            zoomFactor: params["zoom"].flatMap(Double.init),
            hdrEnabled: boolParam("hdr"),
            focusLocked: boolParam("focuslock"),
            trackEnabled: boolParam("enabled") ?? (parsedCategories != nil ? true : nil),
            trackCategories: parsedCategories,
            autoFollowDockKit: boolParam("autofollow"),
            enableMCP: boolParam("enable"),
            cinemaShutterAngle: params["shutter"].flatMap(Int.init),
            cinemaISO: params["iso"].flatMap(Double.init),
            cinemaKelvin: params["wb"].flatMap(Double.init),
            cinemaAppleLog: boolParam("log"),
            cinemaFrameGuide: params["guide"]
        )
    }
}

private extension Optional where Wrapped == String {
    func or(_ fallback: String?) -> String? {
        if let self, !self.isEmpty { return self }
        return fallback
    }
}

/// Errors returned cleanly as MCP JSON-RPC tool errors.
public enum CameraDuoMCPError: Error, Equatable, LocalizedError {
    case invalidParameter(String)
    case actionBlocked(String)
    case clipNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .invalidParameter(let msg): return msg
        case .actionBlocked(let msg): return msg
        case .clipNotFound(let id): return "Clip not found: \(id)"
        }
    }
}

/// Cross-platform MCP 2025-03-26 JSON-RPC 2.0 & HTTP router powering Camera Duo's in-app MCP Service and MCP Page.
public final class CameraDuoMCPRouter: @unchecked Sendable {
    public static let protocolVersion = "2025-03-26"
    public static let serverName = "cameraduo-ios"
    public static let serverVersion = "1.6.0"

    private let handler: any CameraDuoMCPActionHandler
    private let requiredToken: String?
    private let allowBiometricWriteUnlock: Bool
    private let allowLocalhostBypass: Bool
    private let httpsPort: UInt16?
    private let webModuleProvider: (@Sendable (String) -> Data?)?
    private let staticFileProvider: (@Sendable (String) -> (data: Data, contentType: String)?)?
    private let tlsCertificateProvider: (@Sendable () -> SelfSignedTLSCertificate?)?
    private let clientInfoLock = NSLock()
    private var lastInitializedClientName: String?

    private func recordInitializedClientName(_ name: String?) {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return }
        clientInfoLock.lock()
        lastInitializedClientName = trimmed
        clientInfoLock.unlock()
    }

    private func currentInitializedClientName() -> String? {
        clientInfoLock.lock()
        defer { clientInfoLock.unlock() }
        return lastInitializedClientName
    }

    public init(
        handler: any CameraDuoMCPActionHandler,
        requiredToken: String? = nil,
        allowBiometricWriteUnlock: Bool = false,
        allowLocalhostBypass: Bool? = nil,
        httpsPort: UInt16? = nil,
        webModuleProvider: (@Sendable (String) -> Data?)? = nil,
        staticFileProvider: (@Sendable (String) -> (data: Data, contentType: String)?)? = nil,
        tlsCertificateProvider: (@Sendable () -> SelfSignedTLSCertificate?)? = nil
    ) {
        self.handler = handler
        self.requiredToken = requiredToken
        self.allowBiometricWriteUnlock = allowBiometricWriteUnlock
        self.allowLocalhostBypass = allowLocalhostBypass ?? allowBiometricWriteUnlock
        self.httpsPort = httpsPort
        self.webModuleProvider = webModuleProvider
        self.staticFileProvider = staticFileProvider
        self.tlsCertificateProvider = tlsCertificateProvider
    }

    private func hasValidBearerToken(_ request: MCPHTTPRequest) -> Bool {
        guard let expected = requiredToken, !expected.isEmpty else { return true }
        if request.bearerToken == expected { return true }
        if request.query["token"] == expected { return true }
        return false
    }

    private func shouldBypassPhoneAuthorization(_ request: MCPHTTPRequest) -> Bool {
        allowLocalhostBypass && request.isLocalhostClient
    }

    private func isReadAuthorized(_ request: MCPHTTPRequest) -> Bool {
        allowBiometricWriteUnlock || shouldBypassPhoneAuthorization(request) || hasValidBearerToken(request)
    }

    private static let readOnlyToolNames: Set<String> = [
        "get_camera_state",
        "list_capture_profiles",
        "list_recorded_clips",
        "get_calibration",
        "get_dockkit_status",
        "request_write_unlock"
    ]

    /// Routes an incoming HTTP request across `/health`, `/state`, `/mcp`, `/mcp.html`, `/web/*.mjs`,
    /// and the Phone-AI REST API (`/api/v1/status`, `/api/v1/tracker`, `/api/v1/preview.jpg`, `/api/v1/command`, `/api/v1/openapi.json`).
    public func handleHTTP(_ request: MCPHTTPRequest) async -> MCPHTTPResponse {
        if request.method == "OPTIONS" {
            return MCPHTTPResponse(statusCode: 204, reasonPhrase: "No Content")
        }

        switch (request.method, request.path) {
        case ("GET", "/health"):
            let localhostBypass = shouldBypassPhoneAuthorization(request)
            let writeUnlocked: Bool
            if localhostBypass {
                writeUnlocked = true
            } else {
                writeUnlocked = await handler.isWriteAccessUnlocked()
            }
            var healthFields: [String: MCPJSONValue] = [
                "ok": .bool(true),
                "service": .string(Self.serverName),
                "version": .string(Self.serverVersion),
                "protocolVersion": .string(Self.protocolVersion),
                "biometricWriteUnlockSupported": .bool(allowBiometricWriteUnlock),
                "tokenOptional": .bool(allowBiometricWriteUnlock),
                "localhostBypass": .bool(localhostBypass),
                "authorizationFlow": .string(localhostBypass ? "localhost-bypass" : "client-triggered-biometric"),
                "writeAccessUnlocked": .bool(writeUnlocked),
                "endpoints": .object([
                    "mcpService": .string("/mcp"),
                    "mcpPage": .string("/mcp.html"),
                    "remoteControl": .string("/app"),
                    "state": .string("/state"),
                    "restAuthorize": .string("/api/v1/authorize"),
                    "restStatus": .string("/api/v1/status"),
                    "restTracker": .string("/api/v1/tracker"),
                    "restPreviewJPEG": .string("/api/v1/preview.jpg"),
                    "restCommand": .string("/api/v1/command"),
                    "openAPI": .string("/api/v1/openapi.json"),
                    "tlsCertDER": .string("/tls-cert.cer"),
                    "tlsCertPEM": .string("/tls-cert.pem")
                ])
            ]
            if let httpsPort {
                healthFields["httpsPort"] = .number(Double(httpsPort))
                healthFields["selfSignedHTTPS"] = .bool(true)
            }
            let payload = encodeJSON(healthFields)
            return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: payload)

        case ("GET", "/tls-cert.cer"):
            guard let cert = tlsCertificateProvider?() else {
                return MCPHTTPResponse(
                    statusCode: 404,
                    reasonPhrase: "Not Found",
                    body: Data("{\"error\":\"Self-signed HTTPS certificate not initialized\"}".utf8)
                )
            }
            return MCPHTTPResponse(
                statusCode: 200,
                reasonPhrase: "OK",
                contentType: "application/pkix-cert",
                body: cert.derData,
                extraHeaders: ["Content-Disposition": "attachment; filename=\"CameraDuo-Local-HTTPS.cer\""]
            )

        case ("GET", "/tls-cert.pem"):
            guard let cert = tlsCertificateProvider?() else {
                return MCPHTTPResponse(
                    statusCode: 404,
                    reasonPhrase: "Not Found",
                    body: Data("{\"error\":\"Self-signed HTTPS certificate not initialized\"}".utf8)
                )
            }
            return MCPHTTPResponse(
                statusCode: 200,
                reasonPhrase: "OK",
                contentType: "application/x-pem-file",
                body: Data(cert.pemString.utf8),
                extraHeaders: ["Content-Disposition": "attachment; filename=\"CameraDuo-Local-HTTPS.pem\""]
            )

        case ("GET", "/state"):
            let snapshot = await handler.getAppState()
            let data = (try? JSONEncoder().encode(snapshot)) ?? Data("{}".utf8)
            return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: data)

        case ("GET", "/api/v1/status"):
            guard isReadAuthorized(request) else {
                return MCPHTTPResponse(
                    statusCode: 401,
                    reasonPhrase: "Unauthorized",
                    body: Data("{\"error\":\"Missing or invalid Authorization Bearer token / X-MCP-Key / ?token=\"}".utf8)
                )
            }
            let snapshot = await handler.getAppState()
            let cinema = await handler.getCinemaControls()
            let tracker = await handler.getSubjectTrackerState()
            let dockKit = await handler.getDockKitState()
            let combined = RESTCombinedStatus(
                service: Self.serverName,
                version: Self.serverVersion,
                localhostBypass: shouldBypassPhoneAuthorization(request),
                camera: snapshot,
                cinema: cinema,
                tracker: tracker,
                dockKit: dockKit
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = (try? encoder.encode(combined)) ?? Data("{}".utf8)
            return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: data)

        case ("GET", "/api/v1/tracker"):
            guard isReadAuthorized(request) else {
                return MCPHTTPResponse(
                    statusCode: 401,
                    reasonPhrase: "Unauthorized",
                    body: Data("{\"error\":\"Missing or invalid Authorization Bearer token / X-MCP-Key / ?token=\"}".utf8)
                )
            }
            let tracker = await handler.getSubjectTrackerState()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = (try? encoder.encode(tracker)) ?? Data("{}".utf8)
            return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: data)

        case ("GET", "/api/v1/preview.jpg"):
            guard isReadAuthorized(request) else {
                return MCPHTTPResponse(
                    statusCode: 401,
                    reasonPhrase: "Unauthorized",
                    body: Data("{\"error\":\"Missing or invalid Authorization Bearer token / X-MCP-Key / ?token=\"}".utf8)
                )
            }
            if let jpeg = await handler.latestPreviewJPEG(), !jpeg.isEmpty {
                return MCPHTTPResponse(
                    statusCode: 200,
                    reasonPhrase: "OK",
                    contentType: "image/jpeg",
                    body: jpeg
                )
            }
            return MCPHTTPResponse(
                statusCode: 503,
                reasonPhrase: "Service Unavailable",
                body: Data("{\"error\":\"Live preview frame not yet ready\"}".utf8)
            )

        case ("GET", "/api/v1/openapi.json"):
            return MCPHTTPResponse(
                statusCode: 200,
                reasonPhrase: "OK",
                body: Data(Self.openAPISpecJSON.utf8)
            )

        case ("GET", "/api/v1/tools.json"):
            let payload = encodeJSON(["tools": .array(Self.toolDefinitions)])
            return MCPHTTPResponse(
                statusCode: 200,
                reasonPhrase: "OK",
                body: payload
            )

        case ("POST", "/api/v1/authorize"):
            if shouldBypassPhoneAuthorization(request) {
                let bypass = MCPWriteUnlockResult(
                    unlocked: true,
                    expiresInSeconds: 3600,
                    method: "localhost-bypass",
                    message: "Localhost webapp authorized without phone prompt."
                )
                let data = (try? JSONEncoder().encode(bypass)) ?? Data("{}".utf8)
                return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: data)
            }
            guard allowBiometricWriteUnlock || hasValidBearerToken(request) else {
                return MCPHTTPResponse(
                    statusCode: 401,
                    reasonPhrase: "Unauthorized",
                    body: Data("{\"error\":\"Biometric client authorization is disabled and no valid Bearer token was supplied.\"}".utf8)
                )
            }
            let obj = (try? JSONDecoder().decode(MCPJSONValue.self, from: request.body))?.objectValue ?? [:]
            let explicitClient = obj["client"]?.stringValue
            let caller = request.callerDisplayName(initializedClientName: explicitClient ?? currentInitializedClientName())
            let reason = obj["reason"]?.stringValue ?? "Authorize camera control"
            let mins = min(max(obj["durationMinutes"]?.intValue ?? 15, 1), 60)
            let unlock = await handler.requestWriteUnlock(
                client: caller,
                reason: reason,
                durationSeconds: TimeInterval(mins * 60)
            )
            let data = (try? JSONEncoder().encode(unlock)) ?? Data("{}".utf8)
            return MCPHTTPResponse(
                statusCode: unlock.unlocked ? 200 : 403,
                reasonPhrase: unlock.unlocked ? "OK" : "Forbidden",
                body: data
            )

        case ("POST", "/api/v1/command"):
            if !hasValidBearerToken(request) && !shouldBypassPhoneAuthorization(request) {
                guard allowBiometricWriteUnlock else {
                    return MCPHTTPResponse(
                        statusCode: 401,
                        reasonPhrase: "Unauthorized",
                        body: Data("{\"error\":\"Missing or invalid Authorization Bearer token / X-MCP-Key / ?token=\"}".utf8)
                    )
                }
                if !(await handler.isWriteAccessUnlocked()) {
                    let caller = request.callerDisplayName(initializedClientName: currentInitializedClientName())
                    let unlock = await handler.requestWriteUnlock(
                        client: caller,
                        reason: "Run REST camera command",
                        durationSeconds: 900
                    )
                    guard unlock.unlocked else {
                        return MCPHTTPResponse(
                            statusCode: 403,
                            reasonPhrase: "Forbidden",
                            body: Data("{\"error\":\"Authorization pending or denied on iPhone. Approve the Face ID / Touch ID prompt triggered by your client.\"}".utf8)
                        )
                    }
                }
            }
            return await handleRESTCommand(body: request.body)

        case ("GET", "/app"), ("GET", "/app/"), ("GET", "/remote"):
            if let asset = staticFileProvider?("app/index.html") {
                return MCPHTTPResponse(
                    statusCode: 200,
                    reasonPhrase: "OK",
                    contentType: asset.contentType,
                    body: asset.data
                )
            }
            return MCPHTTPResponse(
                statusCode: 200,
                reasonPhrase: "OK",
                contentType: "text/html; charset=utf-8",
                body: Data(Self.renderInAppMCPPageHTML().utf8)
            )

        case ("GET", "/"), ("GET", "/mcp.html"):
            if let asset = staticFileProvider?("mcp.html") {
                return MCPHTTPResponse(
                    statusCode: 200,
                    reasonPhrase: "OK",
                    contentType: asset.contentType,
                    body: asset.data
                )
            }
            let html = Data(Self.renderInAppMCPPageHTML().utf8)
            return MCPHTTPResponse(
                statusCode: 200,
                reasonPhrase: "OK",
                contentType: "text/html; charset=utf-8",
                body: html
            )

        case ("GET", let p) where p.hasPrefix("/web/") && p.hasSuffix(".mjs"):
            let filename = String(p.dropFirst("/web/".count))
            guard !filename.contains("/"), !filename.contains("..") else {
                return MCPHTTPResponse(
                    statusCode: 404,
                    reasonPhrase: "Not Found",
                    body: Data("{\"error\":\"WebMCP module not found\"}".utf8)
                )
            }
            if let asset = staticFileProvider?("web/\(filename)") {
                return MCPHTTPResponse(
                    statusCode: 200,
                    reasonPhrase: "OK",
                    contentType: asset.contentType,
                    body: asset.data
                )
            }
            if let data = webModuleProvider?(filename) {
                return MCPHTTPResponse(
                    statusCode: 200,
                    reasonPhrase: "OK",
                    contentType: "text/javascript; charset=utf-8",
                    body: data
                )
            }
            return MCPHTTPResponse(
                statusCode: 404,
                reasonPhrase: "Not Found",
                body: Data("{\"error\":\"WebMCP module not found\"}".utf8)
            )

        case ("GET", let p) where p.hasPrefix("/") && !p.contains(".."):
            let rel = String(p.dropFirst())
            if !rel.isEmpty, let asset = staticFileProvider?(rel) {
                return MCPHTTPResponse(
                    statusCode: 200,
                    reasonPhrase: "OK",
                    contentType: asset.contentType,
                    body: asset.data
                )
            }
            return MCPHTTPResponse(
                statusCode: 404,
                reasonPhrase: "Not Found",
                body: Data("{\"error\":\"Not found\"}".utf8)
            )

        case ("POST", "/mcp"):
            let hasToken = hasValidBearerToken(request)
            let bypass = shouldBypassPhoneAuthorization(request)
            if !hasToken && !bypass && !allowBiometricWriteUnlock {
                return MCPHTTPResponse(
                    statusCode: 401,
                    reasonPhrase: "Unauthorized",
                    body: Data("{\"error\":\"Missing or invalid Authorization Bearer token / X-MCP-Key\"}".utf8)
                )
            }
            return await handleJSONRPC(body: request.body, hasValidBearerToken: hasToken || bypass, request: request)

        default:
            return MCPHTTPResponse(
                statusCode: 404,
                reasonPhrase: "Not Found",
                body: Data("{\"error\":\"Not found\"}".utf8)
            )
        }
    }

    private struct RESTCombinedStatus: Codable {
        let service: String
        let version: String
        let localhostBypass: Bool
        let camera: MCPAppStateSnapshot
        let cinema: CinemaProControlsState
        let tracker: SubjectTrackerState
        let dockKit: DockKitGimbalState
    }

    /// Lightweight 1-call Phone-AI REST command endpoint (`POST /api/v1/command`) for Shortcuts & local AI apps.
    private func handleRESTCommand(body: Data) async -> MCPHTTPResponse {
        guard let raw = try? JSONDecoder().decode(MCPJSONValue.self, from: body),
              let obj = raw.objectValue,
              let action = obj["action"]?.stringValue?.lowercased() else {
            return MCPHTTPResponse(
                statusCode: 400,
                reasonPhrase: "Bad Request",
                body: Data("{\"ok\":false,\"error\":\"Expected JSON object with string 'action'\"}".utf8)
            )
        }

        do {
            let resultPayload: String
            switch action {
            case "photo", "capture_photo":
                let saved = try await handler.captureStillPhoto()
                resultPayload = String(data: encodeJSON(["ok": .bool(true), "action": .string(action), "result": .string(saved)]), encoding: .utf8) ?? "{}"
            case "start_recording", "record":
                let snap = try await handler.startRecording()
                resultPayload = encodeToString(snap)
            case "stop_recording", "stop":
                let snap = try await handler.stopRecording()
                resultPayload = encodeToString(snap)
            case "pause", "resume", "pause_or_resume":
                let snap = try await handler.togglePauseRecording()
                resultPayload = encodeToString(snap)
            case "zoom":
                let factor = obj["zoomFactor"]?.doubleValue ?? obj["value"]?.doubleValue ?? 1.0
                let snap = try await handler.setZoomFactor(factor)
                resultPayload = encodeToString(snap)
            case "profile":
                let id = obj["profileId"]?.stringValue ?? SpatialCaptureProfile.routeB4K30HDR.id
                let snap = try await handler.selectProfile(profileId: id, customBitrateMbps: obj["bitrateMbps"]?.doubleValue)
                resultPayload = encodeToString(snap)
            case "controls", "viewfinder":
                let snap = try await handler.updateViewfinderTools(obj)
                resultPayload = encodeToString(snap)
            case "settings", "app_settings":
                let snap = try await handler.configureAppSettings(obj)
                resultPayload = encodeToString(snap)
            case "track", "subject_tracker":
                let tracker = try await handler.configureSubjectTracker(obj)
                resultPayload = encodeToString(tracker)
            case "cinema":
                let cinema = try await handler.setCinemaControls(obj)
                resultPayload = encodeToString(cinema)
            case "dockkit":
                let subAction = obj["gimbalAction"]?.stringValue
                if let subAction {
                    let state = try await handler.controlDockKitGimbal(action: subAction, arguments: obj)
                    resultPayload = encodeToString(state)
                } else {
                    let state = try await handler.configureDockKit(obj)
                    resultPayload = encodeToString(state)
                }
            default:
                return MCPHTTPResponse(
                    statusCode: 400,
                    reasonPhrase: "Bad Request",
                    body: Data("{\"ok\":false,\"error\":\"Unsupported action: \(action)\"}".utf8)
                )
            }
            return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: Data(resultPayload.utf8))
        } catch {
            let err = encodeJSON(["ok": .bool(false), "error": .string(error.localizedDescription)])
            return MCPHTTPResponse(statusCode: 409, reasonPhrase: "Conflict", body: err)
        }
    }

    /// Processes a single JSON-RPC 2.0 MCP request payload.
    public func handleJSONRPC(body: Data, hasValidBearerToken: Bool = true, request: MCPHTTPRequest? = nil) async -> MCPHTTPResponse {
        guard let raw = try? JSONDecoder().decode(MCPJSONValue.self, from: body),
              let obj = raw.objectValue,
              let method = obj["method"]?.stringValue else {
            let err = jsonRPCError(id: .null, code: -32700, message: "Parse error: invalid JSON-RPC 2.0 request")
            return MCPHTTPResponse(statusCode: 400, reasonPhrase: "Bad Request", body: err)
        }

        let id = obj["id"] ?? .null
        let params = obj["params"]?.objectValue ?? [:]

        switch method {
        case "notifications/initialized":
            return MCPHTTPResponse(statusCode: 202, reasonPhrase: "Accepted")

        case "ping":
            return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: jsonRPCResult(id: id, result: .object([:])))

        case "initialize":
            if let clientName = params["clientInfo"]?.objectValue?["name"]?.stringValue {
                recordInitializedClientName(clientName)
            }
            let result: MCPJSONValue = .object([
                "protocolVersion": .string(Self.protocolVersion),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)]),
                    "resources": .object(["subscribe": .bool(false), "listChanged": .bool(false)])
                ]),
                "serverInfo": .object([
                    "name": .string(Self.serverName),
                    "version": .string(Self.serverVersion)
                ])
            ])
            return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: jsonRPCResult(id: id, result: result))

        case "tools/list":
            let result: MCPJSONValue = .object([
                "tools": .array(Self.toolDefinitions)
            ])
            return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: jsonRPCResult(id: id, result: result))

        case "tools/call":
            guard let name = params["name"]?.stringValue else {
                return MCPHTTPResponse(
                    statusCode: 200,
                    reasonPhrase: "OK",
                    body: jsonRPCError(id: id, code: -32602, message: "Missing required parameter 'name'")
                )
            }
            let args = params["arguments"]?.objectValue ?? [:]
            let caller = request?.callerDisplayName(initializedClientName: currentInitializedClientName())
                ?? currentInitializedClientName()
                ?? "AI Client"
            if !hasValidBearerToken && !Self.readOnlyToolNames.contains(name) {
                let alreadyUnlocked = await handler.isWriteAccessUnlocked()
                if !alreadyUnlocked {
                    let unlock = await handler.requestWriteUnlock(
                        client: caller,
                        reason: "Run \(name) on Camera Duo",
                        durationSeconds: 900
                    )
                    if !unlock.unlocked {
                        let denied: MCPJSONValue = .object([
                            "content": .array([.object(["type": .string("text"), "text": .string("Authorization not granted on iPhone: \(unlock.message) Retry to trigger Face ID / Touch ID prompt on iPhone.")])]),
                            "isError": .bool(true)
                        ])
                        return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: jsonRPCResult(id: id, result: denied))
                    }
                }
            }
            let result = await dispatchToolCall(name: name, arguments: args, caller: caller)
            return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: jsonRPCResult(id: id, result: result))

        case "resources/list":
            let resources: MCPJSONValue = .object([
                "resources": .array([
                    .object([
                        "uri": .string("cameraduo://state"),
                        "name": .string("Live Camera & Recording State"),
                        "mimeType": .string("application/json")
                    ]),
                    .object([
                        "uri": .string("cameraduo://calibration"),
                        "name": .string("Stereo Optical Calibration"),
                        "mimeType": .string("application/json")
                    ]),
                    .object([
                        "uri": .string("cameraduo://profiles"),
                        "name": .string("Spatial Capture Presets"),
                        "mimeType": .string("application/json")
                    ]),
                    .object([
                        "uri": .string("cameraduo://clips"),
                        "name": .string("Recorded Spatial Clips"),
                        "mimeType": .string("application/json")
                    ]),
                    .object([
                        "uri": .string("cameraduo://dockkit"),
                        "name": .string("Apple DockKit Gimbal Status (Flow 3 Pro)"),
                        "mimeType": .string("application/json")
                    ]),
                    .object([
                        "uri": .string("cameraduo://tracker"),
                        "name": .string("AI Subject Tracker (Face, Animal, Vehicle, Ball)"),
                        "mimeType": .string("application/json")
                    ]),
                    .object([
                        "uri": .string("cameraduo://cinema"),
                        "name": .string("Blackmagic Cinema Pro Controls"),
                        "mimeType": .string("application/json")
                    ])
                ])
            ])
            return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: jsonRPCResult(id: id, result: resources))

        case "resources/read":
            guard let uri = params["uri"]?.stringValue else {
                return MCPHTTPResponse(
                    statusCode: 200,
                    reasonPhrase: "OK",
                    body: jsonRPCError(id: id, code: -32602, message: "Missing required parameter 'uri'")
                )
            }
            return await handleResourceRead(id: id, uri: uri)

        default:
            return MCPHTTPResponse(
                statusCode: 200,
                reasonPhrase: "OK",
                body: jsonRPCError(id: id, code: -32601, message: "Method not found: \(method)")
            )
        }
    }

    private func handleResourceRead(id: MCPJSONValue, uri: String) async -> MCPHTTPResponse {
        let jsonText: String
        switch uri {
        case "cameraduo://state":
            jsonText = encodeToString(await handler.getAppState())
        case "cameraduo://calibration":
            jsonText = encodeToString(await handler.getCalibration())
        case "cameraduo://profiles":
            jsonText = encodeToString(SpatialCaptureProfile.allPresets)
        case "cameraduo://clips":
            jsonText = encodeToString(await handler.listClips())
        case "cameraduo://dockkit":
            jsonText = encodeToString(await handler.getDockKitState())
        case "cameraduo://tracker":
            jsonText = encodeToString(await handler.getSubjectTrackerState())
        case "cameraduo://cinema":
            jsonText = encodeToString(await handler.getCinemaControls())
        default:
            return MCPHTTPResponse(
                statusCode: 200,
                reasonPhrase: "OK",
                body: jsonRPCError(id: id, code: -32602, message: "Unknown resource URI: \(uri)")
            )
        }

        let result: MCPJSONValue = .object([
            "contents": .array([
                .object([
                    "uri": .string(uri),
                    "mimeType": .string("application/json"),
                    "text": .string(jsonText)
                ])
            ])
        ])
        return MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: jsonRPCResult(id: id, result: result))
    }

    private func dispatchToolCall(name: String, arguments: [String: MCPJSONValue], caller: String = "AI Client") async -> MCPJSONValue {
        do {
            let text: String
            switch name {
            case "get_camera_state":
                text = encodeToString(await handler.getAppState())

            case "list_capture_profiles":
                text = encodeToString(SpatialCaptureProfile.allPresets)

            case "list_recorded_clips":
                text = encodeToString(await handler.listClips())

            case "get_calibration":
                let cal = await handler.getCalibration()
                let state = await handler.getAppState()
                let profile = SpatialCaptureProfile.allPresets.first(where: { $0.id == state.activeProfileId }) ?? .routeB4K30HDR
                let descriptor = MVHEVCDescriptor.make(profile: profile, calibration: cal)
                let combined: [String: MCPJSONValue] = [
                    "baselineMillimeters": .number(cal.baselineMillimeters),
                    "horizontalFOVDegrees": .number(cal.horizontalFOVDegrees),
                    "ultraWideCropScale": .number(cal.ultraWideCropScale),
                    "verticalRectificationOffset": .number(cal.verticalRectificationOffset),
                    "rollCorrectionDegrees": .number(cal.rollCorrectionDegrees),
                    "convergenceShiftNormalized": .number(cal.convergenceShiftNormalized),
                    "mvhevcSummary": .object(descriptor.compressionPropertiesSummary().mapValues { .string($0) })
                ]
                text = String(data: encodeJSON(combined), encoding: .utf8) ?? "{}"

            case "select_capture_profile":
                guard let profileId = arguments["profileId"]?.stringValue else {
                    throw CameraDuoMCPError.invalidParameter("Missing required string parameter 'profileId'.")
                }
                let bitrate = arguments["bitrateMbps"]?.doubleValue
                text = encodeToString(try await handler.selectProfile(profileId: profileId, customBitrateMbps: bitrate))

            case "set_viewfinder_controls":
                text = encodeToString(try await handler.updateViewfinderTools(arguments))

            case "configure_app_settings":
                text = encodeToString(try await handler.configureAppSettings(arguments))

            case "update_stereo_calibration":
                text = encodeToString(try await handler.updateCalibration(arguments))

            case "start_recording":
                text = encodeToString(try await handler.startRecording())

            case "stop_recording":
                text = encodeToString(try await handler.stopRecording())

            case "export_clip_3d":
                guard let clipId = arguments["clipId"]?.stringValue else {
                    throw CameraDuoMCPError.invalidParameter("Missing required string parameter 'clipId'.")
                }
                let formatRaw = arguments["format"]?.stringValue ?? StereoExportFormat.sideBySideFull.rawValue
                guard let format = StereoExportFormat(rawValue: formatRaw) else {
                    throw CameraDuoMCPError.invalidParameter("Unsupported 3D export format: \(formatRaw)")
                }
                let swap = arguments["swapEyes"]?.boolValue ?? false
                let outPath = try await handler.exportClip3D(clipId: clipId, format: format, swapEyes: swap)
                text = String(data: encodeJSON(["exportedPath": .string(outPath), "format": .string(format.rawValue)]), encoding: .utf8) ?? "{}"

            case "get_dockkit_status":
                text = encodeToString(await handler.getDockKitState())

            case "set_dockkit_tracking":
                text = encodeToString(try await handler.configureDockKit(arguments))

            case "control_dockkit_gimbal":
                guard let action = arguments["action"]?.stringValue else {
                    throw CameraDuoMCPError.invalidParameter("Missing required string parameter 'action'.")
                }
                text = encodeToString(try await handler.controlDockKitGimbal(action: action, arguments: arguments))

            case "set_zoom_factor":
                guard let factor = arguments["zoomFactor"]?.doubleValue else {
                    throw CameraDuoMCPError.invalidParameter("Missing required number parameter 'zoomFactor'.")
                }
                text = encodeToString(try await handler.setZoomFactor(factor))

            case "set_cinema_controls":
                text = encodeToString(try await handler.setCinemaControls(arguments))

            case "set_subject_tracker":
                text = encodeToString(try await handler.configureSubjectTracker(arguments))

            case "capture_spatial_photo":
                let saved = try await handler.captureStillPhoto()
                text = String(data: encodeJSON(["captured": .string(saved)]), encoding: .utf8) ?? "{}"

            case "pause_or_resume_recording":
                text = encodeToString(try await handler.togglePauseRecording())

            case "request_write_unlock":
                let reason = arguments["reason"]?.stringValue ?? "Authorize camera write controls"
                let mins = min(max(arguments["durationMinutes"]?.intValue ?? 15, 1), 60)
                let unlockRes = await handler.requestWriteUnlock(client: caller, reason: reason, durationSeconds: TimeInterval(mins * 60))
                text = encodeToString(unlockRes)

            default:
                return toolErrorResult("Unknown tool: \(name)")
            }

            return .object([
                "content": .array([
                    .object(["type": .string("text"), "text": .string(text)])
                ]),
                "isError": .bool(false)
            ])
        } catch {
            return toolErrorResult(error.localizedDescription)
        }
    }

    private func toolErrorResult(_ message: String) -> MCPJSONValue {
        .object([
            "content": .array([
                .object(["type": .string("text"), "text": .string(message)])
            ]),
            "isError": .bool(true)
        ])
    }

    private func jsonRPCResult(id: MCPJSONValue, result: MCPJSONValue) -> Data {
        encodeJSON([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result
        ])
    }

    private func jsonRPCError(id: MCPJSONValue, code: Int, message: String) -> Data {
        encodeJSON([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .number(Double(code)),
                "message": .string(message)
            ])
        ])
    }

    private func encodeJSON(_ dict: [String: MCPJSONValue]) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(MCPJSONValue.object(dict))) ?? Data("{}".utf8)
    }

    private func encodeToString<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value), let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    // MARK: - Canonical MCP Tool Schemas (Shared by In-App Service & In-App MCP Page)

    public static let toolDefinitions: [MCPJSONValue] = [
        toolSchema(
            name: "get_camera_state",
            title: "Get Live Camera State",
            description: "Inspect active capture preset, route, HDR mode, EV bias, AE/AF lock, thermal level, orientation, and recording status on the iPhone.",
            properties: [:],
            required: [],
            readOnly: true
        ),
        toolSchema(
            name: "list_capture_profiles",
            title: "List Spatial Capture Profiles",
            description: "List all available Route A and Route B spatial video capture presets with resolution, FPS, HDR mode, and bitrate bounds.",
            properties: [:],
            required: [],
            readOnly: true
        ),
        toolSchema(
            name: "list_recorded_clips",
            title: "List Recorded Spatial Clips",
            description: "List recorded MV-HEVC spatial video clips stored on the device.",
            properties: [:],
            required: [],
            readOnly: true
        ),
        toolSchema(
            name: "get_calibration",
            title: "Get Stereo Optical Calibration",
            description: "Read current Ultra-Wide crop scale, vertical rectification, roll alignment, convergence shift, and MV-HEVC metadata summary.",
            properties: [:],
            required: [],
            readOnly: true
        ),
        toolSchema(
            name: "select_capture_profile",
            title: "Select Spatial Capture Profile",
            description: "Switch the live iPhone camera to a specified spatial capture profile and optional bitrate. Only invoke when explicitly requested by the human user.",
            properties: [
                "profileId": .object([
                    "type": .string("string"),
                    "description": .string("Preset ID: route-b-4k30-hdr, route-b-1080p60-hdr, route-b-4k30-sdr, or route-a-1080p30-native")
                ]),
                "bitrateMbps": .object([
                    "type": .string("number"),
                    "description": .string("Optional custom target MV-HEVC bitrate in Mbps")
                ])
            ],
            required: ["profileId"],
            readOnly: false
        ),
        toolSchema(
            name: "set_viewfinder_controls",
            title: "Configure Pro Viewfinder, Brightness & OLED Power Controls",
            description: "Adjust exposure bias (EV), torch, self-timer, zebra, focus peaking, grid, preview brightness (0.0-1.0), Always-On OLED blackout, Apple Native Guardrail Mode, touch-free wake toggles, media kind, or save destination. Only invoke when explicitly requested by the human user.",
            properties: [
                "mediaKind": .object(["type": .string("string"), "enum": .array([.string("spatial-video"), .string("spatial-photo")])]),
                "exposureBiasEV": .object(["type": .string("number"), "minimum": .number(-2.0), "maximum": .number(2.0)]),
                "torchMode": .object(["type": .string("string"), "enum": .array([.string("off"), .string("auto"), .string("on")])]),
                "timerSeconds": .object(["type": .string("integer"), "enum": .array([.number(0), .number(3), .number(10)])]),
                "showZebraOverexposure": .object(["type": .string("boolean")]),
                "showFocusPeaking": .object(["type": .string("boolean")]),
                "showHorizonGrid": .object(["type": .string("boolean")]),
                "showHorizonLevel": .object(["type": .string("boolean")]),
                "saveDestination": .object(["type": .string("string"), "enum": .array([.string("photos-library"), .string("app-files"), .string("external-usb")])]),
                "lockAEAF": .object(["type": .string("boolean")]),
                "lockFocus": .object(["type": .string("boolean")]),
                "manualLensPosition": .object(["type": .string("number"), "minimum": .number(0.0), "maximum": .number(1.0)]),
                "previewBrightness": .object(["type": .string("number"), "minimum": .number(0.0), "maximum": .number(1.0)]),
                "viewfinderBlackout": .object(["type": .string("boolean")]),
                "appleNativeGuardrailMode": .object(["type": .string("boolean")]),
                "doubleKnockToWakeEnabled": .object(["type": .string("boolean")]),
                "blowToWakeEnabled": .object(["type": .string("boolean")])
            ],
            required: [],
            readOnly: false
        ),
        toolSchema(
            name: "update_stereo_calibration",
            title: "Update Stereo Optical Calibration",
            description: "Fine-tune Metal stereo rectification parameters (crop scale, vertical offset, roll, convergence). Only invoke when explicitly requested by the human user.",
            properties: [
                "ultraWideCropScale": .object(["type": .string("number")]),
                "verticalRectificationOffset": .object(["type": .string("number")]),
                "rollCorrectionDegrees": .object(["type": .string("number")]),
                "convergenceShiftNormalized": .object(["type": .string("number")])
            ],
            required: [],
            readOnly: false
        ),
        toolSchema(
            name: "start_recording",
            title: "Start Spatial Video Recording",
            description: "Start recording a live spatial video on the iPhone if orientation, thermal, and storage guardrails pass. Only invoke when explicitly requested by the human user.",
            properties: [:],
            required: [],
            readOnly: false
        ),
        toolSchema(
            name: "stop_recording",
            title: "Stop Spatial Video Recording",
            description: "Stop the active spatial video recording and finalize the MV-HEVC .mov file. Only invoke when explicitly requested by the human user.",
            properties: [:],
            required: [],
            readOnly: false
        ),
        toolSchema(
            name: "export_clip_3d",
            title: "Export Spatial Clip to 3D Format",
            description: "Convert a recorded MV-HEVC clip to Side-by-Side or Over-Under 3D MP4. Only invoke when explicitly requested by the human user.",
            properties: [
                "clipId": .object(["type": .string("string"), "description": .string("UUID of the clip from list_recorded_clips")]),
                "format": .object(["type": .string("string"), "enum": .array([.string("mvhevc-native"), .string("sbs-full"), .string("sbs-half"), .string("ou-full"), .string("ou-half")])]),
                "swapEyes": .object(["type": .string("boolean")])
            ],
            required: ["clipId"],
            readOnly: false
        ),
        toolSchema(
            name: "get_dockkit_status",
            title: "Get Apple DockKit Gimbal Status",
            description: "Inspect NFC-connected Apple DockKit gimbal status (e.g. Insta360 Flow 3 Pro), tracking mode, framing position, stereo-safe velocity limits, and live yaw/pitch/roll angles.",
            properties: [:],
            required: [],
            readOnly: true
        ),
        toolSchema(
            name: "set_dockkit_tracking",
            title: "Configure Apple DockKit Tracking & Framing",
            description: "Set tracking mode (system-tracking, custom-stereo-tracking, manual-locked), framing position (automatic, center, left, right), or stereo-safe speed limits on a DockKit gimbal like Flow 3 Pro. Only invoke when explicitly requested by the human user.",
            properties: [
                "trackingMode": .object(["type": .string("string"), "enum": .array([.string("system-tracking"), .string("custom-stereo-tracking"), .string("manual-locked")])]),
                "framingPosition": .object(["type": .string("string"), "enum": .array([.string("automatic"), .string("center"), .string("left"), .string("right")])]),
                "stereoSafeSpeedLimitEnabled": .object(["type": .string("boolean")])
            ],
            required: [],
            readOnly: false
        ),
        toolSchema(
            name: "control_dockkit_gimbal",
            title: "Control Apple DockKit Gimbal Motion",
            description: "Send a physical command to the connected DockKit gimbal (recenter, animate yes/no/wakeup/kapow, or set pan/tilt velocity). Only invoke when explicitly requested by the human user.",
            properties: [
                "action": .object(["type": .string("string"), "enum": .array([.string("recenter"), .string("animate"), .string("velocity")])]),
                "animation": .object(["type": .string("string"), "enum": .array([.string("wakeup"), .string("yes"), .string("no"), .string("kapow")])]),
                "yawSpeedRadPerSec": .object(["type": .string("number")]),
                "pitchSpeedRadPerSec": .object(["type": .string("number")])
            ],
            required: ["action"],
            readOnly: false
        ),
        toolSchema(
            name: "set_zoom_factor",
            title: "Set Optical / Multi-Lens Zoom",
            description: "Switch smoothly between 0.5x Ultra-Wide, 1x Wide, 2x, and 3x telephoto zoom.",
            properties: [
                "zoomFactor": .object(["type": .string("number"), "minimum": .number(0.5), "maximum": .number(3.0)])
            ],
            required: ["zoomFactor"],
            readOnly: false
        ),
        toolSchema(
            name: "set_cinema_controls",
            title: "Configure Blackmagic Cinema Pro Controls",
            description: "Adjust shutter angle (180°, 90°, 270°, 360°, auto), manual ISO, Kelvin white balance, Apple Log color space, frame guides (2.39:1, 1.85:1, 16:9), or cinema HUD.",
            properties: [
                "shutterAngle": .object(["type": .string("string"), "enum": .array([.string("auto"), .string("90"), .string("180"), .string("270"), .string("360")])]),
                "manualISO": .object(["type": .string("number"), "minimum": .number(50), "maximum": .number(3200)]),
                "whiteBalanceKelvin": .object(["type": .string("number"), "minimum": .number(2500), "maximum": .number(8500)]),
                "colorSpace": .object(["type": .string("string"), "enum": .array([.string("rec709"), .string("hlg-hdr"), .string("apple-log")])]),
                "frameGuide": .object(["type": .string("string"), "enum": .array([.string("off"), .string("2.39:1"), .string("1.85:1"), .string("16:9"), .string("4:3"), .string("1:1")])]),
                "showCinemaHUD": .object(["type": .string("boolean")]),
                "reset": .object(["type": .string("boolean")])
            ],
            required: [],
            readOnly: false
        ),
        toolSchema(
            name: "set_subject_tracker",
            title: "Configure Cinematic Subject Tracking & DockKit Follow",
            description: "Enable Apple Cinematic subject focus/exposure tracking, pin any target at normalized (lockPointX, lockPointY) coordinates, clear pin, or toggle stereo-safe DockKit physical follow. Only invoke when explicitly requested by the human user.",
            properties: [
                "isEnabled": .object(["type": .string("boolean")]),
                "categories": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string"), "enum": .array([.string("face"), .string("animal"), .string("vehicle"), .string("ball")])])
                ]),
                "autoFollowDockKit": .object(["type": .string("boolean")]),
                "autoZoomEnabled": .object(["type": .string("boolean")]),
                "lockPointX": .object(["type": .string("number"), "minimum": .number(0), "maximum": .number(1)]),
                "lockPointY": .object(["type": .string("number"), "minimum": .number(0), "maximum": .number(1)]),
                "clearPin": .object(["type": .string("boolean")])
            ],
            required: [],
            readOnly: false
        ),
        toolSchema(
            name: "capture_spatial_photo",
            title: "Capture Spatial or 2D Photo",
            description: "Snap a verified StereoPair HEIC Spatial Photo (in landscape) or upright 2D HEIC photo immediately.",
            properties: [:],
            required: [],
            readOnly: false
        ),
        toolSchema(
            name: "pause_or_resume_recording",
            title: "Pause or Resume Active Recording",
            description: "Pause an active spatial video recording or resume a paused recording into the same seamless MV-HEVC clip.",
            properties: [:],
            required: [],
            readOnly: false
        ),
        toolSchema(
            name: "configure_app_settings",
            title: "Configure In-App Settings (Display, Cooling, Language, Quality, Storage)",
            description: "Adjust any Camera Duo in-app setting: language, screen/preview brightness, OLED blackout, auto-dim & auto-EIS cooling, double-knock/blow wake, Apple Safe guardrail mode, Smart Auto Quality / quality-heat ladder (0-3), bitrate, auto-save to Photos, save destination, stereo preview mode, or reset stereo calibration defaults.",
            properties: [
                "language": .object(["type": .string("string"), "enum": .array([.string("system"), .string("zh-Hant"), .string("en"), .string("ja"), .string("ko")])]),
                "previewBrightness": .object(["type": .string("number"), "minimum": .number(0.0), "maximum": .number(1.0)]),
                "previewBrightnessLocked": .object(["type": .string("boolean")]),
                "screenBrightness": .object(["type": .string("number"), "minimum": .number(0.0), "maximum": .number(1.0)]),
                "viewfinderBlackout": .object(["type": .string("boolean")]),
                "blackoutScreenLocked": .object(["type": .string("boolean")]),
                "autoLockDarkScreenEnabled": .object(["type": .string("boolean")]),
                "autoDimScreenDuringRecording": .object(["type": .string("boolean")]),
                "autoDisableEISForCooling": .object(["type": .string("boolean")]),
                "doubleKnockToWakeEnabled": .object(["type": .string("boolean")]),
                "blowToWakeEnabled": .object(["type": .string("boolean")]),
                "appleNativeGuardrailMode": .object(["type": .string("boolean")]),
                "autoQualityEnabled": .object(["type": .string("boolean")]),
                "qualityLadderIndex": .object(["type": .string("integer"), "minimum": .number(0), "maximum": .number(3)]),
                "bitrateMbps": .object(["type": .string("number"), "minimum": .number(10.0), "maximum": .number(100.0)]),
                "autoSaveToPhotos": .object(["type": .string("boolean")]),
                "saveDestination": .object(["type": .string("string"), "enum": .array([.string("photos-library"), .string("app-files"), .string("external-usb")])]),
                "previewMode": .object(["type": .string("string"), "enum": .array([.string("sbs"), .string("anaglyph"), .string("left"), .string("right"), .string("split")])]),
                "resetCalibrationDefaults": .object(["type": .string("boolean")])
            ],
            required: [],
            readOnly: false
        ),
        toolSchema(
            name: "request_write_unlock",
            title: "Request Face ID / Touch ID Write Unlock on iPhone",
            description: "Prompt the human user on their iPhone (Face ID / Touch ID / Passcode) to temporarily authorize AI write controls (recording, zoom, focus, gimbal, brightness) without needing a manual Bearer token.",
            properties: [
                "reason": .object(["type": .string("string"), "description": .string("Short explanation shown in the iPhone Face ID / Touch ID prompt")]),
                "durationMinutes": .object(["type": .string("integer"), "minimum": .number(1), "maximum": .number(60), "description": .string("Unlock lease duration in minutes (default 15)")])
            ],
            required: [],
            readOnly: false
        )
    ]

    public static let openAPISpecJSON: String = """
    {"openapi":"3.1.0","info":{"title":"Camera Duo On-Device Phone AI REST & MCP API","version":"1.6.0"},"paths":{"/api/v1/status":{"get":{"summary":"Unified live camera, cinema, tracker & DockKit status"}},"/api/v1/tracker":{"get":{"summary":"Live Face/Animal/Vehicle/Ball detections & DockKit follow vector"}},"/api/v1/preview.jpg":{"get":{"summary":"Live viewfinder JPEG snapshot for multimodal Phone AI"}},"/api/v1/command":{"post":{"summary":"One-call camera control (photo, start_recording, stop_recording, pause, zoom, track, cinema, dockkit)"}},"/mcp":{"post":{"summary":"MCP 2025-03-26 JSON-RPC 2.0 endpoint (18 tools, 7 resources)"}}}}
    """

    private static func toolSchema(
        name: String,
        title: String,
        description: String,
        properties: [String: MCPJSONValue],
        required: [String],
        readOnly: Bool
    ) -> MCPJSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": .object([
                "type": .string("object"),
                "properties": .object(properties),
                "required": .array(required.map { .string($0) }),
                "additionalProperties": .bool(false)
            ]),
            "annotations": .object([
                "title": .string(title),
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(false),
                "idempotentHint": .bool(readOnly),
                "openWorldHint": .bool(false)
            ])
        ])
    }

    /// Generates the compliant WebMCP `mcp.html` page served directly by the iOS app at `GET /mcp.html`.
    public static func renderInAppMCPPageHTML() -> String {
        """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1" />
          <meta name="color-scheme" content="light dark" />
          <title>Camera Duo In-App MCP Page</title>
          <style>
            :root {
              color-scheme: light dark;
              --bg: light-dark(#f6f8fa, #0d1117);
              --surface: light-dark(#ffffff, #161b22);
              --border: light-dark(#d0d7de, #30363d);
              --text: light-dark(#1f2328, #e6edf3);
              --muted: light-dark(#59636e, #8b949e);
              --accent: light-dark(#08738a, #38ccdb);
            }
            * { box-sizing: border-box; }
            body {
              margin: 0;
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", sans-serif;
              background: var(--bg);
              color: var(--text);
              line-height: 1.6;
            }
            main { max-width: 920px; margin: 0 auto; padding: 2rem 1.25rem 4rem; }
            h1 { margin: 0 0 0.4rem; font-size: 1.5rem; }
            p { color: var(--muted); margin: 0 0 1.25rem; }
            .token-bar {
              display: flex; flex-wrap: wrap; gap: 0.75rem; align-items: center;
              padding: 0.85rem 1rem; margin-bottom: 1.25rem;
              background: var(--surface); border: 1px solid var(--border); border-radius: 10px;
            }
            input {
              flex: 1 1 240px; padding: 0.5rem 0.75rem; border-radius: 8px;
              border: 1px solid var(--border); background: var(--bg); color: var(--text);
              font-family: ui-monospace, Menlo, monospace; font-size: 0.875rem;
            }
            #mcp-catalog {
              background: var(--surface); border: 1px solid var(--border);
              border-radius: 16px; padding: 1.25rem;
            }
          </style>
        </head>
        <body>
          <main>
            <h1>Camera Duo Live Device MCP Page</h1>
            <p>Connected directly to the running Camera Duo iOS app (<code>POST /mcp</code>). <strong>No pre-unlock or manual token is needed in the app</strong>: read-only queries work immediately, and any write action or <code>request_write_unlock</code> call automatically wakes your iPhone and prompts <strong>Face ID / Touch ID</strong>.</p>
            <details class="token-bar">
              <summary style="cursor:pointer;font-size:0.875rem;color:var(--muted);">Optional Legacy Bearer Token (not required when using Face ID / Touch ID unlock)</summary>
              <input id="app-token" type="password" autocomplete="off" style="margin-top:0.6rem;width:100%;" placeholder="Optional: paste session token from Camera Duo Settings" />
            </details>
            <div id="mcp-catalog"></div>
          </main>
          <script type="module">
            import { mountMcpPageUi } from './web/ui.mjs';

            let rpcCounter = 1;
            // Read optional `#token=...` into tab-scoped memory ONLY (never shared storage!) and scrub URL hash immediately.
            let memoryToken = '';
            (function hydrateTokenFromHash() {
              try {
                const rawHash = window.location.hash ? window.location.hash.slice(1) : '';
                if (!rawHash) return;
                const params = new URLSearchParams(rawHash);
                const hashToken = params.get('token');
                if (hashToken) {
                  memoryToken = hashToken.trim();
                  const input = document.getElementById('app-token');
                  if (input) input.value = memoryToken;
                  params.delete('token');
                  const nextHash = params.toString();
                  window.history.replaceState(window.history.state, '', window.location.pathname + window.location.search + (nextHash ? '#' + nextHash : ''));
                }
              } catch {}
            })();
            async function callDeviceMCP(method, params, signal) {
              const token = document.getElementById('app-token')?.value?.trim() || memoryToken || '';
              const headers = { 'Content-Type': 'application/json' };
              if (token) headers['Authorization'] = `Bearer ${token}`;
              const res = await fetch('./mcp', {
                method: 'POST',
                headers,
                signal,
                body: JSON.stringify({ jsonrpc: '2.0', id: rpcCounter++, method, params })
              });
              if (!res.ok) {
                throw new Error(`Device MCP HTTP ${res.status}: ${await res.text()}`);
              }
              const payload = await res.json();
              if (payload.error) throw new Error(payload.error.message || 'MCP error');
              return payload.result;
            }

            async function callTool(name, args, { signal } = {}) {
              const result = await callDeviceMCP('tools/call', { name, arguments: args || {} }, signal);
              const text = result?.content?.[0]?.text || '{}';
              try { return JSON.parse(text); } catch { return { text, isError: Boolean(result?.isError) }; }
            }

            const readOnly = { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false };
            const mutating = { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false };

            const tools = [
              {
                name: 'get_camera_state',
                description: 'Inspect live iPhone camera preset, route, HDR, EV, AE/AF lock, thermal state, and recording status.',
                inputSchema: { type: 'object', properties: {}, additionalProperties: false },
                annotations: { title: 'Get Live Camera State', ...readOnly },
                execute: (_args, ctx) => callTool('get_camera_state', {}, ctx)
              },
              {
                name: 'list_capture_profiles',
                description: 'List available Route A and Route B spatial capture profiles on this iPhone.',
                inputSchema: { type: 'object', properties: {}, additionalProperties: false },
                annotations: { title: 'List Capture Profiles', ...readOnly },
                execute: (_args, ctx) => callTool('list_capture_profiles', {}, ctx)
              },
              {
                name: 'list_recorded_clips',
                description: 'List recorded MV-HEVC spatial video clips stored in Camera Duo.',
                inputSchema: { type: 'object', properties: {}, additionalProperties: false },
                annotations: { title: 'List Recorded Clips', ...readOnly },
                execute: (_args, ctx) => callTool('list_recorded_clips', {}, ctx)
              },
              {
                name: 'get_calibration',
                description: 'Read live Metal stereo calibration and MV-HEVC metadata parameters.',
                inputSchema: { type: 'object', properties: {}, additionalProperties: false },
                annotations: { title: 'Get Stereo Calibration', ...readOnly },
                execute: (_args, ctx) => callTool('get_calibration', {}, ctx)
              },
              {
                name: 'select_capture_profile',
                description: 'Switch the iPhone spatial video preset and optional bitrate. Only invoke when explicitly requested by the human user.',
                inputSchema: {
                  type: 'object',
                  properties: {
                    profileId: { type: 'string' },
                    bitrateMbps: { type: 'number' }
                  },
                  required: ['profileId'],
                  additionalProperties: false
                },
                annotations: { title: 'Select Capture Profile', ...mutating },
                execute: (args, ctx) => callTool('select_capture_profile', args, ctx)
              },
              {
                name: 'set_viewfinder_controls',
                description: 'Update live viewfinder EV, torch, timer, zebra, focus peaking, grid, previewBrightness (0-1), viewfinderBlackout (Always-On OLED), appleNativeGuardrailMode, wake toggles, or save destination. Only invoke when explicitly requested by the human user.',
                inputSchema: {
                  type: 'object',
                  properties: {
                    mediaKind: { type: 'string', enum: ['spatial-video', 'spatial-photo'] },
                    exposureBiasEV: { type: 'number', minimum: -2, maximum: 2 },
                    torchMode: { type: 'string', enum: ['off', 'auto', 'on'] },
                    timerSeconds: { type: 'integer', enum: [0, 3, 10] },
                    showZebraOverexposure: { type: 'boolean' },
                    showFocusPeaking: { type: 'boolean' },
                    showHorizonGrid: { type: 'boolean' },
                    showHorizonLevel: { type: 'boolean' },
                    saveDestination: { type: 'string', enum: ['photos-library', 'app-files', 'external-usb'] },
                    lockAEAF: { type: 'boolean' },
                    lockFocus: { type: 'boolean' },
                    manualLensPosition: { type: 'number', minimum: 0, maximum: 1 },
                    previewBrightness: { type: 'number', minimum: 0, maximum: 1 },
                    viewfinderBlackout: { type: 'boolean' },
                    appleNativeGuardrailMode: { type: 'boolean' },
                    doubleKnockToWakeEnabled: { type: 'boolean' },
                    blowToWakeEnabled: { type: 'boolean' }
                  },
                  additionalProperties: false
                },
                annotations: { title: 'Configure Viewfinder & Power Controls', ...mutating },
                execute: (args, ctx) => callTool('set_viewfinder_controls', args, ctx)
              },
              {
                name: 'start_recording',
                description: 'Start spatial video recording on the iPhone. Only invoke when explicitly requested by the human user.',
                inputSchema: { type: 'object', properties: {}, additionalProperties: false },
                annotations: { title: 'Start Spatial Recording', ...mutating },
                execute: (_args, ctx) => callTool('start_recording', {}, ctx)
              },
              {
                name: 'stop_recording',
                description: 'Stop active spatial video recording and save the MV-HEVC .mov file. Only invoke when explicitly requested by the human user.',
                inputSchema: { type: 'object', properties: {}, additionalProperties: false },
                annotations: { title: 'Stop Spatial Recording', ...mutating },
                execute: (_args, ctx) => callTool('stop_recording', {}, ctx)
              },
              {
                name: 'export_clip_3d',
                description: 'Export a recorded spatial clip to SBS or Over-Under 3D MP4. Only invoke when explicitly requested by the human user.',
                inputSchema: {
                  type: 'object',
                  properties: {
                    clipId: { type: 'string' },
                    format: { type: 'string', enum: ['mvhevc-native', 'sbs-full', 'sbs-half', 'ou-full', 'ou-half'] },
                    swapEyes: { type: 'boolean' }
                  },
                  required: ['clipId'],
                  additionalProperties: false
                },
                annotations: { title: 'Export Clip to 3D', ...mutating },
                execute: (args, ctx) => callTool('export_clip_3d', args, ctx)
              },
              {
                name: 'get_dockkit_status',
                description: 'Inspect connected Apple DockKit NFC gimbal (e.g. Insta360 Flow 3 Pro) tracking mode, framing, and angles.',
                inputSchema: { type: 'object', properties: {}, additionalProperties: false },
                annotations: { title: 'Get DockKit Gimbal Status', ...readOnly },
                execute: (_args, ctx) => callTool('get_dockkit_status', {}, ctx)
              },
              {
                name: 'set_dockkit_tracking',
                description: 'Configure DockKit tracking mode and framing position on Flow 3 Pro. Only invoke when explicitly requested by the human user.',
                inputSchema: {
                  type: 'object',
                  properties: {
                    trackingMode: { type: 'string', enum: ['system-tracking', 'custom-stereo-tracking', 'manual-locked'] },
                    framingPosition: { type: 'string', enum: ['automatic', 'center', 'left', 'right'] },
                    stereoSafeSpeedLimitEnabled: { type: 'boolean' }
                  },
                  additionalProperties: false
                },
                annotations: { title: 'Set DockKit Tracking', ...mutating },
                execute: (args, ctx) => callTool('set_dockkit_tracking', args, ctx)
              },
              {
                name: 'control_dockkit_gimbal',
                description: 'Recenter, animate, or move the connected DockKit gimbal. Only invoke when explicitly requested by the human user.',
                inputSchema: {
                  type: 'object',
                  properties: {
                    action: { type: 'string', enum: ['recenter', 'animate', 'velocity'] },
                    animation: { type: 'string', enum: ['wakeup', 'yes', 'no', 'kapow'] },
                    yawSpeedRadPerSec: { type: 'number' },
                    pitchSpeedRadPerSec: { type: 'number' }
                  },
                  required: ['action'],
                  additionalProperties: false
                },
                annotations: { title: 'Control DockKit Gimbal', ...mutating },
                execute: (args, ctx) => callTool('control_dockkit_gimbal', args, ctx)
              },
              {
                name: 'update_stereo_calibration',
                description: 'Fine-tune Metal stereo rectification parameters (crop scale, vertical offset, roll, convergence).',
                inputSchema: {
                  type: 'object',
                  properties: {
                    ultraWideCropScale: { type: 'number' },
                    verticalRectificationOffset: { type: 'number' },
                    rollCorrectionDegrees: { type: 'number' },
                    convergenceShiftNormalized: { type: 'number' }
                  },
                  additionalProperties: false
                },
                annotations: { title: 'Update Stereo Calibration', ...mutating },
                execute: (args, ctx) => callTool('update_stereo_calibration', args, ctx)
              },
              {
                name: 'set_zoom_factor',
                description: 'Switch smoothly between 0.5x Ultra-Wide, 1x Wide, 2x, and 3x telephoto zoom.',
                inputSchema: {
                  type: 'object',
                  properties: { zoomFactor: { type: 'number', minimum: 0.5, maximum: 3.0 } },
                  required: ['zoomFactor'],
                  additionalProperties: false
                },
                annotations: { title: 'Set Optical Zoom', ...mutating },
                execute: (args, ctx) => callTool('set_zoom_factor', args, ctx)
              },
              {
                name: 'set_cinema_controls',
                description: 'Configure Blackmagic Cinema shutter angle, manual ISO, Kelvin WB, Apple Log, frame guide, or HUD.',
                inputSchema: {
                  type: 'object',
                  properties: {
                    shutterAngle: { type: 'string', enum: ['auto', '90', '180', '270', '360'] },
                    manualISO: { type: 'number', minimum: 50, maximum: 3200 },
                    whiteBalanceKelvin: { type: 'number', minimum: 2500, maximum: 8500 },
                    colorSpace: { type: 'string', enum: ['rec709', 'hlg-hdr', 'apple-log'] },
                    frameGuide: { type: 'string', enum: ['off', '2.39:1', '1.85:1', '16:9', '4:3', '1:1'] },
                    showCinemaHUD: { type: 'boolean' },
                    reset: { type: 'boolean' }
                  },
                  additionalProperties: false
                },
                annotations: { title: 'Configure Cinema Controls', ...mutating },
                execute: (args, ctx) => callTool('set_cinema_controls', args, ctx)
              },
              {
                name: 'set_subject_tracker',
                description: 'Enable Apple Cinematic subject focus/exposure tracking, pin any target at normalized (lockPointX, lockPointY), clear pin, or toggle DockKit physical follow. Only invoke when explicitly requested by the human user.',
                inputSchema: {
                  type: 'object',
                  properties: {
                    isEnabled: { type: 'boolean' },
                    categories: { type: 'array', items: { type: 'string', enum: ['face', 'animal', 'vehicle', 'ball'] } },
                    autoFollowDockKit: { type: 'boolean' },
                    autoZoomEnabled: { type: 'boolean' },
                    lockPointX: { type: 'number', minimum: 0, maximum: 1 },
                    lockPointY: { type: 'number', minimum: 0, maximum: 1 },
                    clearPin: { type: 'boolean' }
                  },
                  additionalProperties: false
                },
                annotations: { title: 'Configure Cinematic Subject Tracker', ...mutating },
                execute: (args, ctx) => callTool('set_subject_tracker', args, ctx)
              },
              {
                name: 'capture_spatial_photo',
                description: 'Snap a verified StereoPair HEIC Spatial Photo or 2D HEIC photo immediately.',
                inputSchema: { type: 'object', properties: {}, additionalProperties: false },
                annotations: { title: 'Capture Spatial Photo', ...mutating },
                execute: (_args, ctx) => callTool('capture_spatial_photo', {}, ctx)
              },
              {
                name: 'pause_or_resume_recording',
                description: 'Pause an active spatial video recording or resume a paused recording.',
                inputSchema: { type: 'object', properties: {}, additionalProperties: false },
                annotations: { title: 'Pause or Resume Recording', ...mutating },
                execute: (_args, ctx) => callTool('pause_or_resume_recording', {}, ctx)
              },
              {
                name: 'configure_app_settings',
                description: 'Adjust Camera Duo in-app settings: language, screen/preview brightness, OLED blackout, auto-dim & EIS cooling, knock/blow wake, Apple Safe mode, quality ladder, bitrate, auto-save, preview mode, or calibration reset.',
                inputSchema: {
                  type: 'object',
                  properties: {
                    language: { type: 'string', enum: ['system', 'zh-Hant', 'en', 'ja', 'ko'] },
                    previewBrightness: { type: 'number', minimum: 0, maximum: 1 },
                    previewBrightnessLocked: { type: 'boolean' },
                    screenBrightness: { type: 'number', minimum: 0, maximum: 1 },
                    viewfinderBlackout: { type: 'boolean' },
                    blackoutScreenLocked: { type: 'boolean' },
                    autoLockDarkScreenEnabled: { type: 'boolean' },
                    autoDimScreenDuringRecording: { type: 'boolean' },
                    autoDisableEISForCooling: { type: 'boolean' },
                    doubleKnockToWakeEnabled: { type: 'boolean' },
                    blowToWakeEnabled: { type: 'boolean' },
                    appleNativeGuardrailMode: { type: 'boolean' },
                    autoQualityEnabled: { type: 'boolean' },
                    qualityLadderIndex: { type: 'integer', minimum: 0, maximum: 3 },
                    bitrateMbps: { type: 'number', minimum: 10, maximum: 100 },
                    autoSaveToPhotos: { type: 'boolean' },
                    saveDestination: { type: 'string', enum: ['photos-library', 'app-files', 'external-usb'] },
                    previewMode: { type: 'string', enum: ['sbs', 'anaglyph', 'left', 'right', 'split'] },
                    resetCalibrationDefaults: { type: 'boolean' }
                  },
                  additionalProperties: false
                },
                annotations: { title: 'Configure In-App Settings', ...mutating },
                execute: (args, ctx) => callTool('configure_app_settings', args, ctx)
              },
              {
                name: 'request_write_unlock',
                description: 'Trigger native Face ID / Touch ID authorization on the iPhone to unlock AI write controls without pasting a manual token.',
                inputSchema: {
                  type: 'object',
                  properties: {
                    reason: { type: 'string' },
                    durationMinutes: { type: 'integer', minimum: 1, maximum: 60 }
                  },
                  additionalProperties: false
                },
                annotations: { title: 'Request Face ID / Touch ID Write Unlock', ...mutating },
                execute: (args, ctx) => callTool('request_write_unlock', args, ctx)
              }
            ];

            mountMcpPageUi({
              container: document.getElementById('mcp-catalog'),
              title: 'Camera Duo Live iPhone Controls (WebMCP)',
              tools
            });
          </script>
        </body>
        </html>
        """
    }
}
