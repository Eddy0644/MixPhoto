import XCTest

final class FlowTests: XCTestCase {
    private var fixtureStart: Int?
    @MainActor
    func testPickerEditPreviewAndSave() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        addUIInterruptionMonitor(withDescription: "Photo add permission") { alert in
            for label in ["Allow Adding Photos Only", "Allow Access to Add Photos", "允许添加照片", "仅允许添加照片", "好", "OK"] {
                if alert.buttons[label].exists { alert.buttons[label].tap(); return true }
            }
            let allow = alert.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Allow' OR label CONTAINS '允许'")).firstMatch
            if allow.exists { allow.tap(); return true }
            return false
        }
        try chooseTwo(app)
        let swap = app.buttons["swap"]
        XCTAssertTrue(swap.waitForExistence(timeout: 15), app.debugDescription)
        swap.tap()
        app.buttons["cell-0"].tap()
        app.buttons["cell-1"].tap()
        let zoom = app.sliders["zoom-slider"]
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
        toggle.tap()
        app.buttons["settings-done"].tap()
        try chooseTwo(app)
        try previewAndSave(app, expectPrompt: false)
    }

    @MainActor
    private func chooseTwo(_ app: XCUIApplication) throws {
        let template = app.buttons["template-0"]
        XCTAssertTrue(template.waitForExistence(timeout: 10), app.debugDescription)
        template.tap()
        let cells = app.collectionViews.cells
        XCTAssertTrue(cells.element(boundBy: 1).waitForExistence(timeout: 15), app.debugDescription)
        // The two imported fixtures are newer than the simulator's bundled photos.
        let first = fixtureStart ?? cells.count - 2
        fixtureStart = first
        cells.element(boundBy: first).tap()
        cells.element(boundBy: first + 1).tap()
        let add = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '添加' OR label BEGINSWITH 'Add' OR label == '完成' OR label == 'Done'")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), app.debugDescription)
        add.tap()
        XCTAssertTrue(app.buttons["swap"].waitForExistence(timeout: 20), app.debugDescription)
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
    }

    @MainActor
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
