import CoreBluetooth
import Combine

struct MotorDevice: Identifiable {
    let id: UUID
    let name: String
}

/// ESP32 keeps its automatic connection and pulse-width protocol. PDMOVIE uses
/// the verified SMART commands. Both retain only the latest requested target.
final class BLELink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published private(set) var state = "Bluetooth indul…"
    @Published private(set) var connected = false
    @Published private(set) var scanning = false
    @Published private(set) var busy = false
    @Published private(set) var calibrating = false
    @Published private(set) var calibrationCommandSent = false
    @Published private(set) var devices: [MotorDevice] = []
    @Published private(set) var motor: MotorKind = .esp32

    private let espService = CBUUID(string: "d4d460b4-0917-44c6-bcb5-1bedf9ba1fe6")
    private let espTarget = CBUUID(string: "02fe3441-a588-4c2b-9e64-6b85d560343c")
    private let pdAdvertisement = CBUUID(string: "6958")
    private let pdService = CBUUID(string: "FFF0")
    private let pdTarget = CBUUID(string: "FFF2")
    private let pdNotifications = [CBUUID(string: "FFF1"), CBUUID(string: "FFF3")]
    private var serviceUUID: CBUUID { motor == .pdmovie ? pdService : espService }
    private var targetUUID: CBUUID { motor == .pdmovie ? pdTarget : espTarget }
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var candidates: [UUID: CBPeripheral] = [:]
    private var target: CBCharacteristic?
    private var requestedID: UUID?
    private var connectionWanted = true
    private var watchdog: Timer?
    private var reconnectTask: DispatchWorkItem?
    private var connectionStarted = Date.distantPast
    private var inFlightSince = Date.distantPast
    private var nextWrite = Date.distantPast
    private var lastAck = Date.distantPast
    private var lastSent: Int?
    private var pending: Int?
    private var motion = FocusMotion()
    private var motionRange = MotorKind.pdmovie.allowedRange
    private var initialization: [Data] = []
    private var notificationSetup: Set<CBUUID> = []
    private var calibrationPending = false
    private enum Write { case initialization, position(Int), calibration }
    private var inFlight: Write?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
        let timer = Timer(timeInterval: 1 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    deinit { watchdog?.invalidate(); reconnectTask?.cancel() }

    func configure(motor: MotorKind) {
        guard self.motor != motor else { return }
        disconnect()
        self.motor = motor
        devices = []
        candidates = [:]
        // Preserve automatic ESP32 discovery; SMART connects only when selected.
        connectionWanted = motor == .esp32
        if connectionWanted { scan() }
        else { state = "Keress és válassz PDMOVIE motort" }
    }

    func startScanning() {
        guard peripheral == nil else { return }
        reconnectTask?.cancel()
        connectionWanted = motor == .esp32
        requestedID = nil
        devices = []
        candidates = [:]
        scan()
    }

    private func scan() {
        guard central.state == .poweredOn else {
            state = "Bluetooth nem elérhető"
            scanning = false
            return
        }
        scanning = true
        state = "Keresés: \(motor.name)…"
        central.scanForPeripherals(withServices: motor == .pdmovie ? [pdAdvertisement, pdService] : [espService])
    }

    func connect(to id: UUID) {
        guard peripheral == nil, let p = candidates[id], p.state == .disconnected else { return }
        reconnectTask?.cancel()
        requestedID = id
        connectionWanted = true
        central.stopScan()
        scanning = false
        clearTransport()
        peripheral = p
        p.delegate = self
        connectionStarted = Date()
        busy = true
        state = "Csatlakozás…"
        central.connect(p)
    }

    func disconnect() {
        connectionWanted = false
        requestedID = nil
        reconnectTask?.cancel()
        central.stopScan()
        scanning = false
        let old = peripheral
        peripheral = nil
        clearTransport()
        if let old { central.cancelPeripheralConnection(old) }
        state = "Kapcsolat bontva"
    }

    func send(us: Int, force: Bool = false, range profileRange: ClosedRange<Int>? = nil) {
        guard connected, !calibrating else { return }
        let range = motor.allowedRange
        let lower = max(range.lowerBound, profileRange?.lowerBound ?? range.lowerBound)
        let upper = min(range.upperBound, profileRange?.upperBound ?? range.upperBound)
        guard lower <= upper else { return }
        motionRange = lower...upper
        let value = min(max(us, lower), upper)
        if !force && pending == nil {
            if case .position(let sending)? = inFlight, sending == value { return }
            if inFlight == nil && value == lastSent { return }
        }
        pending = value
        flush()
    }

    @discardableResult
    func startCalibration() -> Bool {
        guard connected, motor == .pdmovie, !calibrating else { return false }
        pending = nil
        lastSent = nil
        motion.reset()
        calibrating = true
        calibrationCommandSent = false
        calibrationPending = true
        state = "Motor végállás-kalibrációja…"
        flush()
        return true
    }

    func finishCalibration() {
        // Local sending lock only; no undocumented completion command.
        guard calibrating, calibrationCommandSent, inFlight == nil else { return }
        calibrating = false
        calibrationCommandSent = false
        state = "PDMOVIE csatlakozva"
    }

    private func flush() {
        guard let p = peripheral, let t = target, inFlight == nil, Date() >= nextWrite else { return }
        let data: Data
        if !initialization.isEmpty {
            data = initialization.removeFirst()
            inFlight = .initialization
        } else if calibrationPending {
            calibrationPending = false
            data = PDMovieProtocol.calibration
            inFlight = .calibration
        } else if connected, !calibrating, let value = pending {
            let step: Int
            if motor == .pdmovie {
                step = motion.next(target: value, range: motionRange, time: ProcessInfo.processInfo.systemUptime)
                if motion.settled(at: value) { pending = nil }
                if step == lastSent { return }
            } else { step = value; pending = nil }
            data = motor.positionPacket(step)
            inFlight = .position(step)
        } else { return }
        inFlightSince = Date()
        p.writeValue(data, for: t, type: .withResponse)
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard p === peripheral, c === target, let write = inFlight else { return }
        if let error { fail("Bluetooth-írási hiba: \(error.localizedDescription)"); return }
        inFlight = nil
        lastAck = Date()
        switch write {
        case .initialization:
            nextWrite = Date().addingTimeInterval(0.05)
            if initialization.isEmpty { ready() }
        case .position(let value):
            if !calibrating { lastSent = value }
            nextWrite = motor == .pdmovie ? max(Date(), inFlightSince.addingTimeInterval(1 / 30.0)) : Date()
        case .calibration:
            calibrationCommandSent = true
            nextWrite = Date()
        }
        flush()
    }

    private func ready() {
        connected = true
        busy = false
        state = "\(motor.name) csatlakozva"
        // No unsolicited target on connection or reconnection.
    }

    private func tick() {
        guard let p = peripheral else { return }
        let timeout: TimeInterval = motor == .esp32 ? 1.5 : 3
        if inFlight != nil && Date().timeIntervalSince(inFlightSince) > timeout {
            state = "Kapcsolat beragadt, újracsatlakozás…"
            connected = false
            central.cancelPeripheralConnection(p)
            return
        }
        if !connected && Date().timeIntervalSince(connectionStarted) > 20 {
            fail("A csatlakozás nem sikerült. Próbáld újra."); return
        }
        // Keep the original ESP32 heartbeat; SMART sends only requested targets.
        if motor == .esp32, connected, inFlight == nil, pending == nil,
           let lastSent, Date().timeIntervalSince(lastAck) > 1 { pending = lastSent }
        flush()
    }

    private func clearTransport() {
        connected = false
        busy = false
        calibrating = false
        calibrationCommandSent = false
        target = nil
        pending = nil
        lastSent = nil
        motion.reset()
        initialization = []
        notificationSetup = []
        calibrationPending = false
        inFlight = nil
        nextWrite = .distantPast
    }

    private func fail(_ message: String) { disconnect(); state = message }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        if c.state == .poweredOn {
            if connectionWanted { scan() }
            else { state = "Indíts keresést a motor csatlakoztatásához" }
        } else {
            let resumeESP = connectionWanted && motor == .esp32
            disconnect()
            connectionWanted = resumeESP
            state = c.state == .unauthorized ? "Engedélyezd az app Bluetooth-hozzáférését a Beállításokban" : "Bluetooth nem elérhető"
        }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? p.name ?? motor.name
        candidates[p.identifier] = p
        if !devices.contains(where: { $0.id == p.identifier }) { devices.append(MotorDevice(id: p.identifier, name: name)) }
        if connectionWanted && (motor == .esp32 || requestedID == p.identifier) { connect(to: p.identifier) }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        guard p === peripheral else { return }
        state = "\(motor.name) előkészítése…"
        p.discoverServices([serviceUUID])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard p === peripheral else { return }
        peripheral = nil
        clearTransport()
        if motor == .esp32 { scan() }
        else { fail("Nem sikerült csatlakozni: \(error?.localizedDescription ?? "ismeretlen hiba")") }
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p === peripheral else { return }
        peripheral = nil
        clearTransport()
        guard connectionWanted else { return }
        state = "Kapcsolat megszakadt, újrakeresés…"
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.connectionWanted else { return }
            self.scan()
        }
        reconnectTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: task)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === peripheral else { return }
        guard error == nil, let service = p.services?.first(where: { $0.uuid == serviceUUID }) else {
            fail("A motor vezérlőszolgáltatása nem található"); return
        }
        p.discoverCharacteristics(motor == .pdmovie ? [pdTarget] + pdNotifications : [espTarget], for: service)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard p === peripheral, s.uuid == serviceUUID else { return }
        guard error == nil, let characteristic = s.characteristics?.first(where: { $0.uuid == targetUUID }),
              characteristic.properties.contains(.write) else {
            fail("A motor nem támogatja a nyugtázott vezérlést"); return
        }
        target = characteristic
        lastAck = Date()
        if motor == .pdmovie {
            // Match the working local controller's subscription-before-init setup.
            // Receiving notifications does not imply a decoded position response.
            let notifications = (s.characteristics ?? []).filter { pdNotifications.contains($0.uuid) && $0.properties.contains(.notify) }
            notificationSetup = Set(notifications.map(\.uuid))
            for notification in notifications { p.setNotifyValue(true, for: notification) }
            if notificationSetup.isEmpty { initializePDMovie() }
        } else { ready() }
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard p === peripheral, motor == .pdmovie, notificationSetup.remove(c.uuid) != nil else { return }
        // The local controller also continues if an optional subscription fails.
        if notificationSetup.isEmpty { initializePDMovie() }
    }

    private func initializePDMovie() {
        initialization = PDMovieProtocol.initialization
        flush()
    }
}
