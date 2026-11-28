import XCTest
import UIKit
@testable import LiDARFocus

final class HeadFocusRegionTests: XCTestCase {
    func testLandmarksPlaceDepthRegionOnEyesRatherThanFaceCenter() {
        let face = CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.5)
        let region = HeadFocusRegion.eyes(in: face, landmarks: [CGPoint(x: 0.3, y: 0.7), CGPoint(x: 0.7, y: 0.72)])
        XCTAssertTrue(face.contains(region))
        XCTAssertGreaterThan(region.minY, face.midY)
        XCTAssertEqual(region.midY, 0.655, accuracy: 0.00001)
    }

    func testOccludedEyesUseUpperFaceAndNeverBody() {
        let face = CGRect(x: 0.2, y: 0.3, width: 0.2, height: 0.3)
        let region = HeadFocusRegion.eyes(in: face, landmarks: [])
        XCTAssertTrue(face.contains(region))
        XCTAssertGreaterThan(region.minY, face.midY)
    }

    func testEyeRegionSurvivesAllSupportedOrientations() {
        let face = CGRect(x: 0.2, y: 0.3, width: 0.2, height: 0.3)
        let eyes = HeadFocusRegion.eyes(in: face, landmarks: [CGPoint(x: 0.35, y: 0.7)])
        for orientation: UIInterfaceOrientation in [.portrait, .landscapeLeft, .landscapeRight] {
            let geometry = CameraGeometry(interfaceOrientation: orientation)
            let rawFace = geometry.rawRect(fromVision: face)
            let rawEyes = geometry.rawRect(fromVision: eyes)
            XCTAssertTrue(rawFace.contains(rawEyes))
            let restored = geometry.visionRect(fromRaw: rawEyes)
            XCTAssertEqual(restored.midX, eyes.midX, accuracy: 0.00001)
            XCTAssertEqual(restored.midY, eyes.midY, accuracy: 0.00001)
        }
    }
}
