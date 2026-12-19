import Foundation
import CoreBluetooth
import Combine

@MainActor
final class MotoBudsBLEManager: NSObject, ObservableObject {
    // MARK: - Published State

    @Published var connectionState: ConnectionState = .idle
    @Published var protocolHealth: ProtocolHealth = .unknown
    @Published var discoveredDevices: [DiscoveredDevice] = []
    @Published var connectedName: String?
    @Published var rssi: Int?
    @Published var mtuWithResponse: Int?
    @Published var mtuWithoutResponse: Int?
    @Published var autoShowAllDevices: Bool = false

    // GATT Browser
    @Published var gattServices: [GATTServiceInfo] = []

    // Device Metadata (from 180A / 0x0000 / FE2C)
    @Published var manufacturer: String?
    @Published var modelNumber: String?
    @Published var firmwareVersion: String?
    @Published var hardwareVersion: String?
    @Published var fastPairModelID: String?
    @Published var accountKeyHexFromDevice: String?

    // Battery & Telemetry
    @Published var battery: BatterySnapshot = .empty
    @Published var lastSeenCaseBattery: Int?
    @Published var lastSeenCaseTimestamp: Date?

    // Audio & Controls
    @Published var ancMode: ANCMode = .off
    @Published var ancSubMode: ANCSubMode = .high
    @Published var eqPreset: EQPreset = .flat
    @Published var eqGains: [Double] = EQPreset.flat.gains
    @Published var hiResEnabled: Bool = false
    @Published var gameModeEnabled: Bool = false
    @Published var volumeBoostEnabled: Bool = false
    @Published var inEarDetectionEnabled: Bool = false
    @Published var gestures: GestureConfig = GestureConfig()

    // Find & Fit
    @Published var activeRingTarget: FindTarget?
    @Published var isFitTesting: Bool = false
    @Published var leftFitResult: FitResult = .unknown
    @Published var rightFitResult: FitResult = .unknown

    // Confirmation / Honesty
    @Published var unconfirmedWriteOpcode: String?
    @Published var lastACKSummary: String?
    @Published var encryptedPacketCount: Int = 0
    @Published var validFrameCount: Int = 0
    @Published var lastOpaqueHex: String?
    @Published var lastOpaqueEntropy: Double?
    @Published var nonceProbe = NonceProbeSummary()

    // Protocol & Probe Settings
    @Published var framingVariant: FramingVariant = .fullCoreLength
    @Published var crcScope: CRCScope = .headThroughCore
    @Published var useWriteWithResponse: Bool = true
    @Published var encryptTXWithKey: Bool = false
    @Published var matchedCipherMode: AESCipherMode?
    @Published var matchedCipherOffset: Int?
    @Published var hasSavedAESKey: Bool = false
    @Published var hapticsEnabled: Bool = HapticsManager.shared.isEnabled {
        didSet { HapticsManager.shared.isEnabled = hapticsEnabled }
    }

    // Logs
    @Published var logs: [DiagnosticEntry] = []

    // MARK: - Private BLE Properties

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var controlWriteChar: CBCharacteristic?
    private var controlNotifyChar: CBCharacteristic?
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var serviceMap: [String: GATTServiceInfo] = [:]
    private var characteristicIndex: [String: CBCharacteristic] = [:]

    private let streamParser = MotoStreamParser()
    private var sequenceNumber: UInt16 = 1
    private var pendingServicesCount = 0
    private var hasRunInitialHandshake = false
    private var lastTXTimestamp: Date?
    private var awaitingNonceProbeSlot: Int = 0
    private var rawEQTemplate: Data?
    private var rawGestureTemplate: Data?
    private var aesKey: Data?
    private var lastBatteryPollTimer: Timer?
    private var probeTask: Task<Void, Never>?

    private let lastPeripheralDefaultsKey = "motobuds.lastPeripheralUUID"
    private let lastCaseLevelDefaultsKey = "motobuds.lastCaseBattery"
    private let lastCaseDateDefaultsKey = "motobuds.lastCaseBatteryDate"

    private let controlWriteUUID = CBUUID(string: MotoUUID.controlWrite)
    private let controlNotifyUUID = CBUUID(string: MotoUUID.controlNotify)
    private let controlServiceUUID = CBUUID(string: MotoUUID.controlServiceShort)
    private let fastPairServiceUUID = CBUUID(string: MotoUUID.fastPairService)
    private let besVendorServiceUUID = CBUUID(string: MotoUUID.besVendorService)
    private let batteryServiceUUID = CBUUID(string: MotoUUID.batteryService)
    private let batteryLevelUUID = CBUUID(string: MotoUUID.batteryLevelChar)

    override init() {
        super.init()
        if let saved = KeychainStore.loadAESKey() {
            aesKey = saved
            hasSavedAESKey = true
        }
        if let savedCase = UserDefaults.standard.object(forKey: lastCaseLevelDefaultsKey) as? Int {
            lastSeenCaseBattery = savedCase
            lastSeenCaseTimestamp = UserDefaults.standard.object(forKey: lastCaseDateDefaultsKey) as? Date
        }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Public Connection API

    func startScanning() {
        guard central.state == .poweredOn else {
            log(.warn, "Cannot scan — Bluetooth state is \(describeState(central.state))")
            return
        }
        discoveredDevices.removeAll()
        discoveredPeripherals.removeAll()
        connectionState = .scanning
        HapticsManager.shared.selection()

        // First pick up already system-connected peripherals (paired Moto Buds Bass often stay hidden from advertising).
        let alreadyConnected = central.retrieveConnectedPeripherals(withServices: [
            controlServiceUUID,
            fastPairServiceUUID,
            besVendorServiceUUID,
            batteryServiceUUID
        ])
        for dev in alreadyConnected {
            registerDiscovered(dev, rssi: 0, advertisedServices: ["Connected"])
        }
        if !alreadyConnected.isEmpty {
            log(.sys, "Found \(alreadyConnected.count) system-connected BLE peripheral(s)")
        }

        // Also scan all nearby BLE advertisers so devices without FC9D in ADV packets still appear.
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false
        ])
        log(.sys, "Started BLE scan")
    }

    func stopScanning() {
        if central.isScanning {
            central.stopScan()
        }
        if case .scanning = connectionState {
            connectionState = .idle
        }
    }

    func connect(to device: DiscoveredDevice) {
        guard let target = discoveredPeripherals[device.id] else { return }
        stopScanning()
        prepareForNewConnection(target)
        central.connect(target, options: nil)
        HapticsManager.shared.impact(.medium)
    }

    func reconnectLastDevice() {
        guard central.state == .poweredOn else { return }
        if let uuidString = UserDefaults.standard.string(forKey: lastPeripheralDefaultsKey),
           let uuid = UUID(uuidString: uuidString),
           let stored = central.retrievePeripherals(withIdentifiers: [uuid]).first {
            stopScanning()
            prepareForNewConnection(stored)
            central.connect(stored, options: nil)
            log(.sys, "Reconnecting to saved peripheral \(stored.name ?? uuidString)")
            return
        }
        startScanning()
    }

    func disconnect() {
        probeTask?.cancel()
        stopBatteryPolling()
        guard let p = peripheral else {
            connectionState = .idle
            return
        }
        central.cancelPeripheralConnection(p)
        HapticsManager.shared.selection()
    }

    // MARK: - Keychain AES-128 Key Management

    func saveAESKey(hexString: String) -> Bool {
        guard let data = Data(hexString: hexString), data.count == 16 else {
            log(.warn, "AES-128 key must be exactly 16 bytes (32 hex chars)")
            return false
        }
        let ok = KeychainStore.saveAESKey(data)
        if ok {
            aesKey = data
            hasSavedAESKey = true
            matchedCipherMode = nil
            matchedCipherOffset = nil
            log(.ok, "Saved 16-byte AES/Account key to Keychain")
            HapticsManager.shared.notify(.success)
        }
        return ok
    }

    func clearAESKey() {
        KeychainStore.deleteAESKey()
        aesKey = nil
        hasSavedAESKey = false
        encryptTXWithKey = false
        matchedCipherMode = nil
        matchedCipherOffset = nil
        log(.sys, "Cleared AES/Account key from Keychain")
    }

    // MARK: - Protocol Commands

    func runHandshakeAndSync() {
        guard controlWriteChar != nil else {
            log(.warn, "Control write characteristic FC9D0002 not discovered yet")
            return
        }
        probeTask?.cancel()
        if let name = connectedName {
            connectionState = .handshaking(name)
        }
        log(.sys, "Starting handshake & full state sync (\(framingVariant.rawValue), CRC: \(crcScope.rawValue))")
        probeTask = Task { [weak self] in
            guard let self = self else { return }
            let sequence: [MotoOpcode] = [
                .profile,
                .sessionConfig,
                .accountKey,
                .battery,
                .ancGet,
                .eqGet,
                .hiResGet,
                .gameModeGet,
                .volumeBoostGet,
                .inEarGet,
                .gestureGet
            ]
            for opcode in sequence {
                if Task.isCancelled { return }
                self.sendCommand(opcode)
                try? await Task.sleep(nanoseconds: 220_000_000)
            }
            self.evaluateConnectionHealthAfterHandshake()
        }
    }

    func refreshBattery() {
        sendCommand(.battery)
        if let stdBattery = characteristicIndex[MotoUUID.batteryLevelChar.uppercased()] {
            peripheral?.readValue(for: stdBattery)
        }
    }

    func setANC(mode: ANCMode, subMode: ANCSubMode) {
        ancMode = mode
        ancSubMode = subMode
        unconfirmedWriteOpcode = "ANC (0x0201)"
        let payload = MotoBudsProtocol.ancPayload(mode: mode, subMode: subMode)
        sendCommand(.ancSet, payload: payload)
        HapticsManager.shared.impact(.medium)
    }

    func applyEQ(preset: EQPreset, gains: [Double]) {
        eqPreset = preset
        eqGains = gains
        unconfirmedWriteOpcode = "EQ (0x0306)"
        let payload = MotoBudsProtocol.eqPayload(preset: preset, gains: gains, template: rawEQTemplate)
        sendCommand(.eqSet, payload: payload)
        HapticsManager.shared.selection()
    }

    func setHiRes(_ enabled: Bool) {
        hiResEnabled = enabled
        unconfirmedWriteOpcode = "Hi-Res (0x030D)"
        sendCommand(.hiResSet, payload: MotoBudsProtocol.togglePayload(enabled))
        HapticsManager.shared.selection()
    }

    func setGameMode(_ enabled: Bool) {
        gameModeEnabled = enabled
        unconfirmedWriteOpcode = "Game Mode (0x030F)"
        sendCommand(.gameModeSet, payload: MotoBudsProtocol.togglePayload(enabled))
        HapticsManager.shared.selection()
    }

    func setVolumeBoost(_ enabled: Bool) {
        volumeBoostEnabled = enabled
        unconfirmedWriteOpcode = "Volume Boost (0x0314)"
        sendCommand(.volumeBoostSet, payload: MotoBudsProtocol.togglePayload(enabled))
        HapticsManager.shared.selection()
    }

    func setInEarDetection(_ enabled: Bool) {
        inEarDetectionEnabled = enabled
        unconfirmedWriteOpcode = "In-Ear (0x0403)"
        sendCommand(.inEarSet, payload: MotoBudsProtocol.togglePayload(enabled))
        HapticsManager.shared.selection()
    }

    func saveGestures(_ config: GestureConfig) {
        gestures = config
        unconfirmedWriteOpcode = "Gestures (0x0102)"
        let payload = MotoBudsProtocol.gestureSetPayload(config: config, template: rawGestureTemplate)
        sendCommand(.gestureSet, payload: payload)
        HapticsManager.shared.impact(.light)
    }

    func triggerFindMyBuds(target: FindTarget, ring: Bool) {
        activeRingTarget = ring ? target : nil
        unconfirmedWriteOpcode = "Find (0x0405)"
        let payload = MotoBudsProtocol.findMyBudsPayload(target: target, ring: ring)
        sendCommand(.findMyBuds, payload: payload)
        HapticsManager.shared.notify(ring ? .warning : .success)
    }

    func setFitTest(running: Bool) {
        isFitTesting = running
        if running {
            leftFitResult = .unknown
            rightFitResult = .unknown
        }
        unconfirmedWriteOpcode = "Fit Test (0x0400)"
        sendCommand(.fitSet, payload: MotoBudsProtocol.fitTestPayload(running: running))
        HapticsManager.shared.impact(.medium)
    }

    // MARK: - Diagnostics & Probes

    /// Sends the EXACT same `0x0000` frame twice (fixed seq=1) to distinguish
    /// random nonce / IV-counter encryption (changing RX) from static ciphertext / error token (identical RX).
    func runNonceProbe() {
        guard controlWriteChar != nil else {
            log(.warn, "Connect to FC9D before running nonce probe")
            return
        }
        probeTask?.cancel()
        nonceProbe = NonceProbeSummary(firstRXHex: nil, secondRXHex: nil, conclusion: "Running…")
        streamParser.reset()

        let fixedFrame = MotoBudsProtocol.encode(
            opcode: .profile,
            seq: 1,
            payload: [],
            framing: framingVariant,
            crcScope: crcScope
        )
        log(.sys, "Nonce probe: sending identical 0x0000 (seq=1) twice")

        probeTask = Task { [weak self] in
            guard let self = self else { return }
            self.awaitingNonceProbeSlot = 1
            self.writeRawData(fixedFrame, label: "Nonce Probe #1 (0x0000 seq=1)")
            try? await Task.sleep(nanoseconds: 900_000_000)
            if Task.isCancelled { return }
            self.awaitingNonceProbeSlot = 2
            self.writeRawData(fixedFrame, label: "Nonce Probe #2 (0x0000 seq=1)")
            try? await Task.sleep(nanoseconds: 900_000_000)
            self.awaitingNonceProbeSlot = 0
            self.finalizeNonceProbe()
        }
    }

    /// Cycles through framing variants and CRC scopes with `0x0000` to find which triggers plaintext RX.
    func runFramingMatrixProbe() {
        guard controlWriteChar != nil else {
            log(.warn, "Connect to FC9D before running framing probe")
            return
        }
        probeTask?.cancel()
        log(.sys, "Starting framing matrix probe (core vs HEAD+len variants)")

        probeTask = Task { [weak self] in
            guard let self = self else { return }
            let combos: [(FramingVariant, CRCScope, Bool)] = [
                (.fullCoreLength, .headThroughCore, true),
                (.fullCoreLength, .lengthThroughCore, true),
                (.fullCoreLength, .coreOnly, true),
                (.fullTotalLength, .headThroughCore, true),
                (.fullLengthWithCRC, .headThroughCore, true),
                (.coreOnly, .headThroughCore, true),
                (.fullCoreLength, .headThroughCore, false)
            ]
            for (framing, scope, withResp) in combos {
                if Task.isCancelled { return }
                let packet = MotoBudsProtocol.encode(
                    opcode: .profile,
                    seq: self.nextSeq(),
                    payload: [],
                    framing: framing,
                    crcScope: scope
                )
                self.writeRawData(
                    packet,
                    label: "Probe \(framing.rawValue) | CRC \(scope.rawValue) | \(withResp ? "WResp" : "WNoResp")",
                    overrideWithResponse: withResp
                )
                try? await Task.sleep(nanoseconds: 550_000_000)
            }
            self.log(.sys, "Framing matrix probe finished")
        }
    }

    func sendRawHex(_ hex: String, characteristicUUID: String? = nil) {
        guard let data = Data(hexString: hex) else {
            log(.warn, "Invalid hex string: \(hex)")
            return
        }
        if let uuid = characteristicUUID?.uppercased(), let target = characteristicIndex[uuid] {
            writeData(data, to: target, label: "Manual raw -> \(uuid.prefix(8))", overrideWithResponse: nil)
        } else {
            writeRawData(data, label: "Manual raw -> FC9D0002")
        }
    }

    func readCharacteristic(uuid: String) {
        guard let c = characteristicIndex[uuid.uppercased()] else { return }
        peripheral?.readValue(for: c)
        log(.sys, "Requested read on \(uuid)")
    }

    func toggleNotify(uuid: String) {
        guard let c = characteristicIndex[uuid.uppercased()] else { return }
        peripheral?.setNotifyValue(!c.isNotifying, for: c)
        log(.sys, "Set notify=\(!c.isNotifying) on \(uuid)")
    }

    func clearLogs() {
        logs.removeAll()
    }

    func exportDiagnosticReport() -> String {
        var lines = [String]()
        lines.append("=== Moto Buds Studio Diagnostic Report ===")
        lines.append("Date: \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("Bundle: com.prayag.motobudsstudio")
        lines.append("Device: \(connectedName ?? "Not connected") | RSSI: \(rssi.map { "\($0) dBm" } ?? "--")")
        lines.append("State: \(connectionState.title)")
        lines.append("Protocol Health: \(protocolHealth.rawValue)")
        lines.append("Framing: \(framingVariant.rawValue) | CRC: \(crcScope.rawValue)")
        lines.append("Write Type: \(useWriteWithResponse ? "withResponse" : "withoutResponse")")
        lines.append("MTU (withResp/noResp): \(mtuWithResponse.map(String.init) ?? "--") / \(mtuWithoutResponse.map(String.init) ?? "--")")
        lines.append("Valid Frames: \(validFrameCount) | Opaque/Encrypted RX: \(encryptedPacketCount)")
        if let hex = lastOpaqueHex, let ent = lastOpaqueEntropy {
            lines.append(String(format: "Last Opaque RX: %@ (%.2f bits/byte)", hex, ent))
        }
        if let conclusion = nonceProbe.conclusion {
            lines.append("Nonce Probe: \(conclusion)")
        }
        if let m = manufacturer { lines.append("Manufacturer (2A29): \(m)") }
        if let mo = modelNumber { lines.append("Model (2A24): \(mo)") }
        if let fw = firmwareVersion { lines.append("Firmware (2A26): \(fw)") }
        if let hw = hardwareVersion { lines.append("Hardware (2A27): \(hw)") }
        if let fp = fastPairModelID { lines.append("Fast Pair Model ID (FE2C1233): \(fp)") }
        if let ak = accountKeyHexFromDevice { lines.append("Account Key (0x0010): \(ak)") }

        lines.append("")
        lines.append("--- Discovered GATT Services ---")
        for svc in gattServices {
            lines.append("\(svc.uuid) (\(svc.label))")
            for ch in svc.characteristics {
                let notifyTag = ch.isNotifying ? " [NOTIFYING]" : ""
                let valTag = ch.lastValueHex.map { " val=\($0)" } ?? ""
                lines.append("  • \(ch.uuid) [\(ch.properties)]\(notifyTag)\(valTag)")
            }
        }

        lines.append("")
        lines.append("--- Packet Log (\(logs.count)) ---")
        for entry in logs {
            lines.append(entry.formattedLine)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Internal Helpers

    private func prepareForNewConnection(_ target: CBPeripheral) {
        peripheral = target
        target.delegate = self
        connectedName = target.name ?? "Moto Buds"
        connectionState = .connecting(connectedName ?? "Moto Buds")
        protocolHealth = .unknown
        gattServices.removeAll()
        serviceMap.removeAll()
        characteristicIndex.removeAll()
        controlWriteChar = nil
        controlNotifyChar = nil
        hasRunInitialHandshake = false
        validFrameCount = 0
        encryptedPacketCount = 0
        lastOpaqueHex = nil
        lastOpaqueEntropy = nil
        unconfirmedWriteOpcode = nil
        lastACKSummary = nil
        nonceProbe = NonceProbeSummary()
        streamParser.reset()
        UserDefaults.standard.set(target.identifier.uuidString, forKey: lastPeripheralDefaultsKey)
    }

    private func nextSeq() -> UInt16 {
        let current = sequenceNumber
        sequenceNumber = sequenceNumber == UInt16.max ? 1 : sequenceNumber + 1
        return current
    }

    private func sendCommand(_ opcode: MotoOpcode, payload: [UInt8] = []) {
        let seq = nextSeq()
        var packet = MotoBudsProtocol.encode(
            opcode: opcode,
            seq: seq,
            payload: payload,
            framing: framingVariant,
            crcScope: crcScope
        )
        if encryptTXWithKey, let key = aesKey {
            if let encrypted = MotoCrypto.encryptAES128(data: packet, key: key, mode: matchedCipherMode ?? .ecbNoPadding) {
                packet = encrypted
            } else {
                log(.warn, "AES TX encryption failed for \(opcode.label)")
            }
        }
        writeRawData(packet, label: "\(opcode.label) seq=\(seq)")
    }

    private func writeRawData(_ data: Data, label: String, overrideWithResponse: Bool? = nil) {
        guard let writeChar = controlWriteChar else {
            log(.warn, "Dropped TX (\(label)) — FC9D0002 unavailable")
            return
        }
        writeData(data, to: writeChar, label: label, overrideWithResponse: overrideWithResponse)
    }

    private func writeData(
        _ data: Data,
        to characteristic: CBCharacteristic,
        label: String,
        overrideWithResponse: Bool?
    ) {
        guard let p = peripheral else { return }
        let wantsResponse = overrideWithResponse ?? useWriteWithResponse
        let canWriteResp = characteristic.properties.contains(.write)
        let canWriteNoResp = characteristic.properties.contains(.writeWithoutResponse)

        let actualType: CBCharacteristicWriteType
        if wantsResponse && canWriteResp {
            actualType = .withResponse
        } else if !wantsResponse && canWriteNoResp {
            actualType = .withoutResponse
        } else if canWriteResp {
            actualType = .withResponse
        } else {
            actualType = .withoutResponse
        }

        let maxLen = max(20, p.maximumWriteValueLength(for: actualType))
        lastTXTimestamp = Date()

        var offset = 0
        var chunkIndex = 0
        while offset < data.count {
            let end = min(offset + maxLen, data.count)
            let chunk = data.subdata(in: offset..<end)
            p.writeValue(chunk, for: characteristic, type: actualType)
            offset = end
            chunkIndex += 1
        }

        let chunkSuffix = chunkIndex > 1 ? " (\(chunkIndex) chunks, max=\(maxLen))" : ""
        log(.tx, "\(label) · \(data.count)B\(chunkSuffix)", detail: data.hexString)
    }

    private func handleIncomingControlData(_ data: Data) {
        let deltaMS: String
        if let last = lastTXTimestamp {
            deltaMS = String(format: "+%.0fms", Date().timeIntervalSince(last) * 1000.0)
        } else {
            deltaMS = "async"
        }

        if awaitingNonceProbeSlot == 1 {
            nonceProbe.firstRXHex = data.hexString
        } else if awaitingNonceProbeSlot == 2 {
            nonceProbe.secondRXHex = data.hexString
        }

        let packets = streamParser.feed(data, aesKey: aesKey)
        if packets.isEmpty {
            log(.rx, "Fragment buffered (\(data.count)B, \(deltaMS))", detail: data.hexString)
            return
        }

        for packet in packets {
            switch packet {
            case .frame(let frame):
                validFrameCount += 1
                protocolHealth = frame.wasWrapped ? .plaintextHEAD : .plaintextCore
                if let name = connectedName {
                    connectionState = .connected(name)
                }
                let crcText = frame.crcValid.map { $0 ? "CRC OK(\(frame.matchedCRCScope?.rawValue ?? ""))" : "CRC FAIL" } ?? "no-CRC"
                log(.ok, "RX \(frame.knownOpcode?.label ?? String(format: "0x%04X", frame.opcode)) · \(crcText) · \(deltaMS)", detail: frame.payload.hexString)
                processFrame(frame)

            case .decryptedFrame(let frame, let mode, let offset):
                validFrameCount += 1
                protocolHealth = .aesDecrypted
                matchedCipherMode = mode
                matchedCipherOffset = offset
                if let name = connectedName {
                    connectionState = .connected(name)
                }
                log(.ok, "RX DECRYPTED (\(mode.rawValue) @+\(offset)) \(frame.knownOpcode?.label ?? String(format: "0x%04X", frame.opcode))", detail: frame.payload.hexString)
                processFrame(frame)

            case .opaque(let raw, let entropy):
                encryptedPacketCount += 1
                lastOpaqueHex = raw.hexString
                lastOpaqueEntropy = entropy
                let blockHint = raw.count == 16 ? "exact AES-128 block (16B)" : (raw.count == 20 ? "20B (16B block+4B or ATT MTU-23)" : "\(raw.count)B")
                log(
                    .warn,
                    String(format: "Opaque RX · %@ · entropy %.2f b/B · %@", blockHint, entropy, deltaMS),
                    detail: "\(raw.hexString)\nASCII: \(raw.asciiPreview)"
                )
                if validFrameCount == 0, let name = connectedName {
                    protocolHealth = .opaqueEncrypted
                    connectionState = .encryptedBlocked(name)
                }
            }
        }
    }

    private func processFrame(_ frame: MotoFrame) {
        if frame.isSuccess {
            lastACKSummary = "\(frame.knownOpcode?.label ?? String(format: "0x%04X", frame.opcode)) OK"
            if let op = frame.knownOpcode, [.ancSet, .eqSet, .hiResSet, .gameModeSet, .volumeBoostSet, .inEarSet, .gestureSet, .findMyBuds, .fitSet].contains(op) {
                unconfirmedWriteOpcode = nil
                HapticsManager.shared.notify(.success)
            }
        } else {
            lastACKSummary = "\(frame.knownOpcode?.label ?? String(format: "0x%04X", frame.opcode)) ERR=0x\(String(format: "%02X", frame.result))"
            HapticsManager.shared.notify(.error)
        }

        switch frame.knownOpcode {
        case .profile:
            let text = frame.payload.asciiPreview.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            if !text.isEmpty {
                firmwareVersion = text
            }

        case .battery, .batteryEvent:
            if var parsed = MotoBudsProtocol.parseBattery(frame.payload) {
                if let c = parsed.caseLevel {
                    lastSeenCaseBattery = c
                    lastSeenCaseTimestamp = Date()
                    UserDefaults.standard.set(c, forKey: lastCaseLevelDefaultsKey)
                    UserDefaults.standard.set(lastSeenCaseTimestamp, forKey: lastCaseDateDefaultsKey)
                } else {
                    // 0xFF sentinel means buds are out of the case; preserve last-seen separately.
                    parsed.caseLevel = nil
                }
                battery = parsed
            }

        case .accountKey:
            if !frame.payload.isEmpty {
                accountKeyHexFromDevice = frame.payload.hexString
                log(.ok, "Device returned Account Key candidate (\(frame.payload.count)B)", detail: frame.payload.hexString)
            }

        case .ancGet, .ancSet:
            if let parsed = MotoBudsProtocol.parseANC(frame.payload) {
                ancMode = parsed.mode
                ancSubMode = parsed.subMode
            }

        case .eqGet:
            if frame.payload.count == 173 {
                rawEQTemplate = frame.payload
            }
            if let parsed = MotoBudsProtocol.parseEQ(frame.payload) {
                eqPreset = parsed.preset
                eqGains = parsed.gains
            }

        case .hiResGet, .hiResSet:
            if let v = MotoBudsProtocol.parseToggle(frame.payload) { hiResEnabled = v }

        case .gameModeGet, .gameModeSet:
            if let v = MotoBudsProtocol.parseToggle(frame.payload) { gameModeEnabled = v }

        case .volumeBoostGet, .volumeBoostSet:
            if let v = MotoBudsProtocol.parseToggle(frame.payload) { volumeBoostEnabled = v }

        case .inEarGet, .inEarSet:
            if let v = MotoBudsProtocol.parseToggle(frame.payload) { inEarDetectionEnabled = v }

        case .gestureGet:
            if frame.payload.count >= 6 {
                rawGestureTemplate = frame.payload
            }
            if let parsed = MotoBudsProtocol.parseGestures(frame.payload) {
                gestures = parsed
            }

        case .fitStatus:
            if let parsed = MotoBudsProtocol.parseFitStatus(frame.payload) {
                leftFitResult = parsed.left
                rightFitResult = parsed.right
                isFitTesting = false
                HapticsManager.shared.notify(.success)
            }

        default:
            break
        }
    }

    private func evaluateConnectionHealthAfterHandshake() {
        guard let name = connectedName else { return }
        if validFrameCount > 0 {
            connectionState = .connected(name)
            startBatteryPolling()
        } else if encryptedPacketCount > 0 {
            protocolHealth = .opaqueEncrypted
            connectionState = .encryptedBlocked(name)
            log(.warn, "Handshake returned opaque/encrypted RX only. Run Nonce Probe in Diagnostics or provide 16-byte Account/AES key.")
        } else {
            connectionState = .connected(name)
            log(.warn, "Handshake completed with no RX on FC9D0003. Try Framing Matrix Probe in Diagnostics.")
        }
    }

    private func finalizeNonceProbe() {
        guard let a = nonceProbe.firstRXHex, let b = nonceProbe.secondRXHex else {
            nonceProbe.conclusion = "Incomplete — did not receive 2 replies. Check framing/write type."
            log(.warn, "Nonce probe incomplete")
            return
        }
        if a == b {
            nonceProbe.conclusion = "Identical RX for identical TX — static block (AES-ECB, fixed error frame, or obfuscated reply)."
        } else {
            nonceProbe.conclusion = "Changing RX for identical TX — dynamic nonce / challenge / CBC-IV / counter encryption detected!"
        }
        log(.sys, "Nonce probe result: \(nonceProbe.conclusion ?? "")")
    }

    private func startBatteryPolling() {
        stopBatteryPolling()
        lastBatteryPollTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.validFrameCount > 0 else { return }
                self.refreshBattery()
            }
        }
    }

    private func stopBatteryPolling() {
        lastBatteryPollTimer?.invalidate()
        lastBatteryPollTimer = nil
    }

    private func registerDiscovered(_ p: CBPeripheral, rssi: Int, advertisedServices: [String], advName: String? = nil) {
        discoveredPeripherals[p.identifier] = p
        let displayName = (p.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? p.name : advName)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (displayName?.isEmpty == false) ? displayName! : "Unknown (\(p.identifier.uuidString.prefix(4)))"

        let matchesMoto = resolvedName.localizedCaseInsensitiveContains("moto")
            || resolvedName.localizedCaseInsensitiveContains("buds")
            || advertisedServices.contains { s in
                let u = s.uppercased()
                return u.contains("FC9D") || u.contains("FE2C") || u.contains("01000100") || u == "Connected"
            }

        guard autoShowAllDevices || matchesMoto else { return }

        let entry = DiscoveredDevice(
            id: p.identifier,
            name: resolvedName,
            rssi: rssi,
            advertisedServices: advertisedServices
        )
        if let idx = discoveredDevices.firstIndex(where: { $0.id == entry.id }) {
            discoveredDevices[idx] = entry
        } else {
            discoveredDevices.append(entry)
        }
        discoveredDevices.sort { $0.rssi > $1.rssi }
    }

    private func serviceLabel(for uuid: String) -> String {
        let u = uuid.uppercased()
        if u.contains("FC9D") { return "Lenovo/Moto Control" }
        if u.contains("FE2C") { return "Google Fast Pair (GFPS)" }
        if u.contains("01000100") { return "BES Vendor / OTA" }
        if u == "180F" { return "Battery Service" }
        if u == "180A" { return "Device Information" }
        if u == "1800" { return "Generic Access" }
        if u == "1801" { return "Generic Attribute" }
        return "Custom Service"
    }

    private func describeProperties(_ props: CBCharacteristicProperties) -> String {
        var list = [String]()
        if props.contains(.read) { list.append("R") }
        if props.contains(.write) { list.append("W") }
        if props.contains(.writeWithoutResponse) { list.append("WNR") }
        if props.contains(.notify) { list.append("N") }
        if props.contains(.indicate) { list.append("I") }
        return list.joined(separator: ",")
    }

    private func describeState(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "poweredOn"
        case .poweredOff: return "poweredOff"
        case .unauthorized: return "unauthorized"
        case .unsupported: return "unsupported"
        case .resetting: return "resetting"
        default: return "unknown"
        }
    }

    private func log(_ direction: LogDirection, _ summary: String, detail: String? = nil) {
        let entry = DiagnosticEntry(timestamp: Date(), direction: direction, summary: summary, detail: detail)
        logs.append(entry)
        if logs.count > 250 {
            logs.removeFirst(logs.count - 250)
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension MotoBudsBLEManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn:
                if case .bluetoothOff = self.connectionState {
                    self.connectionState = .idle
                }
                self.log(.sys, "Bluetooth powered on")
            case .poweredOff:
                self.connectionState = .bluetoothOff
                self.log(.warn, "Bluetooth is turned off")
            case .unauthorized:
                self.connectionState = .unauthorized
                self.log(.warn, "Bluetooth permission denied in iOS Settings")
            default:
                break
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        Task { @MainActor in
            if let existing = self.discoveredDevices.first(where: { $0.id == peripheral.identifier }),
               existing.rssi >= RSSI.intValue && serviceUUIDs.isEmpty {
                return
            }
            self.registerDiscovered(peripheral, rssi: RSSI.intValue, advertisedServices: serviceUUIDs, advName: advName)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            let name = peripheral.name ?? "Moto Buds"
            self.connectedName = name
            self.connectionState = .discovering(name)
            self.mtuWithResponse = peripheral.maximumWriteValueLength(for: .withResponse)
            self.mtuWithoutResponse = peripheral.maximumWriteValueLength(for: .withoutResponse)
            self.log(
                .ok,
                "Connected to \(name) · maxWrite WResp=\(self.mtuWithResponse ?? 0)B / WNoResp=\(self.mtuWithoutResponse ?? 0)B"
            )
            peripheral.readRSSI()
            peripheral.discoverServices(nil)
            HapticsManager.shared.notify(.success)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.connectionState = .disconnected("Connection failed")
            self.log(.warn, "Failed to connect: \(error?.localizedDescription ?? "unknown error")")
            HapticsManager.shared.notify(.error)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.stopBatteryPolling()
            self.probeTask?.cancel()
            self.controlWriteChar = nil
            self.controlNotifyChar = nil
            self.connectionState = .disconnected(error?.localizedDescription)
            self.log(.warn, "Disconnected: \(error?.localizedDescription ?? "clean disconnect")")
        }
    }
}

// MARK: - CBPeripheralDelegate

extension MotoBudsBLEManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil else { return }
        Task { @MainActor in
            self.rssi = RSSI.intValue
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            if let error = error {
                self.log(.warn, "Service discovery error: \(error.localizedDescription)")
                return
            }
            let services = peripheral.services ?? []
            self.pendingServicesCount = services.count
            self.log(.sys, "Discovered \(services.count) GATT service(s)")
            for svc in services {
                let id = svc.uuid.uuidString.uppercased()
                self.serviceMap[id] = GATTServiceInfo(
                    id: id,
                    uuid: id,
                    label: self.serviceLabel(for: id),
                    characteristics: []
                )
                peripheral.discoverCharacteristics(nil, for: svc)
            }
            self.gattServices = Array(self.serviceMap.values).sorted { $0.uuid < $1.uuid }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            let svcID = service.uuid.uuidString.uppercased()
            if let error = error {
                self.log(.warn, "Char discovery error on \(svcID): \(error.localizedDescription)")
                return
            }
            var infos = [GATTCharacteristicInfo]()
            for ch in service.characteristics ?? [] {
                let chID = ch.uuid.uuidString.uppercased()
                self.characteristicIndex[chID] = ch
                infos.append(GATTCharacteristicInfo(
                    id: chID,
                    uuid: chID,
                    serviceUUID: svcID,
                    properties: self.describeProperties(ch.properties),
                    isNotifying: ch.isNotifying,
                    lastValueHex: nil,
                    lastValueASCII: nil
                ))

                if ch.uuid == self.controlWriteUUID {
                    self.controlWriteChar = ch
                    self.log(.ok, "Found control WRITE: \(chID) [\(self.describeProperties(ch.properties))]")
                } else if ch.uuid == self.controlNotifyUUID {
                    self.controlNotifyChar = ch
                    self.log(.ok, "Found control NOTIFY: \(chID) [\(self.describeProperties(ch.properties))] — subscribing…")
                    peripheral.setNotifyValue(true, for: ch)
                }

                // Read safe metadata characteristics automatically.
                let safeReadable: Set<String> = [
                    MotoUUID.batteryLevelChar,
                    MotoUUID.manufacturerChar,
                    MotoUUID.modelNumberChar,
                    MotoUUID.firmwareRevChar,
                    MotoUUID.hardwareRevChar,
                    MotoUUID.fastPairModelID
                ]
                if safeReadable.contains(chID), ch.properties.contains(.read) {
                    peripheral.readValue(for: ch)
                }
            }
            self.serviceMap[svcID]?.characteristics = infos
            self.gattServices = Array(self.serviceMap.values).sorted { $0.uuid < $1.uuid }

            self.pendingServicesCount = max(0, self.pendingServicesCount - 1)
            if self.pendingServicesCount == 0 && self.controlWriteChar != nil && self.controlNotifyChar == nil && !self.hasRunInitialHandshake {
                self.hasRunInitialHandshake = true
                self.log(.warn, "No FC9D0003 notify char found — check GATT Browser")
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            let chID = characteristic.uuid.uuidString.uppercased()
            let svcID = characteristic.service?.uuid.uuidString.uppercased() ?? ""
            if let error = error {
                let ns = error as NSError
                let authHint = (ns.domain == CBATTErrorDomain && (ns.code == CBATTError.insufficientEncryption.rawValue || ns.code == CBATTError.insufficientAuthentication.rawValue))
                    ? " [PAIRING/ENCRYPTION REQUIRED]"
                    : ""
                self.log(.warn, "Notify error on \(chID): \(error.localizedDescription) (code \(ns.code))\(authHint)")
                return
            }

            if var svc = self.serviceMap[svcID],
               let idx = svc.characteristics.firstIndex(where: { $0.id == chID }) {
                svc.characteristics[idx].isNotifying = characteristic.isNotifying
                self.serviceMap[svcID] = svc
                self.gattServices = Array(self.serviceMap.values).sorted { $0.uuid < $1.uuid }
            }

            self.log(.ok, "Notify \(characteristic.isNotifying ? "ON" : "OFF") for \(chID)")
            if characteristic.uuid == self.controlNotifyUUID && characteristic.isNotifying && !self.hasRunInitialHandshake {
                self.hasRunInitialHandshake = true
                self.runHandshakeAndSync()
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let error = error else { return }
        Task { @MainActor in
            let ns = error as NSError
            let chID = characteristic.uuid.uuidString.uppercased()
            self.log(.warn, "Write error on \(chID): \(error.localizedDescription) (CBATT code \(ns.code))")
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            let chID = characteristic.uuid.uuidString.uppercased()
            let svcID = characteristic.service?.uuid.uuidString.uppercased() ?? ""
            if let error = error {
                let ns = error as NSError
                self.log(.warn, "Read/Notify error on \(chID): \(error.localizedDescription) (CBATT code \(ns.code))")
                return
            }
            guard let data = characteristic.value else { return }

            if var svc = self.serviceMap[svcID],
               let idx = svc.characteristics.firstIndex(where: { $0.id == chID }) {
                svc.characteristics[idx].lastValueHex = data.hexString
                svc.characteristics[idx].lastValueASCII = data.asciiPreview
                self.serviceMap[svcID] = svc
                self.gattServices = Array(self.serviceMap.values).sorted { $0.uuid < $1.uuid }
            }

            if characteristic.uuid == self.controlNotifyUUID {
                self.handleIncomingControlData(data)
                return
            }

            switch chID {
            case MotoUUID.batteryLevelChar:
                if let level = data.first, level <= 100 {
                    if self.battery.leftLevel == nil && self.battery.rightLevel == nil {
                        self.battery = BatterySnapshot(
                            leftLevel: Int(level),
                            rightLevel: nil,
                            caseLevel: nil,
                            leftCharging: nil,
                            rightCharging: nil,
                            caseCharging: nil,
                            leftInEar: nil,
                            rightInEar: nil,
                            source: "180F"
                        )
                        if self.protocolHealth == .unknown {
                            self.protocolHealth = .standardBatteryOnly
                        }
                    }
                    self.log(.ok, "Standard GATT Battery (2A19): \(level)%")
                }
            case MotoUUID.manufacturerChar:
                self.manufacturer = String(data: data, encoding: .utf8)
            case MotoUUID.modelNumberChar:
                self.modelNumber = String(data: data, encoding: .utf8)
            case MotoUUID.firmwareRevChar:
                self.firmwareVersion = String(data: data, encoding: .utf8)
            case MotoUUID.hardwareRevChar:
                self.hardwareVersion = String(data: data, encoding: .utf8)
            case MotoUUID.fastPairModelID:
                self.fastPairModelID = data.spacedHexString
                self.log(.sys, "Fast Pair Model ID (FE2C1233): \(data.spacedHexString)")
            default:
                self.log(.rx, "Other char \(chID.prefix(8)) (\(data.count)B)", detail: data.hexString)
            }
        }
    }
}
