import XCTest
@testable import CameraDuoCore

private actor MockMCPHandler: CameraDuoMCPActionHandler {
    var controller = RecordingSessionController(profile: .routeB4K30HDR, capabilities: .iPhone15ProIOS18)
    var tools = ViewfinderToolsState()
    var dockKit = DockKitGimbalState()
    var cinema = CinemaProControlsState()
    var tracker = SubjectTrackerState()
    var previewJPEGData: Data? = Data([0xFF, 0xD8, 0xFF, 0xD9])
    var photoCount = 0
    var previewMode: StereoPreviewMode = .sideBySide
    var clips: [MCPClipSummary] = [
        MCPClipSummary(
            id: "clip-1",
            filename: "CameraDuo_4K30_HDR.mov",
            profileId: SpatialCaptureProfile.routeB4K30HDR.id,
            profileName: SpatialCaptureProfile.routeB4K30HDR.name,
            durationSeconds: 32,
            fileSizeBytes: 240_000_000
        )
    ]

    func getAppState() async -> MCPAppStateSnapshot {
        MCPAppStateSnapshot(controller: controller, tools: tools, previewMode: previewMode, clipCount: clips.count)
    }

    func getCalibration() async -> StereoCalibrationProfile {
        controller.calibration
    }

    func listClips() async -> [MCPClipSummary] {
        clips
    }

    func selectProfile(profileId: String, customBitrateMbps: Double?) async throws -> MCPAppStateSnapshot {
        guard var preset = SpatialCaptureProfile.allPresets.first(where: { $0.id == profileId }) else {
            throw CameraDuoMCPError.invalidParameter("Unknown profileId: \(profileId)")
        }
        if let customBitrateMbps {
            preset = preset.withBitrateMbps(customBitrateMbps)
        }
        controller.selectProfile(preset)
        return await getAppState()
    }

    func updateViewfinderTools(_ patch: [String: MCPJSONValue]) async throws -> MCPAppStateSnapshot {
        if let ev = patch["exposureBiasEV"]?.doubleValue {
            tools.setExposureBias(ev)
        }
        if let z = patch["showZebraOverexposure"]?.boolValue {
            tools.showZebraOverexposure = z
        }
        if let lock = patch["lockAEAF"]?.boolValue {
            if lock {
                tools.focus(at: .center, lockAEAF: true)
            } else {
                tools.unlockAEAF()
            }
        }
        return await getAppState()
    }

    func updateCalibration(_ patch: [String: MCPJSONValue]) async throws -> StereoCalibrationProfile {
        var cal = controller.calibration
        if let scale = patch["ultraWideCropScale"]?.doubleValue {
            cal = StereoCalibrationProfile(
                baselineMillimeters: cal.baselineMillimeters,
                horizontalFOVDegrees: cal.horizontalFOVDegrees,
                ultraWideCropScale: scale,
                verticalRectificationOffset: cal.verticalRectificationOffset,
                rollCorrectionDegrees: cal.rollCorrectionDegrees,
                convergenceShiftNormalized: cal.convergenceShiftNormalized
            )
        }
        controller.updateCalibration(cal)
        return cal
    }

    func startRecording() async throws -> MCPAppStateSnapshot {
        guard controller.startRecording(at: 100) else {
            throw CameraDuoMCPError.actionBlocked("Cannot start recording")
        }
        return await getAppState()
    }

    func stopRecording() async throws -> MCPAppStateSnapshot {
        _ = controller.stopRecording(at: 115)
        controller.completeFinishing()
        return await getAppState()
    }

    func exportClip3D(clipId: String, format: StereoExportFormat, swapEyes: Bool) async throws -> String {
        guard clips.contains(where: { $0.id == clipId }) else {
            throw CameraDuoMCPError.clipNotFound(clipId)
        }
        return "/Documents/\(clipId).\(format.rawValue).\(format.fileExtension)"
    }

    func getDockKitState() async -> DockKitGimbalState {
        dockKit
    }

    func configureDockKit(_ patch: [String: MCPJSONValue]) async throws -> DockKitGimbalState {
        if let raw = patch["trackingMode"]?.stringValue, let mode = DockKitTrackingMode(rawValue: raw) {
            dockKit.trackingMode = mode
        }
        if let raw = patch["framingPosition"]?.stringValue, let pos = DockKitFramingPosition(rawValue: raw) {
            dockKit.framingPosition = pos
        }
        if let safe = patch["stereoSafeSpeedLimitEnabled"]?.boolValue {
            dockKit.setStereoSafeLimits(enabled: safe)
        }
        return dockKit
    }

    func controlDockKitGimbal(action: String, arguments: [String: MCPJSONValue]) async throws -> DockKitGimbalState {
        switch action {
        case "recenter":
            dockKit.updateAngles(yawRadians: 0, pitchRadians: 0, rollRadians: 0)
            dockKit.lastHardwareEvent = "Recentered"
        case "animate":
            let anim = arguments["animation"]?.stringValue ?? "wakeup"
            dockKit.lastHardwareEvent = "Animated \(anim)"
        case "velocity":
            let yaw = arguments["yawSpeedRadPerSec"]?.doubleValue ?? 0
            let pitch = arguments["pitchSpeedRadPerSec"]?.doubleValue ?? 0
            let clamped = dockKit.clampedVelocity(yaw: yaw, pitch: pitch)
            dockKit.lastHardwareEvent = "Velocity (\(clamped.yaw), \(clamped.pitch))"
        default:
            throw CameraDuoMCPError.invalidParameter("Unsupported gimbal action: \(action)")
        }
        return dockKit
    }

    func setZoomFactor(_ zoom: Double) async throws -> MCPAppStateSnapshot {
        tools.setZoomFactor(zoom)
        return await getAppState()
    }

    func getCinemaControls() async -> CinemaProControlsState {
        cinema
    }

    func setCinemaControls(_ patch: [String: MCPJSONValue]) async throws -> CinemaProControlsState {
        if patch["reset"]?.boolValue == true {
            cinema.resetToAuto()
            return cinema
        }
        if let iso = patch["manualISO"]?.doubleValue {
            cinema.setManualISO(iso)
        }
        if let k = patch["whiteBalanceKelvin"]?.doubleValue {
            cinema.setWhiteBalanceKelvin(k)
        }
        if let raw = patch["colorSpace"]?.stringValue, let cs = CinemaColorSpace(rawValue: raw) {
            cinema.colorSpace = cs
        }
        if let raw = patch["frameGuide"]?.stringValue, let fg = CinemaFrameGuide(rawValue: raw) {
            cinema.frameGuide = fg
        }
        if let hud = patch["showCinemaHUD"]?.boolValue {
            cinema.showCinemaHUD = hud
        }
        return cinema
    }

    func getSubjectTrackerState() async -> SubjectTrackerState {
        tracker
    }

    func configureSubjectTracker(_ patch: [String: MCPJSONValue]) async throws -> SubjectTrackerState {
        if let enabled = patch["isEnabled"]?.boolValue {
            tracker.isEnabled = enabled
        }
        if case .array(let arr)? = patch["categories"] {
            let parsed = Set(arr.compactMap { $0.stringValue.flatMap(TrackableSubjectCategory.init(rawValue:)) })
            if !parsed.isEmpty {
                tracker.enabledCategories = parsed
            }
        }
        if let auto = patch["autoFollowDockKit"]?.boolValue {
            tracker.autoFollowDockKit = auto
        }
        return tracker
    }

    func captureStillPhoto() async throws -> String {
        photoCount += 1
        return "CameraDuo_Photo_\(photoCount).heic"
    }

    func togglePauseRecording() async throws -> MCPAppStateSnapshot {
        if controller.phase.isPaused {
            _ = controller.resumeRecording(at: 108)
        } else if controller.phase.isRecording {
            _ = controller.pauseRecording(at: 105)
        }
        return await getAppState()
    }

    func latestPreviewJPEG() async -> Data? {
        previewJPEGData
    }
}

final class MCPProtocolTests: XCTestCase {
    func testHTTPParsingAndSerialization() {
        let raw = Data("POST /mcp?foo=bar%20baz HTTP/1.1\r\nHost: 127.0.0.1:8790\r\nAuthorization: Bearer secret-123\r\nContent-Length: 2\r\n\r\n{}".utf8)
        let req = MCPHTTPRequest.parse(raw)
        XCTAssertNotNil(req)
        XCTAssertEqual(req?.method, "POST")
        XCTAssertEqual(req?.path, "/mcp")
        XCTAssertEqual(req?.query["foo"], "bar baz")
        XCTAssertEqual(req?.bearerToken, "secret-123")

        // Incomplete body returns nil
        let partial = Data("POST /mcp HTTP/1.1\r\nContent-Length: 100\r\n\r\n{}".utf8)
        XCTAssertNil(MCPHTTPRequest.parse(partial))
        XCTAssertNil(MCPHTTPRequest.parse(Data("GET /".utf8)))

        // X-MCP-Key fallback
        let keyReq = MCPHTTPRequest(method: "POST", path: "/mcp", headers: ["x-mcp-key": "k99"])
        XCTAssertEqual(keyReq.bearerToken, "k99")

        let resp = MCPHTTPResponse(statusCode: 200, reasonPhrase: "OK", body: Data("ok".utf8), extraHeaders: ["X-Test": "1"])
        let serialized = String(data: resp.serialize(), encoding: .utf8) ?? ""
        XCTAssertTrue(serialized.contains("HTTP/1.1 200 OK"))
        XCTAssertTrue(serialized.contains("X-Test: 1"))
        XCTAssertTrue(serialized.hasSuffix("\r\n\r\nok"))
    }

    func testHTTPEndpointsAuthAndWebModules() async {
        let handler = MockMCPHandler()
        let router = CameraDuoMCPRouter(
            handler: handler,
            requiredToken: "tok-42",
            webModuleProvider: { name in
                name == "ui.mjs" ? Data("export const ok = true;".utf8) : nil
            }
        )

        let options = await router.handleHTTP(MCPHTTPRequest(method: "OPTIONS", path: "/mcp"))
        XCTAssertEqual(options.statusCode, 204)

        let health = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/health"))
        XCTAssertEqual(health.statusCode, 200)
        XCTAssertTrue(String(data: health.body, encoding: .utf8)?.contains("cameraduo-ios") == true)

        let state = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/state"))
        XCTAssertEqual(state.statusCode, 200)

        let page = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/mcp.html"))
        XCTAssertEqual(page.statusCode, 200)
        XCTAssertTrue(String(data: page.body, encoding: .utf8)?.contains("mountMcpPageUi") == true)

        let webOK = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/web/ui.mjs"))
        XCTAssertEqual(webOK.statusCode, 200)

        let webMissing = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/web/../secret.mjs"))
        XCTAssertEqual(webMissing.statusCode, 404)

        let unauthorized = await router.handleHTTP(MCPHTTPRequest(method: "POST", path: "/mcp", body: Data("{}".utf8)))
        XCTAssertEqual(unauthorized.statusCode, 401)

        let notFound = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/unknown"))
        XCTAssertEqual(notFound.statusCode, 404)
    }

    func testJSONRPCLifecycleToolsAndResources() async throws {
        let handler = MockMCPHandler()
        let router = CameraDuoMCPRouter(handler: handler, requiredToken: "tok")
        let auth = ["authorization": "Bearer tok"]

        func rpc(_ json: String) async -> (Int, [String: MCPJSONValue]?) {
            let res = await router.handleHTTP(MCPHTTPRequest(method: "POST", path: "/mcp", headers: auth, body: Data(json.utf8)))
            let parsed = try? JSONDecoder().decode(MCPJSONValue.self, from: res.body).objectValue
            return (res.statusCode, parsed)
        }

        let (initCode, initBody) = await rpc(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        XCTAssertEqual(initCode, 200)
        XCTAssertEqual(initBody?["result"]?.objectValue?["protocolVersion"]?.stringValue, CameraDuoMCPRouter.protocolVersion)

        let (notifCode, _) = await rpc(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertEqual(notifCode, 202)

        let (pingCode, _) = await rpc(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#)
        XCTAssertEqual(pingCode, 200)

        let (_, listBody) = await rpc(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#)
        if case .array(let tools)? = listBody?["result"]?.objectValue?["tools"] {
            XCTAssertEqual(tools.count, 20)
        } else {
            XCTFail("Expected tools array")
        }

        // Verify configure_app_settings & rich telemetry fields (screenBrightness, isLandscape, activeLens, meteringMode)
        let (_, settingsBody) = await rpc(#"{"jsonrpc":"2.0","id":301,"method":"tools/call","params":{"name":"configure_app_settings","arguments":{"autoDimScreenDuringRecording":false,"doubleKnockToWakeEnabled":true,"language":"zh-Hant"}}}"#)
        XCTAssertEqual(settingsBody?["result"]?.objectValue?["isError"]?.boolValue, false)
        let settingsText = settingsBody?["result"]?.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue ?? ""
        XCTAssertTrue(settingsText.contains("\"screenBrightness\""))
        XCTAssertTrue(settingsText.contains("\"isLandscape\""))
        XCTAssertTrue(settingsText.contains("\"activeLens\""))
        XCTAssertTrue(settingsText.contains("\"equivalentFocalLengthMm\""))
        XCTAssertTrue(settingsText.contains("\"meteringMode\""))

        // Read tools
        for toolName in ["get_camera_state", "list_capture_profiles", "list_recorded_clips", "get_calibration", "get_dockkit_status"] {
            let (_, callBody) = await rpc(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"\#(toolName)","arguments":{}}}"#)
            XCTAssertEqual(callBody?["result"]?.objectValue?["isError"]?.boolValue, false)
        }

        // Mutating tools
        let (_, selectBody) = await rpc(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"select_capture_profile","arguments":{"profileId":"route-b-1080p60-hdr","bitrateMbps":48}}}"#)
        XCTAssertEqual(selectBody?["result"]?.objectValue?["isError"]?.boolValue, false)

        let (_, vfBody) = await rpc(#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"set_viewfinder_controls","arguments":{"exposureBiasEV":-0.5,"showZebraOverexposure":true,"lockAEAF":true}}}"#)
        XCTAssertEqual(vfBody?["result"]?.objectValue?["isError"]?.boolValue, false)

        let (_, calBody) = await rpc(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"update_stereo_calibration","arguments":{"ultraWideCropScale":1.98}}}"#)
        XCTAssertEqual(calBody?["result"]?.objectValue?["isError"]?.boolValue, false)

        let (_, startBody) = await rpc(#"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"start_recording","arguments":{}}}"#)
        XCTAssertEqual(startBody?["result"]?.objectValue?["isError"]?.boolValue, false)

        let (_, stopBody) = await rpc(#"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"stop_recording","arguments":{}}}"#)
        XCTAssertEqual(stopBody?["result"]?.objectValue?["isError"]?.boolValue, false)

        let (_, exportBody) = await rpc(#"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"export_clip_3d","arguments":{"clipId":"clip-1","format":"sbs-full","swapEyes":false}}}"#)
        XCTAssertEqual(exportBody?["result"]?.objectValue?["isError"]?.boolValue, false)

        let (_, dockTrack) = await rpc(#"{"jsonrpc":"2.0","id":20,"method":"tools/call","params":{"name":"set_dockkit_tracking","arguments":{"trackingMode":"system-tracking","framingPosition":"left","stereoSafeSpeedLimitEnabled":true}}}"#)
        XCTAssertEqual(dockTrack?["result"]?.objectValue?["isError"]?.boolValue, false)

        let (_, dockCtrl) = await rpc(#"{"jsonrpc":"2.0","id":21,"method":"tools/call","params":{"name":"control_dockkit_gimbal","arguments":{"action":"recenter"}}}"#)
        XCTAssertEqual(dockCtrl?["result"]?.objectValue?["isError"]?.boolValue, false)

        let (_, zoomTool) = await rpc(#"{"jsonrpc":"2.0","id":22,"method":"tools/call","params":{"name":"set_zoom_factor","arguments":{"zoomFactor":2.0}}}"#)
        XCTAssertEqual(zoomTool?["result"]?.objectValue?["isError"]?.boolValue, false)

        let (_, cineTool) = await rpc(#"{"jsonrpc":"2.0","id":23,"method":"tools/call","params":{"name":"set_cinema_controls","arguments":{"manualISO":400,"colorSpace":"apple-log","frameGuide":"2.39:1","showCinemaHUD":true}}}"#)
        XCTAssertEqual(cineTool?["result"]?.objectValue?["isError"]?.boolValue, false)

        let (_, trackTool) = await rpc(#"{"jsonrpc":"2.0","id":24,"method":"tools/call","params":{"name":"set_subject_tracker","arguments":{"isEnabled":true,"categories":["face","animal","vehicle","ball"],"autoFollowDockKit":true}}}"#)
        XCTAssertEqual(trackTool?["result"]?.objectValue?["isError"]?.boolValue, false)

        let (_, photoTool) = await rpc(#"{"jsonrpc":"2.0","id":25,"method":"tools/call","params":{"name":"capture_spatial_photo","arguments":{}}}"#)
        XCTAssertEqual(photoTool?["result"]?.objectValue?["isError"]?.boolValue, false)

        let (_, pauseTool) = await rpc(#"{"jsonrpc":"2.0","id":26,"method":"tools/call","params":{"name":"pause_or_resume_recording","arguments":{}}}"#)
        XCTAssertEqual(pauseTool?["result"]?.objectValue?["isError"]?.boolValue, false)

        // Resources
        let (_, resList) = await rpc(#"{"jsonrpc":"2.0","id":11,"method":"resources/list"}"#)
        XCTAssertNotNil(resList?["result"]?.objectValue?["resources"])
        for uri in ["cameraduo://state", "cameraduo://calibration", "cameraduo://profiles", "cameraduo://clips", "cameraduo://dockkit", "cameraduo://tracker", "cameraduo://cinema"] {
            let (_, resRead) = await rpc(#"{"jsonrpc":"2.0","id":12,"method":"resources/read","params":{"uri":"\#(uri)"}}"#)
            XCTAssertNotNil(resRead?["result"]?.objectValue?["contents"])
        }

        // Error paths
        let (badParse, _) = await rpc("not-json")
        XCTAssertEqual(badParse, 400)

        let (_, badMethod) = await rpc(#"{"jsonrpc":"2.0","id":13,"method":"does/not/exist"}"#)
        XCTAssertEqual(badMethod?["error"]?.objectValue?["code"]?.intValue, -32601)

        let (_, badTool) = await rpc(#"{"jsonrpc":"2.0","id":14,"method":"tools/call","params":{"name":"nope"}}"#)
        XCTAssertEqual(badTool?["result"]?.objectValue?["isError"]?.boolValue, true)

        let (_, badClip) = await rpc(#"{"jsonrpc":"2.0","id":15,"method":"tools/call","params":{"name":"export_clip_3d","arguments":{"clipId":"missing","format":"sbs-full"}}}"#)
        XCTAssertEqual(badClip?["result"]?.objectValue?["isError"]?.boolValue, true)

        let (_, badFormat) = await rpc(#"{"jsonrpc":"2.0","id":16,"method":"tools/call","params":{"name":"export_clip_3d","arguments":{"clipId":"clip-1","format":"invalid"}}}"#)
        XCTAssertEqual(badFormat?["result"]?.objectValue?["isError"]?.boolValue, true)

        let (_, missingUri) = await rpc(#"{"jsonrpc":"2.0","id":17,"method":"resources/read","params":{}}"#)
        XCTAssertEqual(missingUri?["error"]?.objectValue?["code"]?.intValue, -32602)

        let (_, unknownUri) = await rpc(#"{"jsonrpc":"2.0","id":18,"method":"resources/read","params":{"uri":"cameraduo://nope"}}"#)
        XCTAssertEqual(unknownUri?["error"]?.objectValue?["code"]?.intValue, -32602)

        let (_, missingName) = await rpc(#"{"jsonrpc":"2.0","id":19,"method":"tools/call","params":{}}"#)
        XCTAssertEqual(missingName?["error"]?.objectValue?["code"]?.intValue, -32602)
    }

    func testPhoneAIRESTAPIEndpointsAndDeepLinkParser() async {
        let handler = MockMCPHandler()
        let router = CameraDuoMCPRouter(handler: handler, requiredToken: "phone-ai-tok")

        // Unauthenticated REST endpoints rejected with 401
        let unauthStatus = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/api/v1/status"))
        XCTAssertEqual(unauthStatus.statusCode, 401)
        let unauthPreview = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/api/v1/preview.jpg"))
        XCTAssertEqual(unauthPreview.statusCode, 401)

        let authHeader = ["authorization": "Bearer phone-ai-tok"]
        let statusRes = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/api/v1/status", headers: authHeader))
        XCTAssertEqual(statusRes.statusCode, 200)
        let statusStr = String(data: statusRes.body, encoding: .utf8) ?? ""
        XCTAssertTrue(statusStr.contains("\"camera\""))
        XCTAssertTrue(statusStr.contains("\"tracker\""))
        XCTAssertTrue(statusStr.contains("\"cinema\""))

        let trackerRes = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/api/v1/tracker", query: ["token": "phone-ai-tok"]))
        XCTAssertEqual(trackerRes.statusCode, 200)

        let previewRes = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/api/v1/preview.jpg", query: ["token": "phone-ai-tok"]))
        XCTAssertEqual(previewRes.statusCode, 200)
        XCTAssertEqual(previewRes.contentType, "image/jpeg")
        XCTAssertEqual(previewRes.body.prefix(2), Data([0xFF, 0xD8]))

        let openAPIRes = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/api/v1/openapi.json"))
        XCTAssertEqual(openAPIRes.statusCode, 200)

        // Unauthorized command rejected
        let unauth = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/api/v1/command",
            body: Data(#"{"action":"photo"}"#.utf8)
        ))
        XCTAssertEqual(unauth.statusCode, 401)

        // Query ?token= works effortlessly for Apple Shortcuts / on-phone AI
        let photoCmd = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/api/v1/command",
            query: ["token": "phone-ai-tok"],
            body: Data(#"{"action":"photo"}"#.utf8)
        ))
        XCTAssertEqual(photoCmd.statusCode, 200)

        let trackCmd = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/api/v1/command",
            headers: ["authorization": "Bearer phone-ai-tok"],
            body: Data(#"{"action":"track","isEnabled":true,"categories":["face","ball"],"autoFollowDockKit":true}"#.utf8)
        ))
        XCTAssertEqual(trackCmd.statusCode, 200)

        let zoomCmd = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/api/v1/command",
            headers: ["authorization": "Bearer phone-ai-tok"],
            body: Data(#"{"action":"zoom","zoomFactor":2.0}"#.utf8)
        ))
        XCTAssertEqual(zoomCmd.statusCode, 200)

        // Deep link parser (`cameraduo://`)
        let link = CameraDuoDeepLink.parse(URL(string: "cameraduo://capture?action=record&profile=route-b-4k30-hdr&zoom=2&track=face,animal,vehicle,ball&autofollow=true&hdr=true&shutter=180&iso=400&wb=5600&log=true&guide=2.39:1")!)
        XCTAssertEqual(link?.host, "capture")
        XCTAssertEqual(link?.action, "record")
        XCTAssertEqual(link?.profileId, "route-b-4k30-hdr")
        XCTAssertEqual(link?.zoomFactor, 2.0)
        XCTAssertEqual(link?.trackEnabled, true)
        XCTAssertEqual(link?.trackCategories, [.face, .animal, .vehicle, .ball])
        XCTAssertEqual(link?.autoFollowDockKit, true)
        XCTAssertEqual(link?.hdrEnabled, true)
        XCTAssertEqual(link?.cinemaShutterAngle, 180)
        XCTAssertEqual(link?.cinemaISO, 400)
        XCTAssertEqual(link?.cinemaKelvin, 5600)
        XCTAssertEqual(link?.cinemaAppleLog, true)
        XCTAssertEqual(link?.cinemaFrameGuide, "2.39:1")
        XCTAssertNil(CameraDuoDeepLink.parse(URL(string: "https://example.com")!))
    }

    func testBiometricWriteUnlockAllowsTokenFreeReadAndPromptsOnWrite() async {
        actor BiometricMockHandler: CameraDuoMCPActionHandler {
            var controller = RecordingSessionController(profile: .routeB4K30HDR, capabilities: .iPhone15ProIOS18)
            var tools = ViewfinderToolsState()
            var dockKit = DockKitGimbalState()
            var shouldApproveBiometric = false
            var writeUnlocked = false
            var promptCount = 0
            var lastRequestedClient: String?

            func setApprove(_ approve: Bool) { shouldApproveBiometric = approve }
            func getAppState() async -> MCPAppStateSnapshot {
                MCPAppStateSnapshot(controller: controller, tools: tools, previewMode: .sideBySide, clipCount: 0, mcpWriteUnlocked: writeUnlocked)
            }
            func getCalibration() async -> StereoCalibrationProfile { .iPhone15ProDefault }
            func listClips() async -> [MCPClipSummary] { [] }
            func selectProfile(profileId: String, customBitrateMbps: Double?) async throws -> MCPAppStateSnapshot { await getAppState() }
            func updateViewfinderTools(_ patch: [String: MCPJSONValue]) async throws -> MCPAppStateSnapshot {
                if let ev = patch["exposureBiasEV"]?.doubleValue { tools.setExposureBias(ev) }
                return await getAppState()
            }
            func updateCalibration(_ patch: [String: MCPJSONValue]) async throws -> StereoCalibrationProfile { .iPhone15ProDefault }
            func startRecording() async throws -> MCPAppStateSnapshot { await getAppState() }
            func stopRecording() async throws -> MCPAppStateSnapshot { await getAppState() }
            func exportClip3D(clipId: String, format: StereoExportFormat, swapEyes: Bool) async throws -> String { "out.mp4" }
            func getDockKitState() async -> DockKitGimbalState { dockKit }
            func configureDockKit(_ patch: [String: MCPJSONValue]) async throws -> DockKitGimbalState { dockKit }
            func controlDockKitGimbal(action: String, arguments: [String: MCPJSONValue]) async throws -> DockKitGimbalState { dockKit }
            func isWriteAccessUnlocked() async -> Bool { writeUnlocked }
            func requestWriteUnlock(reason: String, durationSeconds: TimeInterval) async -> MCPWriteUnlockResult {
                await requestWriteUnlock(client: "AI Client", reason: reason, durationSeconds: durationSeconds)
            }
            func requestWriteUnlock(client: String, reason: String, durationSeconds: TimeInterval) async -> MCPWriteUnlockResult {
                promptCount += 1
                lastRequestedClient = client
                if shouldApproveBiometric {
                    writeUnlocked = true
                    return MCPWriteUnlockResult(unlocked: true, expiresInSeconds: Int(durationSeconds), method: "device-owner-biometric", message: "Approved")
                }
                return MCPWriteUnlockResult(unlocked: false, expiresInSeconds: 0, method: "denied", message: "User denied")
            }
        }

        let handler = BiometricMockHandler()
        let router = CameraDuoMCPRouter(
            handler: handler,
            requiredToken: "optional-legacy-token",
            allowBiometricWriteUnlock: true
        )

        // 0) Client initializes with clientInfo.name so the iPhone Face ID prompt identifies the caller
        let initResp = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/mcp",
            body: Data(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"clientInfo":{"name":"Claude Desktop","version":"1.0"}}}"#.utf8),
            remoteAddress: "192.168.1.42"
        ))
        XCTAssertEqual(initResp.statusCode, 200)

        // 1) Token-free read-only tool succeeds with ZERO biometric prompts!
        let readResp = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/mcp",
            body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_camera_state","arguments":{}}}"#.utf8),
            remoteAddress: "192.168.1.42"
        ))
        XCTAssertEqual(readResp.statusCode, 200)
        let promptsAfterRead = await handler.promptCount
        XCTAssertEqual(promptsAfterRead, 0, "Read-only MCP tool must work with zero token and zero biometric prompts")

        // 2) Token-free write tool while locked triggers biometric prompt with caller identity; when denied, write does NOT apply!
        let deniedResp = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/mcp",
            body: Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"set_viewfinder_controls","arguments":{"exposureBiasEV":-0.7}}}"#.utf8),
            remoteAddress: "192.168.1.42"
        ))
        XCTAssertEqual(deniedResp.statusCode, 200)
        let deniedText = String(data: deniedResp.body, encoding: .utf8) ?? ""
        XCTAssertTrue(deniedText.contains("\"isError\":true"))
        let callerSeen = await handler.lastRequestedClient
        XCTAssertEqual(callerSeen, "Claude Desktop (192.168.1.42)")
        let evAfterDenied = await handler.tools.exposureBiasEV
        XCTAssertEqual(evAfterDenied, 0.0, accuracy: 0.001, "Denied biometric prompt must block write mutation")

        // 3) Client-triggered REST handshake (`POST /api/v1/authorize`) triggers Face ID directly without app pre-unlock
        await handler.setApprove(true)
        let authResp = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/api/v1/authorize",
            headers: ["x-client-name": "Gemini CLI"],
            body: Data(#"{"reason":"Start filming","durationMinutes":20}"#.utf8),
            remoteAddress: "192.168.1.88"
        ))
        XCTAssertEqual(authResp.statusCode, 200)
        let authCaller = await handler.lastRequestedClient
        XCTAssertEqual(authCaller, "Gemini CLI (192.168.1.88)")

        // 4) Subsequent write during active lease runs immediately with 0 additional prompts!
        let approvedResp = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/mcp",
            body: Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"set_viewfinder_controls","arguments":{"exposureBiasEV":-0.7}}}"#.utf8),
            remoteAddress: "192.168.1.42"
        ))
        XCTAssertEqual(approvedResp.statusCode, 200)
        let evAfterApproved = await handler.tools.exposureBiasEV
        XCTAssertEqual(evAfterApproved, -0.7, accuracy: 0.001)
        let promptsAfterApprove = await handler.promptCount
        XCTAssertEqual(promptsAfterApprove, 2, "Active client-triggered lease must allow subsequent writes without re-prompting")
    }

    func testLocalhostWebappBypassesPhoneAuthorizationAndTokenIsOptional() async {
        actor LocalhostAuthMockHandler: CameraDuoMCPActionHandler {
            var controller = RecordingSessionController(profile: .routeB4K30HDR, capabilities: .iPhone15ProIOS18)
            var tools = ViewfinderToolsState()
            var dockKit = DockKitGimbalState()
            var promptCount = 0

            func getAppState() async -> MCPAppStateSnapshot {
                MCPAppStateSnapshot(controller: controller, tools: tools, previewMode: .sideBySide, clipCount: 0)
            }
            func getCalibration() async -> StereoCalibrationProfile { .iPhone15ProDefault }
            func listClips() async -> [MCPClipSummary] { [] }
            func selectProfile(profileId: String, customBitrateMbps: Double?) async throws -> MCPAppStateSnapshot { await getAppState() }
            func updateViewfinderTools(_ patch: [String: MCPJSONValue]) async throws -> MCPAppStateSnapshot {
                if let ev = patch["exposureBiasEV"]?.doubleValue { tools.setExposureBias(ev) }
                return await getAppState()
            }
            func updateCalibration(_ patch: [String: MCPJSONValue]) async throws -> StereoCalibrationProfile { .iPhone15ProDefault }
            func startRecording() async throws -> MCPAppStateSnapshot { await getAppState() }
            func stopRecording() async throws -> MCPAppStateSnapshot { await getAppState() }
            func exportClip3D(clipId: String, format: StereoExportFormat, swapEyes: Bool) async throws -> String { "out.mp4" }
            func getDockKitState() async -> DockKitGimbalState { dockKit }
            func configureDockKit(_ patch: [String: MCPJSONValue]) async throws -> DockKitGimbalState { dockKit }
            func controlDockKitGimbal(action: String, arguments: [String: MCPJSONValue]) async throws -> DockKitGimbalState { dockKit }
            func setZoomFactor(_ zoom: Double) async throws -> MCPAppStateSnapshot {
                tools.setZoomFactor(zoom)
                return await getAppState()
            }
            func isWriteAccessUnlocked() async -> Bool { false }
            func requestWriteUnlock(client: String, reason: String, durationSeconds: TimeInterval) async -> MCPWriteUnlockResult {
                promptCount += 1
                return MCPWriteUnlockResult(unlocked: false, expiresInSeconds: 0, method: "denied", message: "Prompt triggered")
            }
        }

        let handler = LocalhostAuthMockHandler()
        let router = CameraDuoMCPRouter(
            handler: handler,
            requiredToken: "optional-secret-token",
            allowBiometricWriteUnlock: true
        )

        // 1) Localhost webapp Origin over Wi-Fi LAN skips phone authorization & needs NO token
        let healthLocalhost = await router.handleHTTP(MCPHTTPRequest(
            method: "GET",
            path: "/health",
            headers: ["origin": "http://localhost:5173"],
            remoteAddress: "192.168.86.157"
        ))
        XCTAssertEqual(healthLocalhost.statusCode, 200)
        let healthStr = String(data: healthLocalhost.body, encoding: .utf8) ?? ""
        XCTAssertTrue(healthStr.contains("\"localhostBypass\":true"))
        XCTAssertTrue(healthStr.contains("\"writeAccessUnlocked\":true"))

        let cmdLocalhost = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/api/v1/command",
            headers: ["origin": "http://localhost:5173"],
            body: Data(#"{"action":"zoom","zoomFactor":2.0}"#.utf8),
            remoteAddress: "192.168.86.157"
        ))
        XCTAssertEqual(cmdLocalhost.statusCode, 200)
        let zoom1 = await handler.tools.zoomFactor
        XCTAssertEqual(zoom1, 2.0, accuracy: 0.01)

        // 2) Loopback 127.0.0.1 peer also skips phone authorization on MCP write tool & /api/v1/authorize
        let mcpLoopback = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/mcp",
            body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"set_viewfinder_controls","arguments":{"exposureBiasEV":-0.5}}}"#.utf8),
            remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(mcpLoopback.statusCode, 200)
        let ev1 = await handler.tools.exposureBiasEV
        XCTAssertEqual(ev1, -0.5, accuracy: 0.01)

        let authLoopback = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/api/v1/authorize",
            headers: ["origin": "http://127.0.0.1:8790"],
            remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(authLoopback.statusCode, 200)
        let promptsAfterLocalhost = await handler.promptCount
        XCTAssertEqual(promptsAfterLocalhost, 0, "Localhost / loopback webapp must skip phone Face ID prompt")

        // 3) Spoofed localhost-like domain and remote LAN/GitHub Pages origins MUST still prompt phone authorization
        let spoofed = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/api/v1/command",
            headers: ["origin": "http://localhost.evil.com"],
            body: Data(#"{"action":"zoom","zoomFactor":3.0}"#.utf8),
            remoteAddress: "192.168.86.200"
        ))
        XCTAssertEqual(spoofed.statusCode, 403)
        let promptsAfterSpoofed = await handler.promptCount
        XCTAssertEqual(promptsAfterSpoofed, 1, "Spoofed localhost.evil.com origin must NOT bypass phone authorization")
    }

    func testSelfSignedTLSCertificateGenerationAndCertEndpoints() async throws {
        let cert: SelfSignedTLSCertificate
        #if canImport(Security)
        let (_, generated) = try SelfSignedTLSCertificateBuilder.generateEphemeral(
            commonName: "Camera Duo (192.168.86.141)",
            dnsNames: ["localhost", "CameraDuo.local"],
            ipAddresses: ["127.0.0.1", "::1", "192.168.86.141"],
            validityDays: 365
        )
        XCTAssertGreaterThan(generated.derData.count, 300)
        XCTAssertTrue(generated.pemString.hasPrefix("-----BEGIN CERTIFICATE-----\n"))
        XCTAssertTrue(generated.pemString.hasSuffix("-----END CERTIFICATE-----\n"))
        XCTAssertNotNil(SecCertificateCreateWithData(nil, generated.derData as CFData))
        cert = generated
        #else
        let mockDER = Data([0x30, 0x82, 0x01, 0x0A, 0x02, 0x01, 0x01])
        cert = SelfSignedTLSCertificate(
            derData: mockDER,
            pemString: "-----BEGIN CERTIFICATE-----\nMIIBCgIBAQ==\n-----END CERTIFICATE-----\n",
            commonName: "Camera Duo (192.168.86.141)",
            dnsNames: ["localhost", "CameraDuo.local"],
            ipAddresses: ["127.0.0.1", "::1", "192.168.86.141"]
        )
        #endif

        let handler = MockMCPHandler()
        let router = CameraDuoMCPRouter(
            handler: handler,
            requiredToken: "tok",
            allowBiometricWriteUnlock: true,
            httpsPort: 8791,
            tlsCertificateProvider: { cert }
        )

        let health = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/health"))
        XCTAssertEqual(health.statusCode, 200)
        let healthStr = String(data: health.body, encoding: .utf8) ?? ""
        XCTAssertTrue(healthStr.contains("\"httpsPort\":8791"))
        XCTAssertTrue(healthStr.contains("\"selfSignedHTTPS\":true"))

        let cerResp = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/tls-cert.cer"))
        XCTAssertEqual(cerResp.statusCode, 200)
        XCTAssertEqual(cerResp.contentType, "application/pkix-cert")
        XCTAssertEqual(cerResp.body, cert.derData)

        let pemResp = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/tls-cert.pem"))
        XCTAssertEqual(pemResp.statusCode, 200)
        XCTAssertEqual(pemResp.contentType, "application/x-pem-file")
        XCTAssertEqual(String(data: pemResp.body, encoding: .utf8), cert.pemString)
    }
}
