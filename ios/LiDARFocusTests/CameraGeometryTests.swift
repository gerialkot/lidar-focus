import XCTest
import UIKit
@testable import LiDARFocus

final class CameraGeometryTests: XCTestCase {
    func testPortraitKeepsExistingCoordinateMapping() {
        let geometry = CameraGeometry(interfaceOrientation: .portrait)
        let vision = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        assertRect(geometry.rawRect(fromVision: vision), CGRect(x: 0.4, y: 0.6, width: 0.4, height: 0.3))
        XCTAssertEqual(geometry.visionOrientation, .right)
    }

    func testLandscapeBoxesMapToTheCorrectSensorRegion() {
        let vision = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        let right = CameraGeometry(interfaceOrientation: .landscapeRight)
        XCTAssertEqual(right.visionOrientation, .up)
        assertRect(right.rawRect(fromVision: vision), CGRect(x: 0.1, y: 0.4, width: 0.3, height: 0.4))
        let left = CameraGeometry(interfaceOrientation: .landscapeLeft)
        XCTAssertEqual(left.visionOrientation, .down)
        assertRect(left.rawRect(fromVision: vision), CGRect(x: 0.6, y: 0.2, width: 0.3, height: 0.4))
    }

    func testTrackingRegionSurvivesOrientationChanges() {
        let regions = [CGRect(x: 0.03, y: 0.17, width: 0.21, height: 0.34),
                       CGRect(x: 0.7, y: 0.6, width: 0.3, height: 0.4),
                       CGRect(x: 0, y: 0, width: 1, height: 1)]
        for orientation: UIInterfaceOrientation in [.portrait, .landscapeLeft, .landscapeRight, .portraitUpsideDown] {
            let geometry = CameraGeometry(interfaceOrientation: orientation)
            for region in regions { assertRect(geometry.rawRect(fromVision: geometry.visionRect(fromRaw: region)), region) }
        }
    }

    private func assertRect(_ actual: CGRect, _ expected: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.minX, expected.minX, accuracy: 0.000001, file: file, line: line)
        XCTAssertEqual(actual.minY, expected.minY, accuracy: 0.000001, file: file, line: line)
        XCTAssertEqual(actual.width, expected.width, accuracy: 0.000001, file: file, line: line)
        XCTAssertEqual(actual.height, expected.height, accuracy: 0.000001, file: file, line: line)
    }
}
