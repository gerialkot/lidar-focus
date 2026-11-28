import Foundation
import Combine

/// Egy kalibrációs pont: ezen a távolságon ennél a szervóértéknél éles a kép.
struct CalPoint: Codable, Identifiable, Equatable {
    var id = UUID()
    var distance: Float   // méter
    var us: Int           // motorcélérték; a régi tárolási kulcs a kompatibilitás miatt marad
}

/// Lencseprofil: objektívenként saját kalibráció és szervóhatárok.
struct LensProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var motor: MotorKind = .esp32
    var minUs: Int = 600
    var maxUs: Int = 2400
    var points: [CalPoint] = []

    init(name: String, motor: MotorKind = .esp32) {
        self.name = name
        self.motor = motor
        minUs = motor.defaultRange.lowerBound
        maxUs = motor.defaultRange.upperBound
    }

    mutating func changeMotor(to motor: MotorKind) {
        guard self.motor != motor else { return }
        self.motor = motor
        minUs = motor.defaultRange.lowerBound
        maxUs = motor.defaultRange.upperBound
        points.removeAll()
    }

    var isCalibrated: Bool { points.count >= 2 }

    /// Távolság -> szervó µs. Az élességskála kb. az 1/távolsággal arányos, ezért 1/d szerint interpolál.
    func us(for d: Float) -> Int? {
        guard isCalibrated, d > 0 else { return nil }
        let p = points.sorted { 1 / $0.distance < 1 / $1.distance }
        let x = 1 / d
        var result: Int
        if x <= 1 / p[0].distance {
            result = p[0].us
        } else if x >= 1 / p[p.count - 1].distance {
            result = p[p.count - 1].us
        } else {
            result = p[0].us
            for i in 0..<(p.count - 1) {
                let a = p[i], b = p[i + 1]
                let xa = 1 / a.distance, xb = 1 / b.distance
                if x >= xa && x <= xb {
                    if xb - xa < 1e-6 { result = a.us; break }
                    let t = (x - xa) / (xb - xa)
                    result = Int((Float(a.us) + t * Float(b.us - a.us)).rounded())
                    break
                }
            }
        }
        return min(max(result, minUs), maxUs)
    }
}

extension LensProfile {
    private enum CodingKeys: String, CodingKey { case id, name, motor, minUs, maxUs, points }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        // Profiles written before PDMOVIE support contain ESP32 pulse widths.
        motor = try values.decodeIfPresent(MotorKind.self, forKey: .motor) ?? .esp32
        minUs = try values.decode(Int.self, forKey: .minUs)
        maxUs = try values.decode(Int.self, forKey: .maxUs)
        points = try values.decode([CalPoint].self, forKey: .points)
        let range = motor.allowedRange
        minUs = min(max(minUs, range.lowerBound), range.upperBound - 1)
        maxUs = min(max(maxUs, minUs + 1), range.upperBound)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(motor, forKey: .motor)
        try values.encode(minUs, forKey: .minUs)
        try values.encode(maxUs, forKey: .maxUs)
        try values.encode(points, forKey: .points)
    }
}

/// Lencseprofilok tárolása (UserDefaults), aktív profil kezelése.
final class ProfileStore: ObservableObject {
    @Published var profiles: [LensProfile] {
        didSet { archiveRemovedPoints(from: oldValue); save() }
    }
    @Published private(set) var recoveryProfiles: [LensProfile] = []
    @Published var activeID: UUID {
        didSet {
            // Sosem mutathat törölt profilra (ez okozta a "szellem" profilt és a rossz helyre mentett pontokat)
            if !profiles.contains(where: { $0.id == activeID }) { activeID = profiles[0].id; return }
            defaults.set(activeID.uuidString, forKey: activeKey)
        }
    }

    private let key = "lens.profiles"
    private let activeKey = "lens.active"
    private let recoveryKey = "lens.profileRecovery"
    private let defaults: UserDefaults
    private var restoring = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var loaded: [LensProfile] = []
        if let data = defaults.data(forKey: key),
           let p = try? JSONDecoder().decode([LensProfile].self, from: data) {
            loaded = p
        }
        if loaded.isEmpty {
            // Az előző verzió kalibrációjának átvétele
            var first = LensProfile(name: "Alap objektív")
            if let data = defaults.data(forKey: "calibration.points"),
               let pts = try? JSONDecoder().decode([CalPoint].self, from: data) {
                first = LensProfile(name: "Alap objektív", motor: .esp32)
                first.points = pts
            }
            loaded = [first]
        }
        defaults.removeObject(forKey: "calibration.points")   // régi kalibráció csak egyszer jöjjön át
        let savedID = defaults.string(forKey: activeKey).flatMap(UUID.init(uuidString:))
        profiles = loaded
        activeID = loaded.first(where: { $0.id == savedID })?.id ?? loaded[0].id
        if let data = defaults.data(forKey: recoveryKey),
           let saved = try? JSONDecoder().decode([LensProfile].self, from: data) {
            recoveryProfiles = saved
        }
        save()
    }

    var active: LensProfile {
        profiles.first { $0.id == activeID } ?? profiles[0]
    }

    func updateActive(_ change: (inout LensProfile) -> Void) {
        update(activeID, change)
    }

    /// Mindig a megadott azonosítójú profilt módosítja, sosem egy másikat.
    func update(_ id: UUID, _ change: (inout LensProfile) -> Void) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        var p = profiles[i]
        change(&p)
        profiles[i] = p
    }

    func add(name: String) {
        let p = LensProfile(name: name)
        profiles.append(p)
        activeID = p.id
    }

    /// Törlés. Az utolsó profil helyett egy üres, új profil jön létre, így a törlés mindig tényleges.
    func delete(_ id: UUID) {
        var list = profiles.filter { $0.id != id }
        if list.isEmpty { list = [LensProfile(name: "Alap objektív")] }
        profiles = list
        if !list.contains(where: { $0.id == activeID }) { activeID = list[0].id }
    }

    /// Preserve the pre-edit profile whenever an existing point is removed or
    /// replaced. Adding points or renaming a profile cannot replace this copy.
    private func archiveRemovedPoints(from previous: [LensProfile]) {
        guard !restoring else { return }
        for old in previous where !old.points.isEmpty {
            let remaining = profiles.first(where: { $0.id == old.id })?.points ?? []
            guard old.points.contains(where: { !remaining.contains($0) }) else { continue }
            if let existing = recoveryProfiles.first(where: { $0.id == old.id }) {
                if existing.isCalibrated && !old.isCalibrated { continue }
                // Repeated row deletions must retain the original full set,
                // rather than shrinking its copy one point at a time.
                if old.points.allSatisfy({ existing.points.contains($0) }) { continue }
            }
            recoveryProfiles.removeAll { $0.id == old.id }
            recoveryProfiles.insert(old, at: 0)
        }
        if let data = try? JSONEncoder().encode(recoveryProfiles) {
            defaults.set(data, forKey: recoveryKey)
        }
    }

    func restoreRecovery(_ id: UUID) {
        guard let saved = recoveryProfiles.first(where: { $0.id == id }) else { return }
        restoring = true
        defer { restoring = false }
        if let index = profiles.firstIndex(where: { $0.id == id }) { profiles[index] = saved }
        else { profiles.append(saved) }
        activeID = id
    }

    private func save() {
        if let d = try? JSONEncoder().encode(profiles) {
            defaults.set(d, forKey: key)
        }
    }
}

/// One Euro szűrő: álló célpontnál erősen simít, gyors mozgásnál alig késik.
struct OneEuroFilter {
    private let minCutoff: Double
    private let beta: Double
    private let dCutoff: Double
    private var x: Double?
    private var dx: Double = 0
    private var t: Double?

    init(minCutoff: Double, beta: Double, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    mutating func reset() {
        x = nil
        t = nil
        dx = 0
    }

    mutating func filter(_ value: Double, time: Double) -> Double {
        guard let px = x, let pt = t, time > pt else {
            x = value
            t = time
            return value
        }
        let dt = time - pt
        let ad = alpha(dCutoff, dt)
        dx = ad * ((value - px) / dt) + (1 - ad) * dx
        let a = alpha(minCutoff + beta * abs(dx), dt)
        let nx = a * value + (1 - a) * px
        x = nx
        t = time
        return nx
    }

    private func alpha(_ cutoff: Double, _ dt: Double) -> Double {
        let tau = 1 / (2 * Double.pi * cutoff)
        return 1 / (1 + tau / dt)
    }
}
