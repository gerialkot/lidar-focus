import XCTest
import UIKit

final class OrientationTests: XCTestCase {
    func testSettingsRemainEditableWithoutMotorOrCalibration() {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let motor = app.buttons["motor-settings"]
        let profiles = app.buttons["profile-settings"]
        XCTAssertTrue(motor.waitForExistence(timeout: 15))
        XCTAssertTrue(motor.isEnabled)
        XCTAssertTrue(profiles.isEnabled)
        XCTAssertTrue(app.buttons["Kézi"].isEnabled)
        XCTAssertTrue(app.buttons["Szelfi"].isEnabled)
        XCTAssertTrue(app.sliders.firstMatch.isEnabled)
        motor.tap()
        XCTAssertTrue(app.buttons["motor-scan"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["motor-scan"].isEnabled)
        app.buttons["Kész"].tap()
        profiles.tap()
        XCTAssertTrue(app.buttons["Új profil"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Új profil"].isEnabled)
        XCTAssertTrue(app.buttons["Átnevezés"].isEnabled)
        app.buttons["Új profil"].tap()
        let alert = app.alerts["Új lencseprofil"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.textFields.firstMatch.tap()
        alert.textFields.firstMatch.typeText("UI-beállítások")
        alert.buttons["Létrehozás"].tap()
        app.buttons["Kész"].tap()
        XCTAssertTrue(profiles.isEnabled)
        XCTAssertTrue(app.sliders.firstMatch.isEnabled)
    }

    func testControlsRemainAccessibleInPortraitAndBothLandscapes() {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        XCTAssertTrue(app.buttons["Kézi"].waitForExistence(timeout: 15))
        app.buttons["Szelfi"].tap()
        XCTAssertTrue(app.staticTexts["VÁRAKOZÁS ARCRA"].waitForExistence(timeout: 5))
        for (name, orientation): (String, UIDeviceOrientation) in [
            ("portrait", .portrait), ("landscape-left", .landscapeLeft), ("landscape-right", .landscapeRight)
        ] {
            XCUIDevice.shared.orientation = orientation
            let landscape = orientation != .portrait
            let rotated = NSPredicate { _, _ in
                let frame = app.windows.firstMatch.frame
                return landscape ? frame.width > frame.height : frame.height > frame.width
            }
            expectation(for: rotated, evaluatedWith: app)
            waitForExpectations(timeout: 10)
            let slider = app.sliders.firstMatch
            XCTAssertTrue(slider.isHittable)
            XCTAssertTrue(app.buttons["Kézi"].isHittable)
            XCTAssertTrue(app.buttons["Kézi"].isEnabled)
            XCTAssertTrue(app.buttons["Szelfi"].isHittable)
            XCTAssertTrue(app.buttons["Szelfi"].isEnabled)
            XCTAssertTrue(app.staticTexts["VÁRAKOZÁS ARCRA"].exists)
            XCTAssertTrue(app.windows.firstMatch.frame.contains(slider.frame))
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCUIDevice.shared.orientation = .portrait
    }
}
