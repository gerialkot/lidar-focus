import XCTest
@testable import LiDARFocus

final class MotorTests: XCTestCase {
    func testVersion07SavedProfilesAndActiveSelectionSurviveRepeatedLaunches() throws {
        let defaults = UserDefaults.standard
        let keys = ["lens.profiles", "lens.active", "calibration.points"]
        let original = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, original) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        let saved = Data("""
        [{"id":"D6A9702E-20AD-4C83-BF70-671C7D20C811","name":"Mentett SMART",
          "motor":"pdmovie","minUs":1200,"maxUs":14500,"points":[
          {"id":"10000000-0000-0000-0000-000000000001","distance":0.75,"us":1400},
          {"id":"10000000-0000-0000-0000-000000000002","distance":4,"us":13900}]},
         {"id":"D6A9702E-20AD-4C83-BF70-671C7D20C812","name":"Másik objektív",
          "motor":"esp32","minUs":700,"maxUs":2300,"points":[]}]
        """.utf8)
        let expected = try JSONDecoder().decode([LensProfile].self, from: saved)
        defaults.set(saved, forKey: "lens.profiles")
        defaults.set(expected[0].id.uuidString, forKey: "lens.active")
        for _ in 0..<3 {
            let store = ProfileStore()
            XCTAssertEqual(store.profiles, expected)
            XCTAssertEqual(store.activeID, expected[0].id)
            XCTAssertEqual(store.active, expected[0])
        }
    }

    func testSMARTPacketsMatchWorkingController() {
        let fixtures: [(Int, String)] = [
            (0, "@100000071\n"),
            (3000, "@100B80B79\n"),
            (3600, "@100100E05\n"),
            (4200, "@10068107E\n"),
            (16383, "@100FF3F04\n")
        ]
        for (value, expected) in fixtures {
            XCTAssertEqual(PDMovieProtocol.position(value), Data(expected.utf8), "Target \(value)")
        }
        XCTAssertEqual(PDMovieProtocol.position(-1), PDMovieProtocol.position(0))
        XCTAssertEqual(PDMovieProtocol.position(65535), PDMovieProtocol.position(16383))
        XCTAssertEqual(PDMovieProtocol.initialization, ["@00070\n", "@00070\n", "@00070\n",
                                                       "@13F04\n", "@13F04\n", "@13F04\n",
                                                       "@83F0D\n", "@83F0D\n", "@83F0D\n"].map { Data($0.utf8) })
        XCTAssertEqual(PDMovieProtocol.calibration, Data("@0FF70\n".utf8))
    }

    func testESP32KeepsDecimalPulseWidthProtocol() {
        XCTAssertEqual(MotorKind.esp32.positionPacket(1500), Data("1500".utf8))
        let profile = LensProfile(name: "ESP32")
        XCTAssertEqual(profile.motor, .esp32)
        XCTAssertEqual(profile.minUs, 600)
        XCTAssertEqual(profile.maxUs, 2400)
    }

    func testOldProfileLoadsAsESP32WithoutLosingCalibration() throws {
        let data = Data("""
        {"id":"D6A9702E-20AD-4C83-BF70-671C7D20C811","name":"Régi objektív",
         "minUs":700,"maxUs":2300,"points":[
         {"id":"10000000-0000-0000-0000-000000000001","distance":1,"us":1000},
         {"id":"10000000-0000-0000-0000-000000000002","distance":3,"us":2000}]}
        """.utf8)
        let profile = try JSONDecoder().decode(LensProfile.self, from: data)
        XCTAssertEqual(profile.motor, .esp32)
        XCTAssertEqual(profile.minUs, 700)
        XCTAssertEqual(profile.maxUs, 2300)
        XCTAssertEqual(profile.points.map(\.us), [1000, 2000])
        XCTAssertEqual(profile.us(for: 1.5), 1500)
        XCTAssertEqual(try JSONDecoder().decode(LensProfile.self, from: JSONEncoder().encode(profile)), profile)
    }

    func testSMARTUsesSameDistanceCalibrationAndPersistsItsMotorType() throws {
        var profile = LensProfile(name: "SMART", motor: .pdmovie)
        XCTAssertEqual(profile.minUs, 0)
        XCTAssertEqual(profile.maxUs, 16383)
        profile.points = [CalPoint(distance: 1, us: 1000), CalPoint(distance: 3, us: 15000)]
        XCTAssertEqual(profile.us(for: 1.5), 8000)
        XCTAssertEqual(profile.us(for: 0.5), 1000)
        XCTAssertEqual(profile.us(for: 10), 15000)
        let decoded = try JSONDecoder().decode(LensProfile.self, from: JSONEncoder().encode(profile))
        XCTAssertEqual(decoded, profile)
        profile.changeMotor(to: .esp32)
        XCTAssertTrue(profile.points.isEmpty)
        XCTAssertEqual(profile.minUs, 600)
        XCTAssertEqual(profile.maxUs, 2400)
    }
}
