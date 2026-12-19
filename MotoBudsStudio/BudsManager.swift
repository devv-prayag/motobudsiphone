import Foundation
import CoreBluetooth
import UIKit
import CommonCrypto
import CryptoKit

// Moto Buds Bass - fresh build. Protocol: core header opcode BE, type, result,
// payloadLen LE, seq LE, payload. BLE documented core-only to FC9D0002,
// notify FC9D0003. Fallbacks auto-tested on connect, results logged.
@MainActor final class BudsManager: NSObject, ObservableObject {
    @Published var btOn = false
    @Published var connected = false
    @Published var controlReady = false
    @Published var status = "Searching for buds…"
    @Published var devices: [(id: UUID, name: String, rssi: Int)] = []
    @Published var batteryL: Int?
    @Published var batteryR: Int?
    @Published var batteryCase: Int?
    @Published var caseLastSeen: String?
    @Published var ancMode = 2 // 0 off 1 anc 2 transparency
    @Published var ancStrength = 2
    @Published var gameMode = false
    @Published var volumeBoost = false
    @Published var inEar = true
    @Published var hiRes = false
    @Published var eqGains: [Double] = Array(repeating: 0, count: 10)
    @Published var logLines: [String] = []
    @Published var validRX = 0
    @Published var opaqueRX = 0
    @Published var winning = "testing…"

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var writeChar: CBCharacteristic?   // FC9D0002
    private var notifyChar: CBCharacteristic?  // FC9D0003
    private var readChars: [CBCharacteristic] = []
    private var candidateKeys: [Data] = [Data(count: 16)]
    private var seq: UInt16 = 0
    private var framing = 0 // 0 core, 1 HEAD
    private var eqTemplate: Data?
    private var rxBuffer = Data()
    private var probeTask: Task<Void, Never>?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
        if let c = UserDefaults.standard.object(forKey: "caseBattery") as? Int {
            batteryCase = c
            caseLastSeen = UserDefaults.standard.string(forKey: "caseSeen")
        }
    }
    func log(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        logLines.append("[\(f.string(from: Date()))] \(s)")
        if logLines.count > 200 { logLines.removeFirst(logLines.count - 200) }
    }
    func report() -> String {
        "Moto Buds Studio fresh\nStatus: \(status)\nWinning: \(winning)\nValid/Opaque RX: \(validRX)/\(opaqueRX)\nBattery L\(batteryL.map(String.init) ?? "--") R\(batteryR.map(String.init) ?? "--") Case\(batteryCase.map(String.init) ?? "--")\n\n" + logLines.joined(separator: "\n")
    }
    func scan() {
        guard central.state == .poweredOn else { status = "Bluetooth is off"; return }
        status = "Searching for buds…"
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        for p in central.retrieveConnectedPeripherals(withServices: [CBUUID(string: "FC9D")]) { connect(p) }
    }
    func connect(_ p: CBPeripheral) {
        if connected || peripheral === p { return }
        peripheral = p; p.delegate = self
        status = "Connecting…"
        central.stopScan()
        central.connect(p)
    }
    func disconnect() { if let p = peripheral { central.cancelPeripheralConnection(p) } }

    // MARK: packet
    private func packet(_ opcode: UInt16, _ payload: [UInt8] = [], framing: Int? = nil) -> Data {
        seq &+= 1
        var core = Data([UInt8(opcode >> 8), UInt8(opcode & 0xFF), 0x80, 0,
                         UInt8(payload.count & 0xFF), UInt8(payload.count >> 8),
                         UInt8(seq & 0xFF), UInt8(seq >> 8)])
        core.append(contentsOf: payload)
        if (framing ?? self.framing) == 0 { return core }
        var out = Data("HEAD".utf8)
        out.append(UInt8(core.count & 0xFF)); out.append(UInt8(core.count >> 8))
        out.append(core)
        let crc = CRC32.checksum(out)
        out.append(contentsOf: [UInt8(crc & 0xFF), UInt8((crc >> 8) & 0xFF), UInt8((crc >> 16) & 0xFF), UInt8(crc >> 24)])
        out.append(Data("TAIL".utf8))
        return out
    }
    private func send(_ opcode: UInt16, _ payload: [UInt8] = [], to ch: CBCharacteristic? = nil,
                      framing: Int? = nil, withResponse: Bool = true, label: String = "") {
        guard let p = peripheral, let c = ch ?? writeChar else { return }
        let data = packet(opcode, payload, framing: framing)
        log("TX \(label) op=\(String(format: "%04X", opcode)) ->\(c.uuid.uuidString.prefix(8)) \(data.hex)")
        p.writeValue(data, for: c, type: withResponse ? .withResponse : .withoutResponse)
    }
    func refresh() {
        for op: UInt16 in [0x0005, 0x0200, 0x0305, 0x030C, 0x030E, 0x0313, 0x0402] { send(op) }
    }
    // MARK: features
    func setANC(_ mode: Int) {
        ancMode = mode
        let sub: UInt8 = mode == 1 ? UInt8(ancStrength) : (mode == 2 ? 3 : 0)
        send(0x0201, [UInt8(mode), sub], label: "ANC")
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
    func setToggle(_ op: UInt16, _ on: Bool) { send(op, [on ? 1 : 0], label: "toggle") }
    func applyEQ() {
        guard var t = eqTemplate, t.count >= 173 else { log("EQ template not read yet"); return }
        for i in 0..<10 {
            var g = Float(eqGains[i])
            let off = 1 + 12 + i * 16 + 4
            withUnsafeBytes(of: &g) { t.replaceSubrange(off..<off+4, with: $0) }
        }
        send(0x0306, [UInt8](t), label: "EQ")
    }
    @Published var aesKeyHex = ""
    func saveKeyAndRetry() {
        UserDefaults.standard.set(aesKeyHex, forKey: "aesKey")
        log("Key saved, re-probing")
        validRX = 0; autoProbe()
    }
    private func tryDecrypt(_ data: Data) -> Data? {
        let hex = (UserDefaults.standard.string(forKey: "aesKey") ?? "").filter { $0.isHexDigit }
        var keys = candidateKeys
        if hex.count == 32 {
            var key = Data(); var i = hex.startIndex
            while i < hex.endIndex { let j = hex.index(i, offsetBy: 2); key.append(UInt8(hex[i..<j], radix: 16) ?? 0); i = j }
            keys.insert(key, at: 0)
        }
        for key in keys {
            if let dec = decrypt(data, key: key) { return dec }
        }
        return nil
    }
    private func decrypt(_ data: Data, key: Data) -> Data? {
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var outLen = 0
        let status = out.withUnsafeMutableBytes { o in
            data.withUnsafeBytes { d in
                key.withUnsafeBytes { k in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode), k.baseAddress, kCCKeySizeAES128,
                            nil, d.baseAddress, data.count, o.baseAddress, o.count, &outLen)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        out.count = outLen
        let plausible = out.starts(with: Data("HEAD".utf8)) || (out.count >= 4 && (out[2] == 0x20 || out[2] == 0x40 || out[2] == 0x80))
        guard plausible else { return nil }
        log("DECRYPTED key=\(key.hex) \(out.hex)")
        return out
    }
    func findBuds() { send(0x0405, [1], label: "find") }
    func fitTest() { send(0x0400, [1], label: "fit") }

    // MARK: auto probe: one install settles framing/characteristic
    private func autoProbe() {
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            // 1 documented: core -> 0002
            let variants: [(String, Int, CBCharacteristic?, Bool)] = [
                ("core->0002 WResp", 0, self.writeChar, true),
                ("core->0002 WNoResp", 0, self.writeChar, false),
                ("HEAD->0002 WResp", 1, self.writeChar, true),
                ("core->0003 WResp", 0, self.notifyChar, true),
                ("HEAD->0003 WResp", 1, self.notifyChar, true),
            ]
            for ch in self.readChars { self.peripheral?.readValue(for: ch) }
            try? await Task.sleep(nanoseconds: 500_000_000)
            // MIPP probe: 02 40 + P256 pubkey to 0002 then 0003
            let priv = P256.KeyAgreement.PrivateKey()
            let pub = priv.publicKey.rawRepresentation
            for (nm, ch) in [("MIPP->0002", self.writeChar), ("MIPP->0003", self.notifyChar)] {
                guard let ch else { continue }
                if self.validRX > 0 { break }
                var d = Data([0x02, 0x40]); d.append(pub)
                self.log("PROBE \(nm) \(d.hex)")
                self.peripheral?.writeValue(d, for: ch, type: .withResponse)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            for (name, fr, ch, wr) in variants {
                if Task.isCancelled || self.validRX > 0 { break }
                self.log("PROBE \(name)")
                self.send(0x0000, to: ch, framing: fr, withResponse: wr, label: name)
                try? await Task.sleep(nanoseconds: 700_000_000)
                if self.validRX > 0 {
                    self.framing = fr
                    if ch === self.notifyChar { self.writeChar = ch }
                    self.winning = name
                    break
                }
            }
            if self.validRX > 0 {
                self.controlReady = true
                self.status = "Connected"
                self.log("CONTROL READY via \(self.winning)")
                self.send(0x000B, [0xFC, 0xFF, 0x05, 0x00], label: "config")
                try? await Task.sleep(nanoseconds: 300_000_000)
                self.refresh()
            } else {
                self.winning = "none yet"
                self.status = "Connected - buds not replying in readable form"
                self.log("No valid reply in any variant. Share diagnostics.")
            }
        }
    }

    private func handleRX(_ data: Data, from ch: CBCharacteristic) {
        log("RX \(ch.uuid.uuidString.prefix(8)) \(data.count)B \(data.hex)")
        let u = ch.uuid.uuidString.uppercased()
        if data.count == 16 { candidateKeys.append(data) }
        guard u.hasPrefix("FC9D0002") || u.hasPrefix("FC9D0003") else { return }
        rxBuffer.append(data)
        // try parse HEAD frame or core frame from buffer
        while rxBuffer.count >= 8 {
            var frame: Data?
            if rxBuffer.starts(with: Data("HEAD".utf8)) {
                guard let tail = rxBuffer.range(of: Data("TAIL".utf8)) else { break }
                let total = tail.upperBound
                frame = rxBuffer.subdata(in: 6..<(total - 8)) // core
                rxBuffer.removeSubrange(0..<total)
            } else {
                let len = Int(rxBuffer[4]) | Int(rxBuffer[5]) << 8
                guard len <= 500, rxBuffer.count >= 8 + len else {
                    // opaque block
                    opaqueRX += 1
                    if let dec = self.tryDecrypt(Data(rxBuffer.prefix(16))) {
                        rxBuffer = dec; continue
                    }
                    rxBuffer.removeAll(); return
                }
                frame = rxBuffer.subdata(in: 0..<(8 + len))
                rxBuffer.removeSubrange(0..<(8 + len))
            }
            guard let f = frame, f.count >= 8 else { break }
            let op = UInt16(f[0]) << 8 | UInt16(f[1])
            let payload = f.dropFirst(8)
            validRX += 1
            decode(op, Data(payload))
        }
    }
    private func decode(_ op: UInt16, _ p: Data) {
        log("DECODE op=\(String(format: "%04X", op)) payload=\(p.hex)")
        switch op {
        case 0x0005, 0x0009:
            guard p.count >= 3 else { return }
            func pct(_ b: UInt8) -> Int? { let v = Int(b & 0x7F); return v <= 100 ? v : nil }
            batteryL = pct(p[0]); batteryR = pct(p[1])
            if let c = pct(p[2]) {
                batteryCase = c
                let f = DateFormatter(); f.dateFormat = "HH:mm"
                caseLastSeen = f.string(from: Date())
                UserDefaults.standard.set(c, forKey: "caseBattery")
                UserDefaults.standard.set(caseLastSeen, forKey: "caseSeen")
            }
        case 0x0200, 0x0204:
            guard p.count >= 2 else { return }
            ancMode = Int(p[0]); if p[0] == 1 { ancStrength = max(1, min(3, Int(p[1]))) }
        case 0x0305, 0x0309:
            eqTemplate = p
            if p.count >= 173 {
                for i in 0..<10 {
                    let off = 1 + 12 + i * 16 + 4
                    eqGains[i] = Double(p.subdata(in: off..<off+4).withUnsafeBytes { $0.load(as: Float.self) })
                }
            }
        case 0x030C, 0x0311: hiRes = p.first.map { $0 != 0 } ?? hiRes
        case 0x030E, 0x0312: gameMode = p.first.map { $0 != 0 } ?? gameMode
        case 0x0313, 0x0315: volumeBoost = p.first.map { $0 != 0 } ?? volumeBoost
        case 0x0402, 0x0404: inEar = p.first.map { $0 != 0 } ?? inEar
        default: break
        }
    }
}
extension Data { var hex: String { map { String(format: "%02x", $0) }.joined() } }
enum CRC32 {
    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for b in data {
            crc ^= UInt32(b)
            for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1 }
        }
        return crc ^ 0xFFFFFFFF
    }
}
extension BudsManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) {
        Task { @MainActor in
            self.btOn = c.state == .poweredOn
            if self.btOn { self.scan() } else { self.status = "Bluetooth is off" }
        }
    }
    nonisolated func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                                    advertisementData: [String: Any], rssi: NSNumber) {
        Task { @MainActor in
            let name = p.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "Unknown"
            self.peripherals[p.identifier] = p
            if let i = self.devices.firstIndex(where: { $0.id == p.identifier }) {
                self.devices[i] = (p.identifier, name, rssi.intValue)
            } else { self.devices.append((p.identifier, name, rssi.intValue)) }
            self.devices.sort { $0.rssi > $1.rssi }
            if name.lowercased().contains("moto buds"), !self.connected { self.connect(p) }
        }
    }
    nonisolated func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        Task { @MainActor in
            self.connected = true; self.status = "Connected - testing control…"
            self.log("Connected \(p.name ?? "")")
            p.discoverServices(nil)
        }
    }
    nonisolated func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.connected = false; self.controlReady = false
            self.writeChar = nil; self.notifyChar = nil; self.peripheral = nil
            self.status = "Disconnected - searching…"
            self.scan()
        }
    }
}
extension BudsManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in self.log("Services: \((p.services ?? []).map { $0.uuid.uuidString }.joined(separator: ",")) err=\(String(describing: error))") }
        for s in p.services ?? [] { p.discoverCharacteristics(nil, for: s) }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        Task { @MainActor in
            for ch in s.characteristics ?? [] {
                let u = ch.uuid.uuidString.uppercased()
                self.log("CHAR \(u) props=\(ch.properties.rawValue)")
                if u.hasPrefix("FC9D0002") { self.writeChar = ch; p.setNotifyValue(true, for: ch) }
                if u.hasPrefix("FC9D0003") { self.notifyChar = ch; p.setNotifyValue(true, for: ch) }
                if ch.properties.contains(.read) { self.readChars.append(ch) }
            }
            if self.writeChar != nil, self.notifyChar != nil { self.autoProbe() }
        }
    }
    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard let d = ch.value else { return }
        Task { @MainActor in self.handleRX(d, from: ch) }
    }
}
