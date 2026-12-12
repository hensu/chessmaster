// Chessmaster — GPL-3.0-or-later
//
// Play-first onboarding against the live backend: three questions, one game
// vs the engine, its free engine review, sign-up, the AI coach's free first
// review of that game, then the upgrade sheet.
//
// Live: it creates an anonymous account and spends one coaching report, so it
// only runs with TEST_RUNNER_PLAY_FIRST_LIVE=1. Set TEST_RUNNER_SHOT_DIR to a
// folder to keep a screenshot of each step.

import XCTest

final class PlayFirstTests: XCTestCase {
    @MainActor
    func testPlayFirstOnboarding() throws {
        guard ProcessInfo.processInfo.environment["PLAY_FIRST_LIVE"] == "1" else {
            throw XCTSkip("Set TEST_RUNNER_PLAY_FIRST_LIVE=1 to run the live play-first walk")
        }
        let shotDir = ProcessInfo.processInfo.environment["SHOT_DIR"]
        var shotIndex = 0
        func shot(_ name: String) {
            guard let shotDir else { return }
            shotIndex += 1
            let url = URL(fileURLWithPath: shotDir)
                .appendingPathComponent(String(format: "%02d-%@.png", shotIndex, name))
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
        }

        let app = XCUIApplication()
        // The anonymous session stands in for the account: the sign-up page's
        // email sheet reports "signed in" when it closes.
        app.launchArguments = ["--reset-welcome", "--play-first", "--uitest-signin-anon"]
        app.launch()

        XCTAssertTrue(app.buttons["Get Started"].waitForExistence(timeout: 10))
        app.buttons["Get Started"].tap()

        // Three questions, no goal question and no score reveal.
        XCTAssertTrue(app.staticTexts["How long have you been playing?"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Do you want to get better at chess?"].exists)
        app.buttons["I'm new to chess"].tap()
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Do you know your rating?"].waitForExistence(timeout: 3))
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["How did you hear about us?"].waitForExistence(timeout: 3))
        app.buttons["Something else"].tap()
        app.buttons["Continue"].tap()

        XCTAssertTrue(app.buttons["firstGamePlay"].waitForExistence(timeout: 3))
        shot("intro")
        app.buttons["firstGamePlay"].tap()

        // Nine quiet pawn moves (18 plies with the engine's replies), taking
        // whichever is legal, then resign.
        XCTAssertTrue(app.buttons["Flip"].waitForExistence(timeout: 10))
        let first = app.images.matching(identifier: "White Pawn on a2").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        let square = first.frame.height
        var candidates: [(from: String, to: String)] = []
        for file in "abcdefgh" { candidates.append(("White Pawn on \(file)2", "White Pawn on \(file)3")) }
        for file in "abcdefgh" { candidates.append(("White Pawn on \(file)3", "White Pawn on \(file)4")) }
        var played = 0
        while played < 9, app.buttons["Flip"].exists, !candidates.isEmpty {
            var moved = false
            for (index, candidate) in candidates.enumerated() {
                let piece = app.images.matching(identifier: candidate.from).firstMatch
                guard piece.exists else { continue }
                piece.tap()
                piece.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    .withOffset(CGVector(dx: 0, dy: -square)).tap()
                if app.images.matching(identifier: candidate.to).firstMatch.waitForExistence(timeout: 2) {
                    candidates.remove(at: index)
                    moved = true
                    break
                }
            }
            guard moved else { break }
            played += 1
            sleep(3)   // the engine's reply
        }
        XCTAssertGreaterThanOrEqual(played, 8, "need 16 plies for a review")
        shot("game")
        if app.buttons["resignButton"].exists {
            app.buttons["resignButton"].tap()
            let confirms = app.buttons.matching(NSPredicate(format: "label == 'Resign'"))
            confirms.element(boundBy: confirms.count - 1).tap()
        }

        // The free engine review opens by itself; the coach is the gate.
        XCTAssertTrue(app.navigationBars["Analysis"].waitForExistence(timeout: 90))
        XCTAssertTrue(app.staticTexts["Your first review is free"].waitForExistence(timeout: 10))
        shot("engine-review")
        app.buttons["getAICoaching"].tap()

        XCTAssertTrue(app.staticTexts["Your coach is ready"].waitForExistence(timeout: 10))
        shot("signup")
        app.buttons["Sign up with email"].tap()
        sleep(2)
        // Close the sheet (the anonymous session counts as signed in): drag
        // it down from its top edge.
        for _ in 0..<3 where !app.staticTexts["Name"].exists {
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
            top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
            _ = app.staticTexts["Name"].waitForExistence(timeout: 4)
        }
        XCTAssertTrue(app.staticTexts["Name"].waitForExistence(timeout: 10))
        app.textFields["Your name"].typeText("Play First")
        app.buttons["Continue"].tap()

        // The coach runs by itself on the onboarding game.
        XCTAssertTrue(app.staticTexts["Your coach is reviewing\nyour game"].waitForExistence(timeout: 10))
        sleep(4)
        shot("coach-working")
        XCTAssertTrue(app.staticTexts["Here's what your coach saw"].waitForExistence(timeout: 150),
                      "the free first review should render")
        sleep(1)
        shot("coach-review")
        app.swipeUp()
        shot("coach-review-2")
        app.buttons["Continue"].tap()

        XCTAssertTrue(app.staticTexts["Get this after every game"].waitForExistence(timeout: 10))
        shot("paywall")
    }
}
