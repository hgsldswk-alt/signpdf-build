import CoreGraphics
import XCTest

final class FlowUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        executionTimeAllowance = 900
    }

    private func launch(_ language: String = "en", extras: [String] = []) {
        app = XCUIApplication()
        let region = ["en": "en_US", "zh-Hans": "zh_CN", "zh-Hant": "zh_TW", "ja": "ja_JP"][language] ?? "en_US"
        app.launchArguments = ["-seed", "-AppleLanguages", "(\(language))", "-AppleLocale", region] + extras
        app.launchEnvironment["SIGNPDF_TEST_CODE"] = "SIGNPDF1:black,bold"
        app.launch()
    }

    @discardableResult
    private func tap(_ id: String, timeout: TimeInterval = 12, scroll: Bool = false,
                     file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let button = app.buttons.matching(identifier: id).firstMatch
        if scroll {
            _ = button.waitForExistence(timeout: 2)
            for _ in 0..<12 {
                if button.exists && button.isHittable { break }
                let mid = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                mid.press(forDuration: 0.05, thenDragTo: mid.withOffset(CGVector(dx: 0, dy: -180)))
            }
        }
        XCTAssertTrue(button.waitForExistence(timeout: timeout), id, file: file, line: line)
        XCTAssertTrue(button.isHittable, id, file: file, line: line)
        button.tap()
        return button
    }

    private func onPage(_ x: CGFloat, _ y: CGFloat) {
        let page = app.descendants(matching: .any).matching(identifier: "editor.page").firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 14))
        page.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
    }

    private func openSample() {
        tap("home.choose")
        tap("sample.open")
        XCTAssertTrue(app.buttons.matching(identifier: "tool.signature").firstMatch.waitForExistence(timeout: 15))
    }

    private func signFirstPage() {
        onPage(0.48, 396.0 / 555.0)
        XCTAssertTrue(app.buttons.matching(identifier: "editor.undo").firstMatch.isEnabled)
        tap("tool.date")
        onPage(0.39, 0.81)
        XCTAssertTrue(app.buttons.matching(identifier: "editor.undo").firstMatch.isEnabled)
    }

    private func checkSecondPage() {
        tap("editor.pager.next")
        tap("tool.check")
        onPage(82.0 / 420.0, 373.0 / 555.0)
    }

    func testSignTwoPagesExportSaveAndOpenRecent() {
        launch()
        openSample()
        signFirstPage()
        checkSecondPage()
        tap("editor.export")
        XCTAssertTrue(app.staticTexts.matching(identifier: "result.filename").firstMatch.waitForExistence(timeout: 30))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "result.pdf").firstMatch.exists)
        tap("result.pager.next")
        tap("result.deliver")
        tap("delivery.save")
        let save = app.buttons.matching(identifier: "Save").firstMatch
        let onMyPhone = app.cells.containing(.staticText, identifier: "On My iPhone").firstMatch
        let browse = app.buttons.matching(identifier: "Browse").firstMatch
        if onMyPhone.waitForExistence(timeout: 3), onMyPhone.isHittable {
            onMyPhone.tap()
        } else if browse.exists && browse.isHittable {
            browse.tap()
            if onMyPhone.waitForExistence(timeout: 5) { onMyPhone.tap() }
        }
        XCTAssertTrue(save.waitForExistence(timeout: 12))
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts.matching(identifier: "result.fileSaved").firstMatch.waitForExistence(timeout: 15))
        tap("result.again")
        tap("home.recent.0", scroll: true)
        XCTAssertTrue(app.staticTexts.matching(identifier: "result.filename").firstMatch.waitForExistence(timeout: 12))
    }

    func testFirstHandwrittenSignatureKeepsTappedPosition() {
        launch(extras: ["-seed-empty"])
        openSample()
        onPage(0.48, 396.0 / 555.0)
        let canvas = app.descendants(matching: .any).matching(identifier: "writing.canvas").firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 12))
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.7))
        let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.28))
        start.press(forDuration: 0.12, thenDragTo: end)
        tap("writing.confirm")
        XCTAssertTrue(app.buttons.matching(identifier: "editor.export").firstMatch.isEnabled)
        tap("editor.export")
        XCTAssertTrue(app.staticTexts.matching(identifier: "result.filename").firstMatch.waitForExistence(timeout: 30))
    }

    func testStylePreviewBeforeApply() {
        launch()
        tap("home.library", scroll: true)
        tap("library.importStyle", scroll: true)
        XCTAssertFalse(app.buttons.matching(identifier: "style.apply").firstMatch.exists)
        tap("style.preview")
        let summary = app.staticTexts.matching(identifier: "style.summary").firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertTrue(summary.label.contains("Black Ink"))
        tap("style.apply")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "library.initials").firstMatch.waitForExistence(timeout: 12))
    }

    private func shot(_ language: String, _ screen: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "store-\(language)-\(screen)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func store(_ language: String) {
        launch(language, extras: ["-seed-scan", "-seed-library"])
        openSample()
        signFirstPage()
        tap("tool.signature")
        onPage(0.48, 396.0 / 555.0)
        shot(language, "02-editor")
        tap("editor.export")
        let filename = app.staticTexts.matching(identifier: "result.filename").firstMatch
        guard filename.waitForExistence(timeout: 30) else {
            let hierarchy = app.debugDescription
            print("Export UI hierarchy (\(language)):\n\(hierarchy)")
            XCTFail("Export did not show result.filename (\(language)).")
            return
        }
        shot(language, "03-export")
        tap("result.again")
        XCTAssertTrue(app.buttons.matching(identifier: "home.recent.0").firstMatch.waitForExistence(timeout: 8))
        shot(language, "01-home")

        tap("home.settings")
        let privacy = app.descendants(matching: .any).matching(identifier: "settings.privacy").firstMatch
        XCTAssertTrue(privacy.waitForExistence(timeout: 12))
        XCTAssertTrue(privacy.isHittable)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "settings.contact").firstMatch.isHittable)
        let close = app.buttons.matching(identifier: "panel.close").firstMatch
        XCTAssertTrue(close.isHittable)
        XCTAssertLessThan(close.frame.midY, app.frame.minY + app.frame.height / 3)
        tap("panel.close")

        tap("home.library", scroll: true)
        tap("library.fonts.1")
        for index in 0..<2 {
            XCTAssertTrue(app.staticTexts.matching(identifier: "library.kind.\(index)").firstMatch.isHittable)
        }
        let initials = app.textFields.matching(identifier: "library.initials").firstMatch
        XCTAssertTrue(initials.isHittable)
        XCTAssertEqual(initials.value as? String, "MC")
        for font in ["SnellRoundhand-Bold", "BradleyHandITCTT-Bold", "SavoyeLetPlain", "Noteworthy-Bold", "Zapfino"] {
            XCTAssertTrue(app.buttons.matching(identifier: "writing.font.\(font)").firstMatch.isHittable, font)
        }
        shot(language, "05-library")
        tap("panel.close")

        if !app.buttons.matching(identifier: "home.scan").firstMatch.isHittable { app.swipeDown() }
        tap("home.scan")
        let preview = app.descendants(matching: .any).matching(identifier: "scan.preview").firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 15))
        XCTAssertTrue(preview.isHittable)
        for index in 0..<4 {
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "scan.corner.\(index)").firstMatch.exists)
        }
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "scan.cropStatus").firstMatch.isHittable)
        let confirm = app.buttons.matching(identifier: "scan.confirm").firstMatch
        XCTAssertTrue(confirm.isHittable)
        XCTAssertTrue(confirm.isEnabled)
        shot(language, "04-scan")
        tap("scan.confirm")
        XCTAssertTrue(app.buttons.matching(identifier: "tool.signature").firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons.matching(identifier: "editor.pager.next").firstMatch.isEnabled)
    }

    func testStoreEnglish() { store("en") }
    func testStoreSimplified() { store("zh-Hans") }
    func testStoreTraditional() { store("zh-Hant") }
    func testStoreJapanese() { store("ja") }
}
