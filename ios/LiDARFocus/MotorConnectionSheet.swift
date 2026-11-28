import SwiftUI

struct MotorConnectionSheet: View {
    @ObservedObject var ble: BLELink
    @ObservedObject var store: ProfileStore
    @Binding var autoMode: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var confirmCalibration = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Motor · \(store.active.name)") {
                    ProfileMotorPicker(store: store)
                        .disabled(ble.calibrating)
                    Label(ble.state, systemImage: ble.connected ? "checkmark.circle.fill" : "antenna.radiowaves.left.and.right")
                        .foregroundStyle(ble.connected ? Color.green : Color.secondary)
                    if ble.connected || ble.busy || ble.scanning {
                        Button("Kapcsolat bontása", role: .destructive) { ble.disconnect() }
                    }
                    if !ble.connected && !ble.busy {
                        Button(ble.scanning ? "Keresés újra" : "Motor keresése") { ble.startScanning() }
                            .accessibilityIdentifier("motor-scan")
                    }
                }

                if !ble.connected && !ble.busy && store.active.motor == .pdmovie {
                    Section("Elérhető motorok") {
                        ForEach(ble.devices) { device in
                            Button { ble.connect(to: device.id) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(device.name)
                                    Text(String(device.id.uuidString.prefix(8)))
                                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if ble.devices.isEmpty {
                            Text(ble.scanning ? "Kapcsold be a motort; a gyári appot és kézikereket válaszd le." : "Indíts keresést, majd válaszd ki a motort.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }

                if store.active.motor == .pdmovie {
                    Section("Motor végállásai") {
                        if ble.calibrating {
                            Text("Várd meg, amíg a motor befejezi a kalibrációt. Addig a fókuszvezérlés szünetel.")
                            Button("A motor kalibrációja befejeződött") { ble.finishCalibration() }
                                .disabled(!ble.calibrationCommandSent)
                        } else {
                            Button("Végállás-kalibráció indítása") { confirmCalibration = true }
                                .disabled(!ble.connected)
                            Text("Ha a motor már kalibrálva van, nem kell újraindítani. Ez külön művelet az app távolság–fókusz kalibrációjától.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        Text("A vezérlés közvetlenül az iPhone Bluetooth-kapcsolatán működik. A kijelzett érték a kért motorhelyzet; a motor nem ad vissza mért pozíciót ebben a vezérlésben.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Text("A saját AF végállásban automatikusan bekapcsolhat. Az appos vezérléshez állítsd a motort tisztán kézi módba: a motor gombját háromszor röviden nyomd meg.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Motor csatlakoztatása")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ble.calibrating ? "Kalibráció kész" : "Kész") {
                        if ble.calibrating { ble.finishCalibration() }
                        if !ble.calibrating { dismiss() }
                    }
                    .disabled(ble.calibrating && !ble.calibrationCommandSent)
                }
            }
            .confirmationDialog("A motor végigmozgatja az objektívet. Az aktív profil fókuszpontjait utána újra kell rögzíteni.",
                                isPresented: $confirmCalibration, titleVisibility: .visible) {
                Button("Kalibráció indítása") {
                    if ble.startCalibration() {
                        autoMode = false
                        store.updateActive { $0.points.removeAll() }
                    }
                }
                Button("Mégse", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(ble.calibrating)
    }
}

struct ProfileMotorPicker: View {
    @ObservedObject var store: ProfileStore
    @State private var pendingMotor: MotorKind?

    var body: some View {
        Picker("Motor", selection: Binding(get: { store.active.motor }, set: { motor in
            guard motor != store.active.motor else { return }
            if store.active.points.isEmpty { store.updateActive { $0.changeMotor(to: motor) } }
            else { pendingMotor = motor }
        })) {
            ForEach(MotorKind.allCases) { motor in Text(motor.name).tag(motor) }
        }
        .confirmationDialog("Motorváltáskor a profil kalibrációs pontjai és határai alaphelyzetbe kerülnek. Folytatod?",
                            isPresented: Binding(get: { pendingMotor != nil }, set: { if !$0 { pendingMotor = nil } }),
                            titleVisibility: .visible) {
            Button("Motor váltása", role: .destructive) {
                if let motor = pendingMotor { store.updateActive { $0.changeMotor(to: motor) } }
                pendingMotor = nil
            }
            Button("Mégse", role: .cancel) { pendingMotor = nil }
        }
    }
}
