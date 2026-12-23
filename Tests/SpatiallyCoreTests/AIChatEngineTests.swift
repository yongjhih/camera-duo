import XCTest
@testable import SpatiallyCore

private actor ChatTestHandler: SpatiallyMCPActionHandler {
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
        let router = SpatiallyMCPRouter(handler: handler)
        let engine = SpatiallyAIChatEngine(router: router)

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
        XCTAssertFalse(SpatiallyAIChatEngine.quickPrompts.isEmpty)
    }

    func testOpenAICompatiblePayloadGenerationAndConfig() {
        let config = AIChatBackendConfig()
        XCTAssertEqual(config.mode, .onDeviceMCP)
        for mode in AIChatBackendMode.allCases {
            XCTAssertFalse(mode.displayName.isEmpty)
            XCTAssertEqual(mode.id, mode.rawValue)
        }

        let payload = SpatiallyAIChatEngine.makeOpenAICompatiblePayload(
            model: "gemini-2.5-flash",
            history: [AIChatMessage(role: .user, text: "Hi")],
            userPrompt: "Start 4K HDR recording"
        )
        let jsonText = String(data: payload, encoding: .utf8) ?? ""
        XCTAssertTrue(jsonText.contains("control_dockkit_gimbal"))
        XCTAssertTrue(jsonText.contains("select_capture_profile"))
    }
}
