import ARKit
import Vision
import UIKit
import Combine

enum TargetKind { case person, object, face }
enum TrackState: Equatable { case idle, tracking, searching }

/// ARKit + LiDAR + Vision.
/// - Ember: minden képkockán emberkeresés (Vision), a kijelölt személyt helyzet alapján azonosítja újra.
///   Távolság: szemvonal/felső arc; arc nélkül tartja a fókuszt, nem vált a törzsre.
/// - Tárgy: Vision tárgykövető.
/// Koordináták: "nyers" = a kamera fekvő képe, normalizált 0..1, bal felső origó.
///              "nézet" = a képernyő, normalizált 0..1, bal felső origó.
final class FocusEngine: NSObject, ObservableObject, ARSessionDelegate {
    let session = ARSession()

    @Published var targetView: CGRect?
    @Published var faceView: CGRect?
    @Published var peopleView: [CGRect] = []
    @Published var kind: TargetKind = .person
    @Published var state: TrackState = .idle
    @Published var distance: Float?
    @Published private(set) var selfieMode = false

    private let queue = DispatchQueue(label: "focus.engine", qos: .userInteractive)
    /// Az ARKit ide adja a képkockákat; a feldolgozás a `queue`-n fut. Ha az még foglalt, a képkocka eldobódik:
    /// az Apple szerint ha a delegate túl sok ARFrame-et tart meg, a kamera leáll (ettől akadt az app).
    private let deliveryQueue = DispatchQueue(label: "focus.delivery", qos: .userInteractive)
    private let busyLock = NSLock()
    private var busy = false
    /// Követőnként új kezelő: a Vision típusonként korlátozott számú követőt enged, a régiek így felszabadulnak.
    private var sequenceHandler = VNSequenceRequestHandler()
    private let humanRequest: VNDetectHumanRectanglesRequest = {
        let r = VNDetectHumanRectanglesRequest()
        r.upperBodyOnly = false
        return r
    }()
    private let faceRequest = VNDetectFaceLandmarksRequest()
    private var trackRequest: VNTrackObjectRequest?

    private var semantics: ARConfiguration.FrameSemantics = []
    private enum Pending { case tap(CGPoint), box(CGRect) }
    private var viewSize: CGSize = .zero
    private var cameraGeometry = CameraGeometry(interfaceOrientation: .portrait)
    private var selfieAcquisition = SelfieAcquisition()
    private var pending: Pending?
    private var targetKind: TargetKind = .person
    private var targetRect: CGRect?
    private var faceRect: CGRect?
    private var humans: [CGRect] = []
    private var faces: [CGRect] = []
    private var eyeRegions: [CGRect] = []
    private var active = false
    private var missed = 0
    private var frameCount = 0
    private var filter = OneEuroFilter(minCutoff: 0.8, beta: 0.6)
    private var filtered: Float?

    // MARK: - Indítás

    func start() {
        guard ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) else { return }
        var sem: ARConfiguration.FrameSemantics = [.sceneDepth]
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) { sem.insert(.smoothedSceneDepth) }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) { sem.insert(.personSegmentationWithDepth) }
        session.delegate = self
        session.delegateQueue = deliveryQueue
        queue.async {
            self.semantics = sem
            self.runConfig()
        }
    }

    private func runConfig() {
        let config = ARWorldTrackingConfiguration()
        config.frameSemantics = semantics
        session.run(config)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        // Ha a személyszegmentálás a mélységgel együtt nem fut, nélküle indítjuk újra
        queue.async {
            if self.semantics.contains(.personSegmentationWithDepth) {
                self.semantics.remove(.personSegmentationWithDepth)
                self.runConfig()
            }
        }
    }

    // MARK: - Vezérlés

    func updateViewport(size: CGSize, orientation: UIInterfaceOrientation) {
        guard size.width > 0, size.height > 0, orientation != .unknown else { return }
        queue.async {
            self.viewSize = size
            guard self.cameraGeometry.interfaceOrientation != orientation else { return }
            self.cameraGeometry = CameraGeometry(interfaceOrientation: orientation)
            self.pending = nil
            self.humans = []
            self.faces = []
            self.eyeRegions = []
            // Tracker observations are expressed in the oriented Vision image.
            // Recreate the tracker from its sensor-space region after rotation.
            if self.active, self.targetKind != .person, let rect = self.targetRect {
                self.makeTracker(rect)
            } else { self.releaseTracker() }
        }
    }

    func tap(at point: CGPoint, viewSize size: CGSize) {
        selfieMode = false
        let norm = CGPoint(x: point.x / size.width, y: point.y / size.height)
        queue.async {
            self.selfieAcquisition.setEnabled(false)
            self.viewSize = size
            self.pending = .tap(norm)
        }
    }

    /// Kézzel húzott keret (képernyő pontokban).
    func select(box r: CGRect, viewSize size: CGSize) {
        selfieMode = false
        let norm = CGRect(x: r.minX / size.width, y: r.minY / size.height,
                          width: r.width / size.width, height: r.height / size.height)
        queue.async {
            self.selfieAcquisition.setEnabled(false)
            self.viewSize = size
            self.pending = .box(norm)
        }
    }

    func clear() {
        selfieMode = false
        queue.async {
            self.selfieAcquisition.setEnabled(false)
            self.resetTracking()
        }
    }

    func setSelfieMode(_ enabled: Bool) {
        selfieMode = enabled
        queue.async {
            self.selfieAcquisition.setEnabled(enabled)
            self.resetTracking()
        }
    }

    private func resetTracking() {
        active = false
        pending = nil
        missed = 0
        releaseTracker()
        targetRect = nil
        faceRect = nil
        filter.reset()
        filtered = nil
        DispatchQueue.main.async {
            self.targetView = nil
            self.faceView = nil
            self.distance = nil
            self.state = .idle
        }
    }

    // MARK: - Képkockánként (a saját sorunkon)

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        busyLock.lock()
        if busy { busyLock.unlock(); return }   // még dolgozunk az előzőn: ezt eldobjuk
        busy = true
        busyLock.unlock()
        queue.async {
            self.process(frame)
            self.busyLock.lock(); self.busy = false; self.busyLock.unlock()
        }
    }

    private func process(_ frame: ARFrame) {
        guard viewSize != .zero else { return }
        frameCount += 1
        let toView = frame.displayTransform(for: cameraGeometry.interfaceOrientation, viewportSize: viewSize)
        let runDetect = frameCount % 2 == 0 || pending != nil

        // 1) Ember- és arckeresés (30 Hz)
        if runDetect {
            let handler = VNImageRequestHandler(cvPixelBuffer: frame.capturedImage, orientation: cameraGeometry.visionOrientation)
            let detected = (try? handler.perform([humanRequest, faceRequest])) != nil
            if detected {
            humans = (humanRequest.results ?? []).filter { $0.confidence > 0.4 }.map { cameraGeometry.rawRect(fromVision: $0.boundingBox) }
            faces = (faceRequest.results ?? []).map { cameraGeometry.rawRect(fromVision: $0.boundingBox) }
            eyeRegions = (faceRequest.results ?? []).map { face in
                let eyes = (face.landmarks?.leftEye?.normalizedPoints ?? [])
                    + (face.landmarks?.rightEye?.normalizedPoints ?? [])
                return cameraGeometry.rawRect(fromVision: HeadFocusRegion.eyes(in: face.boundingBox, landmarks: eyes))
            }
            } else {
                humans = []
                faces = []
                eyeRegions = []
            }
        }

        // 2) Új kijelölés
        if let p = pending {
            pending = nil
            let inv = toView.inverted()
            switch p {
            case .tap(let pt): select(at: pt.applying(inv), frame: frame)
            case .box(let r): startObject(r.applying(inv).standardized.intersection(unitRect), frame: frame)
            }
        }

        if runDetect, let face = selfieAcquisition.firstFace(in: faces) {
            targetKind = .face
            targetRect = face
            faceRect = face
            active = true
            missed = 0
            filter.reset()
            filtered = nil
            makeTracker(face)
        }

        // 3) Célpont frissítése
        if active, let last = targetRect, runDetect {
            switch targetKind {
            case .face:
                var predicted = last
                var tracked = false
                if let req = trackRequest,
                   (try? sequenceHandler.perform([req], on: frame.capturedImage, orientation: cameraGeometry.visionOrientation)) != nil,
                   let observation = req.results?.first as? VNDetectedObjectObservation, observation.confidence > 0.3 {
                    predicted = cameraGeometry.rawRect(fromVision: observation.boundingBox)
                    req.inputObservation = observation
                    tracked = true
                }
                if let match = bestMatch(for: predicted, in: faces, allowWideSearch: false) {
                    targetRect = match
                    faceRect = match
                    missed = 0
                    // Keep the tracker's observation identity between frames;
                    // creating a new one every detection can restart tracking.
                    if !tracked || (frameCount % 30 == 0 && iou(predicted, match) < 0.5) { makeTracker(match) }
                } else {
                    targetRect = predicted
                    faceRect = nil
                    missed += 1
                    if missed >= 15, selfieAcquisition.enabled {
                        selfieAcquisition.trackingLost()
                        releaseTracker()
                    }
                }
            case .person:
                if let match = bestMatch(for: last, in: humans) {
                    targetRect = lerp(last, match, 0.6)
                    missed = 0
                    faceRect = faces
                        .filter { match.contains(CGPoint(x: $0.midX, y: $0.midY)) }
                        .max { area($0) < area($1) }
                } else {
                    missed += 1
                    faceRect = nil
                }
            case .object:
                var ok = false
                if let req = trackRequest,
                   (try? sequenceHandler.perform([req], on: frame.capturedImage, orientation: cameraGeometry.visionOrientation)) != nil,
                   let obs = req.results?.first as? VNDetectedObjectObservation, obs.confidence > 0.3 {
                    req.inputObservation = obs
                    targetRect = cameraGeometry.rawRect(fromVision: obs.boundingBox)
                    ok = true
                }
                if ok {
                    missed = 0
                    // A képkövető lassan elcsúszhat: fél másodpercenként a LiDAR mélységfolt alapján igazítjuk
                    if frameCount % 30 == 0 { refineObject(frame: frame, reinitOnly: false) }
                } else {
                    missed += 1
                    // Elveszett: az utolsó helyen, azonos távolságban keressük újra
                    if missed % 8 == 0 { refineObject(frame: frame, reinitOnly: true) }
                }
            }
        }

        // 4) Távolság (60 Hz) – csak ha a célpont látszik
        if active, missed == 0, let r = targetRect {
            var d: Float?
            if targetKind == .face || targetKind == .person {
                // Only fresh, confirmed head/eye detections may drive human focus.
                // A missing/invalid head measurement holds the lens, without a
                // fallback to chest, hands or the background.
                if runDetect, let face = faceRect,
                   let index = faces.firstIndex(of: face), eyeRegions.indices.contains(index) {
                    d = sampleDepth(eyeRegions[index], shrink: 0, useMask: false, percentile: 0.5, frame: frame)
                }
            } else {
                // Csak a tárgy mélységéhez közeli pontok számítanak, a mögötte lévő háttér nem húzza el
                d = sampleDepth(r, shrink: 0.4, useMask: false, percentile: filtered == nil ? 0.3 : 0.5,
                                near: filtered, frame: frame)
                    ?? sampleDepth(r, shrink: 0.5, useMask: false, percentile: 0.3, frame: frame)
            }
            if let d {
                filtered = Float(filter.filter(Double(d), time: frame.timestamp))
            }
        }

        // 5) Közzététel a felületnek
        let tView = active ? targetRect?.applying(toView) : nil
        let fView = active ? faceRect?.applying(toView) : nil
        let pView = humans.map { $0.applying(toView) }
        let humanHeadMissing = targetKind != .object && (missed > 0 || faceRect == nil)
        let st: TrackState = !active ? .idle : (missed > 6 || humanHeadMissing ? .searching : .tracking)
        let k = targetKind
        let dist = active && !humanHeadMissing ? filtered : nil
        DispatchQueue.main.async {
            self.targetView = tView
            self.faceView = fView
            self.peopleView = pView
            self.state = st
            self.kind = k
            self.distance = dist
        }
    }

    /// Bökés: ha ténylegesen emberre (az ARKit emberpixelére) bökött, az embert követi;
    /// különben a bökött pont körüli, azonos távolságú LiDAR foltot jelöli ki tárgyként.
    private func select(at p: CGPoint, frame: ARFrame) {
        let human = humans.filter { $0.contains(p) }.min { area($0) < area($1) }
        if let h = human, isPersonPixel(p, frame: frame) ?? true {
            targetKind = .person
            targetRect = h
            releaseTracker()
            faceRect = nil
            active = true
            missed = 0
            filter.reset()
            filtered = nil
            return
        }
        let half: CGFloat = 0.07
        let r = depthRegion(at: p, frame: frame)?.rect
            ?? CGRect(x: p.x - half, y: p.y - half, width: half * 2, height: half * 2).intersection(unitRect)
        startObject(r, frame: frame)
    }

    private func startObject(_ r: CGRect, frame: ARFrame) {
        guard !r.isNull, r.width > 0.01, r.height > 0.01 else { return }
        targetKind = .object
        targetRect = r
        makeTracker(r)
        faceRect = nil
        active = true
        missed = 0
        filter.reset()
        filtered = nil
    }

    private func makeTracker(_ r: CGRect) {
        releaseTracker()
        let req = VNTrackObjectRequest(detectedObjectObservation:
            VNDetectedObjectObservation(boundingBox: cameraGeometry.visionRect(fromRaw: minSize(r))))
        req.trackingLevel = .accurate
        trackRequest = req
    }

    /// A régi követő lezárása (isLastFrame) és új kezelő, hogy ne fogyjon el a Vision követőkerete.
    private func releaseTracker() {
        trackRequest?.isLastFrame = true
        trackRequest = nil
        sequenceHandler = VNSequenceRequestHandler()
    }

    /// Túl kicsi keretre a Vision követő belső hibát dob (Code=9), ezért legalább 6%-os oldal.
    private func minSize(_ r: CGRect) -> CGRect {
        let s: CGFloat = 0.06
        let w = max(r.width, s), h = max(r.height, s)
        return CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h).intersection(unitRect)
    }

    /// LiDAR-alapú igazítás/újrakeresés: a keret közepén lévő, az eddigi távolsághoz illő mélységfolt.
    private func refineObject(frame: ARFrame, reinitOnly: Bool) {
        guard let last = targetRect, let ref = filtered,
              let reg = depthRegion(at: CGPoint(x: last.midX, y: last.midY), frame: frame),
              abs(reg.depth - ref) < max(0.12, ref * 0.12) else { return }
        let ratio = area(reg.rect) / max(area(last), 1e-6)
        if reinitOnly {
            guard ratio > 0.2, ratio < 5 else { return }
            targetRect = reg.rect
            missed = 0
        } else {
            // Csak valódi elcsúszásnál indítjuk újra a követőt, különben elveszítené a megtanult képét
            guard ratio > 0.4, ratio < 2.5, iou(last, reg.rect) < 0.5 else { return }
            targetRect = lerp(last, reg.rect, 0.5)
        }
        makeTracker(targetRect!)
    }

    /// Az ARKit személyszegmentálása szerint ember-e a pont (nil, ha nincs szegmentálás).
    private func isPersonPixel(_ p: CGPoint, frame: ARFrame) -> Bool? {
        guard let seg = frame.segmentationBuffer else { return nil }
        CVPixelBufferLockBaseAddress(seg, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(seg, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(seg) else { return nil }
        let w = CVPixelBufferGetWidth(seg), h = CVPixelBufferGetHeight(seg)
        let row = CVPixelBufferGetBytesPerRow(seg)
        let cx = min(w - 1, max(0, Int(p.x * CGFloat(w)))), cy = min(h - 1, max(0, Int(p.y * CGFloat(h))))
        // 5x5 környezet, hogy a szegmentálás széle ne döntsön véletlenül
        var hits = 0, total = 0
        for y in max(0, cy - 2)...min(h - 1, cy + 2) {
            let r = (base + y * row).assumingMemoryBound(to: UInt8.self)
            for x in max(0, cx - 2)...min(w - 1, cx + 2) {
                total += 1
                if r[x] >= 128 { hits += 1 }
            }
        }
        return hits * 2 >= total
    }

    /// Mélységfolt-növesztés a LiDAR képen: a ponttól indulva a folytonos, hasonló távolságú pixelek
    /// befoglaló kerete. Így a bökés a tényleges tárgyat jelöli ki, nem egy fix méretű négyzetet.
    private func depthRegion(at p: CGPoint, frame: ARFrame) -> (rect: CGRect, depth: Float)? {
        guard let sd = frame.smoothedSceneDepth ?? frame.sceneDepth else { return nil }
        let dm = sd.depthMap
        CVPixelBufferLockBaseAddress(dm, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(dm, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(dm) else { return nil }
        let w = CVPixelBufferGetWidth(dm), h = CVPixelBufferGetHeight(dm)
        let row = CVPixelBufferGetBytesPerRow(dm)
        func depth(_ x: Int, _ y: Int) -> Float {
            let v = (base + y * row).assumingMemoryBound(to: Float32.self)[x]
            return v.isFinite && v > 0 ? v : 0
        }
        let sx = min(w - 1, max(0, Int(p.x * CGFloat(w)))), sy = min(h - 1, max(0, Int(p.y * CGFloat(h))))

        // Kiinduló mélység: a 5x5 környezet mediánja
        var seed: [Float] = []
        for y in max(0, sy - 2)...min(h - 1, sy + 2) {
            for x in max(0, sx - 2)...min(w - 1, sx + 2) { let v = depth(x, y); if v > 0 { seed.append(v) } }
        }
        guard seed.count >= 5 else { return nil }
        seed.sort()
        let d0 = seed[seed.count / 2]
        let tol = max(0.10, d0 * 0.08)

        var visited = [Bool](repeating: false, count: w * h)
        var stack: [Int] = []
        // A legközelebbi, d0-hoz illő pixelből indul
        var start = -1
        for y in max(0, sy - 2)...min(h - 1, sy + 2) {
            for x in max(0, sx - 2)...min(w - 1, sx + 2) where start < 0 && abs(depth(x, y) - d0) < 0.02 + d0 * 0.01 {
                start = y * w + x
            }
        }
        guard start >= 0 else { return nil }
        visited[start] = true
        stack.append(start)
        var minX = w, maxX = 0, minY = h, maxY = 0, count = 0
        let limit = w * h * 35 / 100
        while let i = stack.popLast() {
            let x = i % w, y = i / w
            count += 1
            if count > limit { return nil }   // fal / padló: túl nagy, nem tárgy
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            let cur = depth(x, y)
            let step = 0.03 + cur * 0.02
            for k in 0..<4 {   // 4 szomszéd, tömbfoglalás nélkül
                let nx = k == 0 ? x + 1 : (k == 1 ? x - 1 : x)
                let ny = k == 2 ? y + 1 : (k == 3 ? y - 1 : y)
                guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                let j = ny * w + nx
                if visited[j] { continue }
                let v = depth(nx, ny)
                if v > 0, abs(v - cur) < step, abs(v - d0) < tol {
                    visited[j] = true
                    stack.append(j)
                }
            }
        }
        guard count >= 12 else { return nil }
        var r = CGRect(x: CGFloat(minX) / CGFloat(w), y: CGFloat(minY) / CGFloat(h),
                       width: CGFloat(maxX - minX + 1) / CGFloat(w), height: CGFloat(maxY - minY + 1) / CGFloat(h))
        guard r.width < 0.7, r.height < 0.7 else { return nil }
        r = r.insetBy(dx: -r.width * 0.06 - 0.01, dy: -r.height * 0.06 - 0.01).intersection(unitRect)
        return (r, d0)
    }

    /// Az előző helyhez legjobban illő ember: először átfedés, ha nincs, a legközelebbi.
    private func bestMatch(for last: CGRect, in cands: [CGRect], allowWideSearch: Bool = true) -> CGRect? {
        guard !cands.isEmpty else { return nil }
        if let best = cands.max(by: { iou($0, last) < iou($1, last) }), iou(best, last) > 0.25 {
            return best
        }
        let lc = CGPoint(x: last.midX, y: last.midY)
        let maxDist: CGFloat = missed > 0 && allowWideSearch ? 0.35 : 0.15
        guard let near = cands.min(by: { dist($0, lc) < dist($1, lc) }) else { return nil }
        return dist(near, lc) < maxDist ? near : nil
    }

    // MARK: - LiDAR mélység mintavétel

    /// A téglalap (szűkítve) mélységpontjaiból a megadott percentilis.
    /// useMask: csak az ARKit által emberként jelölt pixelek számítanak.
    private func sampleDepth(_ r: CGRect, shrink: CGFloat, useMask: Bool, percentile: Float,
                             near: Float? = nil, frame: ARFrame) -> Float? {
        guard let sd = frame.smoothedSceneDepth ?? frame.sceneDepth else { return nil }
        let dm = sd.depthMap
        let cm = sd.confidenceMap
        let seg = useMask ? frame.segmentationBuffer : nil
        if useMask && seg == nil { return nil }

        let bufs = [dm, cm, seg].compactMap { $0 }
        bufs.forEach { CVPixelBufferLockBaseAddress($0, .readOnly) }
        defer { bufs.forEach { CVPixelBufferUnlockBaseAddress($0, .readOnly) } }

        guard let dBase = CVPixelBufferGetBaseAddress(dm) else { return nil }
        let w = CVPixelBufferGetWidth(dm), h = CVPixelBufferGetHeight(dm)
        let dRow = CVPixelBufferGetBytesPerRow(dm)
        let cBase = cm.flatMap { CVPixelBufferGetBaseAddress($0) }
        let cRow = cm.map { CVPixelBufferGetBytesPerRow($0) } ?? 0
        let sBase = seg.flatMap { CVPixelBufferGetBaseAddress($0) }
        let sW = seg.map { CVPixelBufferGetWidth($0) } ?? 1
        let sH = seg.map { CVPixelBufferGetHeight($0) } ?? 1
        let sRow = seg.map { CVPixelBufferGetBytesPerRow($0) } ?? 0

        let rr = r.insetBy(dx: r.width * shrink / 2, dy: r.height * shrink / 2)
        let x0 = max(0, Int(rr.minX * CGFloat(w))), x1 = min(w - 1, Int(rr.maxX * CGFloat(w)))
        let y0 = max(0, Int(rr.minY * CGFloat(h))), y1 = min(h - 1, Int(rr.maxY * CGFloat(h)))
        guard x0 <= x1, y0 <= y1 else { return nil }

        var vals: [Float] = []
        vals.reserveCapacity((x1 - x0 + 1) * (y1 - y0 + 1))
        for y in y0...y1 {
            let drow = (dBase + y * dRow).assumingMemoryBound(to: Float32.self)
            let crow = cBase.map { ($0 + y * cRow).assumingMemoryBound(to: UInt8.self) }
            let srow = sBase.map { ($0 + min(sH - 1, y * sH / h) * sRow).assumingMemoryBound(to: UInt8.self) }
            for x in x0...x1 {
                let v = drow[x]
                guard v > 0, v.isFinite else { continue }
                if let crow, crow[x] < 1 { continue }
                if let srow, srow[min(sW - 1, x * sW / w)] < 128 { continue }
                vals.append(v)
            }
        }
        guard vals.count >= 4 else { return nil }
        if let n = near {
            let tol = max(0.15, n * 0.12)
            let close = vals.filter { abs($0 - n) < tol }
            // Ha a pontok nagy része már máshol van, a tárgy tényleg elmozdult: nem kényszerítjük
            guard close.count >= 4, close.count * 5 >= vals.count else { return nil }
            vals = close
        }
        vals.sort()
        return vals[min(vals.count - 1, Int(Float(vals.count) * percentile))]
    }
}

// MARK: - Geometria segédfüggvények

private let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)

private func area(_ r: CGRect) -> CGFloat { r.width * r.height }

private func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
    let i = a.intersection(b)
    if i.isNull { return 0 }
    let u = area(a) + area(b) - area(i)
    return u > 0 ? area(i) / u : 0
}

private func dist(_ r: CGRect, _ p: CGPoint) -> CGFloat {
    hypot(r.midX - p.x, r.midY - p.y)
}

private func lerp(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
    CGRect(x: a.minX + (b.minX - a.minX) * t,
           y: a.minY + (b.minY - a.minY) * t,
           width: a.width + (b.width - a.width) * t,
           height: a.height + (b.height - a.height) * t)
}
