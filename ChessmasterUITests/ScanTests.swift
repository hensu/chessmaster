// Chessmaster — GPL-3.0-or-later
import XCTest

/// Best move from a photo, from the read board onwards (`--preview-scan`
/// stands in for the backend; the engine is real).
final class ScanTests: XCTestCase {
    @MainActor
    private func launch(_ arguments: String...) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest"] + arguments
        app.launch()
        return app
    }

    @MainActor
    private func text(_ app: XCUIApplication, _ part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testFindsTheOnlyMate() {
        let app = launch("--premium", "--preview-scan=6k1/5ppp/8/8/8/8/5PPP/R5K1")
        for _ in 0..<4 { app.buttons["scanTurn"].tap() } // all the way round
        app.buttons["scanFindMove"].tap()
        XCTAssertTrue(text(app, "Ra8#").waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Best move"].exists)
        XCTAssertFalse(text(app, "Does this match your board?").exists)
        shot(app, "unrated")
        app.buttons["scanThumbUp"].tap()
        XCTAssertTrue(text(app, "Thanks for the feedback!").waitForExistence(timeout: 5))
        shot(app, "one")
    }

    @MainActor
    func testShowsTheReasonAndTheReply() {
        // The knight forks king and rook; the king has to step away.
        let app = launch("--premium", "--preview-scan=r3k3/8/8/3N4/8/8/5PPP/6K1")
        app.buttons["scanFindMove"].tap()
        XCTAssertTrue(text(app, "Nc7+").waitForExistence(timeout: 20))
        XCTAssertTrue(text(app, "Attacks the king and the rook at once.").exists)
        XCTAssertTrue(text(app, "Black likely plays K").exists)
        shot(app, "reply")
    }

    @MainActor
    func testListsEquallyStrongMoves() {
        // Either rook mates on the back rank.
        let app = launch("--premium", "--preview-scan=6k1/5ppp/8/8/8/8/5PPP/RR4K1")
        app.buttons["scanFindMove"].tap()
        XCTAssertTrue(app.staticTexts["2 equally strong moves"].waitForExistence(timeout: 20))
        XCTAssertTrue(text(app, "Ra8#").exists)
        XCTAssertTrue(text(app, "Rb8#").exists)
        shot(app, "two")
    }

    @MainActor
    func testTheNextPhotoKeepsTheSettings() {
        let app = launch("--premium", "--preview-scan=6k1/5ppp/8/8/8/8/5PPP/R5K1")
        let black = app.buttons.matching(NSPredicate(format: "label == 'Black'"))
        XCTAssertTrue(black.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(black.element(boundBy: 0).isSelected)
        black.element(boundBy: 0).tap() // To move; the photo stays White's
        app.buttons["New photo"].tap()
        app.buttons["scanChoosePhoto"].tap()
        let picture = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo'")).firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 20))
        // The system picker runs in its own process, where a plain tap() is refused.
        picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(picture.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["scanFindMove"].waitForExistence(timeout: 20))
        XCTAssertTrue(black.element(boundBy: 0).isSelected)
        XCTAssertFalse(black.element(boundBy: 1).isSelected)
        shot(app, "kept")
    }

    @MainActor
    func testOnlyPlatinumIsOfferedFasterScans() {
        let board = "--preview-scan=6k1/5ppp/8/8/8/8/5PPP/R5K1"
        var app = launch("--diamond", board)
        XCTAssertTrue(app.buttons["scanFindMove"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["scanSpeed"].exists)
        app.terminate()
        app = launch("--premium", board)
        XCTAssertTrue(app.buttons["scanSpeed"].waitForExistence(timeout: 10))
        shot(app, "speed")
        app.buttons["scanSpeed"].tap()
        XCTAssertTrue(text(app, "300 board scans").waitForExistence(timeout: 10))
        sleep(1)
        shot(app, "sheet")
    }

    @MainActor
    func testFixingAMisreadBoard() {
        // Black's king is missing: no search until it is put back.
        let app = launch("--premium", "--preview-scan=8/5ppp/8/8/8/8/5PPP/R5K1")
        XCTAssertTrue(text(app, "Black king is missing").waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["scanFindMove"].isEnabled)
        let pawn = app.images["Black Pawn on g7"]
        pawn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: -pawn.frame.height)).tap()
        shot(app, "palette")
        app.buttons["Put Black King"].tap()
        XCTAssertTrue(app.buttons["scanFindMove"].isEnabled)
        app.buttons["scanFindMove"].tap()
        XCTAssertTrue(text(app, "Ra8#").waitForExistence(timeout: 20))
    }

    /// A real board laid out a quarter turn wrong, without White's king.
    @MainActor
    func testBoardLaidOutWrong() {
        let app = launch("--diamond", "--preview-scan=4q2k/8/8/6n1/8/7B/8/7R", "--preview-scan-colors-off")
        XCTAssertTrue(text(app, "White king is missing").waitForExistence(timeout: 10))
        XCTAssertTrue(text(app, "quarter turn off").exists)
        XCTAssertEqual(app.buttons["scanFindMove"].label, "Add the white king first")
        shot(app, "missing")
        app.buttons["scanTurn"].tap()
        XCTAssertFalse(text(app, "quarter turn off").exists)
        app.buttons["Discard scan"].tap() // back to the camera
        XCTAssertTrue(app.buttons["scanChoosePhoto"].waitForExistence(timeout: 5))
        sleep(1)
        shot(app, "camera")
        app.buttons["Close camera"].tap()
        XCTAssertTrue(app.buttons["scanStart"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["scanFindMove"].exists)
        XCTAssertFalse(app.buttons["Discard scan"].exists)
        shot(app, "discarded")
    }

    @MainActor
    func testFreePlayerGetsTheUpgradeSheet() {
        let app = launch()
        let row = app.buttons["scanBoard"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        while !row.isHittable { app.swipeUp() }
        shot(app, "home")
        row.tap()
        XCTAssertTrue(app.tabBars.buttons["Scan"].isSelected)
        shot(app, "intro")
        app.buttons["scanStart"].tap()
        XCTAssertTrue(app.staticTexts["Upgrade your coach"].waitForExistence(timeout: 10))
        sleep(2)
        shot(app, "paywall")
    }

    /// App Store screenshot: TEST_RUNNER_SHOT_DIR gets scan.png.
    @MainActor
    func testStoreShot() throws {
        guard let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] else { throw XCTSkip("No SHOT_DIR") }
        let app = launch("--diamond", "--preview-scan=r5rk/5p1p/5R2/4B3/8/8/7P/7K")
        app.buttons["scanFindMove"].tap()
        XCTAssertTrue(text(app, "mates in 3").waitForExistence(timeout: 20))
        try app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/scan.png"))
    }
}
