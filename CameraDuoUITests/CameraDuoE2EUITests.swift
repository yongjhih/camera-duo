import XCTest

final class CameraDuoE2EUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testCaptureStudioRouteSwitchingAndProToolsE2E() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-ui-tab", "capture", "-ui-demo-dockkit", "-ui-lang", "en"]
        app.launch()

        // Verify Capture tab & top quick-toggle buttons (Flash, Resolution, HDR)
        let flashButton = app.buttons["quickFlashButton"]
        XCTAssertTrue(flashButton.waitForExistence(timeout: 6))
        flashButton.tap()
        flashButton.tap()
        flashButton.tap()

        let hdrButton = app.buttons["Dynamic range"]
        XCTAssertTrue(hdrButton.waitForExistence(timeout: 6))
        hdrButton.tap()
        hdrButton.tap()

        // Cycle resolution/FPS via top quick pill
        let resButton = app.buttons["Resolution and frame rate"]
        XCTAssertTrue(resButton.exists)
        resButton.tap()
        resButton.tap()

        // Verify Apple Native Camera floating [.5 · 1 · 2 · 3] zoom selector & quick Timer / MF buttons
        let zoom05x = app.buttons["zoomFactor_05x"]
        let zoom1x = app.buttons["zoomFactor_1x"]
        let zoom2x = app.buttons["zoomFactor_2x"]
        let zoom3x = app.buttons["zoomFactor_3x"]
        XCTAssertTrue(zoom05x.waitForExistence(timeout: 2), "Floating 0.5x ultra-wide zoom button must exist in portrait/photo mode")
        XCTAssertTrue(zoom1x.exists, "Floating 1x zoom button must exist")
        XCTAssertTrue(zoom2x.exists, "Floating 2x zoom button must exist")
        XCTAssertTrue(zoom3x.exists, "Floating 3x zoom button must exist")
        XCTAssertGreaterThanOrEqual(zoom1x.frame.width, 44, "1x zoom button hit area must be at least 44pt wide")
        XCTAssertGreaterThanOrEqual(zoom2x.frame.width, 44, "2x zoom button hit area must be at least 44pt wide")
        zoom05x.tap()
        zoom2x.tap()
        zoom3x.tap()
        zoom1x.tap()
        XCTAssertFalse(app.otherElements["focusReticleEVScrollbar"].exists, "Tapping .5/1/2/3 zoom buttons must NEVER trigger viewfinder focus reticle")

        let quickTimer = app.buttons["quickTimerButton"]
        XCTAssertTrue(quickTimer.exists, "Bottom-right quick Timer button must exist")
        quickTimer.tap() // 3s
        quickTimer.tap() // 10s
        quickTimer.tap() // off

        // Switch SPATIAL PHOTO <-> SPATIAL VIDEO and verify ZERO vertical height shift on shutter deck!
        let photoMode = app.buttons["Spatial Photo, 12 megapixel HDR"]
        if photoMode.waitForExistence(timeout: 2) {
            let videoShutter = app.buttons["Start spatial video recording"]
            let videoShutterFrame = videoShutter.exists ? videoShutter.frame : .zero
            let deck = app.otherElements["bottomShutterDeck"]
            let videoDeckHeight = deck.exists ? deck.frame.height : 0

            photoMode.tap()
            let photoShutter = app.buttons["Capture spatial photo"]
            XCTAssertTrue(photoShutter.waitForExistence(timeout: 2))
            if videoShutterFrame != .zero {
                XCTAssertEqual(photoShutter.frame.midY, videoShutterFrame.midY, accuracy: 1.5, "Shutter Y must not jump when switching modes")
                XCTAssertEqual(photoShutter.frame.height, videoShutterFrame.height, accuracy: 1.5, "Shutter height must stay identical across Video/Photo")
            }
            if videoDeckHeight > 0 && deck.exists {
                XCTAssertEqual(deck.frame.height, videoDeckHeight, accuracy: 1.5, "Bottom shutter deck height must stay fixed across Video/Photo")
            }

            let videoMode = app.buttons["Spatial Video"]
            if videoMode.waitForExistence(timeout: 2) {
                videoMode.tap()
            }
        }

        // Verify Apple Native Camera horizontal swipe on viewfinder switches Spatial Video <-> Spatial Photo
        app.swipeLeft()
        XCTAssertTrue(app.buttons["Capture spatial photo"].waitForExistence(timeout: 2), "Swiping left on viewfinder must switch to Spatial Photo")
        app.swipeRight()
        XCTAssertTrue(app.buttons["Start spatial video recording"].waitForExistence(timeout: 2), "Swiping right on viewfinder must switch back to Spatial Video")

        // Verify Thermal Overheat & Quality <-> Low-Heat Seekbar forecast card toggles cleanly in-place
        let thermalBadge = app.buttons["thermalForecastBadge"]
        XCTAssertTrue(thermalBadge.waitForExistence(timeout: 2))
        thermalBadge.tap()
        let thermalCard = app.otherElements["thermalForecastCard"]
        XCTAssertTrue(thermalCard.waitForExistence(timeout: 2), "Tapping thermal pill must reveal overheat & remaining recording forecast card")
        XCTAssertTrue(app.sliders["qualityThermalSeekbar"].waitForExistence(timeout: 2))
        app.buttons["qualityStepDownButton"].tap()
        app.buttons["qualityStepUpButton"].tap()
        app.buttons["smartAutoToggleButton"].tap()
        thermalBadge.tap()

        // Tap center of viewfinder -> verify yellow focus reticle EV scrollbar AND 1-tap focus lock button appear
        let centerCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        centerCoord.tap()
        let evScrollbar = app.otherElements["focusReticleEVScrollbar"]
        XCTAssertTrue(evScrollbar.waitForExistence(timeout: 3), "Tapping viewfinder must reveal focus-reticle EV scrollbar")
        let reticleLockBtn = app.buttons["focusReticleLockButton"]
        XCTAssertTrue(reticleLockBtn.waitForExistence(timeout: 2), "Focus reticle must provide adjacent 1-tap focus lock button")
        reticleLockBtn.tap() // lock
        reticleLockBtn.tap() // unlock

        // Open Pro Tools config overlay and verify it covers the exact same bottom deck area in-place
        let deckBeforeOverlay = app.otherElements["bottomShutterDeck"].exists
            ? app.otherElements["bottomShutterDeck"].frame
            : .zero
        let toolsToggle = app.buttons["Pro camera tools"]
        XCTAssertTrue(toolsToggle.exists)
        toolsToggle.tap()

        let proOverlay = app.otherElements["proToolsOverlay"]
        XCTAssertTrue(proOverlay.waitForExistence(timeout: 2), "Pro Tools config overlay must appear in-place")
        if deckBeforeOverlay != .zero {
            XCTAssertEqual(proOverlay.frame.height, deckBeforeOverlay.height, accuracy: 2.0, "Pro Tools overlay must match bottom deck height without pushing viewfinder")
            XCTAssertEqual(proOverlay.frame.midY, deckBeforeOverlay.midY, accuracy: 2.0, "Pro Tools overlay must cover bottom deck in-place")
        }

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

        // Switch to Blackmagic Cinema tools page inside the same in-place 160pt overlay
        let cineTab = app.buttons["proToolsTabCinema"]
        XCTAssertTrue(cineTab.waitForExistence(timeout: 2), "Cinema tools tab must exist inside Pro Tools overlay")
        cineTab.tap()
        let shutterAngleBtn = app.buttons["Cinema shutter angle"]
        XCTAssertTrue(shutterAngleBtn.waitForExistence(timeout: 2))
        shutterAngleBtn.tap() // AUTO -> 180°
        XCTAssertTrue(app.sliders["cinemaISOSlider"].waitForExistence(timeout: 2), "180° shutter must reveal Manual ISO slider")
        let cineHudBtn = app.buttons["Cinema HUD telemetry"]
        XCTAssertTrue(cineHudBtn.exists)
        cineHudBtn.tap()
        XCTAssertTrue(app.otherElements["cinemaTelemetryStrip"].waitForExistence(timeout: 2))
        cineHudBtn.tap() // turn off to keep default HUD pure
        app.buttons["proToolsTabStandard"].tap()

        // Close in-place overlay & verify landscape posture unblocks recording
        app.buttons["Pro camera tools"].tap()

        XCUIDevice.shared.orientation = .landscapeLeft
        let shutter = app.buttons["Start spatial video recording"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["Rotate iPhone to landscape for horizontal stereo baseline."].exists)
        XCUIDevice.shared.orientation = .portrait

        XCTAssertEqual(app.state, .runningForeground)
    }

    func testSpatialLibrary3DViewerAndBatchSelectE2E() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-tab", "library", "-ui-demo-clips", "-ui-lang", "en"]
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

        // Dismiss nested 3D viewer sheet (firstMatch targets the top-most modal Done button)
        app.buttons["Done"].firstMatch.tap()

        // Enter multi-select batch convert mode
        let selectBtn = app.buttons["Select"]
        XCTAssertTrue(selectBtn.waitForExistence(timeout: 4))
        selectBtn.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 3))
        app.buttons["Done"].firstMatch.tap()
    }

    func testAIChatCopilotExecutesMCPToolLiveE2E() {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-tab", "chat", "-ui-demo-dockkit", "-ui-lang", "en"]
        app.launch()

        XCTAssertTrue(app.navigationBars["AI Copilot"].waitForExistence(timeout: 6))

        // Tap first localized quick prompt chip to execute live MCP tools
        let quickPrompt = app.buttons["aiQuickPrompt_0"]
        XCTAssertTrue(quickPrompt.waitForExistence(timeout: 4))
        quickPrompt.tap()

        // Verify live assistant response & MCP tool execution card appeared
        let toolCard = app.staticTexts["select_capture_profile"]
        XCTAssertTrue(toolCard.waitForExistence(timeout: 6))
    }

    func testOpticsMCPServiceAndDockKitControlsE2E() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-ui-tab", "optics", "-ui-demo-dockkit", "-ui-lang", "en"]
        app.launch()

        XCTAssertTrue(app.navigationBars["Optics & Calibration"].waitForExistence(timeout: 6))

        // In-App MCP Service defaults ON so AI clients can connect immediately
        let mcpToggle = app.switches["mcpServiceToggle"]
        if !mcpToggle.waitForExistence(timeout: 4) {
            app.swipeUp()
        }
        XCTAssertTrue(mcpToggle.waitForExistence(timeout: 4))

        // Verify compact `ai-proxy` copy button exists while MCP service is ON
        let copyBtn = app.buttons["ai-proxy"]
        if !copyBtn.waitForExistence(timeout: 2) || !copyBtn.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(copyBtn.waitForExistence(timeout: 4))
        copyBtn.tap()

        // Toggle MCP service OFF and back ON cleanly
        if !mcpToggle.isHittable {
            app.swipeDown()
            app.swipeDown()
        }
        if mcpToggle.isHittable {
            mcpToggle.tap()
            mcpToggle.tap()
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Automated anti-clipping / zero-overlap ("零破圖") check when HUD icons are rotated +90°
    /// in landscape posture (both main shutter deck AND in-place Pro Tools overlay).
    func testRotatedHUDControlsHaveZeroOverlapAndStayInBoundsE2E() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        // Launch with DockKit (Route B 4K HDR) so 1x/2x/3x zoom stops are visible at +90° Landscape!
        app.launchArguments = ["-ui-tab", "capture", "-ui-demo-dockkit", "-ui-hud-rotate", "90", "-ui-lang", "en"]
        app.launch()

        let screen = app.windows.firstMatch.frame
        let flashBtn = app.buttons["quickFlashButton"]
        let resBtn = app.buttons["Resolution and frame rate"]
        let hdrBtn = app.buttons["Dynamic range"]
        let zoom1xBtn = app.buttons["zoomFactor_1x"]
        let zoom2xBtn = app.buttons["zoomFactor_2x"]
        let mfBtn = app.buttons["quickFocusLockButton"]
        let shutterBtn = app.buttons["Start spatial video recording"]
        let toolsBtn = app.buttons["Pro camera tools"]
        let timerBtn = app.buttons["quickTimerButton"]

        XCTAssertTrue(flashBtn.waitForExistence(timeout: 6))
        XCTAssertTrue(resBtn.exists)
        XCTAssertTrue(hdrBtn.exists)
        XCTAssertTrue(zoom1xBtn.exists)
        XCTAssertTrue(zoom2xBtn.exists)
        XCTAssertTrue(mfBtn.exists)
        XCTAssertTrue(shutterBtn.exists)
        XCTAssertTrue(toolsBtn.exists)
        XCTAssertTrue(timerBtn.exists)

        // Top rotated 1:1 circular buttons must NOT overlap each other and stay inside screen
        XCTAssertFalse(flashBtn.frame.intersects(resBtn.frame), "Rotated Flash and 4K buttons must not overlap")
        XCTAssertFalse(resBtn.frame.intersects(hdrBtn.frame), "Rotated 4K and HDR circular buttons must not overlap")
        XCTAssertFalse(zoom1xBtn.frame.intersects(zoom2xBtn.frame), "Rotated 1x and 2x zoom buttons must not overlap")
        XCTAssertTrue(screen.contains(flashBtn.frame), "Rotated flash button must stay inside viewport")
        XCTAssertTrue(screen.contains(resBtn.frame), "Rotated resolution button must stay inside viewport")
        XCTAssertTrue(screen.contains(hdrBtn.frame), "Rotated HDR button must stay inside viewport")
        XCTAssertTrue(screen.contains(toolsBtn.frame), "Rotated Tools circular button must stay inside viewport")
        XCTAssertTrue(screen.contains(timerBtn.frame), "Rotated Timer circular button must stay inside viewport")
        XCTAssertFalse(mfBtn.frame.intersects(shutterBtn.frame), "Rotated MF button must not collide with shutter")
        XCTAssertFalse(shutterBtn.frame.intersects(toolsBtn.frame), "Rotated Tools button must not collide with shutter")

        // Open in-place Pro Tools overlay at +90° and verify all 5 rotated 1:1 tool tiles AND menu button stay strictly sized with ZERO overlap
        toolsBtn.tap()
        let overlay = app.otherElements["proToolsOverlay"]
        XCTAssertTrue(overlay.waitForExistence(timeout: 3))

        let previewMenu = app.buttons["Stereo preview mode"]
        if previewMenu.waitForExistence(timeout: 2) {
            XCTAssertLessThanOrEqual(previewMenu.frame.width, 44, "Rotated preview Menu button must never blow up in width")
            XCTAssertLessThanOrEqual(previewMenu.frame.height, 44, "Rotated preview Menu button must never blow up in height")
        }

        let toolNames = ["Focus", "Torch", "Timer", "Zebra", "Peaking"]
        let frames = toolNames.compactMap { name -> (String, CGRect)? in
            let b = app.buttons[name]
            guard b.waitForExistence(timeout: 2) else { return nil }
            return (name, b.frame)
        }
        XCTAssertEqual(frames.count, 5, "All 5 Pro Tool tiles must be present when HUD is rotated 90°")

        for i in 0..<frames.count {
            XCTAssertTrue(overlay.frame.insetBy(dx: -2, dy: -2).contains(frames[i].1),
                          "Rotated tool \(frames[i].0) must stay strictly inside proToolsOverlay")
            for j in (i + 1)..<frames.count {
                XCTAssertFalse(frames[i].1.intersects(frames[j].1),
                               "Rotated tools \(frames[i].0) and \(frames[j].0) must NOT overlap")
            }
        }
    }

    /// Verifies live zh-Hant, Japanese, and Korean i18n UI rendering on Simulator.
    func testMultilingualCjkI18nRenderingE2E() {
        let cases: [(lang: String, expectedLibraryTitle: String)] = [
            ("zh-Hant", "空間圖庫"),
            ("ja", "空間ライブラリ"),
            ("ko", "공간 보관함")
        ]
        for testCase in cases {
            let app = XCUIApplication()
            app.launchArguments = ["-ui-tab", "library", "-ui-lang", testCase.lang]
            app.launch()
            XCTAssertTrue(
                app.navigationBars[testCase.expectedLibraryTitle].waitForExistence(timeout: 6),
                "Expected localized navigation title '\(testCase.expectedLibraryTitle)' for lang=\(testCase.lang)"
            )
        }
    }

    /// Verifies that while recording/paused:
    /// - Pause/Resume & Secondary Spatial Photo shutter appear with zero overlap
    /// - Mode switcher (Photo/Video) and TabBar switching are strictly blocked
    func testPausedRecordingLocksModeAndAllowsStillSpatialPhotoE2E() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-ui-tab", "capture", "-ui-demo-paused", "-ui-lang", "en"]
        app.launch()

        let resumeBtn = app.buttons["pauseResumeRecordingButton"]
        let stillPhotoBtn = app.buttons["stillPhotoDuringRecordingButton"]
        let stopBtn = app.buttons["Stop spatial video recording"]

        XCTAssertTrue(resumeBtn.waitForExistence(timeout: 6), "Pause/Resume button must appear while recording/paused")
        XCTAssertTrue(stillPhotoBtn.exists, "Secondary Spatial Photo button must appear while recording/paused")
        XCTAssertTrue(stopBtn.exists, "Stop shutter must appear while recording/paused")

        // Zero overlap between the 3 hardware controls
        XCTAssertFalse(resumeBtn.frame.intersects(stopBtn.frame))
        XCTAssertFalse(stillPhotoBtn.frame.intersects(stopBtn.frame))
        XCTAssertFalse(resumeBtn.frame.intersects(stillPhotoBtn.frame))

        // Cannot switch to Photo mode or other tabs while recording/paused!
        XCTAssertFalse(app.buttons["Spatial Photo, 12 megapixel HDR"].exists, "Mode switcher must be hidden while recording/paused")
        XCTAssertFalse(app.tabBars.buttons["Library"].exists, "TabBar must be hidden while recording/paused")

        // Can tap secondary Spatial Photo button cleanly while paused
        stillPhotoBtn.tap()
        XCTAssertTrue(resumeBtn.exists, "Taking a Spatial Photo while paused must keep recording paused")
    }

    /// Full Simulator-only E2E test driven by `FakeCameraCaptureEngine` (ZERO real phone required!):
    /// - Verifies live synthetic viewfinder feed
    /// - Opens [PRO | CINE | AI] drawer -> enables Face / Animal / Vehicle / Ball tracking + DockKit auto-follow
    /// - Verifies live bounding boxes render on viewfinder
    /// - Captures a real verified StereoPair Spatial Photo and confirms corner thumbnail populates
    /// - Starts a real recording on Simulator, pauses, resumes, and stops cleanly!
    func testFakeCameraSubjectTrackingPhotoAndRecordingE2E() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-ui-tab", "capture", "-ui-fake-camera", "-ui-demo-dockkit", "-ui-hud-rotate", "90", "-ui-lang", "en"]
        app.launch()

        let toolsBtn = app.buttons["Pro camera tools"]
        XCTAssertTrue(toolsBtn.waitForExistence(timeout: 6))

        // 1) Open Pro Tools -> switch to AI Subject Tracking tab
        toolsBtn.tap()
        let aiTab = app.buttons["proToolsTabTracker"]
        XCTAssertTrue(aiTab.waitForExistence(timeout: 3), "AI Subject Tracker tab must exist inside Pro Tools drawer")
        aiTab.tap()

        let masterToggle = app.buttons["subjectTrackerMasterToggle"]
        XCTAssertTrue(masterToggle.waitForExistence(timeout: 3))
        masterToggle.tap()

        // Confirm all 4 category chips exist (Face, Animal, Vehicle, Ball) + DockKit Follow
        XCTAssertTrue(app.buttons["trackCategory_face"].exists)
        XCTAssertTrue(app.buttons["trackCategory_animal"].exists)
        XCTAssertTrue(app.buttons["trackCategory_vehicle"].exists)
        XCTAssertTrue(app.buttons["trackCategory_ball"].exists)
        XCTAssertTrue(app.buttons["trackDockKitFollowButton"].exists)

        // Close drawer & verify live multi-region tracking bounding boxes appear on the viewfinder
        toolsBtn.tap()
        let faceBox = app.otherElements["trackedSubjectBox_face"]
        XCTAssertTrue(faceBox.waitForExistence(timeout: 4), "FakeCamera Human Face bounding box must appear on Simulator viewfinder")
        let bodyBox = app.otherElements["trackedSubjectBox_human_body"]
        XCTAssertTrue(bodyBox.waitForExistence(timeout: 3), "FakeCamera Human Body bounding box must appear on Simulator viewfinder")

        // Double-tap person's torso (lower portion of humanBody, outside humanFace) -> auto-selects Human Body!
        let torsoCoord = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: bodyBox.frame.midX, dy: bodyBox.frame.minY + bodyBox.frame.height * 0.78))
        torsoCoord.doubleTap()
        let pinnedReticle = app.otherElements["pinnedTrackingReticle"]
        XCTAssertTrue(pinnedReticle.waitForExistence(timeout: 3), "Double-tapping torso must pin Human Body tracking reticle")
        XCTAssertEqual(pinnedReticle.value as? String, "human_body", "Double-tapping torso must auto-select human_body region")

        // Double-tap person's face (inside BOTH humanBody & humanFace) -> auto-switches to tighter Human Face!
        let faceCoord = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: faceBox.frame.midX, dy: faceBox.frame.midY))
        faceCoord.doubleTap()
        XCTAssertTrue(pinnedReticle.waitForExistence(timeout: 3))
        XCTAssertEqual(pinnedReticle.value as? String, "human_face", "Double-tapping face must auto-select tighter human_face region")

        // Double-tap the moving Ball -> selection window pins onto Ball & moves with it!
        let ballBox = app.otherElements["trackedSubjectBox_ball"]
        XCTAssertTrue(ballBox.waitForExistence(timeout: 4), "FakeCamera Ball bounding box must appear on Simulator viewfinder")
        let ballCoord = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: ballBox.frame.midX, dy: ballBox.frame.midY))
        ballCoord.doubleTap()

        XCTAssertFalse(
            app.otherElements["focusReticleEVScrollbar"].exists,
            "Double-tapping viewfinder must pin the moving follow window instead of a static yellow focus box"
        )
        XCTAssertTrue(
            pinnedReticle.waitForExistence(timeout: 3),
            "Double-tapping a subject must display the pinned moving selection window"
        )
        XCTAssertEqual(pinnedReticle.value as? String, "ball", "Double-tapping ball must auto-select ball region")
        let initialReticleCenter = CGPoint(x: pinnedReticle.frame.midX, y: pinnedReticle.frame.midY)
        Thread.sleep(forTimeInterval: 0.85)
        let movedReticleCenter = CGPoint(x: pinnedReticle.frame.midX, y: pinnedReticle.frame.midY)
        let movedDistance = hypot(
            movedReticleCenter.x - initialReticleCenter.x,
            movedReticleCenter.y - initialReticleCenter.y
        )
        XCTAssertGreaterThan(
            movedDistance,
            3.0,
            "Pinned AI selection window must actively move along with the tracked object (moved \(movedDistance)pt)"
        )

        // Release manual pin cleanly via the fixed HUD '×' unpin button
        let clearPinBtn = app.buttons["clearPinnedSubjectButton"]
        XCTAssertTrue(clearPinBtn.exists, "Fixed HUD must provide a 1-tap unpin button")
        clearPinBtn.tap()
        XCTAssertFalse(
            pinnedReticle.waitForExistence(timeout: 1.5),
            "Tapping unpin must release the pinned tracking reticle cleanly"
        )

        // 2) Switch to Spatial Photo mode and capture a REAL StereoPair HEIC via FakeCamera
        let photoModeBtn = app.buttons["Spatial Photo, 12 megapixel HDR"]
        XCTAssertTrue(photoModeBtn.waitForExistence(timeout: 3))
        photoModeBtn.tap()

        let photoShutter = app.buttons["Capture spatial photo"]
        XCTAssertTrue(photoShutter.waitForExistence(timeout: 3))
        photoShutter.tap()

        let populatedThumb = app.buttons["View latest captured spatial media"]
        XCTAssertTrue(populatedThumb.waitForExistence(timeout: 5), "FakeCamera photo capture must populate the corner preview thumbnail")

        // 3) Switch back to Spatial Video mode -> Start -> Pause -> Resume -> Stop on Simulator!
        let videoModeBtn = app.buttons["Spatial Video"]
        XCTAssertTrue(videoModeBtn.waitForExistence(timeout: 3))
        videoModeBtn.tap()

        let startRecBtn = app.buttons["Start spatial video recording"]
        XCTAssertTrue(startRecBtn.waitForExistence(timeout: 3))
        let idleShutterMidY = startRecBtn.frame.midY
        startRecBtn.tap()

        let pauseBtn = app.buttons["pauseResumeRecordingButton"]
        XCTAssertTrue(pauseBtn.waitForExistence(timeout: 4), "Simulator FakeCamera recording must activate Pause/Resume button")
        let stopBtn = app.buttons["Stop spatial video recording"]
        XCTAssertTrue(stopBtn.waitForExistence(timeout: 3))
        XCTAssertEqual(
            stopBtn.frame.midY,
            idleShutterMidY,
            accuracy: 3.0,
            "Shutter button must stay at the exact same vertical position when recording starts (no downward jump when TabBar hides)"
        )
        pauseBtn.tap()
        XCTAssertTrue(app.buttons["Resume spatial video recording"].waitForExistence(timeout: 3))
        app.buttons["Resume spatial video recording"].tap()

        stopBtn.tap()
        XCTAssertTrue(startRecBtn.waitForExistence(timeout: 5), "Stopping FakeCamera recording must cleanly return to idle shutter")

        // 4) Real drag gesture on the centered Liquid Glass mode pill:
        // Dragging left from Spatial Video MUST switch cleanly to Spatial Photo without Button snapping back!
        let videoLabel = app.buttons["Spatial Video"]
        XCTAssertTrue(videoLabel.waitForExistence(timeout: 3))
        let dragStart = videoLabel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let dragLeft = dragStart.withOffset(CGVector(dx: -54, dy: 0))
        dragStart.press(forDuration: 0.05, thenDragTo: dragLeft)
        XCTAssertTrue(
            app.buttons["Capture spatial photo"].waitForExistence(timeout: 3),
            "Dragging left on centered mode pill must reliably commit switch to Spatial Photo"
        )

        // Dragging right from Spatial Photo MUST switch cleanly back to Spatial Video!
        let photoLabel = app.buttons["Spatial Photo, 12 megapixel HDR"]
        XCTAssertTrue(photoLabel.waitForExistence(timeout: 3))
        let backStart = photoLabel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let dragRight = backStart.withOffset(CGVector(dx: 54, dy: 0))
        backStart.press(forDuration: 0.05, thenDragTo: dragRight)
        XCTAssertTrue(
            app.buttons["Start spatial video recording"].waitForExistence(timeout: 3),
            "Dragging right on centered mode pill must reliably commit switch back to Spatial Video"
        )
    }

    /// True End-to-End UI test using FakeCamera's `.trackingStressPlushie` routed through the REAL VisionSubjectDetector
    /// (`-ui-fake-camera-vision-live`):
    /// - Double-tap directly on the plushie in the viewfinder (Apple Cinematic UX, zero Pro Tools menu needed)
    /// - Verifies `pinnedTrackingReticle` appears and actively moves via real Vision/ViTTrack/CNObjectTracker output
    /// - Single-tap background cleanly cancels tracking and shows Tap-to-Focus reticle!
    func testFakeCameraRealVisionDoubleTapPlushieE2E() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-tab", "capture",
            "-ui-fake-camera",
            "-ui-fake-camera-vision-live",
            "-ui-fake-camera-scenario", "trackingStressPlushie",
            "-ui-demo-dockkit",
            "-ui-hud-rotate", "90",
            "-ui-lang", "en"
        ]
        app.launch()

        let toolsBtn = app.buttons["Pro camera tools"]
        XCTAssertTrue(toolsBtn.waitForExistence(timeout: 6))

        // Double-tap directly on the live FakeCamera preview where the animated plushie starts
        let preview = app.images["fakeCameraLivePreview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 4), "FakeCamera live preview must render on viewfinder")
        let centerCoord = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.50))
        centerCoord.doubleTap()

        let pinnedReticle = app.otherElements["pinnedTrackingReticle"]
        XCTAssertTrue(
            pinnedReticle.waitForExistence(timeout: 4),
            "Double-tapping plushie in real-Vision FakeCamera mode must pin tracking reticle without opening Pro Tools"
        )
        let startCenter = CGPoint(x: pinnedReticle.frame.midX, y: pinnedReticle.frame.midY)
        var maxMovedPts: CGFloat = 0
        for _ in 0..<4 {
            Thread.sleep(forTimeInterval: 0.45)
            if pinnedReticle.exists {
                let movedCenter = CGPoint(x: pinnedReticle.frame.midX, y: pinnedReticle.frame.midY)
                maxMovedPts = max(maxMovedPts, hypot(movedCenter.x - startCenter.x, movedCenter.y - startCenter.y))
            }
        }
        XCTAssertGreaterThan(
            maxMovedPts,
            2.0,
            "Real Vision tracker must actively glide the pinned reticle along the moving plushie (maxMoved=\(maxMovedPts)pt)"
        )

        // Single-tap upper background -> immediately cancels tracking and performs pure Tap-to-Focus!
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.28)).tap()
        XCTAssertFalse(
            pinnedReticle.waitForExistence(timeout: 2.0),
            "Single-tapping empty viewfinder must cleanly unlock tracking"
        )
    }

    /// Verifies Locked Dark-Screen Mode (same-position Lock -> Slide-to-Unlock with zero overlap in both
    /// Portrait 0° and Sideways +90°) and independent edge Preview Brightness Lock indicator!
    func testLockedDarkScreenAndBrightnessLockZeroOverlapE2E() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-ui-tab", "capture", "-ui-lang", "en"]
        app.launch()

        let screen = app.windows.firstMatch.frame

        // 1) Slide edge Preview Brightness seekbar -> lock indicator appears; tapping lock unlocks cleanly
        let brightnessBar = app.descendants(matching: .any)["hudPreviewBrightnessSeekbar"].firstMatch
        XCTAssertTrue(brightnessBar.waitForExistence(timeout: 6))
        let topPt = brightnessBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        let midPt = brightnessBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        topPt.press(forDuration: 0.05, thenDragTo: midPt)

        let brightnessLockBtn = app.buttons["hudPreviewBrightnessLockIndicator"]
        XCTAssertTrue(brightnessLockBtn.waitForExistence(timeout: 3), "Sliding edge brightness bar must engage manual brightness lock indicator")
        brightnessLockBtn.tap()
        XCTAssertFalse(brightnessLockBtn.waitForExistence(timeout: 1.5), "Tapping brightness lock indicator must unlock back to Auto mode")

        // 2) Enter OLED Blackout -> verify Lock button & Start button do NOT overlap, then engage Lock -> verify Slide-to-Unlock sits at the SAME position!
        let blackoutToggle = app.buttons["blackoutPreviewToggle"]
        XCTAssertTrue(blackoutToggle.waitForExistence(timeout: 3))
        blackoutToggle.tap()

        let lockBtn = app.buttons["blackoutEngageLockButton"]
        let aodShutter = app.buttons["blackoutStartRecordingButton"]
        XCTAssertTrue(lockBtn.waitForExistence(timeout: 3), "OLED blackout must expose Lock Dark Screen button")
        XCTAssertTrue(aodShutter.exists)
        XCTAssertFalse(lockBtn.frame.intersects(aodShutter.frame), "Lock Dark Screen button must NOT overlap primary AOD shutter")
        XCTAssertTrue(screen.contains(lockBtn.frame), "Lock button must stay strictly inside screen bounds")
        let lockButtonMidY = lockBtn.frame.midY

        lockBtn.tap()

        let lockedBadge = app.descendants(matching: .any)["darkScreenLockedBadge"].firstMatch
        let slideTrack = app.descendants(matching: .any)["darkScreenSlideToUnlockTrack"].firstMatch
        XCTAssertTrue(lockedBadge.waitForExistence(timeout: 3) || app.staticTexts["Dark Screen Locked"].waitForExistence(timeout: 3))
        XCTAssertTrue(slideTrack.waitForExistence(timeout: 3), "Locked Dark-Screen Mode must present Slide-to-Unlock track")
        XCTAssertFalse(app.buttons["blackoutStartRecordingButton"].exists, "Locked Dark-Screen Mode must hide primary tap shutter")
        XCTAssertEqual(slideTrack.frame.midY, lockButtonMidY, accuracy: 8.0, "Slide-to-Unlock track must sit at the exact same vertical position as the Lock button")
        XCTAssertTrue(screen.contains(slideTrack.frame), "Slide-to-Unlock track must stay strictly inside screen bounds")

        // Single-tapping empty dark screen while locked must NOT unlock!
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        XCTAssertTrue(slideTrack.exists, "Single tap on locked dark screen must NEVER unlock")

        // Sliding horizontal track past 82% unlocks and restores viewfinder!
        let slideStart = slideTrack.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5))
        let slideEnd = slideTrack.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5))
        slideStart.press(forDuration: 0.05, thenDragTo: slideEnd)
        XCTAssertTrue(blackoutToggle.waitForExistence(timeout: 3), "Completing Slide-to-Unlock must wake live viewfinder")

        // 3) Sideways (+90° Landscape posture) zero-overlap check for Timer vs Hint, and Lock vs Shutter
        let sidewaysApp = XCUIApplication()
        sidewaysApp.launchArguments = ["-ui-tab", "capture", "-ui-hud-rotate", "90", "-ui-lang", "en", "-ui-fake-camera"]
        sidewaysApp.launch()
        let sidewaysScreen = sidewaysApp.windows.firstMatch.frame
        let sidewaysBlackout = sidewaysApp.buttons["blackoutPreviewToggle"]
        XCTAssertTrue(sidewaysBlackout.waitForExistence(timeout: 6))
        sidewaysBlackout.tap()

        let sidewaysLockBtn = sidewaysApp.buttons["blackoutEngageLockButton"]
        let sidewaysShutter = sidewaysApp.buttons["blackoutStartRecordingButton"]
        XCTAssertTrue(sidewaysLockBtn.waitForExistence(timeout: 3))
        XCTAssertTrue(sidewaysShutter.exists)
        XCTAssertFalse(sidewaysLockBtn.frame.intersects(sidewaysShutter.frame), "Sideways +90° Lock button must NEVER overlap AOD shutter")
        XCTAssertTrue(sidewaysScreen.contains(sidewaysLockBtn.frame), "Sideways +90° Lock button must stay inside screen bounds")

        // Start recording in Sideways +90° AOD and verify Timer text & Wake Hint NEVER overlap each other or Lock rail!
        sidewaysShutter.tap()
        let sidewaysTimer = sidewaysApp.descendants(matching: .any)["blackoutRecordingTimer"].firstMatch
        let sidewaysHint = sidewaysApp.descendants(matching: .any)["blackoutWakeHint"].firstMatch
        XCTAssertTrue(sidewaysTimer.waitForExistence(timeout: 3), "Sideways AOD recording must show timer")
        XCTAssertTrue(sidewaysHint.waitForExistence(timeout: 3), "Sideways AOD recording must show wake hint")
        XCTAssertFalse(sidewaysTimer.frame.intersects(sidewaysHint.frame), "Sideways +90° AOD timer MUST NOT overlap wake hint text!")
        XCTAssertFalse(sidewaysTimer.frame.intersects(sidewaysLockBtn.frame), "Sideways +90° AOD timer must not overlap Lock button")
        XCTAssertFalse(sidewaysHint.frame.intersects(sidewaysLockBtn.frame), "Sideways +90° AOD wake hint must not overlap Lock button")

        // Engage Locked Dark-Screen Mode during active Sideways recording -> verify Slide-to-Unlock stays on exact same rail & clear of Timer/Hint!
        let sidewaysLockCenter = CGPoint(x: sidewaysLockBtn.frame.midX, y: sidewaysLockBtn.frame.midY)
        sidewaysLockBtn.tap()
        let sidewaysSlide = sidewaysApp.descendants(matching: .any)["darkScreenSlideToUnlockTrack"].firstMatch
        XCTAssertTrue(sidewaysSlide.waitForExistence(timeout: 3))
        XCTAssertTrue(sidewaysScreen.contains(sidewaysSlide.frame), "Sideways +90° Slide-to-Unlock track must stay inside screen bounds")
        XCTAssertEqual(sidewaysSlide.frame.midX, sidewaysLockCenter.x, accuracy: 12.0, "Sideways Lock & Unlock must share exact same horizontal rail")
        XCTAssertEqual(sidewaysSlide.frame.midY, sidewaysLockCenter.y, accuracy: 12.0, "Sideways Lock & Unlock must share exact same vertical center")
        XCTAssertFalse(sidewaysTimer.frame.intersects(sidewaysHint.frame), "Locked Sideways +90° AOD timer MUST NOT overlap locked hint text!")
        XCTAssertFalse(sidewaysSlide.frame.intersects(sidewaysTimer.frame), "Locked Sideways +90° Slide-to-Unlock must not overlap timer")
        XCTAssertFalse(sidewaysSlide.frame.intersects(sidewaysHint.frame), "Locked Sideways +90° Slide-to-Unlock must not overlap hint")
    }
}
