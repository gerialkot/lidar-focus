import XCTest
@testable import LiDARFocus

final class FocusMotionTests: XCTestCase {
    func testOrdinaryFocusCorrectionReachesNinetyPercentWithinTwoTenths() {
        var motion = FocusMotion()
        _ = motion.next(target: 5000, range: 0...16383, time: 0)
        for i in 1...6 { _ = motion.next(target: 7000, range: 0...16383, time: Double(i) / 30) }
        XCTAssertGreaterThanOrEqual(motion.position!, 6800)
        XCTAssertLessThanOrEqual(motion.position!, 7000)
    }

    func testUnknownPositionStartsOnlyAtExplicitTarget() {
        var motion = FocusMotion()
        XCTAssertNil(motion.position)
        XCTAssertEqual(motion.next(target: 4200, range: 0...16383, time: 0), 4200)
        XCTAssertTrue(motion.settled(at: 4200))
    }

    func testPullEasesInAndOutWithoutOvershootAndFinishesExactly() {
        var motion = FocusMotion()
        _ = motion.next(target: 1000, range: 0...16383, time: 0)
        var values = [1000]
        for frame in 1...180 {
            values.append(motion.next(target: 15000, range: 0...16383, time: Double(frame) / 30))
        }
        let steps = zip(values.dropFirst(), values).map { $0.0 - $0.1 }
        XCTAssertTrue(values.allSatisfy { (1000...15000).contains($0) })
        XCTAssertTrue(steps.allSatisfy { $0 >= 0 && $0 <= 1093 })
        XCTAssertLessThan(steps[0], steps.max()!)
        XCTAssertLessThan(steps[steps.count - 1], steps.max()!)
        XCTAssertEqual(values.last, 15000)
        XCTAssertTrue(motion.settled(at: 15000))
    }

    func testRetargetingUsesLatestTargetWithoutReplayingOldPath() {
        var motion = FocusMotion()
        _ = motion.next(target: 2000, range: 1000...12000, time: 0)
        for i in 1...8 { _ = motion.next(target: 12000, range: 1000...12000, time: Double(i) / 30) }
        let before = motion.position!
        let after = motion.next(target: 1000, range: 1000...12000, time: 9 / 30.0)
        XCTAssertLessThan(abs(Double(after) - before), 734)
        for i in 10...180 { _ = motion.next(target: 1000, range: 1000...12000, time: Double(i) / 30) }
        XCTAssertTrue(motion.settled(at: 1000))
    }

    func testRunLoopStallCannotCreateCatchupJumpAndResetDropsHistory() {
        var motion = FocusMotion()
        _ = motion.next(target: 0, range: 0...16383, time: 0)
        let value = motion.next(target: 16383, range: 0...16383, time: 20)
        XCTAssertLessThan(value, 1700)
        motion.reset()
        XCTAssertNil(motion.position)
        XCTAssertEqual(motion.velocity, 0)
        XCTAssertEqual(motion.next(target: 8000, range: 0...16383, time: 21), 8000)
    }

    func testManualSingleTickPrecisionAndChangedLimits() {
        var motion = FocusMotion()
        _ = motion.next(target: 8000, range: 0...16383, time: 0)
        for i in 1...90 { _ = motion.next(target: 8001, range: 0...16383, time: Double(i) / 30) }
        XCTAssertTrue(motion.settled(at: 8001))
        XCTAssertEqual(motion.next(target: 9000, range: 2000...5000, time: 4), 5000)
    }
}
