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
        exerciseMaskGestures(app, mask: cell)

        app.buttons["tool-photo"].tap()
        app.buttons["mask-fill"].tap()
        try chooseOne(app)
        XCTAssertTrue(app.buttons["precision-toggle"].waitForExistence(timeout: 20))
        try exerciseMaskedPhotoGestures(app, mask: cell)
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
        let oldText = text.frame
        drag(text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), dx: 40, dy: -24)
        XCTAssertEqual(text.frame.midX, oldText.midX + 40, accuracy: 5)
        XCTAssertEqual(text.frame.midY, oldText.midY - 24, accuracy: 5)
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
        let oldImage = selectionBounds("layer-selection", in: app)
        // The image accessibility wrapper spans the workspace. Aim inside the real corners instead.
        drag(bodyCenter(oldImage, in: app), dx: -26, dy: 24)
        let movedImage = selectionBounds("layer-selection", in: app)
        XCTAssertEqual(movedImage.maxX, oldImage.maxX - 26, accuracy: 5)
        XCTAssertEqual(movedImage.maxY, oldImage.maxY + 24, accuracy: 5)
        XCTAssertEqual(movedImage.width, oldImage.width, accuracy: 1)
        XCTAssertEqual(movedImage.height, oldImage.height, accuracy: 1)
        let imageHandle = element("layer-selection-bottom-right", in: app)
        drag(imageHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), dx: -20, dy: -20)
        let resizedImage = selectionBounds("layer-selection", in: app)
        XCTAssertLessThan(resizedImage.width, movedImage.width - 5)
        XCTAssertLessThan(resizedImage.height, movedImage.height - 5)
        screenshot(app, "GestureEditing")
        app.buttons["tool-mask"].tap()
        let imageRow = app.descendants(matching: .any)[image.identifier.replacingOccurrences(of: "imageLayer-", with: "layer-row-")].firstMatch
        let textRow = app.descendants(matching: .any)[text.identifier.replacingOccurrences(of: "textLayer-", with: "layer-row-")].firstMatch
        scrollTo(textRow, in: app)
        let reorder = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder' OR label BEGINSWITH '重新排序' OR label BEGINSWITH '重排'"))
        XCTAssertGreaterThanOrEqual(reorder.count, 2, app.debugDescription)
        let firstRow = reorder.element(boundBy: 0)
        let secondRow = reorder.element(boundBy: 1)
        let from = firstRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 1, thenDragTo: secondRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.1)),
                   withVelocity: .slow, thenHoldForDuration: 0.5)
        screenshot(app, "LayerOrder")
        XCTAssertGreaterThan(imageRow.frame.midY, textRow.frame.midY, app.debugDescription)
        app.buttons["inspector-close"].tap()
        expectation(for: NSPredicate(format: "label == '草稿已保存'"), evaluatedWith: app.staticTexts["draft-status"])
        waitForExpectations(timeout: 15)
        screenshot(app, "CustomCanvas")
    }

    @MainActor
    private func exerciseMaskGestures(_ app: XCUIApplication, mask: XCUIElement) {
        let prefix = "mask-selection-box"
        for edge in ["left", "right", "top", "bottom"] {
            XCTAssertTrue(element("\(prefix)-edge-\(edge)", in: app).exists)
        }

        let original = selectionBounds(prefix, in: app)
        let originalMask = mask.frame
        drag(bodyCenter(original, in: app), dx: 25, dy: 18)
        let moved = selectionBounds(prefix, in: app)
        XCTAssertEqual(moved.midX, original.midX + 25, accuracy: 5)
        XCTAssertEqual(moved.midY, original.midY + 18, accuracy: 5)
        XCTAssertEqual(moved.width, original.width, accuracy: 1)
        XCTAssertEqual(moved.height, original.height, accuracy: 1)
        XCTAssertEqual(mask.frame.midX, originalMask.midX + 25, accuracy: 5)
        XCTAssertEqual(mask.frame.midY, originalMask.midY + 18, accuracy: 5)

        let right = element("\(prefix)-edge-right", in: app)
        drag(right.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), dx: 26, dy: 14)
        let widened = selectionBounds(prefix, in: app)
        XCTAssertEqual(widened.width, moved.width + 26, accuracy: 5)
        XCTAssertEqual(widened.minX, moved.minX, accuracy: 1)
        XCTAssertEqual(widened.minY, moved.minY, accuracy: 1)
        XCTAssertEqual(widened.height, moved.height, accuracy: 1)

        let bottom = element("\(prefix)-edge-bottom", in: app)
        drag(bottom.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), dx: 13, dy: 22)
        let taller = selectionBounds(prefix, in: app)
        XCTAssertEqual(taller.height, widened.height + 22, accuracy: 5)
        XCTAssertEqual(taller.minY, widened.minY, accuracy: 1)
        XCTAssertEqual(taller.minX, widened.minX, accuracy: 1)
        XCTAssertEqual(taller.width, widened.width, accuracy: 1)

        let corner = element("\(prefix)-bottom-right", in: app)
        drag(corner.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)), dx: -35, dy: -25)
        let scaled = selectionBounds(prefix, in: app)
        XCTAssertLessThan(scaled.width, taller.width - 10)
        XCTAssertLessThan(scaled.height, taller.height - 10)
        XCTAssertEqual(scaled.width / scaled.height, taller.width / taller.height, accuracy: 0.02)
        XCTAssertEqual(scaled.midX, taller.midX, accuracy: 1)
        XCTAssertEqual(scaled.midY, taller.midY, accuracy: 1)
        screenshot(app, "MaskEdgeHandles")
    }

    @MainActor
    private func exerciseMaskedPhotoGestures(_ app: XCUIApplication, mask: XCUIElement) throws {
        let canvas = app.images["editor-canvas-frame"]
        app.buttons["inspector-close"].tap()
        XCTAssertTrue(canvas.exists)
        for edge in ["left", "right", "top", "bottom"] {
            XCTAssertFalse(element("mask-selection-box-edge-\(edge)", in: app).exists)
        }
        let originalMask = mask.frame
        let originalCanvas = canvas.frame
        let originalPhoto = selectionBounds("photo-selection", in: app)
        drag(bodyCenter(originalMask, in: app), dx: -22, dy: 17)
        let movedPhoto = selectionBounds("photo-selection", in: app)
        XCTAssertEqual(movedPhoto.midX, originalPhoto.midX - 22, accuracy: 5)
        XCTAssertEqual(movedPhoto.midY, originalPhoto.midY + 17, accuracy: 5)
        XCTAssertEqual(movedPhoto.width, originalPhoto.width, accuracy: 1)
        XCTAssertEqual(movedPhoto.height, originalPhoto.height, accuracy: 1)
        XCTAssertEqual(mask.frame, originalMask)
        XCTAssertEqual(canvas.frame, originalCanvas, app.debugDescription)

        app.buttons["tool-photo"].tap()
        app.buttons["precision-toggle"].tap()
        let double = app.buttons["zoom-double"]
        let half = app.buttons["zoom-half"]
        let zoom = app.sliders["zoom-slider"]
        scrollTo(double, in: app)
        XCTAssertEqual(zoom.value as? String, "1.00×")
        let basePhoto = selectionBounds("photo-selection", in: app)
        let fixedMask = mask.frame
        let fixedCanvas = canvas.frame
        for (button, expected) in [(double, 2.0), (double, 4.0), (double, 8.0),
                                   (half, 4.0), (half, 2.0), (half, 1.0), (half, 0.5)] {
            button.tap()
            let display = try XCTUnwrap(zoom.value as? String)
            let actual = try XCTUnwrap(Double(display.replacingOccurrences(of: "×", with: "")))
            XCTAssertEqual(actual, expected)
            XCTAssertEqual(mask.frame, fixedMask, "Mask moved or resized at \(actual)×")
            XCTAssertEqual(canvas.frame, fixedCanvas, "Canvas moved or resized at \(actual)×\n\(app.debugDescription)")
            if expected == 2 {
                let enlarged = selectionBounds("photo-selection", in: app)
                XCTAssertEqual(enlarged.width, basePhoto.width * 2, accuracy: 2)
                XCTAssertEqual(enlarged.height, basePhoto.height * 2, accuracy: 2)
            } else if expected == 8 {
                // At 8× the native corners are offscreen. Use the measured 1× outline and the verified zoom.
                XCTAssertGreaterThan(basePhoto.width * CGFloat(actual), fixedCanvas.width)
                XCTAssertGreaterThan(basePhoto.height * CGFloat(actual), fixedCanvas.height)
            }
        }
        // Keep the existing 0.5× setup for the following numeric offset test.
        let reducedPhoto = selectionBounds("photo-selection", in: app)
        XCTAssertEqual(reducedPhoto.width, basePhoto.width / 2, accuracy: 1)
        XCTAssertEqual(reducedPhoto.height, basePhoto.height / 2, accuracy: 1)
    }

    @MainActor
    private func selectionBounds(_ prefix: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> CGRect {
        let topLeft = element("\(prefix)-top-left", in: app)
        let bottomRight = element("\(prefix)-bottom-right", in: app)
        XCTAssertTrue(topLeft.exists && bottomRight.exists, "Missing \(prefix) corner controls", file: file, line: line)
        let a = topLeft.frame, b = bottomRight.frame
        return CGRect(x: a.midX, y: a.midY, width: b.midX - a.midX, height: b.midY - a.midY)
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    @MainActor
    private func bodyCenter(_ bounds: CGRect, in app: XCUIApplication) -> XCUICoordinate {
        let origin = app.frame.origin
        return app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: bounds.midX - origin.x, dy: bounds.midY - origin.y))
    }

    @MainActor
    private func drag(_ start: XCUICoordinate, dx: CGFloat, dy: CGFloat) {
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)))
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
            let distance = element.exists ? min((bottom - top) * 0.7, max(42, abs(element.frame.midY - mid))) : (bottom - top) * 0.7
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
        let old = field.value as? String ?? ""
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + value + "\n")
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
