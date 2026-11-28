import CoreGraphics

/// Empty frames must not finish acquisition: the subject can enter later.
/// Once acquired, subsequent detections are handled by the locked tracker.
struct SelfieAcquisition {
    private(set) var enabled = false
    private(set) var acquired = false

    mutating func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        acquired = false
    }

    mutating func firstFace(in faces: [CGRect]) -> CGRect? {
        guard enabled, !acquired, let face = faces.first else { return nil }
        acquired = true
        return face
    }

    /// Brief occlusions retain the local tracker. A prolonged loss rearms
    /// acquisition across the entire image, including the opposite edge.
    mutating func trackingLost() {
        guard enabled else { return }
        acquired = false
    }
}
