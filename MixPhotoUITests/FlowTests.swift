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
        XCTAssertFalse(app.sliders["zoom-slider"].exists)
        app.buttons["tool-photo"].tap()
        let swap = app.buttons["swap"]
        XCTAssertTrue(swap.waitForExistence(timeout: 15), app.debugDescription)
        swap.tap()
        app.buttons["cell-0"].tap()
        app.buttons["cell-1"].tap()
        let cell = app.buttons["cell-0"]
        cell.tap()
        let start = cell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let width = cell.frame.width
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 30, dy: 0)))
        app.buttons["tool-photo"].tap()
        app.buttons["precision-toggle"].tap()
        let moved = try XCTUnwrap(app.sliders["horizontal-offset-slider"].value as? String)
        XCTAssertEqual(try XCTUnwrap(Double(moved.replacingOccurrences(of: "%", with: ""))) * width / 100, 30, accuracy: 4)
        app.buttons["inspector-close"].tap()
        let zoom = app.sliders["zoom-slider"]
        app.buttons["cell-0"].pinch(withScale: 1.4, velocity: 1)
        app.buttons["cell-0"].rotate(.pi / 8, withVelocity: 1)
        app.buttons["tool-photo"].tap()
        app.buttons["precision-toggle"].tap()
        let zoomText = try XCTUnwrap(zoom.value as? String)
        XCTAssertGreaterThan(try XCTUnwrap(Double(zoomText.replacingOccurrences(of: "×", with: ""))), 1.05)
        let angleText = try XCTUnwrap(app.sliders["rotation-slider"].value as? String)
        XCTAssertGreaterThan(abs(try XCTUnwrap(Double(angleText.replacingOccurrences(of: "°", with: "")))), 2)
        scrollTo(app.buttons["zoom-half"], in: app)
        // The synthesized rotate gesture may also pinch. Check each actual scale change.
        var scale = try XCTUnwrap(Double(try XCTUnwrap(zoom.value as? String).replacingOccurrences(of: "×", with: "")))
        for _ in 0..<8 where scale >= 1 {
            let before = scale
            app.buttons["zoom-half"].tap()
            scale = try XCTUnwrap(Double(try XCTUnwrap(zoom.value as? String).replacingOccurrences(of: "×", with: "")))
            XCTAssertEqual(scale, before / 2, accuracy: 0.01)
        }
        XCTAssertLessThan(scale, 1)
        scrollTo(app.buttons["rotation-zero"], in: app)
        app.buttons["rotation-zero"].tap()
        XCTAssertEqual(app.sliders["rotation-slider"].value as? String, "0.0°")
        scrollTo(app.buttons["photo-x-zero"], in: app)
        app.buttons["photo-x-zero"].tap()
        XCTAssertEqual(app.sliders["horizontal-offset-slider"].value as? String, "+0.0%")
        scrollTo(app.buttons["photo-y-zero"], in: app)
        app.buttons["photo-y-zero"].tap()
        XCTAssertEqual(app.sliders["vertical-offset-slider"].value as? String, "+0.0%")
        app.buttons["inspector-close"].tap()
        let photoCorner = app.descendants(matching: .any)["photo-selection-bottom-right"].firstMatch
        XCTAssertTrue(photoCorner.exists)
        let corner = photoCorner.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        corner.press(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: 15, dy: 15)))
        let rotateHandle = app.descendants(matching: .any)["photo-selection-rotation"].firstMatch
        let rotateStart = rotateHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        rotateStart.press(forDuration: 0.1, thenDragTo: rotateStart.withOffset(CGVector(dx: 24, dy: -8)))
        screenshot(app, "PhotoSelectionHandles")
        app.buttons["tool-photo"].tap()
        app.buttons["precision-toggle"].tap()
        let handleZoom = try XCTUnwrap(Double(try XCTUnwrap(zoom.value as? String).replacingOccurrences(of: "×", with: "")))
        XCTAssertGreaterThan(handleZoom, scale)
        let handleAngle = try XCTUnwrap(Double(try XCTUnwrap(app.sliders["rotation-slider"].value as? String).replacingOccurrences(of: "°", with: "")))
        XCTAssertGreaterThan(abs(handleAngle), 3)
        app.buttons["inspector-close"].tap()
        let originalHeight = cell.frame.height
        app.buttons["view-zoom"].tap()
        XCTAssertEqual(app.buttons["view-zoom"].value as? String, "2 倍")
        app.buttons["view-pan"].tap()
        XCTAssertGreaterThan(cell.frame.height, originalHeight * 1.8)
        app.buttons["view-zoom"].tap()
        XCTAssertEqual(app.buttons["view-zoom"].value as? String, "4 倍")
        app.buttons["view-zoom"].tap()
        XCTAssertEqual(app.buttons["view-zoom"].value as? String, "1 倍")
        screenshot(app, "AdaptiveEditor")
        try previewAndSave(app, expectPrompt: true, inspectMetadata: true)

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
        let autoSave = app.switches["settings-autosave-draft"]
        XCTAssertEqual(autoSave.value as? String, "0")
        autoSave.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(autoSave.value as? String, "1")
        screenshot(app, "Settings")
        app.buttons["settings-done"].tap()
        try createCustomCanvas(app)
        try previewAndSave(app, expectPrompt: false)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["draft-save"].tap()
        expectation(for: NSPredicate(format: "label == '草稿已保存'"), evaluatedWith: app.staticTexts["draft-status"])
        waitForExpectations(timeout: 15)
        app.terminate()
        app.launch()
        app.buttons["drafts-open"].tap()
        let savedDraft = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'draft-row-'")).firstMatch
        XCTAssertTrue(savedDraft.waitForExistence(timeout: 10))
        savedDraft.tap()
        XCTAssertTrue(app.buttons["tool-add"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'textLayer-'")).firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'imageLayer-'")).firstMatch.exists)
        app.buttons["tool-canvas"].tap()
        XCTAssertTrue(app.staticTexts["canvas-dimensions"].label.contains("3200 × 2400"))
        screenshot(app, "RestoredDraft")
    }

    @MainActor
    private func createCustomCanvas(_ app: XCUIApplication) throws {
        let custom = app.buttons["custom-canvas"]
        XCTAssertTrue(custom.waitForExistence(timeout: 10))
        custom.tap()
        app.buttons["tool-mask"].tap()
        let add = app.buttons["mask-add-2"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["cell-0"].exists)
        scrollTo(add, in: app)
        add.tap()
        scrollTo(app.buttons["border-color-0"], in: app)
        app.buttons["border-color-0"].tap()
        app.buttons["inspector-close"].tap()
        let cell = app.buttons["cell-0"]
        XCTAssertTrue(cell.waitForExistence(timeout: 5))
        let before = cell.frame.size
        let handle = app.descendants(matching: .any)["mask-selection-box-bottom-right"].firstMatch
        XCTAssertTrue(handle.exists, app.debugDescription)
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: -35, dy: -25)))
        XCTAssertLessThan(cell.frame.width, before.width - 10)
        XCTAssertLessThan(cell.frame.height, before.height - 10)

        app.buttons["tool-photo"].tap()
        app.buttons["mask-fill"].tap()
        try chooseOne(app)
        XCTAssertTrue(app.buttons["precision-toggle"].waitForExistence(timeout: 20))
        app.buttons["precision-toggle"].tap()
        scrollTo(app.buttons["zoom-half"], in: app)
        app.buttons["zoom-half"].tap()
        XCTAssertEqual(app.sliders["zoom-slider"].value as? String, "0.50×")
        replaceNumber(app.textFields["photo-x"], with: "200", in: app)
        let bounded = try XCTUnwrap(app.sliders["horizontal-offset-slider"].value as? String)
        XCTAssertLessThan(try XCTUnwrap(Double(bounded.replacingOccurrences(of: "%", with: ""))), 100)
        app.buttons["tool-background"].tap()
        scrollTo(app.buttons["background-black"], in: app)
        app.buttons["background-black"].tap()
        XCTAssertEqual(app.buttons["background-black"].value as? String, "已选择")
        app.buttons["background-photo"].tap()
        try chooseOne(app)
        XCTAssertTrue(app.buttons["background-remove"].waitForExistence(timeout: 5))
        app.buttons["tool-canvas"].tap()
        app.buttons["canvas-grow"].tap()
        XCTAssertTrue(app.staticTexts["canvas-dimensions"].label.contains("3960 × 3960"))
        app.buttons["canvas-shrink"].tap()
        XCTAssertTrue(app.staticTexts["canvas-dimensions"].label.contains("3564 × 3564"))
        let edge = app.descendants(matching: .any)["canvas-edge-0"].firstMatch
        let edgeStart = edge.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        edgeStart.press(forDuration: 0.1, thenDragTo: edgeStart.withOffset(CGVector(dx: -12, dy: 0)))
        XCTAssertFalse(app.staticTexts["canvas-dimensions"].label.contains("3564 × 3564"))
        replaceNumber(app.textFields["canvas-width"], with: "3200", in: app)
        replaceNumber(app.textFields["canvas-height"], with: "2400", in: app)
        XCTAssertTrue(app.staticTexts["canvas-dimensions"].label.contains("3200 × 2400"))
        app.buttons["inspector-close"].tap()
        app.buttons["tool-add"].tap()
        app.buttons["add-text"].tap()
        let input = app.textViews["textContent"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        app.buttons["textCancelButton"].tap()
        app.buttons["tool-add"].tap()
        app.buttons["add-text"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap(); input.typeText("MixPhoto")
        app.buttons["textSaveButton"].tap()
        let text = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'textLayer-'")).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        let oldTextCenter = text.frame.midX
        let textCenter = text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        textCenter.press(forDuration: 0.1, thenDragTo: textCenter.withOffset(CGVector(dx: 40, dy: -24)))
        XCTAssertEqual(text.frame.midX, oldTextCenter + 40, accuracy: 5)
        text.tap()
        app.buttons["text-edit"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "MixPhoto")
        app.buttons["textCancelButton"].tap()
        app.buttons["tool-add"].tap()
        app.buttons["add-image"].tap()
        try chooseOne(app)
        let image = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'imageLayer-'")).firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 15))
        let imageHandle = app.descendants(matching: .any)["layer-selection-bottom-right"].firstMatch
        let imageTopLeft = app.descendants(matching: .any)["layer-selection-top-left"].firstMatch
        let imageWidth = imageHandle.frame.midX - imageTopLeft.frame.midX
        let imageHeight = imageHandle.frame.midY - imageTopLeft.frame.midY
        let imageStart = imageHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        imageStart.press(forDuration: 0.1, thenDragTo: imageStart.withOffset(CGVector(dx: -20, dy: -20)))
        XCTAssertLessThan(imageHandle.frame.midX - imageTopLeft.frame.midX, imageWidth - 5)
        XCTAssertLessThan(imageHandle.frame.midY - imageTopLeft.frame.midY, imageHeight - 5)
        app.buttons["tool-mask"].tap()
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'layer-row-'")).matching(identifier: image.identifier.replacingOccurrences(of: "imageLayer-", with: "layer-row-"))
        scrollTo(rows.firstMatch, in: app)
        let reorder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder' OR label BEGINSWITH '重新排序' OR label BEGINSWITH '重排'"))
        XCTAssertGreaterThanOrEqual(reorder.count, 2, app.debugDescription)
        let firstRow = reorder.element(boundBy: 0)
        let secondRow = reorder.element(boundBy: 1)
        let from = firstRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.5, thenDragTo: secondRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        let imageRow = app.descendants(matching: .any)[image.identifier.replacingOccurrences(of: "imageLayer-", with: "layer-row-")].firstMatch
        let textRow = app.descendants(matching: .any)[text.identifier.replacingOccurrences(of: "textLayer-", with: "layer-row-")].firstMatch
        XCTAssertGreaterThan(imageRow.frame.midY, textRow.frame.midY)
        app.buttons["inspector-close"].tap()
        expectation(for: NSPredicate(format: "label == '草稿已保存'"), evaluatedWith: app.staticTexts["draft-status"])
        waitForExpectations(timeout: 15)
        screenshot(app, "CustomCanvas")
    }

    @MainActor
    private func chooseOne(_ app: XCUIApplication) throws {
        let photos = app.images.matching(identifier: "PXGGridLayout-Info")
        XCTAssertTrue(photos.element(boundBy: savedCount).waitForExistence(timeout: 60))
        photos.element(boundBy: savedCount).tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: photos.firstMatch)
        waitForExpectations(timeout: 15)
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 {
            if element.isHittable { return }
            let heading = app.staticTexts["inspector-heading"]
            let top = heading.exists ? heading.frame.maxY + 30 : app.frame.height * 0.25
            let bottom = heading.exists ? app.buttons["tool-photo"].frame.minY - 16 : app.frame.height * 0.82
            let moveDown = element.exists && element.frame.midY < (top + bottom) / 2
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let mid = (top + bottom) / 2
            let distance = min((bottom - top) * 0.7, max(42, abs(element.frame.midY - mid)))
            let half = moveDown ? distance / 2 : -distance / 2
            let start = origin.withOffset(CGVector(dx: app.frame.width - 12, dy: mid - half))
            let end = origin.withOffset(CGVector(dx: app.frame.width - 12, dy: mid + half))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
        }
        XCTAssertTrue(element.isHittable, "Control not reachable: \(element)")
    }

    @MainActor
    private func replaceNumber(_ field: XCUIElement, with value: String, in app: XCUIApplication) {
        scrollTo(field, in: app)
        field.tap()
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        let old = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + value + "\n")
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
        XCTAssertFalse(app.buttons["tool-photo"].exists)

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
        XCTAssertFalse(app.buttons["tool-photo"].exists)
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
        XCTAssertTrue(app.buttons["tool-photo"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(photos.firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any)["picker-loading"].exists)
    }

    @MainActor
    private func previewAndSave(_ app: XCUIApplication, expectPrompt: Bool, inspectMetadata: Bool = false) throws {
        let editorCell = app.buttons["cell-0"]
        let editorFrame = editorCell.frame
        let editorSelection = editorCell.value as? String
        let zoom = app.sliders["zoom-slider"]
        let angle = app.sliders["rotation-slider"]
        let dimensions = app.staticTexts["canvas-dimensions"]
        let editorZoom = zoom.exists ? zoom.value as? String : nil
        let editorAngle = angle.exists ? angle.value as? String : nil
        let canvasDimensions = dimensions.exists ? dimensions.label : nil
        func assertUnchangedEditor() {
            expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: app.buttons["export-preview"])
            waitForExpectations(timeout: 10)
            XCTAssertTrue(editorCell.isHittable)
            XCTAssertEqual(editorCell.frame, editorFrame)
            XCTAssertEqual(editorCell.value as? String, editorSelection)
            XCTAssertEqual(zoom.exists ? zoom.value as? String : nil, editorZoom)
            XCTAssertEqual(angle.exists ? angle.value as? String : nil, editorAngle)
            XCTAssertEqual(dimensions.exists ? dimensions.label : nil, canvasDimensions)
            XCTAssertFalse(app.buttons["export-save"].exists)
            XCTAssertFalse(app.staticTexts["export-dimensions"].exists)
        }
        func dismissMetadataBySwipe() {
            let title = app.navigationBars["是否写入照片信息？"]
            XCTAssertTrue(title.exists)
            let start = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)))
            expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["metadata-done"])
            waitForExpectations(timeout: 10)
            assertUnchangedEditor()
        }
        let done = app.buttons["metadata-done"]
        app.buttons["export-preview"].tap()
        XCTAssertTrue(done.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(done.label, "完成")
        XCTAssertTrue(done.isHittable)
        XCTAssertGreaterThan(done.frame.width, app.frame.width * 0.7)
        XCTAssertFalse(app.buttons["export-save"].exists)
        XCTAssertFalse(app.buttons["metadata-none"].exists)
        XCTAssertFalse(app.buttons["metadata-apply"].exists)
        XCTAssertTrue(app.buttons["metadata-date-0"].exists)
        XCTAssertTrue(app.buttons["metadata-gps-0"].exists)
        if inspectMetadata {
            let date = app.buttons["metadata-date-0"]
            let gps = app.buttons["metadata-gps-1"]
            XCTAssertTrue(date.isEnabled)
            XCTAssertTrue(gps.isEnabled)
            date.tap()
            gps.tap()
            dismissMetadataBySwipe()
            app.buttons["export-preview"].tap()
            XCTAssertTrue(done.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(date.value as? String, "未选择")
            XCTAssertEqual(gps.value as? String, "未选择")
            XCTAssertEqual(app.buttons["metadata-date-none"].value as? String, "已选择")
            XCTAssertEqual(app.buttons["metadata-gps-none"].value as? String, "已选择")
            date.tap()
            gps.tap()
            XCTAssertEqual(date.value as? String, "已选择")
            XCTAssertEqual(gps.value as? String, "已选择")
            XCTAssertEqual(app.buttons["metadata-gps-0"].value as? String, "未选择")
            XCTAssertEqual(app.buttons["metadata-date-1"].value as? String, "未选择")
            screenshot(app, "MetadataTable")
        }
        done.tap()
        let save = app.buttons["export-save"]
        let ready = NSPredicate(format: "enabled == true")
        expectation(for: ready, evaluatedWith: save)
        waitForExpectations(timeout: 30)
        if inspectMetadata {
            app.buttons["export-metadata"].tap()
            XCTAssertTrue(done.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(app.buttons["metadata-date-0"].value as? String, "已选择")
            XCTAssertEqual(app.buttons["metadata-gps-1"].value as? String, "已选择")
            app.buttons["metadata-date-none"].tap()
            app.buttons["metadata-gps-none"].tap()
            dismissMetadataBySwipe()
            app.buttons["export-preview"].tap()
            XCTAssertTrue(done.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(app.buttons["metadata-date-0"].value as? String, "已选择")
            XCTAssertEqual(app.buttons["metadata-gps-1"].value as? String, "已选择")
            done.tap()
            expectation(for: ready, evaluatedWith: save)
            waitForExpectations(timeout: 30)
        }
        app.segmentedControls["export-quality"].buttons["高清"].tap()
        let preview = app.descendants(matching: .any)["export-preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5), app.debugDescription)
        let before = try XCTUnwrap(preview.value as? String)
        preview.pinch(withScale: 2, velocity: 1)
        XCTAssertNotEqual(preview.value as? String, before)
        screenshot(app, "Preview")
        scrollTo(save, in: app)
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
        let delete = app.buttons["delete-originals"]
        scrollTo(delete, in: app)
        XCTAssertEqual(delete.frame.width, save.frame.width, accuracy: 2)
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
