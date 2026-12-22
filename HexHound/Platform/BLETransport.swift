// BLE transport to the MeshCore companion over the Nordic UART Service, CoreBluetooth
// edition of src/transport.js / src/transport-native.js: scan, connect, one frame per
// notification, one whole frame per write, writes serialised, and an automatic
// reconnect when the link drops in the field.
//
// iOS specifics:
//   - There is no browser device picker: `startScan()` publishes what it finds and the
//     Settings sheet lets the user pick (DevicePickerView). The chosen peripheral's
//     identifier is remembered, so the next Connect goes straight to it.
//   - A reconnect is `central.connect(peripheral)` again. CoreBluetooth keeps that
//     request pending with no timeout and completes it the moment the companion is
//     back in range, also with the app in the background (UIBackgroundModes
//     bluetooth-central), so the JS backoff loop is only needed for a setup that fails
//     after the link itself came up.
//   - The MTU is negotiated by iOS. A companion frame is at most 176 bytes
//     (MAX_FRAME_SIZE); maximumWriteValueLength is checked and logged once.
@preconcurrency import CoreBluetooth
import HexHoundKit
import Foundation

let nusService = CBUUID(string: "6e400001-b5a3-f393-e0a9-e50e24dcca9e")
let nusWrite = CBUUID(string: "6e400002-b5a3-f393-e0a9-e50e24dcca9e")   // app → firmware
let nusNotify = CBUUID(string: "6e400003-b5a3-f393-e0a9-e50e24dcca9e")  // firmware → app

struct DiscoveredCompanion: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
}

enum BLEStatus: String {
    case connected, reconnecting, lost
}

struct BLEError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

@MainActor
final class BLETransport: NSObject, ObservableObject, FrameLink {
    /// The Bluetooth identifier of the companion used last (auto connect reconnects to it).
    nonisolated static let lastDeviceKey = "hexhound.lastCompanionDevice"
    /// Where it was kept before 1.3.0. The app also keeps the companion's public key under that
    /// name (the map's "only mine"), which overwrote it after every connect, so auto connect
    /// never found a companion to reconnect to. Read once, if it still holds an identifier.
    nonisolated static let oldDeviceKey = "hexhound.lastCompanion"

    @Published private(set) var discovered: [DiscoveredCompanion] = []
    @Published private(set) var scanning = false
    @Published private(set) var bluetoothState: CBManagerState = .unknown
    // Nerd tab: link facts and traffic counters.
    @Published private(set) var linkRSSI: Int?
    @Published private(set) var maxWriteLen: Int?
    @Published private(set) var linkUpSince: Date?
    @Published private(set) var peripheralName: String?
    private(set) var framesIn = 0, bytesIn = 0, framesOut = 0, bytesOut = 0, reconnects = 0

    /// Asks iOS for the companion link's RSSI (answered in didReadRSSI).
    func readRSSI() { if isUp { peripheral?.readRSSI() } }

    /// Created on first use (the first Connect), not at app launch: creating it is what makes
    /// iOS ask for Bluetooth permission, and that prompt belongs to the tap that needs it.
    private var centralStore: CBCentralManager?
    private var central: CBCentralManager {
        if let c = centralStore { return c }
        // queue nil = main queue, so every delegate callback arrives on the main thread
        // and is handed to the main actor (MainActor.assumeIsolated below).
        let c = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: true])
        centralStore = c
        return c
    }
    /// The setup screen's "Allow Bluetooth": creating the manager is what makes iOS ask.
    func requestAuthorization() { _ = central }
    static var authorized: Bool { CBManager.authorization == .allowedAlways }
    static var decided: Bool { CBManager.authorization != .notDetermined }

    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var ready = false
    private var intentional = false
    private var listeners: [ListenerToken: @MainActor (Bytes) -> Void] = [:]
    private var listenerOrder: [ListenerToken] = []
    private var nextToken: UInt64 = 0
    private var onStatus: ((BLEStatus) -> Void)?
    var log: ((String, LogLevel) -> Void)?

    // Continuations of the connect/setup steps in flight.
    private var poweredOnWaiters: [(id: Int, cont: CheckedContinuation<Void, Error>)] = []
    /// Numbers each write, connect, setup and wait, so a timeout only ends its own: a timer
    /// left over from an earlier one that went well used to fail the next.
    private var opSeq = 0
    private var writeOp = 0, connectOp = 0, setupOp = 0
    private func newOp() -> Int { opSeq += 1; return opSeq }
    private var connectCont: CheckedContinuation<Void, Error>?
    private var setupCont: CheckedContinuation<Void, Error>?
    private var writeCont: CheckedContinuation<Void, Error>?
    private var writeChain: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?

    override init() {
        super.init()
    }

    // MARK: FrameLink

    var isUp: Bool { ready && peripheral?.state == .connected && writeChar != nil }

    @discardableResult
    func addFrameListener(_ cb: @escaping @MainActor (Bytes) -> Void) -> ListenerToken {
        nextToken += 1
        let t = ListenerToken(nextToken)
        listeners[t] = cb
        listenerOrder.append(t)
        return t
    }

    func removeFrameListener(_ token: ListenerToken) {
        listeners[token] = nil
        listenerOrder.removeAll { $0 == token }
    }

    func onStatus(_ cb: @escaping (BLEStatus) -> Void) { onStatus = cb }

    /// One GATT write at a time: a second write before the first settled would fail, and
    /// callers (discover sweep, region asks, RF sampler) fire independently. Each caller
    /// still sees its own write's outcome; one failure does not poison the chain.
    func send(_ frame: Bytes) async throws {
        let previous = writeChain
        let mine = Task { @MainActor () -> Result<Void, Error> in
            await previous?.value
            do { try await self.writeNow(frame); return .success(()) } catch { return .failure(error) }
        }
        writeChain = Task { _ = await mine.value }
        try await mine.value.get()
    }

    private func writeNow(_ frame: Bytes) async throws {
        guard isUp, let p = peripheral, let c = writeChar else { throw LinkError("not connected") }
        let data = Data(frame)
        framesOut += 1
        bytesOut += frame.count
        if c.properties.contains(.write) {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                writeCont = cont
                let op = newOp(); writeOp = op
                p.writeValue(data, for: c, type: .withResponse)
                Task { @MainActor in
                    await sleepMs(5000)
                    if self.writeOp == op, let w = self.writeCont { self.writeCont = nil; w.resume(throwing: LinkError("write timeout")) }
                }
            }
        } else {
            // Without-response writes are flow-controlled by canSendWriteWithoutResponse.
            var waited = 0.0
            while !p.canSendWriteWithoutResponse && waited < 2000 { await sleepMs(20); waited += 20 }
            guard p.state == .connected else { throw LinkError("not connected") }
            p.writeValue(data, for: c, type: .withoutResponse)
        }
    }

    // MARK: Scan + connect

    func startScan() {
        discovered = []
        Task {
            do { try await waitPoweredOn() } catch { log?("Bluetooth: " + error.localizedDescription, .no); return }
            scanning = true
            // Already-connected companions (e.g. held by the system) do not advertise.
            for p in central.retrieveConnectedPeripherals(withServices: [nusService]) {
                note(p, rssi: 0)
            }
            central.scanForPeripherals(withServices: [nusService], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
    }

    func stopScan() {
        if let c = centralStore, c.isScanning { c.stopScan() }
        scanning = false
    }

    private func note(_ p: CBPeripheral, rssi: Int) {
        let name = p.name ?? tr("ble.defaultName")
        if let i = discovered.firstIndex(where: { $0.id == p.identifier }) {
            discovered[i].rssi = rssi
            discovered[i].name = name
        } else {
            discovered.append(DiscoveredCompanion(id: p.identifier, name: name, rssi: rssi))
        }
    }

    /// The companion chosen last time, if iOS still knows it.
    func rememberedCompanion() -> UUID? {
        let d = UserDefaults.standard
        let id = Self.remembered(current: d.string(forKey: Self.lastDeviceKey), old: d.string(forKey: Self.oldDeviceKey))
        if let id, d.string(forKey: Self.lastDeviceKey) == nil { d.set(id.uuidString, forKey: Self.lastDeviceKey) }
        return id
    }

    /// The remembered companion: its own key, else the old shared key while that still holds
    /// a Bluetooth identifier (not the public key written over it).
    nonisolated static func remembered(current: String?, old: String?) -> UUID? {
        current.flatMap(UUID.init(uuidString:)) ?? old.flatMap(UUID.init(uuidString:))
    }

    /// Connects to `id` (from the scan or remembered) and brings notifications up.
    func connect(to id: UUID) async throws {
        intentional = false
        try await waitPoweredOn()
        stopScan()
        guard let p = central.retrievePeripherals(withIdentifiers: [id]).first else {
            throw BLEError(tr("ble.err.unknownDevice"))
        }
        peripheral = p
        p.delegate = self
        UserDefaults.standard.set(id.uuidString, forKey: Self.lastDeviceKey)
        try await connectPeripheral(p, timeoutMs: 20000)
        try await setup(p)
    }

    private func waitPoweredOn() async throws {
        switch central.state {
        case .poweredOn: return
        case .unauthorized: throw BLEError(tr("ble.err.unauthorized"))
        case .unsupported: throw BLEError(tr("ble.err.unsupported"))
        case .poweredOff: throw BLEError(tr("ble.err.off"))
        default:
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                let op = newOp()
                poweredOnWaiters.append((op, c))
                // 60 s: on the first Connect this wait spans iOS's Bluetooth permission
                // prompt, and nobody should be rushed through reading it.
                Task { @MainActor in
                    await sleepMs(60000)
                    if let i = self.poweredOnWaiters.firstIndex(where: { $0.id == op }) {
                        let w = self.poweredOnWaiters.remove(at: i).cont
                        w.resume(throwing: BLEError(tr("ble.err.notReady")))
                    }
                }
            }
        }
    }

    private func connectPeripheral(_ p: CBPeripheral, timeoutMs: Double?) async throws {
        if p.state == .connected { return }
        // iOS drops a connect asked for while Bluetooth is off: the caller tries again.
        guard central.state == .poweredOn else { throw BLEError(tr("ble.err.off")) }
        if let old = connectCont { connectCont = nil; old.resume(throwing: BLEError("replaced by a newer connect")) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connectCont = c
            let op = newOp(); connectOp = op
            central.connect(p, options: nil)
            if let t = timeoutMs {
                Task { @MainActor in
                    await sleepMs(t)
                    if self.connectOp == op, let cc = self.connectCont {
                        self.connectCont = nil
                        self.central.cancelPeripheralConnection(p)
                        cc.resume(throwing: BLEError(tr("ble.err.noAnswer")))
                    }
                }
            }
        }
    }

    /// (Re)discovers the NUS characteristics and enables notifications. Re-runnable.
    private func setup(_ p: CBPeripheral) async throws {
        ready = false
        writeChar = nil
        notifyChar = nil
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            setupCont = c
            let op = newOp(); setupOp = op
            p.discoverServices([nusService])
            Task { @MainActor in
                await sleepMs(10000)
                if self.setupOp == op, let s = self.setupCont { self.setupCont = nil; s.resume(throwing: BLEError(tr("ble.err.noService"))) }
            }
        }
        ready = true
        let maxLen = p.maximumWriteValueLength(for: writeChar?.properties.contains(.write) == true ? .withResponse : .withoutResponse)
        maxWriteLen = maxLen
        linkUpSince = Date()
        peripheralName = p.name
        log?("BLE: link up, max write \(maxLen) bytes", .st)
    }

    func disconnect() async {
        intentional = true
        ready = false
        reconnectTask?.cancel()
        reconnectTask = nil
        if let p = peripheral { centralStore?.cancelPeripheralConnection(p) }
        writeChar = nil
        notifyChar = nil
    }

    private func handleDisconnect(_ p: CBPeripheral) {
        ready = false
        writeChar = nil
        notifyChar = nil
        if let w = writeCont { writeCont = nil; w.resume(throwing: LinkError("GATT Server is disconnected")) }
        linkUpSince = nil
        linkRSSI = nil
        if intentional || p != peripheral { return }
        reconnects += 1
        onStatus?(.reconnecting)
        reconnect(p)
    }

    private func reconnect(_ p: CBPeripheral) {
        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor in
            var delay = 1500.0
            while !Task.isCancelled && !self.intentional {
                do {
                    // No timeout: iOS completes the pending connect when the companion is
                    // back in range, foreground or background.
                    try await self.connectPeripheral(p, timeoutMs: nil)
                    try await self.setup(p)
                    self.reconnectTask = nil
                    self.onStatus?(.connected)
                    return
                } catch {
                    if Task.isCancelled || self.intentional { return }
                    self.onStatus?(.reconnecting)
                    await sleepMs(delay)
                    delay = min(delay * 2, 30000)
                }
            }
        }
    }

    fileprivate func deliver(_ data: Data) {
        let bytes = Bytes(data)
        framesIn += 1
        bytesIn += bytes.count
        for t in listenerOrder { listeners[t]?(bytes) }
    }
}

// MARK: - CoreBluetooth delegates (main queue → main actor)

extension BLETransport: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            bluetoothState = central.state
            if central.state == .poweredOn {
                let w = poweredOnWaiters
                poweredOnWaiters = []
                w.forEach { $0.cont.resume() }
                // Bluetooth was off meanwhile, which ended the waiting connect: ask again.
                if reconnectTask != nil, !intentional, let p = peripheral { reconnect(p) }
            } else if central.state == .poweredOff || central.state == .unauthorized {
                let w = poweredOnWaiters
                poweredOnWaiters = []
                let msg = central.state == .poweredOff ? tr("ble.err.off") : tr("ble.err.unauthorized")
                w.forEach { $0.cont.resume(throwing: BLEError(msg)) }
                // iOS ends every link and waiting connect, not always with a callback each.
                if let c = connectCont { connectCont = nil; c.resume(throwing: BLEError(msg)) }
                if let s = setupCont { setupCont = nil; s.resume(throwing: BLEError(msg)) }
                if ready, let p = peripheral { handleDisconnect(p) }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let local = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let rssi = RSSI.intValue
        MainActor.assumeIsolated {
            note(peripheral, rssi: rssi)
            if let local, let i = discovered.firstIndex(where: { $0.id == peripheral.identifier }) { discovered[i].name = local }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            if let c = connectCont { connectCont = nil; c.resume() }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            if let c = connectCont { connectCont = nil; c.resume(throwing: BLEError(error?.localizedDescription ?? "connect failed")) }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            if let c = connectCont { connectCont = nil; c.resume(throwing: BLEError(error?.localizedDescription ?? "disconnected")) }
            if let s = setupCont { setupCont = nil; s.resume(throwing: BLEError("disconnected during setup")) }
            handleDisconnect(peripheral)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let s = peripheral.services?.first(where: { $0.uuid == nusService }) else {
                if let c = setupCont { setupCont = nil; c.resume(throwing: BLEError(tr("ble.err.noService"))) }
                return
            }
            peripheral.discoverCharacteristics([nusWrite, nusNotify], for: s)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            let chars = service.characteristics ?? []
            writeChar = chars.first { $0.uuid == nusWrite }
            notifyChar = chars.first { $0.uuid == nusNotify }
            guard let n = notifyChar, writeChar != nil else {
                if let c = setupCont { setupCont = nil; c.resume(throwing: BLEError(tr("ble.err.incomplete"))) }
                return
            }
            peripheral.setNotifyValue(true, for: n)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard characteristic.uuid == nusNotify, let c = setupCont else { return }
            setupCont = nil
            if let error { c.resume(throwing: BLEError(tr("ble.err.notify.fmt", error.localizedDescription))) }
            else { c.resume() }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == nusNotify, error == nil, let v = characteristic.value else { return }
        MainActor.assumeIsolated { deliver(v) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        let v = RSSI.intValue
        MainActor.assumeIsolated { if error == nil { linkRSSI = v } }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard let w = writeCont else { return }
            writeCont = nil
            if let error { w.resume(throwing: LinkError(error.localizedDescription)) } else { w.resume() }
        }
    }
}
