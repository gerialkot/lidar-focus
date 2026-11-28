import XCTest
@testable import LiDARFocus

final class ProfileRecoveryTests: XCTestCase {
    private func withStore(_ body: (ProfileStore, UserDefaults) throws -> Void) rethrows {
        let name = "ProfileRecoveryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try body(ProfileStore(defaults: defaults), defaults)
    }

    private func populate(_ store: ProfileStore) -> LensProfile {
        store.updateActive {
            $0.changeMotor(to: .pdmovie)
            $0.name = "Saját objektív"
            $0.minUs = 1200
            $0.maxUs = 14500
            $0.points = [CalPoint(distance: 0.8, us: 1400), CalPoint(distance: 4, us: 13900)]
        }
        return store.active
    }

    func testClearedCalibrationCanBeRestoredAfterRelaunch() {
        withStore { store, defaults in
            let original = populate(store)
            store.updateActive { $0.points.removeAll() }
            let reopened = ProfileStore(defaults: defaults)
            XCTAssertTrue(reopened.active.points.isEmpty)
            XCTAssertEqual(reopened.recoveryProfiles, [original])
            reopened.restoreRecovery(original.id)
            XCTAssertEqual(reopened.active, original)
            XCTAssertEqual(ProfileStore(defaults: defaults).active, original)
        }
    }

    func testMotorChangeAndProfileDeletionKeepOriginalSnapshot() {
        withStore { store, defaults in
            let original = populate(store)
            store.updateActive { $0.changeMotor(to: .esp32) }
            XCTAssertEqual(store.recoveryProfiles, [original])
            store.delete(original.id)
            let reopened = ProfileStore(defaults: defaults)
            reopened.restoreRecovery(original.id)
            XCTAssertEqual(reopened.active, original)
        }
    }

    func testPartialClearCannotOverwriteCompleteRecoveryCopy() {
        withStore { store, _ in
            _ = populate(store)
            store.updateActive { $0.points.append(CalPoint(distance: 2, us: 8000)) }
            let original = store.active
            store.updateActive { $0.points.removeLast() }
            store.updateActive { $0.points.removeLast() }
            store.updateActive { $0.points.removeAll() }
            XCTAssertEqual(store.recoveryProfiles, [original])
            store.restoreRecovery(original.id)
            XCTAssertEqual(store.active, original)
        }
    }

    func testAddingPointsAndRenamingPreserveEveryPointOnDisk() {
        withStore { store, defaults in
            _ = populate(store)
            store.updateActive { $0.points.append(CalPoint(distance: 2, us: 8000)); $0.name = "Átnevezett" }
            let reopened = ProfileStore(defaults: defaults)
            XCTAssertEqual(reopened.active, store.active)
            XCTAssertEqual(reopened.active.points.count, 3)
            XCTAssertTrue(reopened.recoveryProfiles.isEmpty)
        }
    }
}
