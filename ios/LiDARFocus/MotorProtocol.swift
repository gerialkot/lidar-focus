import Foundation

enum MotorKind: String, Codable, CaseIterable, Identifiable {
    case pdmovie, esp32

    var id: String { rawValue }
    var name: String { self == .pdmovie ? "PDMOVIE" : "ESP32" }
    var unit: String { self == .pdmovie ? "lépés" : "µs" }
    var defaultRange: ClosedRange<Int> { self == .pdmovie ? 0...16383 : 600...2400 }
    var allowedRange: ClosedRange<Int> { self == .pdmovie ? 0...16383 : 500...2500 }
    var midpoint: Int { (defaultRange.lowerBound + defaultRange.upperBound + 1) / 2 }

    func positionPacket(_ value: Int) -> Data {
        let clamped = min(max(value, allowedRange.lowerBound), allowedRange.upperBound)
        return self == .pdmovie ? PDMovieProtocol.position(clamped) : Data(String(clamped).utf8)
    }
}

/// The same MOTOR SMART commands verified with the local controller.
/// These encode targets; no physical position feedback is assumed.
enum PDMovieProtocol {
    static let initialization: [Data] = ["@00070\n", "@13F04\n", "@83F0D\n"]
        .flatMap { command in Array(repeating: Data(command.utf8), count: 3) }
    static let calibration = Data("@0FF70\n".utf8)

    static func position(_ value: Int) -> Data {
        let value = min(max(value, 0), 16383)
        let body = String(format: "@100%02X%02X", value & 0xFF, (value >> 8) & 0xFF)
        let checksum = body.utf8.reduce(UInt8(0), ^)
        return Data((body + String(format: "%02X\n", Int(checksum))).utf8)
    }
}
