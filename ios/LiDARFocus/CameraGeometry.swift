import UIKit
import ImageIO

/// ARKit sensor pixels use a landscape, top-left origin; Vision boxes use the
/// oriented image with a bottom-left origin. UIKit interface orientation is
/// opposite to UIDeviceOrientation for the two landscape cases.
struct CameraGeometry {
    let interfaceOrientation: UIInterfaceOrientation

    var visionOrientation: CGImagePropertyOrientation {
        switch interfaceOrientation {
        case .landscapeRight: return .up
        case .landscapeLeft: return .down
        case .portraitUpsideDown: return .left
        default: return .right
        }
    }

    private var visionToRaw: CGAffineTransform {
        switch visionOrientation {
        case .up: return CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1)
        case .down: return CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 1, ty: 0)
        case .left: return CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        default: return CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 1, ty: 1)
        }
    }

    func rawRect(fromVision rect: CGRect) -> CGRect { rect.applying(visionToRaw).standardized }
    func visionRect(fromRaw rect: CGRect) -> CGRect { rect.applying(visionToRaw.inverted()).standardized }
}
