//
//  ScreenshotTests.swift
//  ShinkansleepUITests
//
//  Taps through the app and saves the App Store screenshots. Run with `fastlane screenshots`
//  (see ios/fastlane/README.md); a plain `xcodebuild test` also works but only fastlane
//  collects the PNGs.
//
//  Every test launches the app in screenshot mode (`-ShinkansleepScreenshots`, see
//  Shinkansleep/App/ScreenshotMode.swift): fresh sample trains, Demo delay on, no alarm or
//  notification prompts. Names start with a number so the shots sort in App Store order.
//

import XCTest

@MainActor
final class ScreenshotTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    // MARK: Shots

    /// Home in the day scene, a Shinkansen blowing past: the alarm moved +25 min.
    func test01HomeDelayed() {
        let app = launch(["-scene", "day", "-passBy", "0.62"])
        waitForDelayedHome(app)
        snapshot("01-Home-Delayed", timeWaitingForIdle: 0)
    }

    /// The night scene with the moon as the Settings button.
    func test02Night() {
        let app = launch(["-scene", "night"])
        waitForDelayedHome(app)
        snapshot("02-Night", timeWaitingForIdle: 0)
    }

    /// Snow falling on the night scene.
    func test03Snow() {
        let app = launch(["-scene", "night", "-weather", "snow"])
        waitForDelayedHome(app)
        settle()
        snapshot("03-Snow", timeWaitingForIdle: 0)
    }

    /// Sweltering heat: wilting plants and a tumbleweed.
    func test04Heat() {
        let app = launch(["-scene", "day", "-weather", "heat"])
        waitForDelayedHome(app)
        settle()
        snapshot("04-Heat", timeWaitingForIdle: 0)
    }

    /// The train editor for the first train. The app opens it itself (`-openEditor`): the plan
    /// cards sit below the fold on a 6.9" screen, and a scripted scroll + tap proved flaky.
    func test05AlarmEditor() {
        let app = launch(["-scene", "day", "-openEditor"])
        let title = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Edit train' OR identifier == 'Edit train'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20), "Editor did not open")
        settle()
        snapshot("05-Alarm-Editor", timeWaitingForIdle: 0)
    }

    /// The first intro page.
    func test06Onboarding() {
        let app = launch(["-onboarding"])
        let title = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Sleep in'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15), "Onboarding did not appear")
        settle()
        snapshot("06-Onboarding", timeWaitingForIdle: 0)
    }

    // MARK: Helpers

    private func launch(_ options: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        setupSnapshot(app, waitForAnimations: false)
        app.launchArguments += ["-ShinkansleepScreenshots"] + options
        app.launch()
        return app
    }

    /// Waits until Home shows the next alarm already moved later by the demo delay.
    private func waitForDelayedHome(_ app: XCUIApplication) {
        let card = app.descendants(matching: .any).matching(identifier: "nextAlarmCard").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "Home did not appear")
        let shifted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'extra sleep'"),
                                                object: card)
        XCTAssertEqual(XCTWaiter.wait(for: [shifted], timeout: 20), .completed,
                       "The demo delay never moved the alarm. Card says: \(card.label)")
        settle()
    }

    /// Lets springs and sheet presentations finish (the scene keeps animating forever,
    /// so waiting for "idle" would never end).
    private func settle(_ seconds: TimeInterval = 1.2) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
