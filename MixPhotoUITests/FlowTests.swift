import XCTest

final class FlowTests: XCTestCase {
    private var savedCount = 0
    @MainActor
    func testPickerEditPreviewAndSave() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        addUIInterruptionMonitor(withDescription: "Photo add permission") { alert in
            // Never substring-match Allow: that also matches the denial button.
            let allow = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Allow' OR label == 'Add Photos Only' OR label BEGINSWITH '允许' OR label BEGINSWITH '仅允许'")).firstMatch
            if allow.exists { allow.tap(); return true }
            return false
        }
        try cancelAndRejectIncompleteSelection(app)
        try chooseTwo(app)
        let swap = app.buttons["swap"]
        XCTAssertTrue(swap.waitForExistence(timeout: 15), app.debugDescription)
        swap.tap()
        app.buttons["cell-0"].tap()
        app.buttons["cell-1"].tap()
        // Use the larger cell so XCTest's synthesized two-finger arc stays inside its mask.
        app.buttons["cell-0"].tap()
        let zoom = app.sliders["zoom-slider"]
        app.buttons["cell-0"].pinch(withScale: 1.4, velocity: 1)
        let zoomText = try XCTUnwrap(zoom.value as? String)
        XCTAssertGreaterThan(try XCTUnwrap(Double(zoomText.replacingOccurrences(of: "×", with: ""))), 1.05)
        app.buttons["cell-0"].rotate(.pi / 8, withVelocity: 1)
        let angleText = try XCTUnwrap(app.sliders["rotation-slider"].value as? String)
        XCTAssertGreaterThan(abs(try XCTUnwrap(Double(angleText.replacingOccurrences(of: "°", with: "")))), 2)
        if !zoom.isHittable { app.swipeUp() }
        zoom.adjust(toNormalizedSliderPosition: 0.12)
        screenshot(app, "Editor")
        try previewAndSave(app, expectPrompt: true)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let settings = app.buttons["settings-open"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        settings.tap()
        let toggle = app.switches["settings-ask-delete"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1")
        // SwiftUI exposes the entire labeled row as the switch; tap the actual trailing control.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
        screenshot(app, "Settings")
        app.buttons["settings-done"].tap()
        try chooseTwo(app)
        try previewAndSave(app, expectPrompt: false)
    }

    @MainActor
    private func cancelAndRejectIncompleteSelection(_ app: XCUIApplication) throws {
        let template = app.buttons["template-0"]
        XCTAssertTrue(template.waitForExistence(timeout: 10))
        template.tap()
        let photos = app.images.matching(identifier: "PXGGridLayout-Info")
        XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 60), app.debugDescription)
        photos.firstMatch.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "identifier == 'Cancel' OR label == '取消'")).firstMatch
        XCTAssertTrue(cancel.exists)
        cancel.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: photos.firstMatch)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(template.isHittable)
        XCTAssertFalse(app.buttons["swap"].exists)

        template.tap()
        XCTAssertTrue(photos.firstMatch.waitForExistence(timeout: 60), app.debugDescription)
        photos.firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '添加' OR label BEGINSWITH 'Add'")).firstMatch.tap()
        let error = app.alerts["无法选择照片"]
        XCTAssertTrue(error.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(error.staticTexts["这个模板需要恰好 2 张图片，请重新选择。"].exists)
        error.buttons["好"].tap()
        XCTAssertFalse(photos.firstMatch.exists)
        XCTAssertTrue(template.isHittable)
        XCTAssertFalse(app.buttons["swap"].exists)
    }

    @MainActor
    private func chooseTwo(_ app: XCUIApplication) throws {
        let template = app.buttons["template-0"]
        XCTAssertTrue(template.waitForExistence(timeout: 10), app.debugDescription)
        template.tap()
        let photos = app.images.matching(identifier: "PXGGridLayout-Info")
        // A freshly booted hosted simulator cold-starts the separate Photos picker service.
        XCTAssertTrue(photos.element(boundBy: savedCount + 1).waitForExistence(timeout: 60), app.debugDescription)
        // The real picker sorts newest first: skip collages saved earlier in this flow.
        photos.element(boundBy: savedCount).tap()
        photos.element(boundBy: savedCount + 1).tap()
        let add = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '添加' OR label BEGINSWITH 'Add' OR label == '完成' OR label == 'Done'")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), app.debugDescription)
        add.tap()
        XCTAssertTrue(app.buttons["swap"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(photos.firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["picker-loading"].exists)
    }

    @MainActor
    private func previewAndSave(_ app: XCUIApplication, expectPrompt: Bool) throws {
        app.buttons["export-preview"].tap()
        let noMetadata = app.buttons["metadata-none"]
        XCTAssertTrue(noMetadata.waitForExistence(timeout: 10), app.debugDescription)
        noMetadata.tap()
        let save = app.buttons["export-save"]
        let ready = NSPredicate(format: "enabled == true")
        expectation(for: ready, evaluatedWith: save)
        waitForExpectations(timeout: 30)
        app.segmentedControls["export-quality"].buttons["高清"].tap()
        let preview = app.descendants(matching: .any)["export-preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5), app.debugDescription)
        let before = try XCTUnwrap(preview.value as? String)
        preview.pinch(withScale: 2, velocity: 1)
        XCTAssertNotEqual(preview.value as? String, before)
        screenshot(app, "Preview")
        save.tap()
        // Interruption monitors run on the next interaction if a system prompt appeared.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.alerts.firstMatch.waitForExistence(timeout: 2) { app.tap() }
        if expectPrompt {
            let keep = app.alerts.buttons["保留原图"]
            XCTAssertTrue(keep.waitForExistence(timeout: 15), app.debugDescription)
            keep.tap()
        }
        XCTAssertTrue(app.staticTexts["export-saved"].waitForExistence(timeout: 15), app.debugDescription)
        if !expectPrompt { XCTAssertFalse(app.alerts["是否删除本次原图？"].exists) }
        screenshot(app, "Saved")
        savedCount += 1
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
