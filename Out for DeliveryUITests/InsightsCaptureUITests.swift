//
//  InsightsCaptureUITests.swift
//  Out for DeliveryUITests
//
//  Navigation smoke test for the Insights tab against the DEBUG sample history
//  (-SeedSampleFeeds). Verifies the tab opens and each chart section actually renders
//  with two weeks of feeds behind it, which no unit test can cover.
//
//  It also pauses at each scroll position so a screenshot can be taken from the host
//  (`xcrun simctl io <udid> screenshot`) while the charts are on screen — the practical
//  way to eyeball chart layout on a machine where the Simulator panel can't attach.
//

import XCTest

final class InsightsCaptureUITests: XCTestCase {

    /// Seconds to hold each position so a host-side screenshot can catch it.
    private let holdSeconds: UInt32 = 12

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testInsightsTabRendersWithSampleHistory() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ResetSampleData", "-SeedSampleFeeds"]
        app.launch()

        let insightsTab = app.buttons["Insights"]
        XCTAssertTrue(insightsTab.waitForExistence(timeout: 15), "Insights tab should exist in newborn mode")
        insightsTab.tap()

        XCTAssertTrue(
            app.staticTexts["Next feed"].waitForExistence(timeout: 10),
            "Projection card should render"
        )
        sleep(holdSeconds)

        // Each subsequent section, scrolling as we go.
        for title in ["When feeds happen", "How long between feeds", "Busiest times"] {
            let element = app.staticTexts[title]
            var attempts = 0
            while !element.isHittable && attempts < 6 {
                app.swipeUp()
                attempts += 1
            }
            XCTAssertTrue(element.exists, "\(title) section should render")
            sleep(holdSeconds)
        }
    }
}
