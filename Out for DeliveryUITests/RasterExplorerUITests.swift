//
//  RasterExplorerUITests.swift
//  Out for DeliveryUITests
//
//  Drives the interactive raster against the DEBUG sample history (-SeedSampleFeeds).
//
//  The thing worth testing here is the part no unit test can reach: whether the pinch,
//  drag and tap gestures actually land where the chart thinks they do. `chartGesture`
//  hands back coordinates in the plot area's space, and if that assumption were wrong
//  the maths would still be self-consistent — zoom would simply anchor on the wrong
//  point and taps would select the wrong mark. Only running it shows that.
//
//  It also holds position at each step so a screenshot can be taken from the host
//  (`xcrun simctl io <udid> screenshot`) while the chart is on screen.
//

import XCTest

final class RasterExplorerUITests: XCTestCase {

    /// Seconds to hold each position so a host-side screenshot can catch it.
    private let holdSeconds: UInt32 = 8

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testExplorerZoomsPansAndSelects() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ResetSampleData", "-SeedSampleFeeds"]
        app.launch()

        let insightsTab = app.buttons["Insights"]
        XCTAssertTrue(insightsTab.waitForExistence(timeout: 15), "Insights tab should exist in newborn mode")
        insightsTab.tap()

        // The inline preview is a link into the explorer.
        let preview = app.buttons.containing(.staticText, identifier: "Explore").firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10), "Raster preview should render and be tappable")
        sleep(holdSeconds)
        preview.tap()

        XCTAssertTrue(
            app.staticTexts["Pinch to zoom · drag to pan · tap a mark"].waitForExistence(timeout: 10),
            "Explorer should open with its interaction hint"
        )
        let reset = app.buttons["Reset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        XCTAssertFalse(reset.isEnabled, "Reset should be disabled at the default view")
        sleep(holdSeconds)

        // Zoom in. The chart is the largest element on screen; pinch it directly.
        let chart = app.descendants(matching: .any).matching(identifier: "RasterChart").firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 5), "Interactive chart should be reachable")
        chart.pinch(withScale: 3.0, velocity: 1.5)
        sleep(2)
        XCTAssertTrue(reset.isEnabled, "Zooming should leave the default view, enabling Reset")
        sleep(holdSeconds)

        // Pan while zoomed in.
        chart.swipeLeft()
        sleep(holdSeconds)

        // Tap near the middle of the plot to select whatever mark is there.
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
        sleep(holdSeconds)

        // Back to the default view.
        reset.tap()
        sleep(2)
        XCTAssertFalse(reset.isEnabled, "Reset should return the chart to its default view")
        sleep(holdSeconds)
    }
}
