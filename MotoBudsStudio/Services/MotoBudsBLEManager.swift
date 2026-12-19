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

    // Device Metadata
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

    // Confirmation & Diagnostics
    @Published var unconfirmedWriteOpcode: String?
    @Published var lastACKSummary: String?
    @Published var txPacketCount: Int = 0
    @Published var rxPacketCount: Int = 0
    @Published var encryptedPacketCount: Int = 0
    @Published var validFrameCount: Int = 0
    @Published var lastTXHex: String?
    @Published var lastRXHex: String?
    @Published var lastRXSource: String?
    @Published var lastOpaqueHex: String?
    @Published var lastOpaqueEntropy: Double?
    @Published var nonceProbe = NonceProbeSummary()
    @Published var autoProbe = AutoProbeStatus()

    // Protocol Settings (Default: exact full HEAD framing + WNoResp fallback)
    @Published var framingVariant: FramingVariant = .fullCoreLength
    @Published var crcScope: CRCScope = .headThroughCore
    @Published var useWriteWithResponse: Bool = true
    @Published var hapticsEnabled: Bool = HapticsManager.shared.isEnabled {
        didSet { HapticsManager.shared.isEnabled = hapticsEnabled }
    }

    // Logs (most recent appended at end)
    @Published var logs: [DiagnosticEntry] = []

    // MARK: - Private BLE Properties

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var controlWriteChars: [CBCharacteristic] = []
    private var controlNotifyChars: [CBCharacteristic] = []
    private var primaryWriteChar: CBCharacteristic?
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var serviceMap: [String: GATTServiceInfo] = [:]
    private var characteristicIndex: [String: CBCharacteristic] = [:]
    private var pendingNotifySubscriptions = Set<String>()

    private let streamParser = MotoStreamParser()
    private var sequenceNumber: UInt16 = 1
    private var pendingServicesCount = 0
    private var hasStartedAutoPipeline = false
    private var autoStartTimer: Timer?
    private var lastTXTimestamp: Date?
    private var awaitingNonceProbeSlot: Int = 0
    private var rawEQTemplate: Data?
    private var rawGestureTemplate: Data?
    private var rawFastPairModelID: Data?
    private var rawDeviceAccountKey: Data?
    private var matchedDecryptHit: AutoDecryptHit?
    private var lastBatteryPollTimer: Timer?
    private var probeTask: Task<Void, Never>?

    private let lastPeripheralDefaultsKey = "motobuds.lastPeripheralUUID"
    private let lastCaseLevelDefaultsKey = "motobuds.lastCaseBattery"
    private let lastCaseDateDefaultsKey = "motobuds.lastCaseBatteryDate"

    private let controlServiceUUID = CBUUID(string: MotoUUID.controlServiceShort)
    private let controlWriteUUID = CBUUID(string: MotoUUID.controlWrite)
    private let controlNotifyUUID = CBUUID(string: MotoUUID.controlNotify)
    private let fastPairServiceUUID = CBUUID(string: MotoUUID.fastPairService)
    private let besVendorServiceUUID = CBUUID(string: MotoUUID.besVendorService)
    private let batteryServiceUUID = CBUUID(string: MotoUUID.batteryService)

    override init() {
        super.init()
        if let saved = KeychainStore.loadAESKey() {
            rawDeviceAccountKey = saved
            accountKeyHexFromDevice = saved.hexString
        }
        if let savedCase = UserDefaults.standard.object(forKey: lastCaseLevelDefaultsKey) as? Int {
            lastSeenCaseBattery = savedCase
            lastSeenCaseTimestamp = UserDefaults.standard.object(forKey: lastCaseDateDefaultsKey) as? Date
        }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Connection API

    func startScanning() {
        guard central.state == .poweredOn else {
            log(.warn, "Bluetooth state is \(describeState(central.state))")
            return
        }
        discoveredDevices.removeAll()
        discoveredPeripherals.removeAll()
        connectionState = .scanning
        HapticsManager.shared.selection()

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
            log(.sys, "Found \(alreadyConnected.count) system-connected peripheral(s)")
        }

        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false
        ])
        log(.sys, "Scanning BLE…")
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
            log(.sys, "Reconnecting to \(stored.name ?? uuidString)")
            return
        }
        startScanning()
    }

    func disconnect() {
        probeTask?.cancel()
        autoStartTimer?.invalidate()
        autoStartTimer = nil
        stopBatteryPolling()
        autoProbe.isRunning = false
        guard let p = peripheral else {
            connectionState = .idle
            return
        }
        central.cancelPeripheralConnection(p)
        HapticsManager.shared.selection()
    }

    // MARK: - Protocol Actions

    func runAutoDiagnosticPipeline() {
        guard !controlWriteChars.isEmpty || primaryWriteChar != nil else {
            log(.warn, "No writable FC9D characteristic discovered yet")
            return
        }
        probeTask?.cancel()
        autoProbe = AutoProbeStatus(phase: "Starting…", isRunning: true, winningConfig: nil, autoDecryptResult: nil)
        nonceProbe = NonceProbeSummary(firstRXHex: nil, secondRXHex: nil, conclusion: "Pending…")
        streamParser.reset()

        if let name = connectedName {
            connectionState = .handshaking(name)
        }

        probeTask = Task { [weak self] in
            guard let self = self else { return }

            // Wait briefly for metadata reads (FE2C1233 / 180A) so auto-AES candidates are populated.
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }

            // Phase 0: Documented BLE framing - core-only to FC9D0002, notify FC9D0003.
            self.autoProbe.phase = "0/3 Core-only FC9D0002"
            if let ch0002 = self.controlWriteChars.first(where: { $0.uuid.uuidString.uppercased().hasPrefix("FC9D0002") }) {
                for (op, seq, payload) in [(MotoOpcode.profile, UInt16(1), [UInt8]()), (.sessionConfig, UInt16(2), [0xFC,0xFF,0x05,0x00]), (.accountKey, UInt16(3), []), (.battery, UInt16(4), [])] {
                    let pkt = MotoBudsProtocol.encode(opcode: op, seq: seq, payload: payload, framing: .coreOnly)
                    self.writeData(pkt, to: ch0002, label: "Core \(op) ->0002 WResp", overrideWithResponse: true)
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if self.validFrameCount > 0 { break }
                }
                if self.validFrameCount == 0 {
                    for (op, seq) in [(MotoOpcode.profile, UInt16(1)), (.battery, UInt16(2))] {
                        let pkt = MotoBudsProtocol.encode(opcode: op, seq: seq, framing: .coreOnly)
                        self.writeData(pkt, to: ch0002, label: "Core \(op) ->0002 WNoResp", overrideWithResponse: false)
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        if self.validFrameCount > 0 { break }
                    }
                }
                if self.validFrameCount > 0 {
                    self.framingVariant = .coreOnly
                    self.primaryWriteChar = ch0002
                    self.autoProbe.winningConfig = "Core-only FC9D0002 PLAINTEXT"
                    self.log(.ok, "CORE-ONLY PLAINTEXT WORKS - syncing")
                    for op in [MotoOpcode.battery, .ancGet, .eqGet, .hiResGet, .gameModeGet, .volumeBoostGet, .inEarGet, .gestureGet] {
                        self.sendCommand(op)
                        try? await Task.sleep(nanoseconds: 250_000_000)
                    }
                    self.autoProbe.isRunning = false
                    self.autoProbe.phase = "Plaintext Ready"
                    self.evaluateConnectionHealthAfterHandshake()
                    return
                }
                self.log(.warn, "Core-only FC9D0002: no valid plaintext")
            }

            // Phase 1: Default full HEAD+coreLen+core+CRC32(LE)+TAIL on FC9D0002 (WResp then WNoResp).
            self.autoProbe.phase = "1/3 Default HEAD TX"
            let basePacket = MotoBudsProtocol.encode(
                opcode: .profile,
                seq: 1,
                payload: [],
                framing: .fullCoreLength,
                crcScope: .headThroughCore
            )

            let beforeRX = self.rxPacketCount
            self.awaitingNonceProbeSlot = 1
            if let primary = self.primaryWriteChar {
                self.log(.sys, "Phase 1A: Full HEAD TX (seq=1) -> \(primary.uuid.uuidString.prefix(8)) [WResp]")
                self.writeData(basePacket, to: primary, label: "Profile 0x0000 [HEAD,WResp]", overrideWithResponse: true)
            }
            try? await Task.sleep(nanoseconds: 650_000_000)
            if Task.isCancelled { return }

            var preferredWriteResp = true
            if self.rxPacketCount == beforeRX, let primary = self.primaryWriteChar {
                self.log(.sys, "Phase 1B: Full HEAD TX (seq=1) -> \(primary.uuid.uuidString.prefix(8)) [WNoResp, 20B chunks]")
                self.writeData(basePacket, to: primary, label: "Profile 0x0000 [HEAD,WNoResp]", overrideWithResponse: false)
                try? await Task.sleep(nanoseconds: 650_000_000)
                if Task.isCancelled { return }
                if self.rxPacketCount > beforeRX {
                    preferredWriteResp = false
                    self.useWriteWithResponse = false
                    self.autoProbe.winningConfig = "HEAD+CRC(LE) · WNoResp (20B)"
                }
            } else if self.rxPacketCount > beforeRX {
                self.autoProbe.winningConfig = "HEAD+CRC(LE) · WResp"
            }

            // Phase 2: Auto Nonce Probe (send exact same HEAD packet seq=1 a second time).
            self.autoProbe.phase = "2/3 Auto Nonce Probe"
            self.awaitingNonceProbeSlot = 2
            if let primary = self.primaryWriteChar {
                self.writeData(
                    basePacket,
                    to: primary,
                    label: "Nonce#2 0x0000 seq=1",
                    overrideWithResponse: preferredWriteResp
                )
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
            if Task.isCancelled { return }
            self.awaitingNonceProbeSlot = 0
            self.finalizeNonceProbe()

            // Phase 3: If no valid plaintext frame yet, sweep framing matrix across FC9D write chars.
            if self.validFrameCount == 0 {
                self.autoProbe.phase = "3/3 Framing Matrix"
                await self.executeFramingMatrixInternal()
            }

            // Phase 4: Send full state query sequence on the best config so battery/ANC/EQ update if plaintext worked.
            if !Task.isCancelled {
                self.autoProbe.phase = "Syncing state…"
                let queries: [MotoOpcode] = [
                    .sessionConfig, .accountKey, .battery, .ancGet, .eqGet,
                    .hiResGet, .gameModeGet, .volumeBoostGet, .inEarGet, .gestureGet
                ]
                for op in queries {
                    if Task.isCancelled { return }
                    self.sendCommand(op)
                    try? await Task.sleep(nanoseconds: 180_000_000)
                }
            }

            self.autoProbe.isRunning = false
            self.autoProbe.phase = self.validFrameCount > 0 ? "Plaintext Ready" : (self.rxPacketCount > 0 ? "Opaque RX Captured" : "No RX on FC9D")
            self.evaluateConnectionHealthAfterHandshake()
        }
    }

    func saveAESKey(hexString: String) -> Bool {
        let clean = hexString.filter { $0.isHexDigit }
        guard clean.count == 32 else { return false }
        var bytes: [UInt8] = []
        var i = clean.startIndex
        while i < clean.endIndex {
            let j = clean.index(i, offsetBy: 2)
            guard let b = UInt8(clean[i..<j], radix: 16) else { return false }
            bytes.append(b); i = j
        }
        return KeychainStore.saveAESKey(Data(bytes))
    }
    @Published var encryptTXWithKey = false
    @Published var matchedCipherMode: AESCipherMode?
    @Published var matchedCipherOffset: Int?
    func clearAESKey() { KeychainStore.deleteAESKey() }
    var hasSavedAESKey: Bool { KeychainStore.loadAESKey() != nil }
    func sendRawHex(_ hex: String) {
        let clean = hex.filter { $0.isHexDigit }
        var bytes: [UInt8] = []
        var i = clean.startIndex
        while i < clean.endIndex {
            let j = clean.index(i, offsetBy: 2, limitedBy: clean.endIndex) ?? clean.endIndex
            if let b = UInt8(clean[i..<j], radix: 16) { bytes.append(b) }
            i = j
        }
        guard let ch = primaryWriteChar ?? controlWriteChars.first, let peripheral else { return }
        peripheral.writeValue(Data(bytes), for: ch, type: .withResponse)
        log(.tx, "Raw hex \(clean)")
    }

    func runHandshakeAndSync() {
        runAutoDiagnosticPipeline()
    }

    func runNonceProbe() {
        guard let primary = primaryWriteChar else {
            log(.warn, "Connect to FC9D first")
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
            self.writeData(fixedFrame, to: primary, label: "Nonce#1 0x0000 seq=1", overrideWithResponse: self.useWriteWithResponse)
            try? await Task.sleep(nanoseconds: 750_000_000)
            if Task.isCancelled { return }
            self.awaitingNonceProbeSlot = 2
            self.writeData(fixedFrame, to: primary, label: "Nonce#2 0x0000 seq=1", overrideWithResponse: self.useWriteWithResponse)
            try? await Task.sleep(nanoseconds: 750_000_000)
            self.awaitingNonceProbeSlot = 0
            self.finalizeNonceProbe()
        }
    }

    func runFramingMatrixProbe() {
        probeTask?.cancel()
        autoProbe.isRunning = true
        autoProbe.phase = "Framing Matrix…"
        probeTask = Task { [weak self] in
            guard let self = self else { return }
            await self.executeFramingMatrixInternal()
            self.autoProbe.isRunning = false
            self.autoProbe.phase = self.validFrameCount > 0 ? "Plaintext Ready" : (self.rxPacketCount > 0 ? "Opaque RX Captured" : "No RX on FC9D")
        }
    }

    private func executeFramingMatrixInternal() async {
        let combos: [(FramingVariant, CRCScope, Bool)] = [
            (.fullCoreLength, .headThroughCore, true),
            (.fullCoreLength, .headThroughCore, false),
            (.fullCoreLength, .lengthThroughCore, false),
            (.fullCoreLength, .coreOnly, false),
            (.fullCoreLengthBE, .headThroughCore, false),
            (.fullTotalLength, .headThroughCore, false),
            (.fullLengthWithCRC, .headThroughCore, false),
            (.coreOnly, .headThroughCore, false)
        ]

        let targets = controlWriteChars.isEmpty ? (primaryWriteChar.map { [$0] } ?? []) : controlWriteChars
        for target in targets {
            let shortID = String(target.uuid.uuidString.prefix(8))
            for (framing, scope, withResp) in combos {
                if Task.isCancelled { return }
                let beforeRX = rxPacketCount
                let beforeValid = validFrameCount
                let packet = MotoBudsProtocol.encode(
                    opcode: .profile,
                    seq: nextSeq(),
                    payload: [],
                    framing: framing,
                    crcScope: scope
                )
                writeData(
                    packet,
                    to: target,
                    label: "[\(shortID)] \(framing.rawValue) | \(scope.rawValue) | \(withResp ? "WResp" : "WNoResp")",
                    overrideWithResponse: withResp
                )
                try? await Task.sleep(nanoseconds: 420_000_000)

                if validFrameCount > beforeValid {
                    framingVariant = framing
                    crcScope = scope
                    useWriteWithResponse = withResp
                    primaryWriteChar = target
                    autoProbe.winningConfig = "\(shortID) · \(framing.rawValue) · \(withResp ? "WResp" : "WNoResp")"
                    log(.ok, "MATRIX MATCH: \(autoProbe.winningConfig ?? "")")
                    return
                } else if rxPacketCount > beforeRX && autoProbe.winningConfig == nil {
                    framingVariant = framing
                    crcScope = scope
                    useWriteWithResponse = withResp
                    primaryWriteChar = target
                    autoProbe.winningConfig = "\(shortID) · \(framing.rawValue) · \(withResp ? "WResp" : "WNoResp") (RX seen)"
                }
            }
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
        sendCommand(.ancSet, payload: MotoBudsProtocol.ancPayload(mode: mode, subMode: subMode))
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
        sendCommand(.findMyBuds, payload: MotoBudsProtocol.findMyBudsPayload(target: target, ring: ring))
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

    func readCharacteristic(uuid: String) {
        guard let c = characteristicIndex[uuid.uppercased()] else { return }
        peripheral?.readValue(for: c)
        log(.sys, "Read \(uuid.prefix(8))")
    }

    func toggleNotify(uuid: String) {
        guard let c = characteristicIndex[uuid.uppercased()] else { return }
        peripheral?.setNotifyValue(!c.isNotifying, for: c)
        log(.sys, "Notify=\(!c.isNotifying) on \(uuid.prefix(8))")
    }

    func clearLogs() {
        logs.removeAll()
    }

    func exportDiagnosticReport() -> String {
        var lines = [String]()
        lines.append("=== Moto Buds Studio v1.1 Report ===")
        lines.append("Date: \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("Device: \(connectedName ?? "Not connected") | RSSI: \(rssi.map { "\($0) dBm" } ?? "--")")
        lines.append("State: \(connectionState.title) | Health: \(protocolHealth.rawValue)")
        lines.append("MTU WResp/WNoResp: \(mtuWithResponse.map(String.init) ?? "--") / \(mtuWithoutResponse.map(String.init) ?? "--")")
        lines.append("TX/RX Packets: \(txPacketCount) / \(rxPacketCount) (Valid \(validFrameCount), Opaque \(encryptedPacketCount))")
        lines.append("Winning Config: \(autoProbe.winningConfig ?? "--")")
        lines.append("Auto Decrypt: \(autoProbe.autoDecryptResult ?? "No candidate matched")")
        if let tx = lastTXHex { lines.append("Last TX: \(tx)") }
        if let rx = lastRXHex { lines.append("Last RX (\(lastRXSource ?? "?")): \(rx)") }
        if let hex = lastOpaqueHex, let ent = lastOpaqueEntropy {
            lines.append(String(format: "Last Opaque RX: %@ (%.2f b/B)", hex, ent))
        }
        if let c = nonceProbe.conclusion { lines.append("Nonce Probe: \(c)") }
        if let fp = fastPairModelID { lines.append("FE2C1233 Model ID: \(fp)") }
        if let ak = accountKeyHexFromDevice { lines.append("Device 0x0010 Key: \(ak)") }
        lines.append("")
        lines.append("--- GATT Services ---")
        for svc in gattServices {
            lines.append("\(svc.uuid) (\(svc.label))")
            for ch in svc.characteristics {
                let n = ch.isNotifying ? " [N=ON]" : ""
                let v = ch.lastValueHex.map { " val=\($0)" } ?? ""
                lines.append("  • \(ch.uuid) [\(ch.properties)]\(n)\(v)")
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
        autoStartTimer?.invalidate()
        autoStartTimer = nil
        probeTask?.cancel()
        peripheral = target
        target.delegate = self
        connectedName = target.name ?? "Moto Buds"
        connectionState = .connecting(connectedName ?? "Moto Buds")
        protocolHealth = .unknown
        gattServices.removeAll()
        serviceMap.removeAll()
        characteristicIndex.removeAll()
        controlWriteChars.removeAll()
        controlNotifyChars.removeAll()
        primaryWriteChar = nil
        pendingNotifySubscriptions.removeAll()
        hasStartedAutoPipeline = false
        txPacketCount = 0
        rxPacketCount = 0
        validFrameCount = 0
        encryptedPacketCount = 0
        lastTXHex = nil
        lastRXHex = nil
        lastRXSource = nil
        lastOpaqueHex = nil
        lastOpaqueEntropy = nil
        unconfirmedWriteOpcode = nil
        lastACKSummary = nil
        matchedDecryptHit = nil
        nonceProbe = NonceProbeSummary()
        autoProbe = AutoProbeStatus()
        streamParser.reset()
        UserDefaults.standard.set(target.identifier.uuidString, forKey: lastPeripheralDefaultsKey)
    }

    private func nextSeq() -> UInt16 {
        let current = sequenceNumber
        sequenceNumber = sequenceNumber == UInt16.max ? 1 : sequenceNumber + 1
        return current
    }

    private func currentDecryptCandidates() -> [AutoDecryptCandidate] {
        MotoCrypto.buildAutoCandidates(
            deviceAccountKey: rawDeviceAccountKey,
            fastPairModelID: rawFastPairModelID,
            modelString: modelNumber,
            firmwareString: firmwareVersion,
            manufacturerString: manufacturer
        )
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
        if let hit = matchedDecryptHit, let key = hit.key, hit.mode != "XOR" {
            let mode: AESCipherMode = hit.mode.contains("CBC") ? .cbcZeroIV : .ecbNoPadding
            if let enc = MotoCrypto.encryptAES128(data: packet, key: key, mode: mode) {
                packet = enc
            }
        }
        guard let target = primaryWriteChar ?? controlWriteChars.first else {
            log(.warn, "Dropped \(opcode.label) — no FC9D write char")
            return
        }
        writeData(packet, to: target, label: "\(opcode.label) seq=\(seq)", overrideWithResponse: nil)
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
        txPacketCount += 1
        lastTXHex = data.hexString

        var offset = 0
        var chunkCount = 0
        while offset < data.count {
            let end = min(offset + maxLen, data.count)
            let chunk = Data(data[offset..<end])
            p.writeValue(chunk, for: characteristic, type: actualType)
            offset = end
            chunkCount += 1
        }

        let modeTag = actualType == .withResponse ? "WResp" : "WNoResp"
        let chunkTag = chunkCount > 1 ? " · \(chunkCount)x≤\(maxLen)B" : ""
        log(.tx, "\(label) · \(data.count)B [\(modeTag)\(chunkTag)]", detail: data.hexString)
    }

    private func handleIncomingControlData(_ data: Data, sourceUUID: String) {
        let shortSrc = String(sourceUUID.prefix(8))
        let deltaMS: String
        if let last = lastTXTimestamp {
            deltaMS = String(format: "+%.0fms", Date().timeIntervalSince(last) * 1000.0)
        } else {
            deltaMS = "async"
        }

        rxPacketCount += 1
        lastRXHex = data.hexString
        lastRXSource = shortSrc

        if awaitingNonceProbeSlot == 1 && nonceProbe.firstRXHex == nil {
            nonceProbe.firstRXHex = data.hexString
        } else if awaitingNonceProbeSlot == 2 && nonceProbe.secondRXHex == nil {
            nonceProbe.secondRXHex = data.hexString
        }

        let candidates = currentDecryptCandidates()
        let packets = streamParser.feed(data, candidates: candidates)
        if packets.isEmpty {
            log(.rx, "[\(shortSrc)] Fragment buffered (\(data.count)B, \(deltaMS))", detail: data.hexString)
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
                log(.ok, "[\(shortSrc)] RX \(frame.knownOpcode?.label ?? String(format: "0x%04X", frame.opcode)) · \(crcText) · \(deltaMS)", detail: frame.payload.hexString)
                processFrame(frame)

            case .decryptedFrame(let frame, let hit):
                validFrameCount += 1
                matchedDecryptHit = hit
                protocolHealth = .aesDecrypted
                autoProbe.autoDecryptResult = "MATCH: \(hit.label) · \(hit.mode) @+\(hit.offset)"
                if let name = connectedName {
                    connectionState = .connected(name)
                }
                log(.ok, "[\(shortSrc)] AUTO-DECRYPTED (\(hit.label) / \(hit.mode) @+\(hit.offset)) \(frame.knownOpcode?.label ?? String(format: "0x%04X", frame.opcode))", detail: frame.payload.hexString)
                processFrame(frame)

            case .opaque(let raw, let entropy):
                encryptedPacketCount += 1
                lastOpaqueHex = raw.hexString
                lastOpaqueEntropy = entropy
                autoProbe.autoDecryptResult = "Tried \(candidates.count) AES + 255 XOR keys — no plaintext match"
                let hint = raw.count == 16 ? "16B AES block" : (raw.count == 20 ? "20B (16B+4B / MTU-23)" : "\(raw.count)B")
                log(
                    .warn,
                    String(format: "[%@] Opaque RX · %@ · %.2f b/B · %@", shortSrc, hint, entropy, deltaMS),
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
            if !text.isEmpty { firmwareVersion = text }

        case .battery, .batteryEvent:
            if var parsed = MotoBudsProtocol.parseBattery(frame.payload) {
                if let c = parsed.caseLevel {
                    lastSeenCaseBattery = c
                    lastSeenCaseTimestamp = Date()
                    UserDefaults.standard.set(c, forKey: lastCaseLevelDefaultsKey)
                    UserDefaults.standard.set(lastSeenCaseTimestamp, forKey: lastCaseDateDefaultsKey)
                } else {
                    parsed.caseLevel = nil
                }
                battery = parsed
            }

        case .accountKey:
            if !frame.payload.isEmpty {
                rawDeviceAccountKey = frame.payload
                accountKeyHexFromDevice = frame.payload.hexString
                if frame.payload.count == 16 {
                    _ = KeychainStore.saveAESKey(frame.payload)
                }
                log(.ok, "Account key received (\(frame.payload.count)B)", detail: frame.payload.hexString)
            }

        case .ancGet, .ancSet:
            if let parsed = MotoBudsProtocol.parseANC(frame.payload) {
                ancMode = parsed.mode
                ancSubMode = parsed.subMode
            }

        case .eqGet:
            if frame.payload.count == 173 { rawEQTemplate = frame.payload }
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
            if frame.payload.count >= 6 { rawGestureTemplate = frame.payload }
            if let parsed = MotoBudsProtocol.parseGestures(frame.payload) { gestures = parsed }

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
        } else {
            connectionState = .connected(name)
        }
    }

    private func finalizeNonceProbe() {
        guard let a = nonceProbe.firstRXHex, let b = nonceProbe.secondRXHex else {
            nonceProbe.conclusion = rxPacketCount == 0
                ? "No RX received yet — trying framing matrix."
                : "Got 1 RX only — trying framing matrix."
            return
        }
        nonceProbe.conclusion = (a == b)
            ? "Identical RX for identical TX — static block (AES-ECB or fixed error token)."
            : "Different RX for identical TX — dynamic nonce / IV / counter encryption!"
        log(.sys, "Nonce probe: \(nonceProbe.conclusion ?? "")")
    }

    private func scheduleAutoPipelineIfReady(force: Bool = false) {
        guard !hasStartedAutoPipeline else { return }
        guard !controlWriteChars.isEmpty else { return }
        guard force || pendingNotifySubscriptions.isEmpty else { return }
        hasStartedAutoPipeline = true
        autoStartTimer?.invalidate()
        autoStartTimer = nil
        runAutoDiagnosticPipeline()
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

        let entry = DiscoveredDevice(id: p.identifier, name: resolvedName, rssi: rssi, advertisedServices: advertisedServices)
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
        if u.contains("FE2C") { return "Google Fast Pair" }
        if u.contains("01000100") { return "BES Vendor / OTA" }
        if u == "180F" { return "Battery Service" }
        if u == "180A" { return "Device Info" }
        if u == "1800" { return "Generic Access" }
        if u == "1801" { return "Generic Attribute" }
        return "Custom"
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
        if logs.count > 300 {
            logs.removeFirst(logs.count - 300)
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension MotoBudsBLEManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn:
                if case .bluetoothOff = self.connectionState { self.connectionState = .idle }
                self.log(.sys, "Bluetooth ON")
            case .poweredOff:
                self.connectionState = .bluetoothOff
            case .unauthorized:
                self.connectionState = .unauthorized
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
            self.log(.ok, "Connected: \(name) · MTU \(self.mtuWithResponse ?? 0)/\(self.mtuWithoutResponse ?? 0)")
            peripheral.readRSSI()
            peripheral.discoverServices(nil)
            HapticsManager.shared.notify(.success)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.connectionState = .disconnected("Connect failed")
            self.log(.warn, "Connect failed: \(error?.localizedDescription ?? "unknown")")
            HapticsManager.shared.notify(.error)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.stopBatteryPolling()
            self.autoStartTimer?.invalidate()
            self.probeTask?.cancel()
            self.controlWriteChars.removeAll()
            self.controlNotifyChars.removeAll()
            self.primaryWriteChar = nil
            self.autoProbe.isRunning = false
            self.connectionState = .disconnected(error?.localizedDescription)
            self.log(.warn, "Disconnected: \(error?.localizedDescription ?? "clean")")
        }
    }
}

// MARK: - CBPeripheralDelegate

extension MotoBudsBLEManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil else { return }
        Task { @MainActor in self.rssi = RSSI.intValue }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            if let error = error {
                self.log(.warn, "Service error: \(error.localizedDescription)")
                return
            }
            let services = peripheral.services ?? []
            self.pendingServicesCount = services.count
            for svc in services {
                let id = svc.uuid.uuidString.uppercased()
                self.serviceMap[id] = GATTServiceInfo(id: id, uuid: id, label: self.serviceLabel(for: id), characteristics: [])
                peripheral.discoverCharacteristics(nil, for: svc)
            }
            self.gattServices = Array(self.serviceMap.values).sorted { $0.uuid < $1.uuid }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            let svcID = service.uuid.uuidString.uppercased()
            if let error = error {
                self.log(.warn, "Char error \(svcID): \(error.localizedDescription)")
                return
            }
            let isFC9D = svcID.contains("FC9D")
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

                if isFC9D {
                    if ch.properties.contains(.write) || ch.properties.contains(.writeWithoutResponse) {
                        self.controlWriteChars.append(ch)
                        if ch.uuid == self.controlWriteUUID || self.primaryWriteChar == nil {
                            self.primaryWriteChar = ch
                        }
                        self.log(.ok, "FC9D WRITE: \(chID.prefix(8)) [\(self.describeProperties(ch.properties))]")
                    }
                    // Subscribe to ALL FC9D notify/indicate characteristics (both 0002 and 0003 if notifying!).
                    if ch.properties.contains(.notify) || ch.properties.contains(.indicate) {
                        self.controlNotifyChars.append(ch)
                        self.pendingNotifySubscriptions.insert(chID)
                        peripheral.setNotifyValue(true, for: ch)
                        self.log(.sys, "Subscribing FC9D NOTIFY: \(chID.prefix(8))…")
                    }
                }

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

            // Sort FC9D write chars so FC9D0002 is always first.
            self.controlWriteChars.sort { a, b in
                if a.uuid == self.controlWriteUUID { return true }
                if b.uuid == self.controlWriteUUID { return false }
                return a.uuid.uuidString < b.uuid.uuidString
            }

            self.serviceMap[svcID]?.characteristics = infos
            self.gattServices = Array(self.serviceMap.values).sorted { $0.uuid < $1.uuid }

            self.pendingServicesCount = max(0, self.pendingServicesCount - 1)
            if self.pendingServicesCount == 0 && !self.controlWriteChars.isEmpty && !self.hasStartedAutoPipeline {
                // Fallback timer in case one notify char refuses or delays confirmation.
                self.autoStartTimer?.invalidate()
                self.autoStartTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
                    Task { @MainActor in
                        self?.scheduleAutoPipelineIfReady(force: true)
                    }
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            let chID = characteristic.uuid.uuidString.uppercased()
            let svcID = characteristic.service?.uuid.uuidString.uppercased() ?? ""
            self.pendingNotifySubscriptions.remove(chID)

            if let error = error {
                let ns = error as NSError
                let auth = (ns.domain == CBATTErrorDomain && (ns.code == CBATTError.insufficientEncryption.rawValue || ns.code == CBATTError.insufficientAuthentication.rawValue))
                    ? " [PAIRING REQUIRED]" : ""
                self.log(.warn, "Notify ERR \(chID.prefix(8)): \(error.localizedDescription) (code \(ns.code))\(auth)")
            } else {
                if var svc = self.serviceMap[svcID],
                   let idx = svc.characteristics.firstIndex(where: { $0.id == chID }) {
                    svc.characteristics[idx].isNotifying = characteristic.isNotifying
                    self.serviceMap[svcID] = svc
                    self.gattServices = Array(self.serviceMap.values).sorted { $0.uuid < $1.uuid }
                }
                self.log(.ok, "Notify \(characteristic.isNotifying ? "ON" : "OFF"): \(chID.prefix(8))")
            }

            if self.pendingNotifySubscriptions.isEmpty && self.pendingServicesCount == 0 {
                self.scheduleAutoPipelineIfReady()
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let error = error else { return }
        Task { @MainActor in
            let ns = error as NSError
            self.log(.warn, "Write ERR \(characteristic.uuid.uuidString.prefix(8)): \(error.localizedDescription) (code \(ns.code))")
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            let chID = characteristic.uuid.uuidString.uppercased()
            let svcID = characteristic.service?.uuid.uuidString.uppercased() ?? ""
            if let error = error {
                let ns = error as NSError
                self.log(.warn, "RX ERR \(chID.prefix(8)): \(error.localizedDescription) (code \(ns.code))")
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

            // Route ALL FC9D notifications (both 0002 AND 0003!) into the stream parser.
            if svcID.contains("FC9D") {
                self.handleIncomingControlData(data, sourceUUID: chID)
                return
            }

            switch chID {
            case MotoUUID.batteryLevelChar:
                if let level = data.first, level <= 100 {
                    if self.battery.leftLevel == nil && self.battery.rightLevel == nil {
                        self.battery = BatterySnapshot(
                            leftLevel: Int(level), rightLevel: nil, caseLevel: nil,
                            leftCharging: nil, rightCharging: nil, caseCharging: nil,
                            leftInEar: nil, rightInEar: nil, source: "180F"
                        )
                        if self.protocolHealth == .unknown {
                            self.protocolHealth = .standardBatteryOnly
                        }
                    }
                    self.log(.ok, "Battery (180F/2A19): \(level)%")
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
                self.rawFastPairModelID = data
                self.fastPairModelID = data.spacedHexString
                self.log(.sys, "FE2C1233 Model ID: \(data.spacedHexString)")
            default:
                self.log(.rx, "Other \(chID.prefix(8)) (\(data.count)B)", detail: data.hexString)
            }
        }
    }
}
