import XCTest
@testable import LiDARFocus

final class SelfieAcquisitionTests: XCTestCase {
    func testWaitsThroughEmptyFramesUntilSubjectEnters() {
        var acquisition = SelfieAcquisition()
        acquisition.setEnabled(true)
        for _ in 0..<300 { XCTAssertNil(acquisition.firstFace(in: [])) }
        let face = CGRect(x: 0.2, y: 0.3, width: 0.1, height: 0.2)
        XCTAssertEqual(acquisition.firstFace(in: [face]), face)
    }

    func testLaterFacesDoNotReplaceTheAcquiredSubject() {
        var acquisition = SelfieAcquisition()
        acquisition.setEnabled(true)
        let first = CGRect(x: 0.1, y: 0.2, width: 0.15, height: 0.2)
        let later = CGRect(x: 0.6, y: 0.2, width: 0.15, height: 0.2)
        XCTAssertEqual(acquisition.firstFace(in: [first, later]), first)
        XCTAssertNil(acquisition.firstFace(in: []))
        XCTAssertNil(acquisition.firstFace(in: [later]))
    }

    func testSwitchingOffAndBackOnStartsNewAcquisition() {
        var acquisition = SelfieAcquisition()
        let face = CGRect(x: 0.2, y: 0.3, width: 0.1, height: 0.2)
        XCTAssertNil(acquisition.firstFace(in: [face]))
        acquisition.setEnabled(true)
        XCTAssertEqual(acquisition.firstFace(in: [face]), face)
        acquisition.setEnabled(false)
        XCTAssertNil(acquisition.firstFace(in: [face]))
        acquisition.setEnabled(true)
        XCTAssertEqual(acquisition.firstFace(in: [face]), face)
    }
}
