import SwiftUI
import ARKit
import SceneKit

@main
struct LiDARFocusApp: App {
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            ContentView().preferredColorScheme(.dark)
                .onAppear { UIApplication.shared.isIdleTimerDisabled = scenePhase == .active }
                .onChange(of: scenePhase) { _, phase in
                    UIApplication.shared.isIdleTimerDisabled = phase == .active
                }
        }
    }
}

extension Color {
    static let amber = Color(red: 1.0, green: 0.72, blue: 0.22)
}

/// Élő kamerakép az ARKit sessionből.
struct ARCameraView: UIViewControllerRepresentable {
    let engine: FocusEngine

    func makeUIViewController(context: Context) -> CameraPreviewController {
        let controller = CameraPreviewController()
        controller.cameraView.session = engine.session
        controller.viewportChanged = { size, orientation in engine.updateViewport(size: size, orientation: orientation) }
        return controller
    }
    func updateUIViewController(_ controller: CameraPreviewController, context: Context) {}
}

final class CameraPreviewController: UIViewController {
    let cameraView = ARSCNView()
    var viewportChanged: ((CGSize, UIInterfaceOrientation) -> Void)?
    private var previousSize = CGSize.zero
    private var previousOrientation = UIInterfaceOrientation.unknown

    override func loadView() {
        cameraView.automaticallyUpdatesLighting = false
        cameraView.backgroundColor = .black
        view = cameraView
    }

    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); publishViewport() }
    override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); publishViewport() }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.publishViewport() }
    }

    private func publishViewport() {
        guard let orientation = view.window?.windowScene?.interfaceOrientation,
              orientation != .unknown, view.bounds.width > 0, view.bounds.height > 0 else { return }
        let size = view.bounds.size
        guard size != previousSize || orientation != previousOrientation else { return }
        previousSize = size
        previousOrientation = orientation
        viewportChanged?(size, orientation)
    }
}

struct ContentView: View {
    @StateObject private var engine = FocusEngine()
    @StateObject private var ble = BLELink()
    @StateObject private var store = ProfileStore()

    @State private var autoMode = false
    @State private var manualUs: Double = 1500
    @State private var outputUs: Int = 1500
    @State private var showProfiles = false
    @State private var showMotor = false
    @State private var dragRect: CGRect?

    var body: some View {
        ZStack {
            GeometryReader { geo in
                ZStack {
                    ARCameraView(engine: engine)
                        .allowsHitTesting(false)
                    TargetOverlay(engine: engine, size: geo.size)
                    if let r = dragRect {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.amber, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                            .background(Color.amber.opacity(0.08))
                            .frame(width: r.width, height: r.height)
                            .position(x: r.midX, y: r.midY)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onChange(of: geo.size) { _, _ in dragRect = nil }
                // Bökés: ember vagy tárgy (a LiDAR mélység alapján körbehatárolva). Húzás: keret a tárgy köré.
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            let r = CGRect(x: min(v.startLocation.x, v.location.x), y: min(v.startLocation.y, v.location.y),
                                           width: abs(v.location.x - v.startLocation.x), height: abs(v.location.y - v.startLocation.y))
                            if dragRect != nil || max(r.width, r.height) > 14 { dragRect = r }
                        }
                        .onEnded { v in
                            if let r = dragRect, r.width > 24, r.height > 24 {
                                engine.select(box: r, viewSize: geo.size)
                            } else {
                                engine.tap(at: v.startLocation, viewSize: geo.size)
                            }
                            dragRect = nil
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        }
                )
            }
            .ignoresSafeArea()

            GeometryReader { geo in
                let landscape = geo.size.width > geo.size.height
                VStack(spacing: 10) {
                    topBar
                    if landscape {
                        HStack(alignment: .bottom, spacing: 24) {
                            DistanceReadout(engine: engine)
                            Spacer(minLength: 0)
                            bottomPanel(compact: true)
                                .frame(width: min(380, geo.size.width * 0.5))
                        }
                        .frame(maxHeight: .infinity, alignment: .bottom)
                    } else {
                        DistanceReadout(engine: engine)
                        Spacer()
                        bottomPanel()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear {
            engine.start()
            ble.configure(motor: store.active.motor)
            clampManual()
        }
        .onReceive(engine.$distance) { d in
            guard autoMode, !ble.calibrating, ble.motor == store.active.motor,
                  let d, let us = store.active.us(for: d) else { return }
            outputUs = us
            ble.send(us: us, range: store.active.minUs...store.active.maxUs)
        }
        .onChange(of: manualUs) { _, v in
            guard !autoMode, !ble.calibrating, ble.motor == store.active.motor else { return }
            outputUs = Int(v)
            ble.send(us: Int(v), range: store.active.minUs...store.active.maxUs)
        }
        .onChange(of: autoMode) { _, auto in
            if !auto && !ble.calibrating && ble.motor == store.active.motor {
                outputUs = Int(manualUs)
                ble.send(us: Int(manualUs), force: true, range: store.active.minUs...store.active.maxUs)
            }
        }
        .onChange(of: store.activeID) { _, _ in
            ble.configure(motor: store.active.motor)
            if !store.active.isCalibrated { autoMode = false }
            clampManual()
        }
        .onChange(of: store.active.motor) { _, motor in
            ble.configure(motor: motor)
            autoMode = false
            manualUs = Double(motor.midpoint)
            clampManual()
        }
        .sheet(isPresented: $showProfiles) {
            ProfilesSheet(store: store)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showMotor) {
            MotorConnectionSheet(ble: ble, store: store, autoMode: $autoMode)
                .presentationDetents([.medium, .large])
        }
    }

    private func clampManual() {
        let p = store.active
        manualUs = min(max(manualUs, Double(p.minUs)), Double(p.maxUs))
        if !autoMode { outputUs = Int(manualUs) }
    }

    private func savePoint() {
        guard let d = engine.distance else { return }
        store.updateActive { $0.points.append(CalPoint(distance: d, us: Int(manualUs))) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: - Felső sáv

    private var topBar: some View {
        HStack(spacing: 8) {
            Button { showMotor = true } label: {
                Pill(icon: ble.connected ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash",
                     text: ble.connected ? ble.motor.name : "\(ble.motor.name)…",
                     color: ble.connected ? .green : .orange, chevron: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("motor-settings")
            Spacer(minLength: 4)
            Button { showProfiles = true } label: {
                Pill(icon: "camera.aperture", text: store.active.name, color: .amber, chevron: true)
            }
            .disabled(ble.calibrating)
            .accessibilityIdentifier("profile-settings")
            Spacer(minLength: 4)
            Button { engine.clear() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .foregroundStyle(.white)
            .opacity(engine.state == .idle ? 0.35 : 1)
            .disabled(engine.state == .idle)
        }
    }

    // MARK: - Alsó panel

    private func bottomPanel(compact: Bool = false) -> some View {
        let p = store.active
        return VStack(spacing: compact ? 10 : 14) {
            FocusBar(minUs: p.minUs, maxUs: p.maxUs, current: outputUs, marks: p.points.map(\.us), unit: p.motor.unit)

            if ble.calibrating {
                Label("Motor-kalibráció folyamatban", systemImage: "gearshape.2.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.amber)
                Text("A fókuszvezérlés szünetel. Ha a motor már megállt, az alábbi gombbal folytathatod.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("A motor megállt – folytatás") { ble.finishCalibration() }
                    .buttonStyle(.borderedProminent)
                    .tint(.amber)
                    .foregroundStyle(.black)
                    .disabled(!ble.calibrationCommandSent)
            } else {
                HStack(spacing: 8) {
                    ModeSwitch(autoMode: $autoMode, autoEnabled: p.isCalibrated)
                    Button {
                        let enabled = !engine.selfieMode
                        engine.setSelfieMode(enabled)
                        if enabled && p.isCalibrated { autoMode = true }
                    } label: {
                        Label("Szelfi", systemImage: "person.crop.square")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 13)
                            .foregroundStyle(engine.selfieMode ? Color.black : Color.white)
                            .background(engine.selfieMode ? Color.amber : Color.white.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Szelfi")
                    .accessibilityValue(engine.selfieMode ? "Bekapcsolva" : "Kikapcsolva")
                }
                .disabled(ble.calibrating)

                if autoMode {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                        Text(focusHint)
                        Spacer()
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: "circle.dashed").foregroundStyle(.secondary)
                        Slider(value: $manualUs, in: Double(p.minUs)...Double(p.maxUs), step: 1)
                            .tint(.amber)
                            .disabled(ble.calibrating)
                        Image(systemName: "circle.circle").foregroundStyle(.secondary)
                    }
                    HStack {
                        Button(action: savePoint) {
                            Label(engine.distance.map { String(format: "Rögzítés  %.2f m", $0) } ?? "Jelölj ki célpontot",
                                  systemImage: "plus.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.amber)
                        .foregroundStyle(engine.distance == nil ? Color.white.opacity(0.55) : Color.black)
                        .disabled(engine.distance == nil || ble.calibrating)

                        Text(p.isCalibrated ? "\(p.points.count) pont" : "\(p.points.count)/2 pont")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(p.isCalibrated ? Color.secondary : Color.orange)
                            .frame(width: 64)
                    }
                }
            }
        }
        .padding(compact ? 12 : 16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Color.white.opacity(0.08)))
    }

    private var focusHint: String {
        if engine.selfieMode {
            switch engine.state {
            case .idle: return "Várakozás az első arcra…"
            case .searching: return "Az arc keresése…"
            case .tracking: return "Az élesség követi az arcot"
            }
        }
        return engine.state == .idle ? "Bökj a célpontra, vagy húzz keretet köré" : "Az élesség követi a célpontot"
    }
}

// MARK: - Komponensek

struct Pill: View {
    let icon: String
    let text: String
    let color: Color
    var chevron = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).lineLimit(1)
            if chevron { Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary) }
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(.ultraThinMaterial, in: Capsule())
    }
}

struct DistanceReadout: View {
    @ObservedObject var engine: FocusEngine

    var body: some View {
        VStack(spacing: 0) {
            (Text(engine.distance.map { String(format: "%.2f", $0) } ?? "–.––")
                .font(.system(size: 56, weight: .semibold, design: .rounded).monospacedDigit())
             + Text(" m")
                .font(.system(size: 22, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.6)))
            HStack(spacing: 6) {
                Circle().fill(stateColor).frame(width: 7, height: 7)
                Text(subtitle)
            }
            .font(.caption.weight(.bold))
            .kerning(1.2)
            .foregroundStyle(stateColor)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.6), radius: 8)
        .animation(.easeOut(duration: 0.2), value: engine.state)
    }

    private var subtitle: String {
        switch engine.state {
        case .idle: return engine.selfieMode ? "VÁRAKOZÁS ARCRA" : "BÖKJ VAGY HÚZZ KERETET"
        case .searching: return engine.kind == .face ? "ARC KERESÉSE…" : "CÉLPONT KERESÉSE…"
        case .tracking:
            if engine.kind == .object { return "TÁRGY · LIDAR" }
            if engine.kind == .face { return "ARC · LIDAR" }
            return engine.faceView != nil ? "ARC · LIDAR" : "EMBER · LIDAR"
        }
    }

    private var stateColor: Color {
        switch engine.state {
        case .idle: return .white.opacity(0.7)
        case .searching: return .red
        case .tracking: return engine.kind == .object ? .amber : .green
        }
    }
}

/// Sarokjelölő keret, mint egy kamera fókuszmezője.
struct CornerBrackets: Shape {
    var length: CGFloat = 20

    func path(in r: CGRect) -> Path {
        var p = Path()
        let l = min(length, r.width / 3, r.height / 3)
        p.move(to: CGPoint(x: r.minX, y: r.minY + l)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + l, y: r.minY))
        p.move(to: CGPoint(x: r.maxX - l, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + l))
        p.move(to: CGPoint(x: r.maxX, y: r.maxY - l)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX - l, y: r.maxY))
        p.move(to: CGPoint(x: r.minX + l, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY - l))
        return p
    }
}

struct TargetOverlay: View {
    @ObservedObject var engine: FocusEngine
    let size: CGSize

    var body: some View {
        ZStack {
            // Felismert emberek (amíg nincs kijelölés): koppintható jelöltek
            if engine.state == .idle {
                ForEach(Array(engine.peopleView.enumerated()), id: \.offset) { _, r in
                    let b = px(r)
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, dash: [7, 6]))
                        .frame(width: b.width, height: b.height)
                        .position(x: b.midX, y: b.midY)
                }
            }

            if let t = engine.targetView {
                let b = px(t)
                CornerBrackets()
                    .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    .frame(width: b.width, height: b.height)
                    .position(x: b.midX, y: b.midY)
                    .shadow(color: color.opacity(0.7), radius: 6)

                if let f = engine.faceView {
                    let fb = px(f)
                    let s = max(fb.width, fb.height)
                    Circle()
                        .stroke(color.opacity(0.9), lineWidth: 2)
                        .frame(width: s, height: s)
                        .position(x: fb.midX, y: fb.midY)
                }

                Text(tag)
                    .font(.caption2.weight(.heavy))
                    .kerning(1)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(color, in: Capsule())
                    .position(x: b.midX, y: max(14, b.minY - 14))
            }
        }
        .animation(.easeOut(duration: 0.12), value: engine.targetView)
        .allowsHitTesting(false)
    }

    private func px(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * size.width, y: r.minY * size.height,
               width: r.width * size.width, height: r.height * size.height)
    }

    private var color: Color {
        switch engine.state {
        case .searching: return .red
        default: return engine.kind == .object ? .amber : .green
        }
    }

    private var tag: String {
        let d = engine.distance.map { String(format: " %.2f m", $0) } ?? ""
        switch engine.state {
        case .searching: return "KERESÉS"
        default: return (engine.kind == .object ? "TÁRGY" : (engine.kind == .face || engine.faceView != nil ? "ARC" : "EMBER")) + d
        }
    }
}

/// Fókuszsáv: a szervó helyzete a profil tartományában, kalibrációs jelekkel.
struct FocusBar: View {
    let minUs: Int
    let maxUs: Int
    let current: Int
    let marks: [Int]
    let unit: String

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("FÓKUSZ").font(.caption2.weight(.heavy)).kerning(1.5).foregroundStyle(.secondary)
                Spacer()
                Text("\(current) \(unit)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            GeometryReader { g in
                let w = g.size.width
                let pos = frac(current) * w
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.14)).frame(height: 6)
                    Capsule()
                        .fill(LinearGradient(colors: [Color.amber.opacity(0.5), .amber], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(6, pos), height: 6)
                    ForEach(Array(marks.enumerated()), id: \.offset) { _, m in
                        Capsule().fill(Color.white.opacity(0.85)).frame(width: 2, height: 12)
                            .offset(x: frac(m) * w - 1)
                    }
                    Circle().fill(Color.white).frame(width: 16, height: 16)
                        .shadow(color: .black.opacity(0.4), radius: 3)
                        .offset(x: pos - 8)
                }
                .frame(height: 16)
                .animation(.easeOut(duration: 0.1), value: current)
            }
            .frame(height: 16)
        }
    }

    private func frac(_ us: Int) -> CGFloat {
        guard maxUs > minUs else { return 0 }
        return CGFloat(min(max(us, minUs), maxUs) - minUs) / CGFloat(maxUs - minUs)
    }
}

struct ModeSwitch: View {
    @Binding var autoMode: Bool
    let autoEnabled: Bool
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 4) {
            segment("Kézi", icon: "hand.point.up.left.fill", value: false)
            segment("Automata", icon: "scope", value: true)
        }
        .padding(4)
        .background(Color.white.opacity(0.08), in: Capsule())
    }

    private func segment(_ title: String, icon: String, value: Bool) -> some View {
        let selected = autoMode == value
        let disabled = value && !autoEnabled
        return Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { autoMode = value }
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .foregroundStyle(selected ? Color.black : Color.white)
                .background {
                    if selected {
                        Capsule().fill(Color.amber).matchedGeometryEffect(id: "seg", in: ns)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }
}

// MARK: - Lencseprofilok

struct ProfilesSheet: View {
    @ObservedObject var store: ProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var showNew = false
    @State private var renameText = ""
    @State private var showRename = false
    @State private var deleteTarget: LensProfile?
    @State private var confirmClear = false
    @State private var recoveryTarget: LensProfile?

    var body: some View {
        NavigationStack {
            List {
                Section("Lencseprofilok") {
                    ForEach(store.profiles) { p in
                        Button { store.activeID = p.id } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "camera.aperture")
                                    .font(.title3)
                                    .foregroundStyle(Color.amber)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name).foregroundStyle(.primary)
                                    Text(p.isCalibrated ? "\(p.points.count) kalibrációs pont" : "Nincs kalibrálva")
                                        .font(.caption)
                                        .foregroundStyle(p.isCalibrated ? Color.secondary : Color.orange)
                                }
                                Spacer()
                                if p.id == store.activeID {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.amber)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button { deleteTarget = p } label: { Label("Törlés", systemImage: "trash") }
                                .tint(.red)
                        }
                    }
                    Button { newName = ""; showNew = true } label: {
                        Label("Új profil", systemImage: "plus")
                    }
                }

                Section("Aktív: \(store.active.name)") {
                    ProfileMotorPicker(store: store)
                    Stepper("Minimum: \(store.active.minUs) \(store.active.motor.unit)", value: minBinding,
                            in: store.active.motor.allowedRange.lowerBound...(store.active.maxUs - 1), step: 10)
                    Stepper("Maximum: \(store.active.maxUs) \(store.active.motor.unit)", value: maxBinding,
                            in: (store.active.minUs + 1)...store.active.motor.allowedRange.upperBound, step: 10)
                    Button("Átnevezés") { renameText = store.active.name; showRename = true }
                }

                Section("Kalibrációs pontok") {
                    if store.active.points.isEmpty {
                        Text("Kézi módban állítsd élesre a célpontot, majd nyomd meg a Rögzítés gombot. Legalább 2 pont kell, a közelitől a távoliig.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    let owner = store.activeID
                    ForEach(sortedPoints) { pt in
                        HStack {
                            Text(String(format: "%.2f m", pt.distance)).monospacedDigit()
                            Spacer()
                            Text("\(pt.us) \(store.active.motor.unit)").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button {
                                store.update(owner) { $0.points.removeAll { $0.id == pt.id } }
                            } label: { Label("Törlés", systemImage: "trash") }
                                .tint(.red)
                        }
                    }
                    if !store.active.points.isEmpty {
                        Button("Összes pont törlése", role: .destructive) { confirmClear = true }
                    }
                }
                .id(store.activeID)   // profilváltáskor a lista teljesen újraépül, nem keveredik
                if !store.recoveryProfiles.isEmpty {
                    Section("Kalibrációs másolatok") {
                        ForEach(store.recoveryProfiles) { saved in
                            Button { recoveryTarget = saved } label: {
                                Label("\(saved.name) · \(saved.points.count) pont visszaállítása", systemImage: "arrow.uturn.backward")
                            }
                        }
                        Text("Pontok törlése, felülírása vagy motorváltás előtt az app megőrzi a korábbi profilt. A másolat ugyanebben az appban tárolódik; az app törlése ellen nem véd.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Objektívek")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Kész") { dismiss() } }
            }
            .alert("Új lencseprofil", isPresented: $showNew) {
                TextField("pl. Sigma 18-35 f/1.8", text: $newName)
                Button("Mégse", role: .cancel) {}
                Button("Létrehozás") {
                    let n = newName.trimmingCharacters(in: .whitespaces)
                    store.add(name: n.isEmpty ? "Új objektív" : n)
                }
            }
            .confirmationDialog("„\(deleteTarget?.name ?? "")” törlése a kalibrációs pontjaival együtt?",
                                isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
                                titleVisibility: .visible) {
                Button("Profil törlése", role: .destructive) {
                    if let id = deleteTarget?.id { store.delete(id) }
                    deleteTarget = nil
                }
                Button("Mégse", role: .cancel) { deleteTarget = nil }
            }
            .confirmationDialog("Törlöd „\(store.active.name)” összes kalibrációs pontját?",
                                isPresented: $confirmClear, titleVisibility: .visible) {
                let owner = store.activeID
                Button("Összes törlése", role: .destructive) { store.update(owner) { $0.points.removeAll() } }
            }
            .confirmationDialog("A mentett másolattal felülírod „\(recoveryTarget?.name ?? "")” profilját, a motor típusával és határaival együtt? Ellenőrizd az élességet használat előtt.",
                                isPresented: Binding(get: { recoveryTarget != nil }, set: { if !$0 { recoveryTarget = nil } }),
                                titleVisibility: .visible) {
                Button("Mentett profil visszaállítása") {
                    if let id = recoveryTarget?.id { store.restoreRecovery(id) }
                    recoveryTarget = nil
                }
                Button("Mégse", role: .cancel) { recoveryTarget = nil }
            }
            .alert("Átnevezés", isPresented: $showRename) {
                TextField("Név", text: $renameText)
                Button("Mégse", role: .cancel) {}
                Button("Mentés") {
                    let n = renameText.trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty { store.updateActive { $0.name = n } }
                }
            }
        }
    }

    private var sortedPoints: [CalPoint] {
        store.active.points.sorted { $0.distance < $1.distance }
    }

    private var minBinding: Binding<Int> {
        Binding(get: { store.active.minUs }, set: { v in store.updateActive { $0.minUs = v } })
    }

    private var maxBinding: Binding<Int> {
        Binding(get: { store.active.maxUs }, set: { v in store.updateActive { $0.maxUs = v } })
    }
}
