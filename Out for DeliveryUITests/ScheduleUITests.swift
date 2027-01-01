//
//  ScheduleUITests.swift
//  Out for DeliveryUITests
//
//  Opens the Home card and Schedule tab on DEBUG sample days at a fixed time, and walks
//  through a day with only feeds logged. Each stop keeps a screenshot.
//

import XCTest

final class ScheduleUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(_ day: String, at time: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ResetSampleData", "-SeedSampleSchedule", day, "-ScheduleNow", time]
        app.launch()
        XCTAssertTrue(app.buttons["Schedule"].waitForExistence(timeout: 15), "Schedule tab should exist")
        return app
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The time as the app writes it, which follows the device's 12- or 24-hour setting.
    private func clock(_ hour: Int, _ minute: Int, amPM: Date.FormatStyle.Symbol.Hour.AMPMStyle = .abbreviated) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date())!
        return amPM == .omitted
            ? date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
            : date.formatted(date: .omitted, time: .shortened)
    }

    private func text(_ app: XCUIApplication, containing part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    @MainActor
    func testShortNapDay() throws {
        let app = launch("shortNap", at: "09:02")
        XCTAssertTrue(text(app, containing: "Awake 2m").waitForExistence(timeout: 5))
        capture(app, "short-home")
        app.buttons["Schedule"].tap()
        XCTAssertTrue(text(app, containing: "Nap 1 was 45m").waitForExistence(timeout: 5))
        XCTAssertTrue(text(app, containing: "Nap 2, \(clock(11, 30))").waitForExistence(timeout: 5))
        capture(app, "short-schedule")

        app.swipeUp()
        let skip = app.buttons["Skip Nap 3 today"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        capture(app, "short-schedule-bottom")
        skip.tap()
        XCTAssertTrue(app.buttons["Bring Nap 3 back"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testRunningNap() throws {
        let app = launch("napRunning", at: "14:06")
        XCTAssertTrue(text(app, containing: "Asleep 16m").waitForExistence(timeout: 5))
        capture(app, "running-home")
        app.buttons["Schedule"].tap()
        XCTAssertTrue(text(app, containing: "Up by \(clock(14, 55))").waitForExistence(timeout: 5))
        XCTAssertTrue(text(app, containing: "Up later").waitForExistence(timeout: 5))
        capture(app, "running-schedule")
    }

    @MainActor
    func testEvening() throws {
        let app = launch("evening", at: "20:51")
        XCTAssertTrue(text(app, containing: "Dream feed").waitForExistence(timeout: 5))
        capture(app, "evening-home")
        app.buttons["Schedule"].tap()
        XCTAssertTrue(text(app, containing: "Asleep since \(clock(18, 45, amPM: .omitted))").waitForExistence(timeout: 5))
        capture(app, "evening-schedule")
    }

    /// Nothing but feeds logged: the naps are assumed, and each can be corrected.
    @MainActor
    func testFeedsOnlyDay() throws {
        let app = launch("feedsOnly", at: "13:30")
        XCTAssertTrue(text(app, containing: "Going by the plan").waitForExistence(timeout: 5))
        capture(app, "assumed-home")
        app.buttons["Schedule"].tap()
        let firstNap = app.buttons["Nap 1, \(clock(9, 10)) to \(clock(10, 25))"]
        XCTAssertTrue(firstNap.waitForExistence(timeout: 5))
        XCTAssertEqual(firstNap.value as? String, "Assumed")
        capture(app, "assumed-schedule")

        firstNap.tap()
        XCTAssertTrue(app.buttons["This nap didn’t happen"].waitForExistence(timeout: 5))
        capture(app, "assumed-edit")
        app.buttons["Save"].tap()
        let logged = NSPredicate(format: "value == %@", "Logged")
        expectation(for: logged, evaluatedWith: firstNap)
        waitForExpectations(timeout: 5)

        app.buttons["Already awake"].tap()
        XCTAssertTrue(app.buttons["Nap 2, \(clock(12, 55)) to \(clock(13, 30))"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Already awake"].exists)
        capture(app, "assumed-corrected")
    }

    @MainActor
    func testNotAsleepYetMovesTheNap() throws {
        let app = launch("feedsOnly", at: "13:00")
        let notAsleep = app.buttons["Not asleep yet"]
        XCTAssertTrue(notAsleep.waitForExistence(timeout: 5))
        notAsleep.tap()
        XCTAssertTrue(notAsleep.waitForNonExistence(timeout: 5))
        XCTAssertTrue(text(app, containing: clock(13, 15)).waitForExistence(timeout: 5))
        capture(app, "assumed-delayed")
    }

    @MainActor
    func testNightAfterAFeedsOnlyDay() throws {
        let app = launch("feedsOnlyNight", at: "20:30")
        XCTAssertTrue(text(app, containing: "Dream feed").waitForExistence(timeout: 5))
        capture(app, "assumed-night")
    }
}
