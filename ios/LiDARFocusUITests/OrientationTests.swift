import XCTest
import UIKit

final class OrientationTests: XCTestCase {
    func testControlsRemainAccessibleInPortraitAndBothLandscapes() {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        XCTAssertTrue(app.buttons["Kézi"].waitForExistence(timeout: 15))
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
            XCTAssertTrue(app.windows.firstMatch.frame.contains(slider.frame))
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCUIDevice.shared.orientation = .portrait
    }
}
