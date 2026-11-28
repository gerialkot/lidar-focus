import CoreGraphics

/// All inputs and output use oriented Vision coordinates (bottom-left origin).
enum HeadFocusRegion {
    static func eyes(in face: CGRect, landmarks: [CGPoint]) -> CGRect {
        let region: CGRect
        if !landmarks.isEmpty {
            let points = landmarks.map { CGPoint(x: face.minX + $0.x * face.width,
                                                y: face.minY + $0.y * face.height) }
            let xs = points.map(\.x), ys = points.map(\.y)
            region = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                .insetBy(dx: -face.width * 0.10, dy: -face.height * 0.08)
        } else {
            // Face detected but eyes obscured: use the upper face, never torso.
            region = CGRect(x: face.minX + face.width * 0.15, y: face.minY + face.height * 0.55,
                            width: face.width * 0.70, height: face.height * 0.25)
        }
        return region.intersection(face).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}
