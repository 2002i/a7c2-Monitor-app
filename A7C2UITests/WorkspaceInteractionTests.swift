import XCTest

final class WorkspaceInteractionTests: XCTestCase {
    private func launch(demo: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--reference-home", "--ui-testing"] + (demo ? ["--demo"] : [])
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["workspace.调色"].waitForExistence(timeout: 15))
        return app
    }

    private func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval = 10) {
        let ready = expectation(for: NSPredicate(format: "exists == true AND hittable == true"), evaluatedWith: element)
        wait(for: [ready], timeout: timeout)
    }

    private func capture(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func openMenu(_ element: XCUIElement) {
        waitUntilHittable(element)
        element.tap()
    }

    private func closePanel(_ app: XCUIApplication) {
        let done = app.buttons["完成并关闭"].firstMatch
        waitUntilHittable(done)
        done.tap()
    }

    func testEditorCloseAndAllCameraModes() {
        let app = launch(demo: true)
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 10))
        app.buttons["workspace.摄像"].tap()
        XCTAssertTrue(app.buttons["camera.record"].waitForExistence(timeout: 5))
        app.buttons["workspace.监看"].tap()
        XCTAssertTrue(app.buttons["展开监看工具"].waitForExistence(timeout: 5))
        app.buttons["workspace.拍照"].tap()
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 5))
        app.buttons["workspace.调色"].tap()
        XCTAssertTrue(app.buttons["develop.close"].waitForExistence(timeout: 10))
        waitUntilHittable(app.buttons["develop.close"])
        capture(app, name: "调色关闭与模式切换")
        app.buttons["develop.close"].tap()
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 5))
    }

    func testGalleryCloseReturnsToCamera() {
        let app = launch(demo: true)
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 10))
        app.buttons["已保存照片与视频"].tap()
        XCTAssertTrue(app.buttons["打开工作台"].waitForExistence(timeout: 5))
        app.buttons["完成并关闭"].tap()
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 5))
    }

    func testGalleryEditorSwitchDismissesEntirePresentation() {
        let app = launch()
        app.buttons["已保存照片与视频"].tap()
        XCTAssertTrue(app.buttons["打开工作台"].waitForExistence(timeout: 5))
        app.buttons["打开工作台"].tap()
        XCTAssertTrue(app.buttons["develop.close"].waitForExistence(timeout: 10))
        app.buttons["develop.workspace.摄像"].tap()
        XCTAssertTrue(app.buttons["打开相机连接"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["develop.close"].exists)
        XCTAssertFalse(app.buttons["打开工作台"].exists)
        XCTAssertTrue(app.buttons["workspace.摄像"].isSelected)
    }

    func testLUTEditorCanReturnToMonitoring() {
        let app = launch(demo: true)
        XCTAssertTrue(app.buttons["camera.shutter"].waitForExistence(timeout: 10))
        app.buttons["LUT 与照片风格"].tap()
        let develop = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "用原片调色")).firstMatch
        XCTAssertTrue(develop.waitForExistence(timeout: 5))
        develop.tap()
        XCTAssertTrue(app.buttons["develop.close"].waitForExistence(timeout: 10))
        app.buttons["develop.workspace.监看"].tap()
        XCTAssertTrue(app.buttons["展开监看工具"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["develop.close"].exists)
    }

    func testExposureLUTAndSettingsPanelsCloseToCamera() {
        let app = launch(demo: true)
        waitUntilHittable(app.buttons["camera.shutter"])
        for entry in ["曝光与镜头参数", "LUT 与照片风格"] {
            app.buttons[entry].tap()
            closePanel(app)
            waitUntilHittable(app.buttons["camera.shutter"])
        }
        openMenu(app.buttons["更多监看工具"])
        let settings = app.buttons["设置"].firstMatch
        waitUntilHittable(settings)
        settings.tap()
        closePanel(app)
        waitUntilHittable(app.buttons["camera.shutter"])
    }

    func testEditorSubpanelsReturnToEditorBeforeClosing() {
        let app = launch(demo: true)
        waitUntilHittable(app.buttons["camera.shutter"])
        app.buttons["workspace.调色"].tap()
        waitUntilHittable(app.buttons["develop.close"])
        for entry in ["选择图片来源", "打开 LUT 滤镜库"] {
            app.buttons[entry].tap()
            closePanel(app)
            waitUntilHittable(app.buttons["develop.close"])
        }
        for entry in ["效果、图层与 Core Image", "调色模板"] {
            openMenu(app.buttons["更多调色操作"])
            let item = app.buttons[entry].firstMatch
            waitUntilHittable(item)
            item.tap()
            closePanel(app)
            waitUntilHittable(app.buttons["develop.close"])
        }
        app.buttons["develop.close"].tap()
        waitUntilHittable(app.buttons["camera.shutter"])
    }

    func testRecordingSwitchSavesMovieAndReenablesShutter() {
        let app = launch(demo: true)
        waitUntilHittable(app.buttons["camera.shutter"])
        app.buttons["workspace.摄像"].tap()
        waitUntilHittable(app.buttons["camera.record"])
        app.buttons["camera.record"].tap()
        let stop = app.buttons["停止录制并保存监看视频"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        waitUntilHittable(app.buttons["workspace.拍照"])
        app.buttons["workspace.拍照"].tap()
        waitUntilHittable(app.buttons["camera.shutter"])
        XCTAssertFalse(stop.exists)
        XCTAssertTrue(app.buttons["camera.shutter"].isEnabled)
        let saved = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "监看视频已保存至 App")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        app.buttons["camera.shutter"].tap()
        let photoSaved = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "照片已保存至 A7C2")).firstMatch
        XCTAssertTrue(photoSaved.waitForExistence(timeout: 10))
    }

    func testSourceImportCanCancelBackToEditor() {
        let app = launch(demo: true)
        waitUntilHittable(app.buttons["camera.shutter"])
        app.buttons["workspace.调色"].tap()
        waitUntilHittable(app.buttons["develop.close"])
        app.buttons["选择图片来源"].tap()
        let importFile = app.buttons["从文件导入"].firstMatch
        waitUntilHittable(importFile)
        importFile.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch
        waitUntilHittable(cancel)
        cancel.tap()
        waitUntilHittable(app.buttons["develop.close"])
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testUSBAndSmartRemoteConnectionEntries() {
        let app = launch()
        app.buttons["遥控拍照"].firstMatch.tap()
        let routes = app.segmentedControls.firstMatch
        waitUntilHittable(routes.buttons["USB 遥控"])
        routes.buttons["USB 遥控"].tap()
        XCTAssertTrue(app.buttons["检测 USB 相机"].waitForExistence(timeout: 5))
        routes.buttons["智能遥控"].tap()
        XCTAssertTrue(app.buttons["连接智能遥控"].waitForExistence(timeout: 5))
        XCTAssertTrue(routes.buttons["Wi-Fi 遥控"].exists)
        routes.buttons["USB 遥控"].tap()
        closePanel(app)
    }

    func testDisconnectedCaptureAndRecordOpenClosableConnection() {
        let app = launch()
        for entry in ["遥控拍照", "录制监看视频"] {
            let action = app.buttons[entry].firstMatch
            waitUntilHittable(action)
            action.tap()
            waitUntilHittable(app.buttons["完成并关闭"].firstMatch)
            if entry == "遥控拍照" { capture(app, name: "连接页紧凑标题栏") }
            closePanel(app)
            waitUntilHittable(app.buttons["workspace.调色"])
        }
        XCTAssertTrue(app.buttons["workspace.摄像"].isSelected)
    }
}
