import XCTest

final class SpatiallyE2EUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testCaptureStudioRouteSwitchingAndProToolsE2E() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-ui-tab", "capture", "-ui-demo-dockkit"]
        app.launch()

        // Verify Capture tab & top quick-toggle buttons
        let hdrButton = app.buttons["Dynamic range"]
        XCTAssertTrue(hdrButton.waitForExistence(timeout: 6))
        hdrButton.tap()
        hdrButton.tap()

        // Cycle resolution/FPS via top quick pill
        let resButton = app.buttons["Resolution and frame rate"]
        XCTAssertTrue(resButton.exists)
        resButton.tap()
        resButton.tap()

        // Switch SPATIAL PHOTO <-> SPATIAL VIDEO (when in portrait deck)
        let photoMode = app.buttons["Spatial Photo, 12 megapixel HDR"]
        if photoMode.waitForExistence(timeout: 2) {
            photoMode.tap()
            let videoMode = app.buttons["Spatial Video"]
            if videoMode.waitForExistence(timeout: 2) {
                videoMode.tap()
            }
        }

        // Open Pro Tools drawer and toggle Fixed Focus Lock, Zebra & Peaking
        let toolsToggle = app.buttons["Pro camera tools"]
        XCTAssertTrue(toolsToggle.exists)
        toolsToggle.tap()

        let focusBtn = app.buttons["Focus"]
        if focusBtn.waitForExistence(timeout: 2) {
            focusBtn.tap()
            XCTAssertTrue(app.sliders["Manual fixed focus distance"].waitForExistence(timeout: 2))
        }

        let zebraBtn = app.buttons["Zebra"]
        if zebraBtn.waitForExistence(timeout: 2) {
            zebraBtn.tap()
        }

        let peakingBtn = app.buttons["Peaking"]
        if peakingBtn.exists {
            peakingBtn.tap()
        }

        // Close drawer & verify landscape posture unblocks recording
        toolsToggle.tap()

        XCUIDevice.shared.orientation = .landscapeLeft
        let shutter = app.buttons["Start spatial video recording"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["Rotate iPhone to landscape for horizontal stereo baseline."].exists)
        XCUIDevice.shared.orientation = .portrait

        XCTAssertEqual(app.state, .runningForeground)
    }

    func testSpatialLibrary3DViewerAndBatchSelectE2E() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-tab", "library", "-ui-demo-clips"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Spatial Library"].waitForExistence(timeout: 6))

        // Open built-in on-device 3D Viewer sheet
        let view3D = app.buttons["3D View"].firstMatch
        XCTAssertTrue(view3D.waitForExistence(timeout: 4))
        view3D.tap()

        // Switch 3D viewing modes (Anaglyph -> Wigglegram -> Parallel)
        let anaglyph = app.buttons["Anaglyph"]
        XCTAssertTrue(anaglyph.waitForExistence(timeout: 4))
        anaglyph.tap()

        let wiggle = app.buttons["Wigglegram"]
        if wiggle.exists { wiggle.tap() }

        // Dismiss sheet
        app.buttons["Done"].tap()

        // Enter multi-select batch convert mode
        let selectBtn = app.buttons["Select"]
        XCTAssertTrue(selectBtn.waitForExistence(timeout: 4))
        selectBtn.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 3))
        app.buttons["Done"].tap()
    }

    func testAIChatCopilotExecutesMCPToolLiveE2E() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-tab", "chat", "-ui-demo-dockkit"]
        app.launch()

        XCTAssertTrue(app.navigationBars["AI Copilot"].waitForExistence(timeout: 6))

        // Tap quick prompt chip to execute live MCP tools
        let quickPrompt = app.buttons["切到 4K 30fps HDR 並開啟過曝斑馬紋"]
        XCTAssertTrue(quickPrompt.waitForExistence(timeout: 4))
        quickPrompt.tap()

        // Verify live assistant response & MCP tool execution card appeared
        let toolCard = app.staticTexts["select_capture_profile"]
        XCTAssertTrue(toolCard.waitForExistence(timeout: 6))
    }

    func testOpticsMCPServiceAndDockKitControlsE2E() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-ui-tab", "optics", "-ui-demo-dockkit"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Optics & Calibration"].waitForExistence(timeout: 6))

        // Toggle In-App MCP Service ON
        let mcpToggle = app.switches.firstMatch
        XCTAssertTrue(mcpToggle.waitForExistence(timeout: 4))
        mcpToggle.tap()

        // Verify endpoint text & Copy button exist
        let copyBtn = app.buttons["Copy ai-proxy"]
        XCTAssertTrue(copyBtn.waitForExistence(timeout: 4))
        copyBtn.tap()

        // Scroll back to top if the Copy tap shifted the Form on compact physical screens
        if !mcpToggle.isHittable {
            app.swipeDown()
            app.swipeDown()
        }
        if mcpToggle.isHittable {
            mcpToggle.tap()
        }
        XCTAssertEqual(app.state, .runningForeground)
    }
}
