import XCTest
@testable import CameraDuoCore

private actor ChatTestHandler: CameraDuoMCPActionHandler {
    var controller = RecordingSessionController(profile: .routeB4K30HDR, capabilities: .iPhone15ProIOS18)
    var tools = ViewfinderToolsState()
    var dockKit = DockKitGimbalState()

    func getAppState() async -> MCPAppStateSnapshot {
        MCPAppStateSnapshot(controller: controller, tools: tools, previewMode: .sideBySide, clipCount: 0)
    }

    func getCalibration() async -> StereoCalibrationProfile { controller.calibration }
    func listClips() async -> [MCPClipSummary] { [] }

    func selectProfile(profileId: String, customBitrateMbps: Double?) async throws -> MCPAppStateSnapshot {
        if let preset = SpatialCaptureProfile.allPresets.first(where: { $0.id == profileId }) {
            controller.selectProfile(preset)
        }
        return await getAppState()
    }

    func updateViewfinderTools(_ patch: [String: MCPJSONValue]) async throws -> MCPAppStateSnapshot {
        if let ev = patch["exposureBiasEV"]?.doubleValue { tools.setExposureBias(ev) }
        if let z = patch["showZebraOverexposure"]?.boolValue { tools.showZebraOverexposure = z }
        return await getAppState()
    }

    func updateCalibration(_ patch: [String: MCPJSONValue]) async throws -> StereoCalibrationProfile { controller.calibration }

    func startRecording() async throws -> MCPAppStateSnapshot {
        _ = controller.startRecording(at: 10)
        return await getAppState()
    }

    func stopRecording() async throws -> MCPAppStateSnapshot {
        _ = controller.stopRecording(at: 20)
        controller.completeFinishing()
        return await getAppState()
    }

    func exportClip3D(clipId: String, format: StereoExportFormat, swapEyes: Bool) async throws -> String { "out.mp4" }
    func getDockKitState() async -> DockKitGimbalState { dockKit }

    func configureDockKit(_ patch: [String: MCPJSONValue]) async throws -> DockKitGimbalState {
        if let raw = patch["trackingMode"]?.stringValue, let m = DockKitTrackingMode(rawValue: raw) { dockKit.trackingMode = m }
        if let raw = patch["framingPosition"]?.stringValue, let p = DockKitFramingPosition(rawValue: raw) { dockKit.framingPosition = p }
        return dockKit
    }

    func controlDockKitGimbal(action: String, arguments: [String: MCPJSONValue]) async throws -> DockKitGimbalState {
        dockKit.lastHardwareEvent = action
        return dockKit
    }
}

final class AIChatEngineTests: XCTestCase {
    func testOnDeviceIntentPlanningAndMCPExecution() async {
        let handler = ChatTestHandler()
        let router = CameraDuoMCPRouter(handler: handler)
        let engine = CameraDuoAIChatEngine(router: router)

        let msg1 = await engine.respondOnDevice(to: "切到 4K 30fps HDR，EV -0.4，開啟斑馬紋並開啟 Flow 3 Pro 雲台追蹤置中", timestamp: 1)
        XCTAssertEqual(msg1.role, .assistant)
        XCTAssertTrue(msg1.toolInvocations.contains(where: { $0.toolName == "select_capture_profile" && $0.succeeded }))
        XCTAssertTrue(msg1.toolInvocations.contains(where: { $0.toolName == "set_viewfinder_controls" && $0.succeeded }))
        XCTAssertTrue(msg1.toolInvocations.contains(where: { $0.toolName == "set_dockkit_tracking" && $0.succeeded }))

        let msg2 = await engine.respondOnDevice(to: "把雲台回中，切 1080p 60fps 並開始錄影", timestamp: 2)
        XCTAssertTrue(msg2.toolInvocations.contains(where: { $0.toolName == "control_dockkit_gimbal" && $0.succeeded }))
        XCTAssertTrue(msg2.toolInvocations.contains(where: { $0.toolName == "start_recording" && $0.succeeded }))

        let msg3 = await engine.respondOnDevice(to: "停止錄影並檢查狀態與校準", timestamp: 3)
        XCTAssertTrue(msg3.toolInvocations.contains(where: { $0.toolName == "stop_recording" && $0.succeeded }))
        XCTAssertTrue(msg3.toolInvocations.contains(where: { $0.toolName == "get_camera_state" && $0.succeeded }))
        XCTAssertTrue(msg3.toolInvocations.contains(where: { $0.toolName == "get_calibration" && $0.succeeded }))

        // Fallback greeting still queries live state
        let fallback = await engine.respondOnDevice(to: "你好")
        XCTAssertEqual(fallback.toolInvocations.count, 2)
        XCTAssertFalse(CameraDuoAIChatEngine.quickPrompts.isEmpty)
    }

    func testOpenAICompatiblePayloadGenerationAndConfig() {
        let config = AIChatBackendConfig()
        XCTAssertEqual(config.mode, .onDeviceMCP)
        for mode in AIChatBackendMode.allCases {
            XCTAssertFalse(mode.displayName.isEmpty)
            XCTAssertEqual(mode.id, mode.rawValue)
        }

        let payload = CameraDuoAIChatEngine.makeOpenAICompatiblePayload(
            model: "gemini-2.5-flash",
            history: [AIChatMessage(role: .user, text: "Hi")],
            userPrompt: "Start 4K HDR recording"
        )
        let jsonText = String(data: payload, encoding: .utf8) ?? ""
        XCTAssertTrue(jsonText.contains("control_dockkit_gimbal"))
        XCTAssertTrue(jsonText.contains("select_capture_profile"))
    }

    func testGeminiClaudeAndLiteLLMRequestBuildingAndNativeToolCallParsing() async {
        // 1) Google Gemini native API request + functionCall parsing
        var geminiCfg = AIChatBackendConfig()
        geminiCfg.applyProviderDefaults(for: .gemini)
        geminiCfg.apiKey = "AIza-test-key"
        let geminiReq = CameraDuoAIChatEngine.makeRequest(config: geminiCfg, history: [], userPrompt: "Turn on blackout")
        XCTAssertEqual(geminiReq?.urlString, "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")
        XCTAssertEqual(geminiReq?.headers["x-goog-api-key"], "AIza-test-key")
        let geminiBodyText = String(data: geminiReq?.body ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(geminiBodyText.contains("functionDeclarations"))
        XCTAssertFalse(geminiBodyText.contains("additionalProperties"), "Gemini schema sanitizer must strip additionalProperties")

        let geminiMockResp = Data(#"""
        {"candidates":[{"content":{"parts":[{"text":"Turning on OLED blackout now."},{"functionCall":{"name":"set_viewfinder_controls","args":{"viewfinderBlackout":true}}}]}}]}
        """#.utf8)
        let geminiParsed = CameraDuoAIChatEngine.parseProviderResponse(mode: .gemini, data: geminiMockResp)
        XCTAssertEqual(geminiParsed.text, "Turning on OLED blackout now.")
        XCTAssertEqual(geminiParsed.plannedCalls.count, 1)
        XCTAssertEqual(geminiParsed.plannedCalls.first?.toolName, "set_viewfinder_controls")
        XCTAssertEqual(geminiParsed.plannedCalls.first?.arguments["viewfinderBlackout"]?.boolValue, true)

        // 2) Anthropic Claude native Messages API request + tool_use parsing
        var claudeCfg = AIChatBackendConfig()
        claudeCfg.applyProviderDefaults(for: .claude)
        claudeCfg.apiKey = "sk-ant-test-key"
        let claudeReq = CameraDuoAIChatEngine.makeRequest(config: claudeCfg, history: [], userPrompt: "Set EV -0.5")
        XCTAssertEqual(claudeReq?.urlString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(claudeReq?.headers["x-api-key"], "sk-ant-test-key")
        XCTAssertEqual(claudeReq?.headers["anthropic-version"], "2023-06-01")
        let claudeBodyText = String(data: claudeReq?.body ?? Data(), encoding: .utf8) ?? ""
        XCTAssertTrue(claudeBodyText.contains("input_schema"))

        let claudeMockResp = Data(#"""
        {"content":[{"type":"text","text":"Dialing EV to -0.5."},{"type":"tool_use","id":"toolu_1","name":"set_viewfinder_controls","input":{"exposureBiasEV":-0.5}}]}
        """#.utf8)
        let claudeParsed = CameraDuoAIChatEngine.parseProviderResponse(mode: .claude, data: claudeMockResp)
        XCTAssertEqual(claudeParsed.text, "Dialing EV to -0.5.")
        XCTAssertEqual(claudeParsed.plannedCalls.count, 1)
        XCTAssertEqual(claudeParsed.plannedCalls.first?.toolName, "set_viewfinder_controls")
        XCTAssertEqual(claudeParsed.plannedCalls.first?.arguments["exposureBiasEV"]?.doubleValue, -0.5)

        // 3) LiteLLM Proxy URL normalization + OpenAI tool_calls parsing
        var litellmCfg = AIChatBackendConfig()
        litellmCfg.applyProviderDefaults(for: .litellm)
        litellmCfg.endpointURL = "http://192.168.1.50:4000"
        litellmCfg.apiKey = "sk-litellm-key"
        let litellmReq = CameraDuoAIChatEngine.makeRequest(config: litellmCfg, history: [], userPrompt: "Start recording")
        XCTAssertEqual(litellmReq?.urlString, "http://192.168.1.50:4000/v1/chat/completions")
        XCTAssertEqual(litellmReq?.headers["Authorization"], "Bearer sk-litellm-key")

        let litellmMockResp = Data(#"""
        {"choices":[{"message":{"content":"Starting 4K HDR capture.","tool_calls":[{"id":"call_1","type":"function","function":{"name":"start_recording","arguments":"{}"}}]}}]}
        """#.utf8)
        let litellmParsed = CameraDuoAIChatEngine.parseProviderResponse(mode: .litellm, data: litellmMockResp)
        XCTAssertEqual(litellmParsed.text, "Starting 4K HDR capture.")
        XCTAssertEqual(litellmParsed.plannedCalls.count, 1)
        XCTAssertEqual(litellmParsed.plannedCalls.first?.toolName, "start_recording")
    }
}
