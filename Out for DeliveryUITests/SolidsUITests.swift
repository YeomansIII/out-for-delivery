//
//  SolidsUITests.swift
//  Out for DeliveryUITests
//
//  Logs a solid-food meal from Home and finds it in the log, the food list, and the
//  allergen list. Each stop keeps a screenshot.
//

import XCTest

final class SolidsUITests: XCTestCase {

    @MainActor
    func testLogAMeal() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ResetSampleData", "-SeedSampleSchedule", "feedsOnly", "-ScheduleNow", "13:30"]
        app.launch()

        let log = app.buttons["Log solids"]
        XCTAssertTrue(log.waitForExistence(timeout: 15))
        // Every log button is on the first screen, above the tab bar.
        let tabBar = app.buttons["Timeline"].frame.minY
        for name in ["Log feed", "Open nursing timer", "Log solids", "Log diaper", "Log pump", "Log asleep"] {
            XCTAssertLessThan(app.buttons[name].frame.maxY, tabBar, "\(name) should not need scrolling")
        }
        capture(app, "home")
        log.tap()

        let field = app.textFields["foodField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save solids"].isEnabled)
        field.tap()
        field.typeText("peanut butter, banana\n")
        let allergens = app.buttons["Allergens in Peanut butter"]
        XCTAssertTrue(allergens.waitForExistence(timeout: 5))
        XCTAssertEqual(allergens.value as? String, "Peanut")
        // Text still in the field is saved too.
        field.typeText("egg")
        capture(app, "solids-editor-typing")
        // Drag the list itself, because the Save bar and keyboard cover the middle.
        let heading = app.staticTexts["Did they like it?"].coordinate(withNormalizedOffset: .zero)
        heading.press(forDuration: 0.05, thenDragTo: heading.withOffset(CGVector(dx: 0, dy: -60)),
                      withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let face = app.buttons["Liked it"]
        let save = app.buttons["Save solids"]
        XCTAssertTrue(face.waitForExistence(timeout: 5))
        XCTAssertLessThan(face.frame.maxY, save.frame.minY, "The faces should be clear of the Save bar")
        face.tap()
        XCTAssertTrue(face.isSelected)
        capture(app, "solids-editor")
        save.tap()

        let tile = app.buttons["Solids, Just now, Peanut butter, Banana, Egg"]
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        capture(app, "solids-home")
        tile.tap()
        let meal = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Peanut butter, Banana, Egg'")).firstMatch
        XCTAssertTrue(meal.waitForExistence(timeout: 5))
        XCTAssertTrue(meal.label.contains("Liked it"))
        capture(app, "solids-meals")

        app.buttons["Foods"].tap()
        XCTAssertTrue(text(app, containing: "Peanut butter").waitForExistence(timeout: 5))
        capture(app, "solids-foods")
        app.buttons["Allergens"].tap()
        XCTAssertTrue(text(app, containing: "Not logged").waitForExistence(timeout: 5))
        capture(app, "solids-allergens")
    }

    private func text(_ app: XCUIApplication, containing part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
