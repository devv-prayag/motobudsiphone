import Foundation
import CoreBluetooth

struct DiscoveredDevice: Identifiable {
    let id: UUID
    var name: String
    var rssi: Int
    var services: String = ""
    var likelyBuds: Bool {
        let n = name.lowercased()
        return n.contains("moto") || n.contains("buds bass")
            || services.lowercased().contains("fc9d")
            || services.lowercased().contains("182b")
    }
}

struct EQBand: Identifiable {
    let id: Int
    var freqHz: Int
    var gainDb: Double
}

/// Controls Moto Buds Bass two ways:
///  1. Direct BLE (GATT write fc9d0002 / notify fc9d0003, core-header framing)
///  2. Windows bridge (Moto Buds Studio running on the PC, LAN mode)
final class BudsManager: NSObject, ObservableObject {
    enum Mode: String, CaseIterable { case direct = "Direct BLE", bridge = "Windows bridge" }

    @Published var mode: Mode = .direct
    @Published var bluetoothReady = false
    @Published var scanning = false
    @Published var bluetoothState: CBManagerState = .unknown
    @Published var devices: [DiscoveredDevice] = []
    @Published var connectedName: String?
    @Published var controlReady = false
    @Published var servicesInfo: [String] = []

    @Published var batteryLeft: Int?
    @Published var batteryRight: Int?
    @Published var batteryCase: Int?
    @Published var batteryCaseLast: Int?
    @Published var batteryCaseLastTime: String?
    var caseLabel: String {
        if batteryCase != nil { return "Case" }
        if batteryCaseLast != nil {
            return "Case · last seen" + (batteryCaseLastTime.map { " \($0)" } ?? "")
        }
        return "Case"
    }
    @Published var inEarLeft: Bool?
    @Published var inEarRight: Bool?
    @Published var ancMode: Int?        // 0 off, 1 ANC, 2 transparency
    @Published var ancSub: Int = 1
    @Published var gameMode = false
    @Published var volumeBoost = false
    @Published var inEarDetection = false
    @Published var hiRes = false
    @Published var eqBands: [EQBand] = []
    @Published var gesturesLeft: [Int: Int] = [:]
    @Published var gesturesRight: [Int: Int] = [:]
    @Published var fitResult: String = "Not run yet"
    @Published var logLines: [String] = []

    @Published var bridgeHost: String =
        UserDefaults.standard.string(forKey: "bridgeHost") ?? ""
    @Published var bridgeConnected = false

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var writeChar: CBCharacteristic?
    private var altWriteChar: CBCharacteristic?
    private var swapped = false
    private var framingStage = 0
    private var primaryWriteChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var seq: UInt16 = 0
    private var rxBuffer = Data()
    private var eqTemplate: Data?
    private var bridgeTimer: Timer?
    @Published var probing = false
    private var connecting = false
    private var probeQueue: [UUID] = []
    private var probeTimer: Timer?
    private var probePendingServices = 0
    private var rescanTimer: Timer?
    private var connectWatchdog: Timer?
    private var manualDisconnect = false

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func log(_ msg: String) {
        let t = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        DispatchQueue.main.async {
            self.logLines = Array((self.logLines + ["\(t)  \(msg)"]).suffix(50))
        }
    }

    // MARK: - Direct BLE scanning / connection

    func startScan() {
        guard bluetoothReady else {
            log("Bluetooth not ready yet - will scan when it powers on")
            return
        }
        if connectedName != nil || controlReady { return }
        // Buds already connected for audio may expose BLE without advertising.
        let knownServices = [CBUUID(string: "182B"),
                             CBUUID(string: "FC9D9FE0-4899-11EE-BE56-0242AC120002")]
        for p in central.retrieveConnectedPeripherals(withServices: knownServices) {
            peripherals[p.identifier] = p
            let d = DiscoveredDevice(id: p.identifier,
                                     name: p.name ?? "moto buds bass", rssi: -50)
            if !devices.contains(where: { $0.id == d.id }) { devices.append(d) }
            log("Found already-connected peripheral \(d.name), connecting")
            connect(to: d)
            return
        }
        bluetoothState = .poweredOn
        scanning = true
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        log("Scanning for BLE devices…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self else { return }
            self.stopScan()
            if self.connectedName == nil && !self.controlReady {
                self.log("Not found yet - rescanning. Open the case near the phone or hold the case button until the LED pulses.")
                self.startScan()
            }
        }
    }

    func stopScan() {
        central.stopScan()
        scanning = false
    }

    func connect(to device: DiscoveredDevice) {
        guard !connecting, let p = peripherals[device.id] else { return }
        connecting = true
        stopScan()
        peripheral = p
        p.delegate = self
        servicesInfo = []
        controlReady = false
        log("Connecting to \(device.name)…")
        central.connect(p, options: nil)
    }

    func disconnect() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
    }

    // MARK: - Protocol

    private func send(opcode: UInt16, payload: [UInt8] = []) {
        if mode == .bridge { return } // bridge commands go through bridgePost
        guard let p = peripheral, let ch = writeChar else {
            log("Not connected to control characteristic yet")
            return
        }
        seq &+= 1
        var data = Data()
        data.append(UInt8(opcode >> 8)); data.append(UInt8(opcode & 0xFF))
        data.append(0x80); data.append(0)
        data.append(UInt8(payload.count & 0xFF)); data.append(UInt8(payload.count >> 8))
        data.append(UInt8(seq & 0xFF)); data.append(UInt8(seq >> 8))
        data.append(contentsOf: payload)
        if framingStage >= 2 {
            var framed = Data("HEAD".utf8)
            let total = UInt16(data.count)
            framed.append(UInt8(total & 0xFF)); framed.append(UInt8(total >> 8))
            framed.append(data)
            let crc = Self.crc32([UInt8](framed))
            framed.append(UInt8(crc & 0xFF)); framed.append(UInt8((crc >> 8) & 0xFF))
            framed.append(UInt8((crc >> 16) & 0xFF)); framed.append(UInt8((crc >> 24) & 0xFF))
            framed.append(Data("TAIL".utf8))
            data = framed
        }
        let type: CBCharacteristicWriteType =
            ch.properties.contains(.write) ? .withResponse : .withoutResponse
        log("TX \(data.map { String(format: "%02x", $0) }.joined())")
        p.writeValue(data, for: ch, type: type)
    }

    private func retryStage() {
        framingStage += 1
        switch framingStage {
        case 1: if let alt = altWriteChar { writeChar = alt }; log("Stage 1: core framing via fc9d0003")
        case 2: if let prim = primaryWriteChar { writeChar = prim }; log("Stage 2: full HEAD/TAIL framing via fc9d0002")
        case 3: if let alt = altWriteChar { writeChar = alt }; log("Stage 3: full HEAD/TAIL framing via fc9d0003")
        default: break
        }
        send(opcode: 0x0000)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.syncAll() }
        if framingStage < 3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
                guard let self, self.batteryLeft == nil else { return }
                self.retryStage()
            }
        }
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for b in bytes {
            crc ^= UInt32(b)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1
            }
        }
        return crc ^ 0xFFFFFFFF
    }

    private func syncAll() {
        let ops: [UInt16] = [0x0005, 0x0200, 0x030C, 0x030E, 0x0313, 0x0402, 0x0100, 0x0305]
        for (i, op) in ops.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18 * Double(i)) { [weak self] in
                self?.send(opcode: op)
            }
        }
    }

    private func handleRX(_ data: Data) {
        // Work on a plain byte array: Data indices can shift after
        // removeFirst, which would corrupt subscript-based parsing.
        var bytes = [UInt8](rxBuffer) + [UInt8](data)
        defer { rxBuffer = Data(bytes) }
        while bytes.count >= 8 {
            // Tolerate full SPP framing if the buds ever send it over BLE.
            if Array(bytes.prefix(4)) == [0x48, 0x45, 0x41, 0x44] { // "HEAD"
                let total = Int(bytes[4]) | Int(bytes[5]) << 8
                let frameLen = total + 14
                if total < 8 { bytes.removeFirst(); continue }
                guard bytes.count >= frameLen else { return }
                let core = Data(bytes[6..<(6 + total)])
                bytes.removeFirst(frameLen)
                handleCore(core)
                continue
            }
            let payloadLen = Int(bytes[4]) | Int(bytes[5]) << 8
            let frameLen = 8 + payloadLen
            if payloadLen > 1024 { bytes.removeFirst(); continue }
            guard bytes.count >= frameLen else { return }
            let core = Data(bytes[0..<frameLen])
            bytes.removeFirst(frameLen)
            handleCore(core)
        }
    }

    private func handleCore(_ core: Data) {
        guard core.count >= 8 else { return }
        let opcode = UInt16(core[0]) << 8 | UInt16(core[1])
        let payload = [UInt8](core.dropFirst(8))
        DispatchQueue.main.async { self.apply(opcode: opcode, payload: payload) }
    }

    private func apply(opcode: UInt16, payload p: [UInt8]) {
        func level(_ raw: UInt8) -> Int? {
            let v = Int(raw & 0x7F)
            return v <= 100 ? v : nil
        }
        switch opcode {
        case 0x0005, 0x0009:
            guard p.count >= 3 else { return }
            batteryLeft = level(p[0]); batteryRight = level(p[1]); batteryCase = level(p[2])
            if let c = batteryCase {
                batteryCaseLast = c
                batteryCaseLastTime = DateFormatter.localizedString(
                    from: Date(), dateStyle: .none, timeStyle: .short)
            }
        case 0x0200, 0x0204:
            guard p.count >= 2 else { return }
            ancMode = Int(p[0]); if p[0] == 1 { ancSub = max(1, min(3, Int(p[1]))) }
        case 0x030C, 0x0311:
            hiRes = p.count >= 2 ? p[1] == 1 : p.first == 1
        case 0x030E, 0x0312:
            gameMode = p.first == 1 || p.first == 0x19
        case 0x0313, 0x0315:
            volumeBoost = p.first == 1 || p.first == 0x1D
        case 0x0402:
            inEarDetection = p.first == 1
        case 0x0404:
            guard p.count >= 2 else { return }
            inEarLeft = p[0] == 1; inEarRight = p[1] == 1
        case 0x0305, 0x0309:
            guard p.count >= 173, p[0] == 0x3F else { return }
            eqTemplate = Data(p.prefix(173))
            eqBands = (0..<10).map { i in
                let base = 13 + i * 16
                let gain = floatLE(p, base + 4)
                let freq = floatLE(p, base + 8)
                return EQBand(id: i, freqHz: Int(freq.rounded()),
                              gainDb: Double((gain * 100).rounded() / 100))
            }
        case 0x0100, 0x0105:
            guard p.count >= 16 else { return }
            var l: [Int: Int] = [:], r: [Int: Int] = [:]
            for i in stride(from: 0, to: 8, by: 2) where p[i] != 0 { l[Int(p[i])] = Int(p[i + 1]) }
            for i in stride(from: 8, to: 16, by: 2) where p[i] != 0 { r[Int(p[i])] = Int(p[i + 1]) }
            gesturesLeft = l; gesturesRight = r
        case 0x0401:
            guard p.count >= 2 else { return }
            fitResult = "Left \(p[0] == 1 ? "good seal" : "adjust tip") · " +
                        "Right \(p[1] == 1 ? "good seal" : "adjust tip")"
        default:
            break
        }
    }

    private func floatLE(_ bytes: [UInt8], _ offset: Int) -> Float {
        guard offset + 4 <= bytes.count else { return 0 }
        let bits = UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 |
                   UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
        return Float(bitPattern: bits)
    }

    // MARK: - Commands (routed by mode)

    func setANC(mode: Int) {
        let sub = mode == 1 ? ancSub : (mode == 2 ? 3 : 0)
        if self.mode == .bridge {
            bridgePost("/api/anc", ["mode": mode, "sub": sub])
        } else {
            send(opcode: 0x0201, payload: [UInt8(mode), UInt8(sub)])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.send(opcode: 0x0200)
            }
        }
        ancMode = mode
    }

    func setToggle(_ name: String, _ enabled: Bool) {
        let opcodes: [String: UInt16] = ["game_mode": 0x030F, "volume_boost": 0x0314,
                                          "in_ear_detection": 0x0403, "hi_res": 0x030D]
        if mode == .bridge {
            bridgePost("/api/toggle", ["name": name, "enabled": enabled])
        } else if let op = opcodes[name] {
            send(opcode: op, payload: [enabled ? 1 : 0])
        }
        log("\(name) -> \(enabled ? "on" : "off")")
    }

    func applyEQ(gains: [Double]) {
        guard gains.count == 10 else { return }
        if mode == .bridge {
            bridgePost("/api/eq", ["gains": gains])
            return
        }
        guard var payload = eqTemplate else {
            log("EQ not read from buds yet — wait for sync")
            return
        }
        for (i, g) in gains.enumerated() {
            let clamped = Float(max(-3.0, min(3.0, g)))
            let bits = clamped.bitPattern
            let base = 13 + i * 16 + 4
            payload[base] = UInt8(bits & 0xFF)
            payload[base + 1] = UInt8((bits >> 8) & 0xFF)
            payload[base + 2] = UInt8((bits >> 16) & 0xFF)
            payload[base + 3] = UInt8((bits >> 24) & 0xFF)
        }
        send(opcode: 0x0306, payload: [UInt8](payload))
        log("EQ applied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.send(opcode: 0x0305)
        }
    }

    func setGesture(earbud: Int, type: Int, func fn: Int) {
        if earbud == 0 { gesturesLeft[type] = fn } else { gesturesRight[type] = fn }
        if mode == .bridge {
            bridgePost("/api/gesture", ["earbud": earbud, "type": type, "func": fn])
        } else {
            send(opcode: 0x0102, payload: [UInt8(earbud), UInt8(type), UInt8(fn)])
        }
    }

    func findBuds(left: Bool, right: Bool) {
        if mode == .bridge {
            bridgePost("/api/find", ["left": left, "right": right])
        } else {
            send(opcode: 0x0405, payload: [left ? 1 : 0, right ? 1 : 0])
        }
    }

    func fitTest(start: Bool) {
        if start { fitResult = "Running… keep both buds in" }
        if mode == .bridge {
            bridgePost("/api/fit", ["start": start])
        } else {
            send(opcode: 0x0400, payload: [start ? 1 : 0])
        }
    }

    /// Buds often advertise unnamed. Probe strong unnamed devices one by
    /// one: connect, check for the fc9d control characteristics, keep the
    /// one that has them, disconnect and move on from the rest.
    func autoFindBuds() {
        let candidates = devices
            .filter { $0.likelyBuds || ($0.name == "(unnamed)" && $0.rssi > -75) }
            .sorted { $0.rssi > $1.rssi }
            .map { $0.id }
        guard !candidates.isEmpty else {
            log("No candidates yet - open the case near the phone and scan again")
            return
        }
        probeQueue = candidates
        probing = true
        log("Auto-find: probing \(candidates.count) candidate(s) for the buds control service")
        probeNext()
    }

    private func probeNext() {
        probeTimer?.invalidate()
        guard probing, !probeQueue.isEmpty else {
            probing = false
            if !controlReady { log("Auto-find finished - buds control service not found. Put buds in pairing mode (hold case button until LED pulses) and try again, or use Windows bridge.") }
            return
        }
        let id = probeQueue.removeFirst()
        guard let target = peripherals[id] else { probeNext(); return }
        peripheral = target
        target.delegate = self
        log("Probing \(target.name ?? "(unnamed)")…")
        central.connect(target, options: nil)
        probeTimer = Timer.scheduledTimer(withTimeInterval: 7, repeats: false) { [weak self] _ in
            guard let self, self.probing, !self.controlReady else { return }
            if let p = self.peripheral { self.central.cancelPeripheralConnection(p) }
        }
    }

    func refresh() {
        if mode == .bridge { bridgeFetchState() } else { syncAll() }
    }

    // MARK: - Windows bridge

    private var bridgeBase: String {
        let host = bridgeHost.trimmingCharacters(in: .whitespaces)
        return host.contains(":") ? "http://\(host)" : "http://\(host):8765"
    }

    func connectBridge() {
        UserDefaults.standard.set(bridgeHost, forKey: "bridgeHost")
        bridgeFetchState()
        bridgeTimer?.invalidate()
        bridgeTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            if self?.mode == .bridge { self?.bridgeFetchState() }
        }
    }

    private func bridgeFetchState() {
        guard let url = URL(string: bridgeBase + "/api/state") else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            DispatchQueue.main.async {
                guard let self, error == nil, let data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else {
                    self?.bridgeConnected = false
                    return
                }
                self.bridgeConnected = true
                self.applyBridgeState(obj)
            }
        }.resume()
    }

    private func bridgePost(_ path: String, _ body: [String: Any]) {
        guard let url = URL(string: bridgeBase + path) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req) { [weak self] data, _, error in
            DispatchQueue.main.async {
                if error != nil { self?.log("Bridge command failed — is Studio LAN mode running?") }
                self?.bridgeFetchState()
            }
        }.resume()
    }

    private func applyBridgeState(_ s: [String: Any]) {
        if let b = s["battery"] as? [String: Any] {
            batteryLeft = b["left"] as? Int
            batteryRight = b["right"] as? Int
            batteryCase = b["case"] as? Int
        }
        if let last = s["case_battery_last"] as? [String: Any] {
            batteryCaseLast = last["value"] as? Int
            if let t = last["t"] as? String, t.count >= 16 {
                batteryCaseLastTime = String(t.dropFirst(11).prefix(5))
            }
        }
        if let e = s["in_ear"] as? [String: Any] {
            inEarLeft = e["left"] as? Bool
            inEarRight = e["right"] as? Bool
        }
        if let a = s["anc"] as? [String: Any] {
            ancMode = a["mode"] as? Int
            if let sub = a["sub_mode"] as? Int, ancMode == 1 {
                ancSub = max(1, min(3, sub))
            }
        }
        gameMode = s["game_mode"] as? Bool ?? gameMode
        volumeBoost = s["volume_boost"] as? Bool ?? volumeBoost
        inEarDetection = s["in_ear_detection"] as? Bool ?? inEarDetection
        hiRes = s["hi_res"] as? Bool ?? hiRes
        connectedName = s["name"] as? String
        controlReady = s["connected"] as? Bool ?? false
        if let bands = s["eq_bands"] as? [[String: Any]], bands.count == 10 {
            eqBands = bands.enumerated().map { i, b in
                EQBand(id: i, freqHz: b["freq_hz"] as? Int ?? 0,
                       gainDb: b["gain_db"] as? Double ?? 0)
            }
        }
        if let g = s["gestures"] as? [String: Any] {
            func conv(_ d: Any?) -> [Int: Int] {
                guard let d = d as? [String: Any] else { return [:] }
                var out: [Int: Int] = [:]
                for (k, v) in d { if let ki = Int(k), let vi = v as? Int { out[ki] = vi } }
                return out
            }
            gesturesLeft = conv(g["left"])
            gesturesRight = conv(g["right"])
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension BudsManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothReady = central.state == .poweredOn
        log("Bluetooth state: \(central.state.rawValue)")
        if bluetoothReady && mode == .direct { startScan() }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        peripherals[peripheral.identifier] = peripheral
        let name = peripheral.name ??
            (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "(unnamed)"
        let advServices = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?
            .map { $0.uuidString }.joined(separator: ",") ?? ""
        let device = DiscoveredDevice(id: peripheral.identifier, name: name,
                                      rssi: RSSI.intValue, services: advServices)
        if let idx = devices.firstIndex(where: { $0.id == device.id }) {
            devices[idx] = device
        } else {
            devices.append(device)
        }
        // Auto-connect directly when the real buds appear by name.
        if name.lowercased().contains("moto buds"), connectedName == nil,
           !probing, !controlReady, !connecting {
            log("Found \(name) - connecting directly")
            connect(to: device)
        }
        devices.sort {
            let a = $0.likelyBuds
            let b = $1.likelyBuds
            if a != b { return a }
            return $0.rssi > $1.rssi
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        bluetoothState = .poweredOn
        connectedName = peripheral.name ?? "Moto Buds"
        log("Connected to \(connectedName ?? "device"), discovering services…")
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        log("Disconnected")
        connecting = false
        connectedName = nil
        controlReady = false
        writeChar = nil
        notifyChar = nil
        if probing { probeNext() }
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connecting = false
        log("Connect failed: \(error?.localizedDescription ?? "unknown")")
    }
}

// MARK: - CBPeripheralDelegate

extension BudsManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else {
            if probing { central.cancelPeripheralConnection(peripheral) }
            return
        }
        servicesInfo = []
        probePendingServices = services.count
        for service in services {
            servicesInfo.append("Service \(service.uuid.uuidString)")
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let chars = service.characteristics else { return }
        for ch in chars {
            let uuid = ch.uuid.uuidString.lowercased()
            servicesInfo.append("  Char \(ch.uuid.uuidString) props=\(ch.properties.rawValue)")
            if uuid.hasPrefix("fc9d0002") || uuid.hasPrefix("182b0105") || uuid.hasPrefix("182b0104") {
                writeChar = ch
                primaryWriteChar = ch
                peripheral.setNotifyValue(true, for: ch)
                log("Found WRITE characteristic \(ch.uuid.uuidString)")
            }
            if uuid.hasPrefix("fc9d0003") || uuid.hasPrefix("182b0106") {
                notifyChar = ch
                altWriteChar = ch
                peripheral.setNotifyValue(true, for: ch)
                log("Found NOTIFY characteristic \(ch.uuid.uuidString)")
            }
        }
        if probing && writeChar != nil && notifyChar != nil {
            probing = false
            probeTimer?.invalidate()
            log("Auto-find: these are the buds")
        }
        if probing {
            probePendingServices -= 1
            if probePendingServices <= 0 && !(writeChar != nil && notifyChar != nil) {
                log("Services on \(peripheral.name ?? "device"): \(servicesInfo.joined(separator: " | "))")
                if (peripheral.name ?? "").lowercased().contains("moto buds") {
                    probing = false
                    log("These ARE the buds but no fc9d/182b control characteristics found - see services above")
                } else {
                    log("Not the buds, trying next…")
                    central.cancelPeripheralConnection(peripheral)
                }
            }
        }
        if writeChar != nil && notifyChar != nil && !controlReady {
            controlReady = true
            log("Control channel ready — handshaking…")
            send(opcode: 0x0000)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.send(opcode: 0x000B, payload: [0xFC, 0xFF, 0x05, 0x00])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                self?.syncAll()
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        log("RX \(data.map { String(format: "%02x", $0) }.joined())")
        handleRX(data)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        log("Notify \(characteristic.uuid.uuidString) enabled=\(characteristic.isNotifying) err=\(error?.localizedDescription ?? "none")")
        if characteristic.isNotifying {
            send(opcode: 0x0000)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.send(opcode: 0x000B, payload: [0xFC, 0xFF, 0x05, 0x00])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.syncAll() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                guard let self, self.batteryLeft == nil else { return }
                self.framingStage += 1
                switch self.framingStage {
                case 1:
                    if let alt = self.altWriteChar { self.writeChar = alt }
                    self.log("Stage 1: core framing via fc9d0003")
                case 2:
                    if let prim = self.primaryWriteChar { self.writeChar = prim }
                    self.log("Stage 2: full HEAD/TAIL framing via fc9d0002")
                case 3:
                    if let alt = self.altWriteChar { self.writeChar = alt }
                    self.log("Stage 3: full HEAD/TAIL framing via fc9d0003")
                default:
                    self.log("All framing stages tried, no reply - retrying stage 3")
                }
                self.send(opcode: 0x0000)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.syncAll() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
                    guard let self, self.batteryLeft == nil, self.framingStage < 3 else { return }
                    self.retryStage()
                }
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { log("Write error: \(error.localizedDescription)") }
    }
}
