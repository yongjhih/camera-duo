import XCTest
@testable import SpatiallyCore

private actor StressMCPHandler: SpatiallyMCPActionHandler {
    var controller = RecordingSessionController(profile: .routeB4K30HDR, capabilities: .iPhone15ProIOS18)
    var tools = ViewfinderToolsState()
    var dockKit = DockKitGimbalState()

    func getAppState() async -> MCPAppStateSnapshot {
        MCPAppStateSnapshot(controller: controller, tools: tools, previewMode: .sideBySide, clipCount: 0)
    }
    func getCalibration() async -> StereoCalibrationProfile { controller.calibration }
    func listClips() async -> [MCPClipSummary] { [] }
    func selectProfile(profileId: String, customBitrateMbps: Double?) async throws -> MCPAppStateSnapshot {
        guard var p = SpatialCaptureProfile.allPresets.first(where: { $0.id == profileId }) else {
            throw SpatiallyMCPError.invalidParameter("Unknown profile \(profileId)")
        }
        if let customBitrateMbps { p = p.withBitrateMbps(customBitrateMbps) }
        controller.selectProfile(p)
        return await getAppState()
    }
    func updateViewfinderTools(_ patch: [String: MCPJSONValue]) async throws -> MCPAppStateSnapshot {
        if let ev = patch["exposureBiasEV"]?.doubleValue { tools.setExposureBias(ev) }
        if let destRaw = patch["saveDestination"]?.stringValue, let d = SaveDestination(rawValue: destRaw) {
            tools.saveDestination = d
        }
        return await getAppState()
    }
    func updateCalibration(_ patch: [String: MCPJSONValue]) async throws -> StereoCalibrationProfile { controller.calibration }
    func startRecording() async throws -> MCPAppStateSnapshot {
        guard controller.startRecording(at: 1) else {
            throw SpatiallyMCPError.actionBlocked("Blocked")
        }
        return await getAppState()
    }
    func stopRecording() async throws -> MCPAppStateSnapshot {
        _ = controller.stopRecording(at: 5)
        controller.completeFinishing()
        return await getAppState()
    }
    func exportClip3D(clipId: String, format: StereoExportFormat, swapEyes: Bool) async throws -> String { "ok.mp4" }
    func getDockKitState() async -> DockKitGimbalState { dockKit }
    func configureDockKit(_ patch: [String: MCPJSONValue]) async throws -> DockKitGimbalState { dockKit }
    func controlDockKitGimbal(action: String, arguments: [String: MCPJSONValue]) async throws -> DockKitGimbalState { dockKit }
}

final class ConcurrencyAndGuardrailTests: XCTestCase {
    func testConcurrentMCPRouterCallsAndRapidRouteSwitches() async {
        let handler = StressMCPHandler()
        let router = SpatiallyMCPRouter(handler: handler, requiredToken: "stress-token")
        let headers = ["authorization": "Bearer stress-token"]

        let presetIDs = SpatialCaptureProfile.allPresets.map(\.id)

        await withTaskGroup(of: Int.self) { group in
            for i in 0..<40 {
                let profileId = presetIDs[i % presetIDs.count]
                group.addTask {
                    let body = Data(#"{"jsonrpc":"2.0","id":\#(i),"method":"tools/call","params":{"name":"select_capture_profile","arguments":{"profileId":"\#(profileId)"}}}"#.utf8)
                    let res = await router.handleHTTP(MCPHTTPRequest(method: "POST", path: "/mcp", headers: headers, body: body))
                    return res.statusCode
                }
            }
            for await code in group {
                XCTAssertEqual(code, 200)
            }
        }

        let finalState = await handler.getAppState()
        XCTAssertTrue(presetIDs.contains(finalState.activeProfileId))
    }

    func testPixelFormatNegotiatorExhaustiveFallbackMatrix() {
        let x420 = PixelFormatNegotiator.yCbCr10BiPlanarVideoRange
        let f420 = PixelFormatNegotiator.yCbCr8BiPlanarFullRange
        let v420 = PixelFormatNegotiator.yCbCr8BiPlanarVideoRange
        let bgra = PixelFormatNegotiator.bgra32

        // Must ALWAYS return an element present in availableFormats
        let pools: [[UInt32]] = [
            [x420, f420, v420, bgra],
            [f420, v420, bgra],
            [v420, bgra],
            [v420],
            [bgra],
            [x420]
        ]
        for pool in pools {
            for preferHDR in [true, false] {
                let picked = PixelFormatNegotiator.selectFormat(preferHDR: preferHDR, availableFormats: pool)
                XCTAssertNotNil(picked)
                XCTAssertTrue(pool.contains(picked!))
            }
        }
    }

    func testAllAIChatIntentsCoverCameraDockKitAndExport() async {
        let handler = StressMCPHandler()
        let router = SpatiallyMCPRouter(handler: handler)
        let engine = SpatiallyAIChatEngine(router: router)

        let prompts = [
            "Switch to 4K SDR, disable zebra, unlock focus, torch on",
            "Switch to Native Route A spatial photo and save to USB",
            "Lock gimbal left third, nod yes, wakeup, check clips list",
            "切到 1080p 60fps，EV -0.4，開啟斑馬紋並把 Flow 3 Pro 雲台設為右側構圖"
        ]
        for prompt in prompts {
            let reply = await engine.respondOnDevice(to: prompt)
            XCTAssertFalse(reply.toolInvocations.isEmpty)
            XCTAssertTrue(reply.toolInvocations.allSatisfy(\.succeeded), "Failed prompt: \(prompt) -> \(reply.text)")
        }
        let state = await handler.getAppState()
        XCTAssertEqual(state.exposureBiasEV, -0.4, accuracy: 0.05)
    }
}
