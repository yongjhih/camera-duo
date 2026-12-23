import XCTest
@testable import SpatiallyCore

private actor MockMCPHandler: SpatiallyMCPActionHandler {
    var controller = RecordingSessionController(profile: .routeB4K30HDR, capabilities: .iPhone15ProIOS18)
    var tools = ViewfinderToolsState()
    var dockKit = DockKitGimbalState()
    var previewMode: StereoPreviewMode = .sideBySide
    var clips: [MCPClipSummary] = [
        MCPClipSummary(
            id: "clip-1",
            filename: "Spatially_4K30_HDR.mov",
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
            throw SpatiallyMCPError.invalidParameter("Unknown profileId: \(profileId)")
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
            throw SpatiallyMCPError.actionBlocked("Cannot start recording")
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
            throw SpatiallyMCPError.clipNotFound(clipId)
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
            throw SpatiallyMCPError.invalidParameter("Unsupported gimbal action: \(action)")
        }
        return dockKit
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
        let router = SpatiallyMCPRouter(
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
        XCTAssertTrue(String(data: health.body, encoding: .utf8)?.contains("spatially-ios") == true)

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
        let router = SpatiallyMCPRouter(handler: handler, requiredToken: "tok")
        let auth = ["authorization": "Bearer tok"]

        func rpc(_ json: String) async -> (Int, [String: MCPJSONValue]?) {
            let res = await router.handleHTTP(MCPHTTPRequest(method: "POST", path: "/mcp", headers: auth, body: Data(json.utf8)))
            let parsed = try? JSONDecoder().decode(MCPJSONValue.self, from: res.body).objectValue
            return (res.statusCode, parsed)
        }

        let (initCode, initBody) = await rpc(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        XCTAssertEqual(initCode, 200)
        XCTAssertEqual(initBody?["result"]?.objectValue?["protocolVersion"]?.stringValue, SpatiallyMCPRouter.protocolVersion)

        let (notifCode, _) = await rpc(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertEqual(notifCode, 202)

        let (pingCode, _) = await rpc(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#)
        XCTAssertEqual(pingCode, 200)

        let (_, listBody) = await rpc(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#)
        if case .array(let tools)? = listBody?["result"]?.objectValue?["tools"] {
            XCTAssertEqual(tools.count, 13)
        } else {
            XCTFail("Expected tools array")
        }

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

        // Resources
        let (_, resList) = await rpc(#"{"jsonrpc":"2.0","id":11,"method":"resources/list"}"#)
        XCTAssertNotNil(resList?["result"]?.objectValue?["resources"])
        for uri in ["spatially://state", "spatially://calibration", "spatially://profiles", "spatially://clips", "spatially://dockkit"] {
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

        let (_, unknownUri) = await rpc(#"{"jsonrpc":"2.0","id":18,"method":"resources/read","params":{"uri":"spatially://nope"}}"#)
        XCTAssertEqual(unknownUri?["error"]?.objectValue?["code"]?.intValue, -32602)

        let (_, missingName) = await rpc(#"{"jsonrpc":"2.0","id":19,"method":"tools/call","params":{}}"#)
        XCTAssertEqual(missingName?["error"]?.objectValue?["code"]?.intValue, -32602)
    }
}
