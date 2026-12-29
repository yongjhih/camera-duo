import AVFoundation
import Combine
import CoreVideo
import CameraDuoCore
import UIKit
import VideoToolbox
import XCTest
@testable import CameraDuo

final class CameraDuoAppIntegrationTests: XCTestCase {

    // MARK: - 1. Live In-App MCP Server (NWListener TCP) End-to-End Test

    func testLiveInAppMCPServerHTTPAndJSONRPCEndToEnd() async throws {
        let vm = await MainActor.run { SpatialCameraViewModel() }
        let bridge = ViewModelMCPBridge(viewModel: vm)
        let port: UInt16 = 18792
        let token = "sp_e2e_test_token_12345"

        let server = CameraDuoMCPServer(
            handler: bridge,
            port: port,
            sessionToken: token,
            allowLAN: false
        )
        try server.start()
        defer { server.stop() }

        // Allow NWListener brief startup moment
        try await Task.sleep(nanoseconds: 250_000_000)

        let base = "http://127.0.0.1:\(port)"

        // 1) GET /health
        let (healthData, healthResp) = try await URLSession.shared.data(from: URL(string: "\(base)/health")!)
        XCTAssertEqual((healthResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(data: healthData, encoding: .utf8)?.contains("cameraduo-ios") == true)

        // 2) GET /mcp.html (In-App MCP Page)
        let (pageData, pageResp) = try await URLSession.shared.data(from: URL(string: "\(base)/mcp.html")!)
        XCTAssertEqual((pageResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(data: pageData, encoding: .utf8)?.contains("mountMcpPageUi") == true)

        // 3) GET /web/ui.mjs (Vendored WebMCP module served from CameraDuo.app bundle!)
        let (webData, webResp) = try await URLSession.shared.data(from: URL(string: "\(base)/web/ui.mjs")!)
        XCTAssertEqual((webResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertFalse(webData.isEmpty)

        // 4) Token-free POST /mcp read-only (`ping`) succeeds immediately (`200 OK`) thanks to Biometric Write-Unlock mode!
        var tokenFreePing = URLRequest(url: URL(string: "\(base)/mcp")!)
        tokenFreePing.httpMethod = "POST"
        tokenFreePing.setValue("application/json", forHTTPHeaderField: "Content-Type")
        tokenFreePing.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)
        let (_, pingResp) = try await URLSession.shared.data(for: tokenFreePing)
        XCTAssertEqual((pingResp as? HTTPURLResponse)?.statusCode, 200)

        // Token-free mutating write without Face ID / Touch ID approval is blocked cleanly (`isError: true`)
        var tokenFreeWrite = URLRequest(url: URL(string: "\(base)/mcp")!)
        tokenFreeWrite.httpMethod = "POST"
        tokenFreeWrite.setValue("application/json", forHTTPHeaderField: "Content-Type")
        tokenFreeWrite.httpBody = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"set_viewfinder_controls","arguments":{"exposureBiasEV":-0.5}}}"#.utf8)
        let (writeData, writeResp) = try await URLSession.shared.data(for: tokenFreeWrite)
        XCTAssertEqual((writeResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(data: writeData, encoding: .utf8)?.contains("\"isError\":true") == true)

        // Helper for authenticated JSON-RPC calls
        func postMCP(_ body: String) async throws -> [String: MCPJSONValue] {
            var req = URLRequest(url: URL(string: "\(base)/mcp")!)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.httpBody = Data(body.utf8)
            let (data, resp) = try await URLSession.shared.data(for: req)
            XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
            let decoded = try JSONDecoder().decode(MCPJSONValue.self, from: data)
            return decoded.objectValue ?? [:]
        }

        // 5) initialize & tools/list (20 tools)
        let initRes = try await postMCP(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        XCTAssertEqual(initRes["result"]?.objectValue?["protocolVersion"]?.stringValue, CameraDuoMCPRouter.protocolVersion)

        let listRes = try await postMCP(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        if case .array(let tools)? = listRes["result"]?.objectValue?["tools"] {
            XCTAssertEqual(tools.count, 20)
        } else {
            XCTFail("Expected 20 tools from live NWListener MCP server")
        }

        // 6) Live camera control via MCP: select 1080p 60fps HDR + EV -0.6 + Zebra + DockKit Left Third
        _ = try await postMCP(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"select_capture_profile","arguments":{"profileId":"route-b-1080p60-hdr","bitrateMbps":48}}}"#)
        _ = try await postMCP(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"set_viewfinder_controls","arguments":{"exposureBiasEV":-0.6,"showZebraOverexposure":true}}}"#)
        _ = try await postMCP(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"set_dockkit_tracking","arguments":{"trackingMode":"system-tracking","framingPosition":"left"}}}"#)
        _ = try await postMCP(#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"control_dockkit_gimbal","arguments":{"action":"recenter"}}}"#)

        await MainActor.run {
            XCTAssertEqual(vm.activeProfile.id, SpatialCaptureProfile.routeB1080p60HDR.id)
            XCTAssertEqual(vm.activeProfile.targetBitrateMbps, 48.0, accuracy: 0.1)
            XCTAssertEqual(vm.viewfinderTools.exposureBiasEV, -0.6, accuracy: 0.05)
            XCTAssertTrue(vm.viewfinderTools.showZebraOverexposure)
            XCTAssertEqual(vm.dockKitState.framingPosition, .left)
        }
    }

    // MARK: - 2. Rapid Route A/B Switching & Preview Layer Thread-Safety Regression Test

    @MainActor
    func testRapidRouteSwitchingAndPreviewLayerLifecycleNeverCrashes() async {
        let vm = SpatialCameraViewModel()
        let previewLayer = AVCaptureVideoPreviewLayer()

        for _ in 0..<5 {
            vm.routeBEngine.attachPreviewLayer(previewLayer)
            vm.selectProfile(.routeB4K30HDR)
            vm.selectProfile(.routeANative1080p30)
            vm.routeBEngine.detachPreviewLayer(previewLayer)
            vm.selectProfile(.routeB1080p60HDR)
            vm.routeBEngine.attachPreviewLayer(previewLayer)
            vm.selectProfile(.routeB4K30SDR)
            try? await Task.sleep(nanoseconds: 40_000_000)
        }

        await vm.routeAEngine.stopRunning()
        await vm.routeBEngine.stopRunning()
        vm.routeBEngine.detachPreviewLayer(previewLayer)
    }

    @MainActor
    func testRapidZoomSwitching05x1x2x3xAndCinemaControlsNeverStalls() async {
        let vm = SpatialCameraViewModel()
        let wideLayer = AVCaptureVideoPreviewLayer()
        let uwLayer = AVCaptureVideoPreviewLayer()
        vm.routeBEngine.attachPreviewLayers(wideLayer: wideLayer, ultraWideLayer: uwLayer)

        // Rapidly switch .5 <-> 1 <-> 2 <-> 3 thirty times to guard against Multi-Cam graph rebuild hangs/SIGKILL
        let sequence: [Double] = [0.5, 1.0, 2.0, 3.0, 0.5, 2.0, 0.5, 3.0, 1.0, 0.5]
        for _ in 0..<3 {
            for z in sequence {
                vm.setZoomFactor(z)
            }
        }
        vm.cycleCinemaShutterAngle()
        XCTAssertEqual(vm.cinemaControls.shutterAngle, .deg180)
        vm.setCinemaManualISO(400)
        vm.cycleCinemaWhiteBalance()
        XCTAssertEqual(vm.cinemaControls.whiteBalancePreset, .daylight5600K)
        vm.cycleCinemaFrameGuide()
        XCTAssertEqual(vm.cinemaControls.frameGuide, .scope239)
        vm.resetCinemaControls()
        XCTAssertFalse(vm.cinemaControls.hasActiveOverrides)

        try? await Task.sleep(nanoseconds: 120_000_000)
        vm.routeBEngine.detachPreviewLayer(wideLayer)
        vm.routeBEngine.detachPreviewLayer(uwLayer)
    }

    @MainActor
    func testAppleWatchRemoteCommandsAndStatusSnapshotEndToEnd() {
        let vm = SpatialCameraViewModel()

        // Switch mode, zoom, focus lock, HDR via Apple Watch remote commands
        vm.handleWatchRemoteCommand(.setMediaKind(.spatialPhoto))
        XCTAssertEqual(vm.viewfinderTools.mediaKind, .spatialPhoto)

        vm.handleWatchRemoteCommand(.setZoomFactor(0.5))
        XCTAssertEqual(vm.viewfinderTools.zoomFactor, 0.5, accuracy: 0.01)

        vm.handleWatchRemoteCommand(.setZoomFactor(2.0))
        XCTAssertEqual(vm.viewfinderTools.zoomFactor, 2.0, accuracy: 0.01)

        vm.handleWatchRemoteCommand(.toggleFocusLock)
        XCTAssertTrue(vm.viewfinderTools.isFocusLocked)

        let wasHDR = vm.activeProfile.hdrMode.isHDR
        vm.handleWatchRemoteCommand(.toggleHDR)
        XCTAssertEqual(vm.activeProfile.hdrMode.isHDR, !wasHDR)

        let snapshot = vm.makeWatchStatusSnapshot()
        XCTAssertEqual(snapshot.mediaKind, .spatialPhoto)
        XCTAssertEqual(snapshot.zoomFactor, 2.0, accuracy: 0.01)
        XCTAssertTrue(snapshot.isFocusLocked)
        XCTAssertEqual(snapshot.isHDR, !wasHDR)

        // DockKit + Tap-to-Follow from Apple Watch remote:
        vm.dockKitController.simulateFlow3ProDocked()
        vm.handleWatchRemoteCommand(.pinTrackingTarget(x: 0.48, y: 0.52))
        let pinnedSnap = vm.makeWatchStatusSnapshot()
        XCTAssertTrue(pinnedSnap.isDockKitConnected)
        XCTAssertTrue(pinnedSnap.isSubjectTrackingEnabled)
        XCTAssertTrue(pinnedSnap.isSubjectPinned)
        XCTAssertNotNil(pinnedSnap.trackedTargetBox)
        vm.handleWatchRemoteCommand(.clearTrackingTarget)
        XCTAssertFalse(vm.makeWatchStatusSnapshot().isSubjectPinned)
        vm.handleWatchRemoteCommand(.dockKitRecenter)
    }

    // MARK: - 2b. Landscape Viewport & Orientation Guardrail Unblock Test

    @MainActor
    func testLandscapeViewportImmediatelyUnblocksRecording() {
        let vm = SpatialCameraViewModel()
        vm.sessionController.updateOrientation(.portrait)
        XCTAssertFalse(vm.sessionController.isCapturingSpatial3D)
        XCTAssertTrue(vm.sessionController.canStartRecording, "Portrait seamlessly falls back to standard 2D recording")

        // Simulating physical landscape viewport switches cleanly into 3D Spatial stereo alignment
        vm.updateViewportSize(CGSize(width: 852, height: 393))
        XCTAssertTrue(vm.sessionController.orientation.isHorizontalStereoAligned)
        XCTAssertTrue(vm.sessionController.isCapturingSpatial3D)
        XCTAssertFalse(vm.sessionController.warnings.contains(.portraitOrientationBlocked))
    }

    @MainActor
    func testSwitchingAwayFromCaptureTabSuspendsCameraForPowerSaving() async {
        let vm = SpatialCameraViewModel()
        XCTAssertTrue(vm.isCaptureTabActive)
        XCTAssertFalse(vm.isCameraSuspendedForPowerSaving)

        // Switching to Library / AI Chat / Optics tabs immediately suspends cameras
        vm.setCaptureTabActive(false)
        XCTAssertFalse(vm.isCaptureTabActive)
        XCTAssertTrue(vm.isCameraSuspendedForPowerSaving)

        // Profile changes made on other tabs must NOT wake camera sensors until returning to Capture
        vm.selectProfile(.routeB1080p60HDR)
        XCTAssertTrue(vm.isCameraSuspendedForPowerSaving)
        XCTAssertFalse(vm.routeBEngine.session.isRunning)
        XCTAssertFalse(vm.routeAEngine.session.isRunning)

        // Returning to Capture tab clears power-saving suspension & resumes cleanly
        vm.setCaptureTabActive(true)
        XCTAssertTrue(vm.isCaptureTabActive)
        XCTAssertFalse(vm.isCameraSuspendedForPowerSaving)

        // While actively recording, suspend must NEVER interrupt the recording session
        var recCtrl = RecordingSessionController(
            profile: vm.activeProfile,
            calibration: vm.calibration,
            capabilities: .iPhone15ProIOS18
        )
        recCtrl.updateOrientation(.landscapeLeft)
        _ = recCtrl.startRecording(at: Date().timeIntervalSince1970)
        vm.sessionController = recCtrl
        vm.setCaptureTabActive(false)
        XCTAssertTrue(vm.isCaptureTabActive, "Must never suspend capture tab while recording")
        XCTAssertFalse(vm.isCameraSuspendedForPowerSaving, "Must never power down cameras while recording")
    }

    #if !targetEnvironment(simulator)
    // MARK: - 2c. Physical iPhone Hardware Dual-Camera Route A & Route B Smoke Test

    func testPhysicalDeviceHardwareRouteBAndRouteAConfigureAndRun() async throws {
        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        guard auth == .authorized else {
            throw XCTSkip("Camera permission not yet granted on physical device")
        }

        let routeB = RouteBMultiCamCaptureEngine()
        try await routeB.configure(profile: .routeB4K30HDR)
        XCTAssertFalse(routeB.session.inputs.isEmpty)
        XCTAssertFalse(routeB.session.outputs.isEmpty)
        await routeB.startRunning()
        // Silky in-place hot-swap: 4K30 HDR -> 1080p60 HDR -> 4K30 SDR without stopping session
        try await routeB.configure(profile: .routeB1080p60HDR)
        try await routeB.configure(profile: .routeB4K30SDR)
        try await Task.sleep(nanoseconds: 200_000_000)
        await routeB.stopRunning()
        XCTAssertFalse(routeB.session.isRunning)

        if RouteASpatialCaptureEngine.isRuntimeSupported {
            let routeA = RouteASpatialCaptureEngine()
            try await routeA.configure(profile: .routeANative1080p30)
            XCTAssertFalse(routeA.session.inputs.isEmpty)
            await routeA.startRunning()
            try await Task.sleep(nanoseconds: 250_000_000)
            await routeA.stopRunning()
            XCTAssertFalse(routeA.session.isRunning)
        }
    }
    #endif

    // MARK: - 3. In-App AI Chat Copilot Live State Mutation E2E Test

    func testInAppAIChatControlsLiveViewModelAndDockKitEndToEnd() async throws {
        let vm = await MainActor.run {
            let m = SpatialCameraViewModel()
            m.dockKitController.simulateFlow3ProDocked()
            return m
        }

        await MainActor.run {
            vm.sendChatPrompt("切到 1080p 60fps，EV -0.4，開啟斑馬紋並把 Flow 3 Pro 雲台設為右側構圖")
        }

        // Wait for async on-device MCP response
        for _ in 0..<30 {
            let done = await MainActor.run { !vm.isChatResponding && vm.chatMessages.count >= 3 }
            if done { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        await MainActor.run {
            XCTAssertEqual(vm.activeProfile.id, SpatialCaptureProfile.routeB1080p60HDR.id)
            XCTAssertEqual(vm.viewfinderTools.exposureBiasEV, -0.4, accuracy: 0.05)
            XCTAssertTrue(vm.viewfinderTools.showZebraOverexposure)
            XCTAssertEqual(vm.dockKitState.framingPosition, .right)
            XCTAssertFalse(vm.chatMessages.last?.toolInvocations.isEmpty ?? true)
        }
    }

    // MARK: - 4. Real Media File Stereo 3D SBS Export E2E Test

    func testStereo3DExporterConvertsSyntheticMOVToSideBySideMP4() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
        let sourceURL = tmpDir.appendingPathComponent("cameraduo_test_src_\(UUID().uuidString).mov")
        let destURL = tmpDir.appendingPathComponent("cameraduo_test_sbs_\(UUID().uuidString).mp4")
        defer {
            try? FileManager.default.removeItem(at: sourceURL)
            try? FileManager.default.removeItem(at: destURL)
        }

        try await writeSyntheticVideo(to: sourceURL, width: 320, height: 180, frameCount: 4)

        let exporter = Stereo3DExporter()
        let outURL = try await exporter.exportStereoVideo(
            sourceURL: sourceURL,
            destinationURL: destURL,
            format: .sideBySideFull,
            swapEyes: false
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))
        let asset = AVURLAsset(url: outURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
        let size = try await tracks[0].load(.naturalSize)
        XCTAssertEqual(Int(size.width), 640)
        XCTAssertEqual(Int(size.height), 180)
    }

    // MARK: - 5. Genuine Apple Spatial Photo (.heic StereoPair) Creation & Verification E2E Test

    func testSpatialPhotoWriterProducesVerifiedAppleStereoHEIC() throws {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cameraduo_test_photo_\(UUID().uuidString).heic")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let left = try makeSyntheticCGImage(width: 640, height: 360, shiftX: -4)
        let right = try makeSyntheticCGImage(width: 640, height: 360, shiftX: 4)

        let writer = SpatialPhotoWriter()
        let writtenURL = try writer.writeSpatialPhoto(
            leftImage: left,
            rightImage: right,
            calibration: .iPhone15ProDefault,
            to: tmpURL
        )

        let report = try SpatialMediaVerifier.verifySpatialPhoto(at: writtenURL)
        XCTAssertTrue(report.isValidSpatialMedia, "Expected verified Apple StereoPair Spatial Photo HEIC")
        XCTAssertTrue(report.hasStereoGroupOrMVHEVC)
        XCTAssertTrue(report.hasLeftEye)
        XCTAssertTrue(report.hasRightEye)
        XCTAssertEqual(report.width, 640)
        XCTAssertEqual(report.height, 360)
        XCTAssertEqual(report.baselineMillimeters ?? 0, StereoCalibrationProfile.iPhone15ProDefault.baselineMillimeters, accuracy: 0.2)
    }

    // MARK: - 5B. Full Simulator-Only FakeCamera Pipeline (Photo + Video + Pause/Resume + Vision Tracking + DockKit + Phone-AI REST API + DeepLink)

    func testFakeCameraFullPipelinePhotoVideoPauseTrackingAndPhoneAIRESTAPI() async throws {
        let vm = await MainActor.run { () -> SpatialCameraViewModel in
            let m = SpatialCameraViewModel()
            m.setFakeCameraEnabled(true)
            m.sessionController.updateOrientation(.landscapeLeft)
            m.dockKitController.simulateFlow3ProDocked()
            return m
        }
        defer {
            Task { @MainActor in vm.setFakeCameraEnabled(false) }
        }

        // 1) Enable AI Subject Tracking across Face, Animal, Vehicle, Ball & verify live FakeCamera detections + DockKit follow
        await MainActor.run {
            vm.subjectTracker.isEnabled = true
            vm.subjectTracker.enabledCategories = Set(TrackableSubjectCategory.allCases)
            vm.subjectTracker.autoFollowDockKit = true
            if let frame = vm.fakeCameraEngine.stepFrameSynchronously() {
                vm.ingestSubjectDetections(frame.detections)
            }
        }

        await MainActor.run {
            XCTAssertEqual(vm.subjectTracker.detectedSubjects.count, 6, "FakeCamera must emit Human Face/Body, Animal Face/Body, Vehicle & Ball regions")
            let regions = Set(vm.subjectTracker.detectedSubjects.map(\.regionKind))
            XCTAssertTrue(regions.isSuperset(of: [.humanFace, .humanBody, .animalFace, .animalBody, .vehicle, .ball]))
            XCTAssertNotNil(vm.subjectTracker.activeTarget)
            XCTAssertNotNil(vm.subjectTracker.lastFollowCommand)
        }

        // 2) Capture a genuine Apple StereoPair .heic Spatial Photo on Simulator via FakeCamera!
        await MainActor.run {
            vm.viewfinderTools.mediaKind = .spatialPhoto
            vm.captureSpatialPhoto()
        }
        for _ in 0..<40 {
            let captured = await MainActor.run { vm.latestCapturedMedia?.isVideo == false }
            if captured { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let photoURL = await MainActor.run { vm.latestCapturedMedia?.url }
        let unwrappedPhoto = try XCTUnwrap(photoURL, "FakeCamera Spatial Photo failed to capture on Simulator")
        defer { try? FileManager.default.removeItem(at: unwrappedPhoto) }
        let photoReport = try SpatialMediaVerifier.verifySpatialPhoto(at: unwrappedPhoto)
        XCTAssertTrue(photoReport.isValidSpatialMedia, "Simulator FakeCamera must write a genuine Apple StereoPair HEIC: \(photoReport.summaryBadge)")

        // 3) Record a real playable .mov clip on Simulator with Pause + Resume!
        let initialClipCount = await MainActor.run { vm.recordedClips.count }
        await MainActor.run {
            vm.viewfinderTools.mediaKind = .spatialVideo
            vm.startRecording()
        }
        let recDiag = await MainActor.run {
            (vm.sessionController.phase.isRecording, "\(vm.sessionController.phase)", vm.sessionController.warnings.map(\.rawValue), vm.statusMessage ?? "nil", vm.sessionController.capabilities)
        }
        XCTAssertTrue(recDiag.0, "Expected recording active; phase=\(recDiag.1) warnings=\(recDiag.2) status=\(recDiag.3) caps=\(recDiag.4)")
        try await Task.sleep(nanoseconds: 350_000_000)

        await MainActor.run { vm.pauseRecording() }
        let isPaused = await MainActor.run { vm.sessionController.phase.isPaused }
        XCTAssertTrue(isPaused)
        try await Task.sleep(nanoseconds: 200_000_000)

        await MainActor.run { vm.resumeRecording() }
        let isRec2 = await MainActor.run { vm.sessionController.phase.isRecording }
        XCTAssertTrue(isRec2)
        try await Task.sleep(nanoseconds: 350_000_000)

        await MainActor.run { vm.stopRecording() }
        for _ in 0..<40 {
            let finished = await MainActor.run { vm.recordedClips.count > initialClipCount && !vm.sessionController.phase.isRecordingOrPaused }
            if finished { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let recordedClipURL: URL? = await MainActor.run { vm.recordedClips.first?.url }
        let clipURL = try XCTUnwrap(recordedClipURL, "FakeCamera failed to finalize .mov clip on Simulator")
        defer { try? FileManager.default.removeItem(at: clipURL) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: clipURL.path))
        let movSize = (try? clipURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        XCTAssertGreaterThan(movSize, 4_000)

        // 4) Live Phone-AI REST API over loopback TCP (`/api/v1/status`, `/api/v1/tracker`, `/api/v1/preview.jpg`, `POST /api/v1/command`)
        let bridge = ViewModelMCPBridge(viewModel: vm)
        let port: UInt16 = 18794
        let token = "sp_phone_ai_rest_tok"
        let server = CameraDuoMCPServer(handler: bridge, port: port, sessionToken: token, allowLAN: false)
        try server.start()
        defer { server.stop() }
        try await Task.sleep(nanoseconds: 200_000_000)

        let base = "http://127.0.0.1:\(port)"
        // Read-only preview is token-free (WebMCP / MCP Pages), while unauthenticated POST writes MUST be rejected (`401`)!
        let (_, readOnlyPreviewResp) = try await URLSession.shared.data(from: URL(string: "\(base)/api/v1/preview.jpg")!)
        XCTAssertEqual((readOnlyPreviewResp as? HTTPURLResponse)?.statusCode, 200)
        var unauthCmdReq = URLRequest(url: URL(string: "\(base)/api/v1/command")!)
        unauthCmdReq.httpMethod = "POST"
        unauthCmdReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        unauthCmdReq.httpBody = Data(#"{"action":"zoom","zoomFactor":2.0}"#.utf8)
        let (_, unauthCmdResp) = try await URLSession.shared.data(for: unauthCmdReq)
        let unauthCode = (unauthCmdResp as? HTTPURLResponse)?.statusCode ?? 0
        XCTAssertTrue([401, 403].contains(unauthCode), "Unauthenticated POST /api/v1/command must be blocked with 401/403, got \(unauthCode)")

        let (statusData, statusResp) = try await URLSession.shared.data(from: URL(string: "\(base)/api/v1/status?token=\(token)")!)
        XCTAssertEqual((statusResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(data: statusData, encoding: .utf8)?.contains("\"tracker\"") == true)

        let (trackerData, trackerResp) = try await URLSession.shared.data(from: URL(string: "\(base)/api/v1/tracker?token=\(token)")!)
        XCTAssertEqual((trackerResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(data: trackerData, encoding: .utf8)?.contains("EV Coupe") == true)

        let (jpegData, jpegResp) = try await URLSession.shared.data(from: URL(string: "\(base)/api/v1/preview.jpg?token=\(token)")!)
        XCTAssertEqual((jpegResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(jpegData.prefix(2), Data([0xFF, 0xD8]), "Expected real JPEG SOI header from /api/v1/preview.jpg")

        var cmdReq = URLRequest(url: URL(string: "\(base)/api/v1/command?token=\(token)")!)
        cmdReq.httpMethod = "POST"
        cmdReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        cmdReq.httpBody = Data(#"{"action":"zoom","zoomFactor":2.0}"#.utf8)
        let (_, cmdResp) = try await URLSession.shared.data(for: cmdReq)
        XCTAssertEqual((cmdResp as? HTTPURLResponse)?.statusCode, 200)
        let actualZoom = await MainActor.run { vm.viewfinderTools.zoomFactor }
        XCTAssertEqual(actualZoom, 2.0, accuracy: 0.01)

        // 5) `cameraduo://` URL Scheme deep link control
        await MainActor.run {
            vm.handleDeepLink(URL(string: "cameraduo://cinema?shutter=180&iso=400&wb=5600&log=true&guide=2.39:1&track=ball,vehicle&autofollow=true")!)
            XCTAssertEqual(vm.cinemaControls.shutterAngle, .deg180)
            XCTAssertEqual(vm.cinemaControls.manualISO, 400, accuracy: 0.1)
            XCTAssertEqual(vm.cinemaControls.colorSpace, .appleLog)
            XCTAssertEqual(vm.cinemaControls.frameGuide, .scope239)
            XCTAssertEqual(vm.subjectTracker.enabledCategories, [.ball, .vehicle])
        }
    }

    #if !targetEnvironment(simulator)
    // MARK: - 6. Real Hardware MV-HEVC Spatial Video Encode & Apple Container Verification Test

    func testHardwareMVHEVCSpatialWriterProducesVerifiedAppleSpatialVideo() async throws {
        guard VTIsStereoMVHEVCEncodeSupported() else {
            throw XCTSkip("Hardware MV-HEVC encode unsupported")
        }

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cameraduo_mvhevc_verify_\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let profile = SpatialCaptureProfile.routeB4K30HDR
        let descriptor = MVHEVCDescriptor.make(profile: profile, calibration: .iPhone15ProDefault)
        let writer = try MVHEVCSpatialWriter(
            outputURL: tmpURL,
            descriptor: descriptor,
            sourcePixelFormat: kCVPixelFormatType_32BGRA,
            enableAudio: false
        )
        try writer.start()

        let ioSurfaceAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        for i in 0..<6 {
            var leftPB: CVPixelBuffer?
            var rightPB: CVPixelBuffer?
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                descriptor.dimensions.width,
                descriptor.dimensions.height,
                kCVPixelFormatType_32BGRA,
                ioSurfaceAttrs as CFDictionary,
                &leftPB
            )
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                descriptor.dimensions.width,
                descriptor.dimensions.height,
                kCVPixelFormatType_32BGRA,
                ioSurfaceAttrs as CFDictionary,
                &rightPB
            )
            if let l = leftPB, let r = rightPB {
                let ok = writer.appendStereoFrame(
                    leftPixelBuffer: l,
                    rightPixelBuffer: r,
                    presentationTime: CMTime(value: CMTimeValue(i), timescale: 30)
                )
                XCTAssertTrue(ok)
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let outURL = try await writer.finish()
        let report = try await SpatialMediaVerifier.verifySpatialVideo(at: outURL)

        XCTAssertTrue(report.isValidSpatialMedia, "Expected valid Apple MV-HEVC Spatial Video: \(report.summaryBadge)")
        XCTAssertTrue(report.isHEVC)
        XCTAssertTrue(report.hasLeftEye)
        XCTAssertTrue(report.hasRightEye)
        XCTAssertEqual(report.width, 3840)
        XCTAssertEqual(report.height, 2160)
        XCTAssertGreaterThan(report.baselineMillimeters ?? 0, 15.0)
        XCTAssertGreaterThan(report.horizontalFOVDegrees ?? 0, 50.0)
        // Confirm Apple Photos & Google Photos (via iOS Photos Library) natively accept this MV-HEVC file
        XCTAssertTrue(
            UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(outURL.path),
            "Recorded MV-HEVC .mov must be natively compatible with iOS Photos Library (and Google Photos sync)"
        )
    }

    // MARK: - 7. Real Live Dual-Camera Hardware Recording & Spatial Photo Capture E2E Test

    func testPhysicalDeviceLiveDualCameraActuallyRecordsAndSavesMOVAndHEIC() async throws {
        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        guard auth == .authorized else {
            throw XCTSkip("Camera permission not yet granted on physical device")
        }

        let tmpDir = FileManager.default.temporaryDirectory
        let movURL = tmpDir.appendingPathComponent("cameraduo_live_rec_\(UUID().uuidString).mov")
        let heicURL = tmpDir.appendingPathComponent("cameraduo_live_photo_\(UUID().uuidString).heic")

        let engine = RouteBMultiCamCaptureEngine()
        var framePairsReceived = 0
        engine.onFramePairCaptured = { _, _ in
            framePairsReceived += 1
        }

        try await engine.configure(profile: .routeB4K30HDR)
        await engine.startRunning()

        // Wait up to 2.5s for live dual-camera frames to flow
        for _ in 0..<25 {
            if framePairsReceived >= 3 { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertGreaterThan(
            framePairsReceived,
            0,
            "Dual-camera delivered 0 frames! isRunning=\(engine.session.isRunning) hwCost=\(engine.session.hardwareCost) pressure=\(engine.session.systemPressureCost) wide=\(engine.wideFramesReceived) uw=\(engine.ultraWideFramesReceived) err=\(engine.lastRuntimeError ?? "none") dims=\(engine.activeDimensions.label) fmt=\(engine.negotiatedPixelFormat)"
        )

        // 1) Record 1.2s of live MV-HEVC Spatial Video
        var savedMOV: URL?
        do {
            try engine.startRecording(to: movURL, profile: .routeB4K30HDR, orientation: .landscapeLeft)
            try await Task.sleep(nanoseconds: 1_200_000_000)
            savedMOV = try await engine.stopRecording()
        } catch {
            await engine.stopRunning()
            XCTFail("Live Route B recording threw: \(error) | frames=\(framePairsReceived) dims=\(engine.activeDimensions.label) fmt=\(engine.negotiatedPixelFormat)")
            return
        }

        // 2) Capture a live StereoPair Spatial Photo from real dual cameras
        let pair = try XCTUnwrap(engine.latestCapturedStereoBuffers(), "Missing live stereo buffers for Spatial Photo")
        let photoWriter = SpatialPhotoWriter()
        do {
            _ = try photoWriter.writeSpatialPhoto(leftBuffer: pair.0, rightBuffer: pair.1, calibration: .iPhone15ProDefault, to: heicURL)
        } catch {
            await engine.stopRunning()
            XCTFail("Live SpatialPhotoWriter threw: \(error)")
            return
        }

        await engine.stopRunning()

        let finalMOV = try XCTUnwrap(savedMOV, "stopRecording returned nil URL")
        XCTAssertTrue(FileManager.default.fileExists(atPath: finalMOV.path))
        let movSize = (try? finalMOV.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        XCTAssertGreaterThan(movSize, 10_000, "Recorded .mov is unexpectedly empty (\(movSize) bytes)")

        let videoReport = try await SpatialMediaVerifier.verifySpatialVideo(at: finalMOV)
        XCTAssertTrue(videoReport.isValidSpatialMedia, "Live recorded video failed MV-HEVC check: \(videoReport.summaryBadge)")
        XCTAssertTrue(UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(finalMOV.path))

        let photoReport = try SpatialMediaVerifier.verifySpatialPhoto(at: heicURL)
        XCTAssertTrue(photoReport.isValidSpatialMedia, "Live captured photo failed StereoPair HEIC check: \(photoReport.summaryBadge)")

        if FileManager.default.fileExists(atPath: movURL.path) { try? FileManager.default.removeItem(at: movURL) }
        if FileManager.default.fileExists(atPath: heicURL.path) { try? FileManager.default.removeItem(at: heicURL) }
    }

    func testPhysicalDeviceRouteANativeSpatialActuallyRecordsValidMVHEVCAndVisionFrames() async throws {
        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        guard auth == .authorized else {
            throw XCTSkip("Camera permission not yet granted on physical device")
        }

        let tmpDir = FileManager.default.temporaryDirectory
        let movURL = tmpDir.appendingPathComponent("cameraduo_routea_spatial_\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: movURL) }

        let engine = RouteASpatialCaptureEngine()
        var visionFrames = 0
        engine.onPreviewBufferForVision = { _ in
            visionFrames += 1
        }
        engine.setVisionFrameCallbackEnabled(true)

        try await engine.configure(profile: .routeANative1080p30)
        await engine.startRunning()

        // Wait up to 2.0s for live frames
        for _ in 0..<20 {
            if visionFrames >= 3 { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        XCTAssertTrue(
            engine.isSpatialCaptureSupportedNow,
            "Route A must report isSpatialVideoCaptureSupported == true! diag=\(engine.spatialDiagnosticsNote)"
        )
        XCTAssertTrue(
            engine.isSpatialCaptureEnabledNow,
            "Route A must activate isSpatialVideoCaptureEnabled == true! diag=\(engine.spatialDiagnosticsNote)"
        )

        let recordedURL: URL = try await withCheckedThrowingContinuation { continuation in
            engine.startRecording(to: movURL, orientation: .landscapeLeft) { result in
                continuation.resume(with: result)
            }
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                engine.stopRecording()
            }
        }
        await engine.stopRunning()

        let report = try await SpatialMediaVerifier.verifySpatialVideo(at: recordedURL)
        XCTAssertTrue(
            report.isValidSpatialMedia,
            "Route A landscape .mov MUST be genuine Apple MV-HEVC Spatial Video! badge=\(report.summaryBadge) diag=\(engine.spatialDiagnosticsNote) visionFrames=\(visionFrames)"
        )
        XCTAssertTrue(report.hasStereoGroupOrMVHEVC, "Missing MV-HEVC/vexu stereo group! diag=\(engine.spatialDiagnosticsNote)")
        XCTAssertTrue(report.hasLeftEye && report.hasRightEye, "Missing Left/Right stereo eyes! diag=\(engine.spatialDiagnosticsNote)")
        XCTAssertGreaterThan(visionFrames, 0, "Route A should also deliver Vision tracking frames alongside Spatial Video! diag=\(engine.spatialDiagnosticsNote)")
    }

    func testPhysicalDeviceRouteADeferredSpatialToggleKeepsPreviewZoomUnlockedAndRecordsValidMVHEVC() async throws {
        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        guard auth == .authorized else {
            throw XCTSkip("Camera permission not yet granted on physical device")
        }

        let tmpDir = FileManager.default.temporaryDirectory
        let movURL = tmpDir.appendingPathComponent("cameraduo_routea_deferred_\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: movURL) }

        let engine = RouteASpatialCaptureEngine()
        // Configure with `enableSpatialVideo: false` (zero-glitch simultaneous dual-lens preview with 0.5x-3x zoom unlocked!)
        try await engine.configure(profile: .routeANative1080p30, enableSpatialVideo: false)
        await engine.startRunning()
        try await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertTrue(engine.isSpatialCaptureSupportedNow)
        XCTAssertFalse(engine.isSpatialCaptureEnabledNow, "Idle preview must keep spatial movie flag OFF so 0.5x-3x zoom stays unlocked with zero rotation blink")

        // Recording in landscape must seamlessly enable native MV-HEVC right on record start
        let recordedURL: URL = try await withCheckedThrowingContinuation { continuation in
            engine.startRecording(to: movURL, orientation: .landscapeLeft) { result in
                continuation.resume(with: result)
            }
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                engine.stopRecording()
            }
        }
        await engine.stopRunning()

        let report = try await SpatialMediaVerifier.verifySpatialVideo(at: recordedURL)
        XCTAssertTrue(
            report.isValidSpatialMedia,
            "Deferred Route A landscape .mov MUST still be genuine Apple MV-HEVC Spatial Video! badge=\(report.summaryBadge)"
        )
        XCTAssertTrue(report.hasStereoGroupOrMVHEVC && report.hasLeftEye && report.hasRightEye)
    }

    /// Reproduces the REAL full `SpatialCameraViewModel` recording path on physical iPhone 15 Pro:
    /// Portrait 2D -> Landscape 3D Spatial -> back-to-back Portrait 2D -> Route B 4K HDR -> active-audio Portrait 2D!
    func testPhysicalDeviceViewModelRealRecordingPortrait2DLandscape3DAndBackToBack() async throws {
        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        guard auth == .authorized else {
            throw XCTSkip("Camera permission not yet granted on physical device")
        }

        let vm = await MainActor.run { SpatialCameraViewModel() }
        await MainActor.run {
            vm.autoSaveToPhotos = false
            vm.selectProfile(.routeANative1080p30)
            vm.setCaptureTabActive(true)
            vm.sessionController.updateOrientation(.portrait)
        }
        try await Task.sleep(nanoseconds: 1_200_000_000)

        func runOneClip(label: String, orientation: DeviceOrientation, profile: SpatialCaptureProfile) async throws {
            let beforeCount = await MainActor.run { vm.recordedClips.count }
            await MainActor.run {
                vm.selectProfile(profile)
                vm.sessionController.updateOrientation(orientation)
            }
            try await Task.sleep(nanoseconds: 600_000_000)
            await MainActor.run {
                vm.startRecording()
            }
            try await Task.sleep(nanoseconds: 1_300_000_000)
            await MainActor.run {
                vm.stopRecording()
            }
            // Wait up to 4s for clip finalization
            for _ in 0..<40 {
                let done = await MainActor.run {
                    !vm.sessionController.phase.isRecordingOrPaused
                        && vm.sessionController.phase != .finishing
                        && (vm.recordedClips.count > beforeCount || vm.statusMessage != nil)
                }
                if done { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let (afterCount, errMsg) = await MainActor.run { (vm.recordedClips.count, vm.statusMessage) }
            XCTAssertNil(errMsg, "[\(label)] Unexpected statusMessage error: \(errMsg ?? "")")
            XCTAssertGreaterThan(afterCount, beforeCount, "[\(label)] Recording did not produce a saved clip! err=\(errMsg ?? "none")")
        }

        // 1) Portrait 2D on Route A (1080p)
        try await runOneClip(label: "RouteA-Portrait-2D-First", orientation: .portrait, profile: .routeANative1080p30)
        // 2) Landscape 3D Spatial on Route A
        try await runOneClip(label: "RouteA-Landscape-3D", orientation: .landscapeLeft, profile: .routeANative1080p30)
        // 3) Back-to-back Portrait 2D on Route A (tests audio detach + re-attach!)
        try await runOneClip(label: "RouteA-Portrait-2D-Second", orientation: .portrait, profile: .routeANative1080p30)
        // 4) Route B 4K 30fps HDR Landscape 3D
        try await runOneClip(label: "RouteB-Landscape-4K30-HDR", orientation: .landscapeLeft, profile: .routeB4K30HDR)

        await MainActor.run {
            vm.setCaptureTabActive(false)
        }
    }
    #endif

    private func makeSyntheticCGImage(width: Int, height: Int, shiftX: Int) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw SpatialMediaError.imageCreationFailed
        }
        ctx.setFillColor(red: 0.05, green: 0.14, blue: 0.18, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.22, green: 0.80, blue: 0.86, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: width / 2 - 40 + shiftX, y: height / 2 - 40, width: 80, height: 80))
        guard let img = ctx.makeImage() else {
            throw SpatialMediaError.imageCreationFailed
        }
        return img
    }

    private func writeSyntheticVideo(to url: URL, width: Int, height: Int, frameCount: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pb)
            if let pb {
                adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let err = writer.error { throw err }
    }

    // MARK: - 14. FakeCamera Real-Vision 5-Phase Adversarial Plushie Tracking & HUD Isolation E2E

    @MainActor
    func testFakeCameraRealVisionStressPlushiePipelineAndHUDIsolationE2E() async throws {
        let vm = SpatialCameraViewModel()
        vm.fakeCameraEngine.scenario = .trackingStressPlushie
        vm.fakeCameraUseRealVisionPipeline = true
        vm.setFakeCameraEnabled(true)
        // Stop wall-clock timer so test steps every frame 100% deterministically with zero sleep flakiness
        vm.fakeCameraEngine.stopRunning()
        vm.fakeCameraEngine.resetTimeline()
        defer {
            vm.clearPinnedTrackingTarget()
            vm.setFakeCameraEnabled(false)
            vm.fakeCameraUseRealVisionPipeline = false
            vm.fakeCameraEngine.scenario = .defaultMultiSubject
        }

        // Frame 0: render initial plushie stress frame (plushie centered at ~0.48, 0.55)
        guard let frame0 = vm.fakeCameraEngine.stepFrameSynchronously() else {
            XCTFail("FakeCamera must render frame 0 for .trackingStressPlushie")
            return
        }
        let gt0 = FakeCameraCaptureEngine.computePlushieStressGroundTruth(phaseSeconds: 0.0)
        let initBox = try XCTUnwrap(gt0.plushieBox)
        let vpSize = CGSize(width: 640, height: 360)

        // Pin target & initialize real VisionSubjectDetector (CNObjectTracker on device / ViTTrack on Simulator)
        vm.subjectTracker.isEnabled = true
        _ = vm.subjectTracker.pinTarget(at: initBox.center, salientObjectBoxes: [initBox])
        vm.visionDetector.startTrackingObject(
            atViewfinderBox: initBox,
            viewportSize: vpSize,
            isCustomObject: true,
            initialPixelBuffer: frame0.left,
            previewRotationAngle: 0
        )
        // Flush async trackQueue initialization from startTrackingObject
        vm.visionDetector.stepTrackedObjectSynchronouslyForTesting(
            pixelBuffer: frame0.left,
            previewRotationAngle: 0,
            viewportSize: vpSize
        )

        // Observe SpatialCameraViewModel.objectWillChange to guarantee TrackingOverlayStore isolates 25Hz box updates!
        var hudRerenderCount = 0
        let cancellable = vm.objectWillChange.sink { _ in
            hudRerenderCount += 1
        }
        defer { cancellable.cancel() }

        var panUpdates = 0
        var panErrorSum = 0.0
        var zoomUpdates = 0
        var brakeEvents = 0
        var postOcclusionUpdates = 0
        var offscreenFalseLocks = 0
        var totalUpdates = 0

        // Step full 10.5s 5-phase adversarial sequence (157 frames @ 15fps)
        for frameIdx in 1..<158 {
            guard let frame = vm.fakeCameraEngine.stepFrameSynchronously() else { continue }
            let phaseSec = Double(frameIdx) / Double(vm.fakeCameraEngine.frameRate)
            let gt = FakeCameraCaptureEngine.computePlushieStressGroundTruth(phaseSeconds: phaseSec)

            var updatedBox: NormalizedRect?
            var updatedConf: Double = 0
            var braked = false

            vm.visionDetector.stepTrackedObjectSynchronouslyForTesting(
                pixelBuffer: frame.left,
                rightEyePixelBuffer: frame.right,
                rightEyeCropScale: 1.0,
                previewRotationAngle: 0,
                viewportSize: vpSize,
                onTrackedObjectUpdate: { rect, conf in
                    updatedBox = rect
                    updatedConf = conf
                },
                onTrackedObjectReacquiring: {
                    braked = true
                }
            )

            if braked {
                brakeEvents += 1
                vm.engageTransientOcclusionFocusFreezeIfNeeded()
            }
            if let box = updatedBox {
                totalUpdates += 1
                vm.handleTrackedObjectBoxUpdate(box, confidence: updatedConf)
                if gt.phaseName == "pan", let trueBox = gt.plushieBox {
                    panUpdates += 1
                    panErrorSum += hypot(box.center.x - trueBox.center.x, box.center.y - trueBox.center.y)
                } else if gt.phaseName == "z_zoom" {
                    zoomUpdates += 1
                } else if gt.phaseName == "occlusion" && phaseSec >= 6.05 && !gt.isOccluded {
                    postOcclusionUpdates += 1
                } else if gt.phaseName == "offscreen_distractors" && phaseSec >= 8.9 {
                    // After 0.4s grace period offscreen, ANY update means false lock onto yellow shirt/cup/wall!
                    offscreenFalseLocks += 1
                }
            }
        }

        let meanPanErr = panUpdates > 0 ? (panErrorSum / Double(panUpdates)) : 1.0
        let finalOverlay = vm.trackingOverlayStore.activeTarget
        XCTAssertNotNil(finalOverlay, "TrackingOverlayStore must reflect real VisionSubjectDetector updates")
        XCTAssertGreaterThanOrEqual(panUpdates, 22, "Phase 1 Pan must sustain continuous real-Vision lock (got \(panUpdates))")
        XCTAssertLessThan(meanPanErr, 0.14, "Phase 1 Pan mean center error must stay tight (got \(meanPanErr))")
        XCTAssertGreaterThanOrEqual(zoomUpdates, 18, "Phase 2 Z-depth zoom must remain locked across 1.55x -> 0.55x (got \(zoomUpdates))")
        XCTAssertGreaterThanOrEqual(brakeEvents, 1, "Occlusion / offscreen exit must fire instant DockKit velocity brake")
        XCTAssertGreaterThanOrEqual(vm.occlusionFocusFreezeCount, 1, "Transient occlusion must engage Apple Cinematic-style AF lens freeze")
        XCTAssertGreaterThanOrEqual(postOcclusionUpdates, 1, "Tracker must automatically re-lock after foreground occlusion clears")
        XCTAssertEqual(offscreenFalseLocks, 0, "Distractor-only offscreen phase (yellow shirt/cup/wall) must produce 0 false locks!")
        XCTAssertGreaterThanOrEqual(totalUpdates, 40)
        XCTAssertEqual(
            hudRerenderCount,
            0,
            "Moving tracking box updates must update TrackingOverlayStore ONLY with 0 full-HUD SpatialCameraViewModel objectWillChange emissions!"
        )
    }

    // MARK: - 15. FakeCamera Real Video File Replay E2E

    func testFakeCameraVideoReplayEngineStreamsRealFrames() async throws {
        let engine = FakeCameraCaptureEngine(width: 320, height: 180, frameRate: 15)
        engine.scenario = .trackingStressPlushie
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("fakecam_replay_e2e_\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        try engine.startRecording(to: tempURL)
        for _ in 0..<8 {
            _ = engine.stepFrameSynchronously()
        }
        let recordedURL = try await engine.stopRecording()
        let unwrappedURL = try XCTUnwrap(recordedURL)

        // Now replay that exact recorded .mov frame-by-frame through FakeCameraCaptureEngine!
        try engine.loadVideoReplay(url: unwrappedURL, loop: false)
        var replayedFrames = 0
        for _ in 0..<8 {
            if let f = engine.stepFrameSynchronously() {
                XCTAssertEqual(CVPixelBufferGetWidth(f.left), 320)
                XCTAssertEqual(CVPixelBufferGetHeight(f.left), 180)
                replayedFrames += 1
            }
        }
        engine.clearVideoReplay()
        XCTAssertEqual(replayedFrames, 8, "Video replay mode must stream all recorded frames as real CVPixelBuffers")
    }

    // MARK: - 16. 10-bit HLG HDR BiPlanar YUV & BGRA Metal Stereo-Locked Dynamic EIS E2E

    func testStereoRectifier10BitHLGHDRAndBGRADynamicEISProducesValidNonZeroPlanes() throws {
        guard let rectifier = StereoRectifier() else {
            throw XCTSkip("Metal GPU unavailable in this test environment")
        }
        XCTAssertTrue(rectifier.supportsPixelFormat(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange))
        XCTAssertTrue(rectifier.supportsPixelFormat(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange))
        XCTAssertTrue(rectifier.supportsPixelFormat(kCVPixelFormatType_32BGRA))

        func make10BitHLGBuffer(width: Int, height: Int, fillY: UInt16, fillUV: UInt16) throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferMetalCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]
            ]
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                attrs as CFDictionary,
                &pb
            )
            XCTAssertEqual(status, kCVReturnSuccess)
            let buffer = try XCTUnwrap(pb)
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            if let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
                let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) / MemoryLayout<UInt16>.size
                let yH = CVPixelBufferGetHeightOfPlane(buffer, 0)
                let ptr = yBase.bindMemory(to: UInt16.self, capacity: yStride * yH)
                for row in 0..<yH {
                    for col in 0..<width {
                        ptr[row * yStride + col] = fillY
                    }
                }
            }
            if let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
                let uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) / MemoryLayout<UInt16>.size
                let uvW = CVPixelBufferGetWidthOfPlane(buffer, 1) * 2
                let uvH = CVPixelBufferGetHeightOfPlane(buffer, 1)
                let ptr = uvBase.bindMemory(to: UInt16.self, capacity: uvStride * uvH)
                for row in 0..<uvH {
                    for col in 0..<uvW {
                        ptr[row * uvStride + col] = fillUV
                    }
                }
            }
            return buffer
        }

        let srcLeft = try make10BitHLGBuffer(width: 320, height: 180, fillY: 32_768, fillUV: 40_000)
        let srcRight = try make10BitHLGBuffer(width: 320, height: 180, fillY: 28_000, fillUV: 36_000)
        let dstLeft = try make10BitHLGBuffer(width: 320, height: 180, fillY: 0, fillUV: 0)
        let dstRight = try make10BitHLGBuffer(width: 320, height: 180, fillY: 0, fillUV: 0)

        let eis = DynamicEISFrameOutput(
            policy: .handheldSafe,
            cropScale: 1.10,
            compRollRadians: 0.02,
            compShiftX: -0.02,
            compShiftY: 0.015,
            rmsAngularSpeedRadPerSec: 0.45,
            isHighShakeWarning: false
        )
        let ok = rectifier.rectifyStereoPairWithDynamicEIS(
            leftBuffer: srcLeft,
            destinationLeftBuffer: dstLeft,
            ultraWideBuffer: srcRight,
            destinationRightBuffer: dstRight,
            calibration: .iPhone15ProDefault,
            eisOutput: eis
        )
        XCTAssertTrue(ok, "10-bit HLG HDR BiPlanar Metal stereo EIS + right-eye rectification must succeed!")

        // Verify center pixel of Plane 0 (Y) and Plane 1 (UV) in both Left & Right outputs preserved 10-bit signal!
        func centerYAndUV(_ pb: CVPixelBuffer) -> (UInt16, UInt16) {
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            let yPtr = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.bindMemory(to: UInt16.self, capacity: 1)
            let yRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 0) / 2
            let yVal = yPtr[(CVPixelBufferGetHeightOfPlane(pb, 0) / 2) * yRow + (CVPixelBufferGetWidthOfPlane(pb, 0) / 2)]

            let uvPtr = CVPixelBufferGetBaseAddressOfPlane(pb, 1)!.bindMemory(to: UInt16.self, capacity: 1)
            let uvRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 1) / 2
            let uvVal = uvPtr[(CVPixelBufferGetHeightOfPlane(pb, 1) / 2) * uvRow + (CVPixelBufferGetWidthOfPlane(pb, 1))]
            return (yVal, uvVal)
        }

        let (leftY, leftUV) = centerYAndUV(dstLeft)
        let (rightY, rightUV) = centerYAndUV(dstRight)
        XCTAssertGreaterThan(leftY, 20_000, "10-bit Left Y plane must carry valid non-zero stabilized luma")
        XCTAssertGreaterThan(leftUV, 20_000, "10-bit Left UV plane must carry valid non-zero stabilized chroma")
        XCTAssertGreaterThan(rightY, 15_000, "10-bit Right Y plane must carry valid rectified luma")
        XCTAssertGreaterThan(rightUV, 15_000, "10-bit Right UV plane must carry valid rectified chroma")
    }

    // MARK: - 17. FakeCamera Simulated Shake -> Real Metal Dynamic EIS Pixel Stabilization & Policy E2E

    func testFakeCameraSimulatedShakeDrivesDynamicEISStabilizesPixelsAndSwitchesPoliciesE2E() async throws {
        guard let rectifier = StereoRectifier() else {
            throw XCTSkip("Metal GPU unavailable in this test environment")
        }

        let vm = await MainActor.run { () -> SpatialCameraViewModel in
            let m = SpatialCameraViewModel()
            m.setFakeCameraEnabled(true)
            m.sessionController.updateOrientation(.landscapeLeft)
            return m
        }
        defer {
            Task { @MainActor in vm.setFakeCameraEnabled(false) }
        }

        // 1) Simulate brisk handheld walk shake -> policy stays .handheldSafe, EIS attacks toward 14%, high-shake HUD fires!
        var t = 0.0
        for _ in 0..<45 {
            t += 0.01
            let s = FakeCameraCaptureEngine.simulatedShakeAndGyro(profile: .handheldWalk, phaseSeconds: t).sample
            await MainActor.run { vm.ingestSimulatedMotionSample(s) }
        }
        await MainActor.run {
            XCTAssertEqual(vm.activeDynamicEIS.policy, .handheldSafe)
            XCTAssertGreaterThanOrEqual(vm.activeDynamicEIS.cropScale, 1.12)
            XCTAssertLessThanOrEqual(vm.activeDynamicEIS.cropScale, 1.14 + 1e-6)
            XCTAssertTrue(vm.spatialSafetyAlerts.contains { if case .handheldHighShake = $0 { return true }; return false })
        }

        // 2) On Route B (where Landscape manual zoom 1x–3x is enabled), zooming to 2.0x during heavy shake
        //    harvests manual zoom headroom > 14% (up to 18%) at ZERO extra crop!
        await MainActor.run {
            vm.selectProfile(.routeB4K30HDR)
            vm.setZoomFactor(2.0, animated: false)
        }
        for _ in 0..<65 {
            t += 0.01
            let s = GyroMotionSample(timestamp: t, attitude: .identity, rotationRateX: 1.5, rotationRateY: 1.2, rotationRateZ: 0.9)
            await MainActor.run { vm.ingestSimulatedMotionSample(s) }
        }
        await MainActor.run {
            XCTAssertTrue(vm.activeDynamicEIS.isUsingHarvestedUserZoomMargin)
            XCTAssertEqual(vm.activeDynamicEIS.zoomSplit.extraZoomAddedForEIS, 1.0, accuracy: 1e-6)
            XCTAssertGreaterThan(vm.activeDynamicEIS.cropScale, 1.14)
            vm.setZoomFactor(1.0, animated: false)
            vm.selectProfile(.routeANative1080p30)
        }

        // 3) Hold iPhone steadily for >= 4.0s while undocked on Route A -> NEVER auto-switches policy/route,
        //    but surfaces the gentle 1-tap `shouldSuggestRouteB4KWhenSteady` prompt; accepting switches cleanly to 4K HDR!
        for _ in 0..<450 {
            t += 0.01
            let s = FakeCameraCaptureEngine.simulatedShakeAndGyro(profile: .staticTripod, phaseSeconds: t).sample
            await MainActor.run { vm.ingestSimulatedMotionSample(s) }
        }
        await MainActor.run {
            XCTAssertEqual(vm.activeDynamicEIS.policy, .handheldSafe, "Stillness must NOT auto-switch stabilization policy")
            XCTAssertEqual(vm.activeProfile.route, .routeANativeAPI, "Stillness must NOT auto-switch to Route B")
            XCTAssertTrue(vm.shouldSuggestRouteB4KWhenSteady, "Sustained >= 4s stillness must show 1-tap Route B 4K HDR prompt")
            vm.acceptSteadyRouteB4KSuggestion()
            XCTAssertEqual(vm.activeProfile.route, .routeBCustomMultiCam)
            XCTAssertEqual(vm.activeProfile.dimensions, VideoDimensions(width: 3840, height: 2160))
            XCTAssertFalse(vm.shouldSuggestRouteB4KWhenSteady)
        }

        // 4) Real Pixel-Level Stabilization Proof: measure optical target beacon centroid jitter BEFORE vs AFTER Metal EIS!
        let shakeEngine = FakeCameraCaptureEngine(width: 320, height: 180, frameRate: 30)
        shakeEngine.scenario = .stabilizationTarget
        shakeEngine.shakeProfile = .handheldWalk

        var eisController = SpatialDynamicEISController(initialScale: 1.14)
        var rawJitterSum = 0.0
        var stabilizedJitterSum = 0.0
        var sampleCount = 0

        func brightCentroid(in pb: CVPixelBuffer) -> CGPoint {
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            let w = CVPixelBufferGetWidth(pb)
            let h = CVPixelBufferGetHeight(pb)
            let stride = CVPixelBufferGetBytesPerRow(pb)
            let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
            var sumX = 0.0, sumY = 0.0, count = 0.0
            for y in 0..<h {
                let row = base + y * stride
                for x in 0..<w {
                    if row[x * 4 + 1] > 200 { // bright white beacon
                        sumX += Double(x)
                        sumY += Double(y)
                        count += 1.0
                    }
                }
            }
            guard count > 0 else { return CGPoint(x: Double(w) * 0.5, y: Double(h) * 0.5) }
            return CGPoint(x: sumX / count, y: sumY / count)
        }

        func makeBGRADst(w: Int, h: Int) throws -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferMetalCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]
            ]
            CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
            return try XCTUnwrap(pb)
        }

        let dstL = try makeBGRADst(w: 320, h: 180)
        let dstR = try makeBGRADst(w: 320, h: 180)
        let center = CGPoint(x: 160.0, y: 90.0)

        for idx in 0..<24 {
            let phase = Double(idx) / 30.0
            let sim = FakeCameraCaptureEngine.simulatedShakeAndGyro(profile: .handheldWalk, phaseSeconds: phase)
            eisController.ingest(sim.sample)
            let eisOut = eisController.evaluateFrame(pts: phase, isDocked: false, orientation: .landscapeLeft)
            guard let frame = shakeEngine.stepFrameSynchronously() else { continue }
            guard idx >= 3 else { continue } // let attitude reference settle

            let ok = rectifier.rectifyStereoPairWithDynamicEIS(
                leftBuffer: frame.left,
                destinationLeftBuffer: dstL,
                ultraWideBuffer: frame.right,
                destinationRightBuffer: dstR,
                calibration: .iPhone15ProDefault,
                eisOutput: eisOut
            )
            XCTAssertTrue(ok)

            let rawPt = brightCentroid(in: frame.left)
            let stabPt = brightCentroid(in: dstL)
            rawJitterSum += hypot(rawPt.x - center.x, rawPt.y - center.y)
            stabilizedJitterSum += hypot(stabPt.x - center.x, stabPt.y - center.y)
            sampleCount += 1
        }

        let meanRawJitter = rawJitterSum / Double(max(1, sampleCount))
        let meanStabJitter = stabilizedJitterSum / Double(max(1, sampleCount))
        XCTAssertGreaterThan(meanRawJitter, 6.0, "Simulated handheld walk must inject meaningful pixel shake (got \(meanRawJitter)px)")
        XCTAssertLessThan(
            meanStabJitter,
            meanRawJitter * 0.55,
            "Stereo-locked Metal Dynamic EIS must cut simulated camera shake jitter by >= 45% (raw=\(String(format: "%.2f", meanRawJitter))px, stabilized=\(String(format: "%.2f", meanStabJitter))px)"
        )
    }

    // MARK: - 18. One-Tap Apple Native Spatial Guardrail Mode (Native 1080p30 SDR + EIS + 1x Lock + Cinematic Track/AF Only)

    func testAppleNativeGuardrailModeOneTapEnforcesNativeLimitsAndPreservesCinematicTracking() async throws {
        UserDefaults.standard.removeObject(forKey: "cameraduo.appleNativeGuardrailMode")
        defer { UserDefaults.standard.removeObject(forKey: "cameraduo.appleNativeGuardrailMode") }

        let vm = await MainActor.run { () -> SpatialCameraViewModel in
            let m = SpatialCameraViewModel()
            m.setFakeCameraEnabled(true)
            m.sessionController.updateOrientation(.landscapeLeft)
            return m
        }
        defer {
            Task { @MainActor in vm.setFakeCameraEnabled(false) }
        }

        // 1) Framing Auto-Zoom must default to OFF & undocked default starts safely on Apple Native 1080p 30fps SDR!
        await MainActor.run {
            XCTAssertFalse(vm.subjectTracker.autoZoomEnabled, "Framing Auto-Zoom must default to OFF")
            XCTAssertFalse(vm.isAppleNativeGuardrailMode)
            XCTAssertEqual(vm.activeProfile.dimensions, VideoDimensions(width: 1920, height: 1080), "Undocked handheld default must match Apple 1080p 30fps SDR safety")
            XCTAssertFalse(vm.activeProfile.hdrMode.isHDR)

            // Connecting DockKit gimbal (Flow 3 Pro) automatically unlocks 4K 30fps 10-bit HLG HDR,
            // and double-tapping a target automatically drives physical DockKit gimbal follow WITHOUT Auto-Zoom!
            vm.dockKitController.simulateFlow3ProDocked()
            XCTAssertTrue(vm.dockKitState.isDocked)
            XCTAssertEqual(vm.activeProfile.dimensions, VideoDimensions(width: 3840, height: 2160), "DockKit gimbal connection must auto-unlock 4K 30fps HDR!")
            XCTAssertTrue(vm.activeProfile.hdrMode.isHDR)
            _ = vm.quickDoubleTapPinTarget(at: NormalizedPoint(x: 0.5, y: 0.5))
            XCTAssertTrue(vm.subjectTracker.autoFollowDockKit, "Docked gimbal must automatically follow pinned target via Pan/Tilt motors")
            XCTAssertFalse(vm.subjectTracker.autoZoomEnabled, "Docked gimbal follow must NOT rely on digital Auto-Zoom")
            vm.clearPinnedTrackingTarget()

            vm.setZoomFactor(2.0, animated: false)
            XCTAssertEqual(vm.viewfinderTools.zoomFactor, 2.0, accuracy: 0.01)
        }

        // 2) Enable One-Tap Apple Native Guardrail Mode (locks native 1080p 30fps SDR + 1.0x even while docked!)
        await MainActor.run {
            vm.setAppleNativeGuardrailMode(true)
            XCTAssertTrue(vm.isAppleNativeGuardrailMode)
            XCTAssertFalse(vm.isAutoQualityEnabled)
            XCTAssertEqual(vm.activeProfile.id, SpatialCaptureProfile.routeANative1080p30.id)
            XCTAssertEqual(vm.activeProfile.dimensions, VideoDimensions(width: 1920, height: 1080))
            XCTAssertEqual(vm.activeProfile.frameRate, 30)
            XCTAssertFalse(vm.activeProfile.hdrMode.isHDR)

            // Zoom is strictly locked to 1.0x in Spatial 3D & framing Auto-Zoom stays OFF!
            XCTAssertEqual(vm.viewfinderTools.zoomFactor, 1.0, accuracy: 0.01)
            vm.setZoomFactor(2.0, animated: false)
            XCTAssertEqual(vm.viewfinderTools.zoomFactor, 1.0, accuracy: 0.01, "Apple Native Guardrail Mode must keep Spatial 3D zoom locked at 1.0x")

            vm.toggleSubjectAutoZoom()
            XCTAssertFalse(vm.subjectTracker.autoZoomEnabled, "Apple Native Guardrail Mode must keep framing Auto-Zoom OFF")

            // Cinematic subject tracking & tracked focus/metering remain 100% available!
            vm.subjectTracker.isEnabled = true
            let pinned = vm.pinTrackingTarget(at: NormalizedPoint(x: 0.5, y: 0.5))
            XCTAssertNotNil(pinned, "Cinematic tracking & focus/metering must remain active in Apple Native Guardrail Mode")
            XCTAssertTrue(vm.subjectTracker.isUserPinned)
        }

        // 3) Disable Guardrail Mode while docked -> cleanly restores Pro 4K 30fps HDR & zoom freedom
        await MainActor.run {
            vm.setAppleNativeGuardrailMode(false)
            XCTAssertFalse(vm.isAppleNativeGuardrailMode)
            XCTAssertEqual(vm.activeProfile.dimensions, VideoDimensions(width: 3840, height: 2160))
            XCTAssertTrue(vm.activeProfile.hdrMode.isHDR)
            vm.setZoomFactor(2.0, animated: false)
            XCTAssertEqual(vm.viewfinderTools.zoomFactor, 2.0, accuracy: 0.01)
        }
    }

    func testViewfinderBlackoutPowerSavingHidesPreviewPreservesRecordingAndTrackingAndWakesInstantly() async throws {
        let vm = await MainActor.run {
            let m = SpatialCameraViewModel()
            m.setFakeCameraEnabled(true)
            m.sessionController.updateOrientation(.landscapeLeft)
            return m
        }
        defer {
            Task { @MainActor in vm.setFakeCameraEnabled(false) }
        }

        await MainActor.run {
            XCTAssertFalse(vm.isViewfinderBlackoutEnabled)
            XCTAssertFalse(vm.isPreviewLayerHiddenForPowerSaving)
            XCTAssertTrue(vm.mcpServerEnabled, "In-App MCP Service & MCP Pages must default to ON")
            XCTAssertFalse(vm.doubleKnockToWakeEnabled, "100Hz double-knock wake must default to OFF (opt-in) to avoid sway false-wakes & save IMU power")
            XCTAssertFalse(vm.blowToWakeEnabled, "Anti-wind blow-to-wake must default to OFF (opt-in)")

            // 1) Pin a Cinematic target and start recording, then activate 1-tap OLED Viewfinder Blackout!
            _ = vm.quickDoubleTapPinTarget(at: NormalizedPoint(x: 0.5, y: 0.5))
            XCTAssertTrue(vm.subjectTracker.isUserPinned)
            vm.startRecording()
            XCTAssertTrue(vm.sessionController.phase.isRecording)

            vm.toggleViewfinderBlackout()
            XCTAssertTrue(vm.isViewfinderBlackoutEnabled)
            XCTAssertTrue(vm.isPreviewLayerHiddenForPowerSaving, "Preview layer must hide behind pure OLED black")
            XCTAssertTrue(vm.sessionController.phase.isRecording, "Blackout must NEVER interrupt active recording")
            XCTAssertTrue(vm.subjectTracker.isUserPinned, "Blackout must keep Cinematic tracking & AF/AE 100% live")

            // 2) Preview Brightness seekbar smoothly dims preview without entering AOD,
            //    0% seamlessly triggers AOD blackout, and wake restores the prior non-zero brightness!
            vm.setViewfinderPreviewBrightness(0.45)
            XCTAssertEqual(vm.viewfinderPreviewBrightness, 0.45, accuracy: 0.01)
            XCTAssertFalse(vm.isViewfinderBlackoutEnabled)
            XCTAssertFalse(vm.isPreviewLayerHiddenForPowerSaving)
            vm.setViewfinderPreviewBrightness(0.0)
            XCTAssertTrue(vm.isViewfinderBlackoutEnabled, "Sliding preview brightness to 0% must enter Always-On OLED Blackout")
            XCTAssertTrue(vm.isPreviewLayerHiddenForPowerSaving)
            vm.wakeFromViewfinderBlackout()
            XCTAssertFalse(vm.isViewfinderBlackoutEnabled)
            XCTAssertEqual(vm.viewfinderPreviewBrightness, 0.45, accuracy: 0.01, "Waking must restore prior non-zero preview brightness")
            vm.setViewfinderPreviewBrightness(1.0)
            XCTAssertEqual(vm.viewfinderPreviewBrightness, 1.0, accuracy: 0.01)

            // 3) Single tap wakes immediately without disturbing recording!
            vm.toggleViewfinderBlackout()
            vm.wakeFromViewfinderBlackout()
            XCTAssertFalse(vm.isViewfinderBlackoutEnabled)
            XCTAssertFalse(vm.isPreviewLayerHiddenForPowerSaving)
            XCTAssertTrue(vm.sessionController.phase.isRecording)

            // 3) Pause & resume directly from manual AOD blackout stays smoothly blacked out (zero blinding flash),
            //    and stopping recording PRESERVES the user's manual dark-screen state!
            vm.toggleViewfinderBlackout()
            XCTAssertTrue(vm.isPreviewLayerHiddenForPowerSaving)
            vm.togglePauseRecording()
            XCTAssertTrue(vm.sessionController.phase.isPaused)
            XCTAssertTrue(vm.isPreviewLayerHiddenForPowerSaving, "Pausing from AOD blackout must stay in OLED blackout without blinding flash")
            vm.togglePauseRecording()
            XCTAssertTrue(vm.sessionController.phase.isRecording)
            XCTAssertTrue(vm.isPreviewLayerHiddenForPowerSaving, "Resuming from AOD blackout must keep OLED blackout active")
            vm.stopRecording()
            XCTAssertTrue(vm.isViewfinderBlackoutEnabled, "Stopping recording must preserve manual dark-screen blackout")
            XCTAssertTrue(vm.isPreviewLayerHiddenForPowerSaving, "Manual dark screen stays dark until user explicitly wakes")
            vm.wakeFromViewfinderBlackout()
            XCTAssertFalse(vm.isViewfinderBlackoutEnabled)
            XCTAssertFalse(vm.isPreviewLayerHiddenForPowerSaving)
        }

        // 5) Verify In-App MCP Service + In-App MCP Page (`POST /mcp` & `GET /mcp.html`) allow AI control
        //    over previewBrightness, viewfinderBlackout (Always-On OLED), and appleNativeGuardrailMode!
        let router = CameraDuoMCPRouter(
            handler: ViewModelMCPBridge(viewModel: vm),
            requiredToken: "test-token"
        )
        let htmlResp = await router.handleHTTP(MCPHTTPRequest(method: "GET", path: "/mcp.html"))
        XCTAssertEqual(htmlResp.statusCode, 200)
        let html = String(data: htmlResp.body, encoding: .utf8) ?? ""
        XCTAssertTrue(html.contains("mountMcpPageUi"), "In-app /mcp.html must mount compliant WebMCP UI")
        XCTAssertTrue(html.contains("previewBrightness"), "In-app /mcp.html must expose previewBrightness control to AI")
        XCTAssertTrue(html.contains("viewfinderBlackout"), "In-app /mcp.html must expose Always-On OLED blackout to AI")
        XCTAssertTrue(html.contains("appleNativeGuardrailMode"), "In-app /mcp.html must expose Apple Safe guardrail to AI")
        XCTAssertTrue(html.contains("request_write_unlock"), "In-app /mcp.html must expose biometric write-unlock tool to AI")

        let rpcBody = Data("""
        {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"set_viewfinder_controls","arguments":{"previewBrightness":0.35,"appleNativeGuardrailMode":true}}}
        """.utf8)
        let rpcResp = await router.handleHTTP(MCPHTTPRequest(
            method: "POST",
            path: "/mcp",
            headers: ["authorization": "Bearer test-token", "content-type": "application/json"],
            body: rpcBody
        ))
        XCTAssertEqual(rpcResp.statusCode, 200)
        let rpcText = String(data: rpcResp.body, encoding: .utf8) ?? ""
        XCTAssertTrue(rpcText.contains("0.35"))
        await MainActor.run {
            XCTAssertEqual(vm.viewfinderPreviewBrightness, 0.35, accuracy: 0.01)
            XCTAssertTrue(vm.isAppleNativeGuardrailMode)
            vm.setViewfinderPreviewBrightness(1.0)
            vm.setAppleNativeGuardrailMode(false)
        }
    }

    // MARK: - 11. Locked Dark-Screen Mode, Independent Brightness Lock, 3x Rotation Reset & Route A Spatial Photo

    func testLockedDarkScreenModeBrightnessLockZoomCacheResetAndRectifiedSpatialPhoto() async throws {
        let vm = await MainActor.run { SpatialCameraViewModel() }

        // 1) Independent Manual Preview Brightness Lock:
        //    sliding sets `isPreviewBrightnessLocked == true`; tapping unlock clears ONLY the lock
        //    while preserving the exact manual brightness progress (never snapping back to 100%)!
        await MainActor.run {
            XCTAssertFalse(vm.isPreviewBrightnessLocked)
            vm.setViewfinderPreviewBrightness(0.45)
            XCTAssertTrue(vm.isPreviewBrightnessLocked)
            XCTAssertEqual(vm.viewfinderPreviewBrightness, 0.45, accuracy: 0.001)
            vm.unlockPreviewBrightnessToAuto()
            XCTAssertFalse(vm.isPreviewBrightnessLocked, "Unlocking brightness must clear lock indicator")
            XCTAssertEqual(vm.viewfinderPreviewBrightness, 0.45, accuracy: 0.001, "Unlocking brightness must preserve current slider level")
            vm.setViewfinderPreviewBrightness(1.0, lockManual: false)
        }

        // 2) Locked Dark-Screen Mode (separate from brightness lock):
        //    blocks single-tap wake and phone-body volume buttons; only Slide-to-Unlock (`unlockDarkScreenAndWake`) wakes!
        await MainActor.run {
            vm.enterLockedDarkScreen()
            XCTAssertTrue(vm.isBlackoutScreenLocked)
            XCTAssertTrue(vm.isPreviewLayerHiddenForPowerSaving)
            vm.wakeFromViewfinderBlackout() // single-tap wake must be blocked!
            XCTAssertTrue(vm.isBlackoutScreenLocked)
            XCTAssertTrue(vm.isPreviewLayerHiddenForPowerSaving)
            vm.unlockDarkScreenAndWake()
            XCTAssertFalse(vm.isBlackoutScreenLocked)
            XCTAssertFalse(vm.isPreviewLayerHiddenForPowerSaving)
        }

        // 3) Landscape zoom allowed on Route A, seamlessly falling back to 2D when zoomed != 1x and returning to 3D at 1x!
        await MainActor.run {
            vm.selectProfile(.routeANative1080p30)
            vm.sessionController.updateOrientation(.portrait)
            vm.syncRouteASpatialVideoEnabledState()
            XCTAssertTrue(vm.supportsManualZoom)
            vm.setZoomFactor(3.0, animated: false)
            XCTAssertEqual(vm.viewfinderTools.zoomFactor, 3.0, accuracy: 0.01)

            // Rotate Portrait (3x) -> Landscape: preserves 3x zoom and seamlessly records 2D (non-spatial)!
            vm.sessionController.updateOrientation(.landscapeLeft)
            vm.syncRouteASpatialVideoEnabledState()
            XCTAssertTrue(vm.supportsManualZoom, "Landscape Route A allows zoom (switches to 2D when zoomed away from 1x)")
            XCTAssertEqual(vm.viewfinderTools.zoomFactor, 3.0, accuracy: 0.01)
            XCTAssertFalse(vm.sessionController.isCapturingSpatial3D, "Landscape zoomed at 3x on Route A must fall back to 2D")

            // Tap 1x in Landscape -> immediately restores 3D Spatial Video & Spatial Photo!
            vm.setZoomFactor(1.0, animated: false)
            XCTAssertTrue(vm.sessionController.isCapturingSpatial3D, "Landscape at 1x on Route A must capture 3D Spatial")

            // Zoom to 0.5x in Landscape -> falls back to 2D; back to 1x -> 3D Spatial!
            vm.setZoomFactor(0.5, animated: false)
            XCTAssertFalse(vm.sessionController.isCapturingSpatial3D, "Landscape at 0.5x must fall back to 2D")
            vm.setZoomFactor(1.0, animated: false)
            XCTAssertTrue(vm.sessionController.isCapturingSpatial3D)

            // Apple Safe Guardrail Mode explicitly locks Landscape to 1x 3D Spatial
            vm.setAppleNativeGuardrailMode(true)
            XCTAssertFalse(vm.supportsManualZoom, "Apple Safe Guardrail Mode locks Landscape strictly to 1x 3D Spatial")
            vm.setAppleNativeGuardrailMode(false)

            // Rotate back to Portrait and tap 3x again -> MUST work immediately!
            vm.sessionController.updateOrientation(.portrait)
            vm.syncRouteASpatialVideoEnabledState()
            XCTAssertTrue(vm.supportsManualZoom)
            vm.setZoomFactor(3.0, animated: false)
            XCTAssertEqual(vm.viewfinderTools.zoomFactor, 3.0, accuracy: 0.01)

            // Starting a Landscape 2D recording at 2x (on both Route A and Route B) must keep zoom indicators
            // visible and allow zooming smoothly through 1x down to 0.5x!
            vm.setFakeCameraEnabled(true)
            defer { vm.setFakeCameraEnabled(false) }
            for profile in [SpatialCaptureProfile.routeANative1080p30, SpatialCaptureProfile.routeB4K30HDR] {
                vm.selectProfile(profile)
                vm.sessionController.updateOrientation(.landscapeLeft)
                vm.setZoomFactor(2.0, animated: false)
                XCTAssertFalse(vm.sessionController.isCapturingSpatial3D)
                XCTAssertTrue(vm.sessionController.startRecording(at: 10.0))
                XCTAssertTrue(vm.sessionController.phase.isRecording)
                XCTAssertTrue(vm.supportsManualZoom, "2D recording must keep focal-length zoom indicators visible")
                XCTAssertTrue(vm.supportsUltraWideZoom)
                vm.setZoomFactor(1.0, animated: false)
                XCTAssertEqual(vm.viewfinderTools.zoomFactor, 1.0, accuracy: 0.01)
                XCTAssertFalse(vm.sessionController.isCapturingSpatial3D, "Mid-recording pass through 1x must stay latched 2D")
                XCTAssertTrue(vm.supportsManualZoom, "Passing 1x mid-2D-recording must NEVER hide zoom indicators")
                XCTAssertTrue(vm.supportsUltraWideZoom, "0.5x must stay available mid-2D-recording after passing 1x")
                vm.setZoomFactor(0.5, animated: false)
                XCTAssertEqual(vm.viewfinderTools.zoomFactor, 0.5, accuracy: 0.01)
                _ = vm.sessionController.stopRecording(at: 14.0)
                vm.sessionController.completeFinishing()
            }
        }

        // 4) Route A Rectified Dual-Lens 3D Spatial Photo (.heic StereoPair) verification in both Landscape Left & Right
        let writer = SpatialPhotoWriter()
        let wide = try makeSyntheticCGImage(width: 640, height: 360, shiftX: -4)
        let ultraWide = try makeSyntheticCGImage(width: 640, height: 360, shiftX: 4)
        for orient in [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] {
            let outURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("cameraduo_routea_spatial_\(orient.rawValue)_\(UUID().uuidString).heic")
            defer { try? FileManager.default.removeItem(at: outURL) }
            _ = try writer.writeRectifiedSpatialPhoto(
                wideImage: wide,
                ultraWideImage: ultraWide,
                orientation: orient,
                calibration: .iPhone15ProDefault,
                to: outURL
            )
            let report = try SpatialMediaVerifier.verifySpatialPhoto(at: outURL)
            XCTAssertTrue(report.isValidSpatialMedia, "Route A rectified spatial photo (\(orient.rawValue)) must pass Apple StereoPair verification")
            XCTAssertTrue(report.hasLeftEye && report.hasRightEye)
        }
    }

    // MARK: - 12. Recording Save-Integrity Torture Test (Rotate -> Blackout -> Lock -> Wake -> Pause -> Background -> Save)

    func testRecordingSurvivesRotationBlackoutLockWakePauseAndAlwaysSavesFile() async throws {
        let vm = await MainActor.run {
            let m = SpatialCameraViewModel()
            m.setFakeCameraEnabled(true)
            m.sessionController.updateOrientation(.landscapeLeft)
            return m
        }
        defer {
            Task { @MainActor in vm.setFakeCameraEnabled(false) }
        }

        // Give FakeCameraCaptureEngine a brief warmup so synthetic frames flow immediately
        try await Task.sleep(nanoseconds: 250_000_000)

        let initialClipCount = await MainActor.run { vm.recordedClips.count }

        // Scenario A: Start recording -> Rotate -> Blackout -> Lock -> Blocked tap -> Unlock/Wake -> Pause -> Resume -> Blackout -> Stop -> Verify saved `.mov`!
        await MainActor.run {
            vm.setZoomFactor(2.0, animated: false)
            vm.startRecording()
            XCTAssertTrue(vm.sessionController.phase.isRecording)
        }

        try await Task.sleep(nanoseconds: 350_000_000)

        await MainActor.run {
            // Rotate through Portrait -> LandscapeRight -> LandscapeLeft mid-recording
            vm.sessionController.updateOrientation(.portrait)
            vm.sessionController.updateOrientation(.landscapeRight)
            vm.sessionController.updateOrientation(.landscapeLeft)
            // Zoom 2x -> 1x -> 0.5x mid-recording
            vm.setZoomFactor(1.0, animated: false)
            vm.setZoomFactor(0.5, animated: false)
            XCTAssertEqual(vm.viewfinderTools.zoomFactor, 0.5, accuracy: 0.01)
            // Brightness dim -> unlock -> OLED Blackout -> Lock Dark Screen -> blocked tap -> Slide-to-Unlock wake
            vm.setViewfinderPreviewBrightness(0.45)
            vm.unlockPreviewBrightnessToAuto()
            vm.setViewfinderBlackoutEnabled(true)
            vm.lockActiveBlackoutScreen()
            vm.wakeFromViewfinderBlackout() // must remain locked
            XCTAssertTrue(vm.isBlackoutScreenLocked)
            XCTAssertTrue(vm.sessionController.phase.isRecording)
            vm.unlockDarkScreenAndWake()
            XCTAssertFalse(vm.isBlackoutScreenLocked)
            XCTAssertTrue(vm.isViewfinderBlackoutEnabled, "Unlocking from manual dark-screen lock must stay in unlocked manual dark screen")
            XCTAssertTrue(vm.isPreviewLayerHiddenForPowerSaving)
            vm.wakeFromViewfinderBlackout()
            XCTAssertFalse(vm.isViewfinderBlackoutEnabled)
            // Transient willResignActive + didBecomeActive must NOT abort recording!
            NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
            NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
            XCTAssertTrue(vm.sessionController.phase.isRecording)
            // Pause -> enter blackout -> Resume -> enter blackout again -> Stop from blackout!
            vm.togglePauseRecording()
            XCTAssertTrue(vm.sessionController.phase.isPaused)
            vm.setViewfinderBlackoutEnabled(true)
            vm.togglePauseRecording()
            XCTAssertTrue(vm.sessionController.phase.isRecording)
        }

        try await Task.sleep(nanoseconds: 350_000_000)

        await MainActor.run {
            vm.stopRecording()
        }

        // Wait up to 4s for async writer finalization + handleFinishedClip
        var savedClip: RecordedSpatialClip?
        for _ in 0..<40 {
            if let clip = await MainActor.run(body: { vm.recordedClips.count > initialClipCount ? vm.recordedClips.first : nil }),
               await MainActor.run(body: { vm.sessionController.phase == .idle }) {
                savedClip = clip
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        let clipA = try XCTUnwrap(savedClip, "Recording after rotate->blackout->lock->wake->pause->stop MUST save a clip and return to .idle!")
        defer { try? FileManager.default.removeItem(at: clipA.url) }
        let attrsA = try FileManager.default.attributesOfItem(atPath: clipA.url.path)
        let sizeA = (attrsA[.size] as? NSNumber)?.int64Value ?? 0
        XCTAssertGreaterThan(sizeA, 1024, "Saved .mov file must be non-empty on disk")
        let tracksA = try await AVURLAsset(url: clipA.url).loadTracks(withMediaType: .video)
        XCTAssertFalse(tracksA.isEmpty, "Saved .mov file must contain a valid playable video track")

        // Scenario B: App enters background mid-recording -> auto-finalizes & saves valid `.mov` file instead of losing it!
        let countBeforeBg = await MainActor.run { vm.recordedClips.count }
        await MainActor.run {
            vm.startRecording()
            XCTAssertTrue(vm.sessionController.phase.isRecording)
        }
        try await Task.sleep(nanoseconds: 450_000_000)
        await MainActor.run {
            NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        }

        var bgSavedClip: RecordedSpatialClip?
        for _ in 0..<40 {
            if let clip = await MainActor.run(body: { vm.recordedClips.count > countBeforeBg ? vm.recordedClips.first : nil }),
               await MainActor.run(body: { vm.sessionController.phase == .idle }) {
                bgSavedClip = clip
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        let clipB = try XCTUnwrap(bgSavedClip, "Backgrounding mid-recording MUST auto-finalize and save the .mov clip!")
        defer { try? FileManager.default.removeItem(at: clipB.url) }
        let attrsB = try FileManager.default.attributesOfItem(atPath: clipB.url.path)
        let sizeB = (attrsB[.size] as? NSNumber)?.int64Value ?? 0
        XCTAssertGreaterThan(sizeB, 1024, "Background-saved .mov file must be non-empty on disk")
        let tracksB = try await AVURLAsset(url: clipB.url).loadTracks(withMediaType: .video)
        XCTAssertFalse(tracksB.isEmpty, "Background-saved .mov file must contain a valid playable video track")

        // Scenario C: Swipe-away termination (`willTerminateNotification`) + launch-time pending Photos recovery!
        let countBeforeTerm = await MainActor.run { vm.recordedClips.count }
        await MainActor.run {
            vm.startRecording()
            XCTAssertTrue(vm.sessionController.phase.isRecording)
        }
        try await Task.sleep(nanoseconds: 450_000_000)
        await MainActor.run {
            NotificationCenter.default.post(name: UIApplication.willTerminateNotification, object: nil)
        }

        var termSavedClip: RecordedSpatialClip?
        for _ in 0..<40 {
            if let clip = await MainActor.run(body: { vm.recordedClips.count > countBeforeTerm ? vm.recordedClips.first : nil }),
               await MainActor.run(body: { vm.sessionController.phase == .idle }) {
                termSavedClip = clip
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        let clipC = try XCTUnwrap(termSavedClip, "Swiping app away (willTerminate) mid-recording MUST save the .mov clip!")
        defer { try? FileManager.default.removeItem(at: clipC.url) }

        // Verify pending Photos recovery finds valid unimported `.mov` AND prunes missing stale entries
        await MainActor.run {
            vm.markFilenamePendingPhotosImport(clipC.url.lastPathComponent)
            vm.markFilenamePendingPhotosImport("CameraDuo_stale_missing_000000.mov")
        }
        let recovered = await vm.recoverPendingPhotosImportsOnLaunch(skipPhotosUploadForTests: true)
        XCTAssertTrue(recovered.contains(clipC.url), "Launch recovery must recover valid unimported .mov files left behind by swipe-kill")
        await MainActor.run {
            vm.clearFilenamePendingPhotosImport(clipC.url.lastPathComponent)
        }
    }
}
