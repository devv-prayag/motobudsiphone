import Foundation

// MARK: - UUIDs

enum MotoUUID {
    // Vendor control service (Lenovo / Motorola SIG member UUID 0xFC9D)
    static let controlServiceShort = "FC9D"
    static let controlWrite = "FC9D0002-7DC1-4D3A-B13E-F9087FC8EDDB"
    static let controlNotify = "FC9D0003-7DC1-4D3A-B13E-F9087FC8EDDB"
    static let controlAux1 = "FC9D0001-7DC1-4D3A-B13E-F9087FC8EDDB"

    // Google Fast Pair Service (GFPS)
    static let fastPairService = "FE2C"
    static let fastPairModelID = "FE2C1233-8366-4814-8EB0-01DE32100BEA"
    static let fastPairKeyBasedPairing = "FE2C1234-8366-4814-8EB0-01DE32100BEA"
    static let fastPairPasskey = "FE2C1235-8366-4814-8EB0-01DE32100BEA"
    static let fastPairAccountKey = "FE2C1236-8366-4814-8EB0-01DE32100BEA"
    static let fastPairAdditionalData = "FE2C1237-8366-4814-8EB0-01DE32100BEA"

    // Bestechnic (BES) vendor dual-mode / TOTA / OTA service
    static let besVendorService = "01000100-0000-1000-8000-009078563412"

    // Standard Bluetooth SIG services
    static let batteryService = "180F"
    static let batteryLevelChar = "2A19"
    static let deviceInfoService = "180A"
    static let manufacturerChar = "2A29"
    static let modelNumberChar = "2A24"
    static let firmwareRevChar = "2A26"
    static let hardwareRevChar = "2A27"
}

// MARK: - Opcodes

enum MotoOpcode: UInt16, CaseIterable {
    case profile = 0x0000
    case battery = 0x0005
    case batteryEvent = 0x0009
    case sessionConfig = 0x000B
    case accountKey = 0x0010

    case gestureGet = 0x0100
    case gestureSet = 0x0102

    case ancGet = 0x0200
    case ancSet = 0x0201

    case eqGet = 0x0305
    case eqSet = 0x0306
    case hiResGet = 0x030C
    case hiResSet = 0x030D
    case gameModeGet = 0x030E
    case gameModeSet = 0x030F
    case volumeBoostGet = 0x0313
    case volumeBoostSet = 0x0314

    case fitSet = 0x0400
    case fitStatus = 0x0401
    case inEarGet = 0x0402
    case inEarSet = 0x0403
    case findMyBuds = 0x0405

    static let allKnownRawValues: Set<UInt16> = Set(allCases.map(\.rawValue))

    var label: String {
        switch self {
        case .profile: return "Profile / Init (0x0000)"
        case .battery: return "Battery (0x0005)"
        case .batteryEvent: return "Battery Event (0x0009)"
        case .sessionConfig: return "Session Config (0x000B)"
        case .accountKey: return "Account Key (0x0010)"
        case .gestureGet: return "Gestures Get (0x0100)"
        case .gestureSet: return "Gestures Set (0x0102)"
        case .ancGet: return "ANC Get (0x0200)"
        case .ancSet: return "ANC Set (0x0201)"
        case .eqGet: return "EQ Get (0x0305)"
        case .eqSet: return "EQ Set (0x0306)"
        case .hiResGet: return "Hi-Res Get (0x030C)"
        case .hiResSet: return "Hi-Res Set (0x030D)"
        case .gameModeGet: return "Game Mode Get (0x030E)"
        case .gameModeSet: return "Game Mode Set (0x030F)"
        case .volumeBoostGet: return "Volume Boost Get (0x0313)"
        case .volumeBoostSet: return "Volume Boost Set (0x0314)"
        case .fitSet: return "Fit Test Start/Stop (0x0400)"
        case .fitStatus: return "Fit Status (0x0401)"
        case .inEarGet: return "In-Ear Get (0x0402)"
        case .inEarSet: return "In-Ear Set (0x0403)"
        case .findMyBuds: return "Find My Buds (0x0405)"
        }
    }
}

// MARK: - Framing Config

enum FramingVariant: String, CaseIterable, Identifiable {
    case fullCoreLength = "HEAD+coreLen+core+CRC+TAIL"
    case fullTotalLength = "HEAD+totalLen+core+CRC+TAIL"
    case fullLengthWithCRC = "HEAD+(core+CRC)Len+core+CRC+TAIL"
    case coreOnly = "Core Only (no wrapper)"

    var id: String { rawValue }
    var isWrapped: Bool { self != .coreOnly }
}

enum CRCScope: String, CaseIterable, Identifiable {
    case headThroughCore = "HEAD..core"
    case lengthThroughCore = "len..core"
    case coreOnly = "core only"

    var id: String { rawValue }
}

// MARK: - Decoded Frame

struct MotoFrame: Equatable {
    let opcode: UInt16
    let type: UInt8
    let result: UInt8
    let seq: UInt16
    let payload: Data
    let crcValid: Bool?
    let matchedCRCScope: CRCScope?
    let wasWrapped: Bool

    var knownOpcode: MotoOpcode? { MotoOpcode(rawValue: opcode) }
    var isSuccess: Bool { result == 0x00 }
}

enum ParsedPacket {
    case frame(MotoFrame)
    case decryptedFrame(MotoFrame, AESCipherMode, Int)
    case opaque(Data, entropy: Double)
}

// MARK: - Protocol Encoder / Decoder

enum MotoBudsProtocol {
    static let headBytes = Data([0x48, 0x45, 0x41, 0x44]) // "HEAD"
    static let tailBytes = Data([0x54, 0x41, 0x49, 0x4C]) // "TAIL"
    static let requestType: UInt8 = 0x80

    /// Encodes core packet: opcode u16BE + 0x80 + 0x00 + payload_len u16LE + seq u16LE + payload
    static func encodeCore(
        opcode: UInt16,
        type: UInt8 = requestType,
        result: UInt8 = 0x00,
        seq: UInt16,
        payload: [UInt8] = []
    ) -> Data {
        var data = Data()
        data.reserveCapacity(8 + payload.count)
        data.append(UInt8((opcode >> 8) & 0xFF))
        data.append(UInt8(opcode & 0xFF))
        data.append(type)
        data.append(result)

        let payloadLen = UInt16(payload.count)
        data.append(UInt8(payloadLen & 0xFF))
        data.append(UInt8((payloadLen >> 8) & 0xFF))

        data.append(UInt8(seq & 0xFF))
        data.append(UInt8((seq >> 8) & 0xFF))

        data.append(contentsOf: payload)
        return data
    }

    static func encode(
        opcode: MotoOpcode,
        seq: UInt16,
        payload: [UInt8] = [],
        framing: FramingVariant = .fullCoreLength,
        crcScope: CRCScope = .headThroughCore
    ) -> Data {
        let core = encodeCore(opcode: opcode.rawValue, seq: seq, payload: payload)
        guard framing.isWrapped else { return core }

        let lengthValue: UInt16
        switch framing {
        case .fullCoreLength:
            lengthValue = UInt16(core.count)
        case .fullTotalLength:
            lengthValue = UInt16(4 + 2 + core.count + 4 + 4)
        case .fullLengthWithCRC:
            lengthValue = UInt16(core.count + 4)
        case .coreOnly:
            lengthValue = UInt16(core.count)
        }

        var lenData = Data(capacity: 2)
        lenData.append(UInt8(lengthValue & 0xFF))
        lenData.append(UInt8((lengthValue >> 8) & 0xFF))

        let crcInput: Data
        switch crcScope {
        case .headThroughCore:
            crcInput = headBytes + lenData + core
        case .lengthThroughCore:
            crcInput = lenData + core
        case .coreOnly:
            crcInput = core
        }

        let crc = CRC32.checksum(crcInput)
        var crcData = Data(capacity: 4)
        crcData.append(UInt8(crc & 0xFF))
        crcData.append(UInt8((crc >> 8) & 0xFF))
        crcData.append(UInt8((crc >> 16) & 0xFF))
        crcData.append(UInt8((crc >> 24) & 0xFF))

        return headBytes + lenData + core + crcData + tailBytes
    }

    static func decodeCore(_ data: Data, crcValid: Bool?, matchedCRCScope: CRCScope?, wasWrapped: Bool) -> MotoFrame? {
        guard data.count >= 8 else { return nil }
        let bytes = [UInt8](data)
        let opcode = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        let type = bytes[2]
        let result = bytes[3]
        let payloadLen = Int(UInt16(bytes[4]) | (UInt16(bytes[5]) << 8))
        let seq = UInt16(bytes[6]) | (UInt16(bytes[7]) << 8)
        guard payloadLen >= 0, bytes.count >= 8 + payloadLen else { return nil }
        let payload = Data(bytes[8..<(8 + payloadLen)])
        return MotoFrame(
            opcode: opcode,
            type: type,
            result: result,
            seq: seq,
            payload: payload,
            crcValid: crcValid,
            matchedCRCScope: matchedCRCScope,
            wasWrapped: wasWrapped
        )
    }

    // MARK: - Feature Payload Builders

    static func ancPayload(mode: ANCMode, subMode: ANCSubMode) -> [UInt8] {
        switch mode {
        case .off:
            return [0x00, 0x00]
        case .anc:
            return [0x01, subMode.ancByte]
        case .transparency:
            return [0x02, subMode.transparencyByte]
        }
    }

    /// Builds a 173-byte IEEE-754 float32 LE payload for opcode `0x0306`.
    /// When `template` from `0x0305` is present and matches 173 bytes, only preset & band gains are patched
    /// to preserve firmware-specific filter types/Q factors safely.
    static func eqPayload(preset: EQPreset, gains: [Double], template: Data?) -> [UInt8] {
        let frequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
        let clampedGains = (0..<10).map { index -> Float in
            let g = index < gains.count ? gains[index] : 0
            return Float(min(max(g, -12.0), 12.0))
        }

        if let template = template, template.count == 173 {
            var bytes = [UInt8](template)
            bytes[0] = preset.hardwareIndex
            bytes[1] = 0x01 // enabled
            for i in 0..<10 {
                // Header (3) + i * 17 + filterType (1) + freq (4) = gain offset
                let gainOffset = 3 + (i * 17) + 5
                let bits = clampedGains[i].bitPattern.littleEndian
                bytes[gainOffset + 0] = UInt8(bits & 0xFF)
                bytes[gainOffset + 1] = UInt8((bits >> 8) & 0xFF)
                bytes[gainOffset + 2] = UInt8((bits >> 16) & 0xFF)
                bytes[gainOffset + 3] = UInt8((bits >> 24) & 0xFF)
            }
            return bytes
        }

        var bytes = [UInt8]()
        bytes.reserveCapacity(173)
        bytes.append(preset.hardwareIndex)
        bytes.append(0x01) // enabled
        bytes.append(10)   // band count

        for i in 0..<10 {
            bytes.append(0x00) // peaking filter
            appendFloat32LE(frequencies[i], to: &bytes)
            appendFloat32LE(clampedGains[i], to: &bytes)
            appendFloat32LE(1.0, to: &bytes)  // Q factor
            appendFloat32LE(0.0, to: &bytes)  // reserved
        }
        return bytes
    }

    static func togglePayload(_ enabled: Bool) -> [UInt8] {
        [enabled ? 0x01 : 0x00]
    }

    static func findMyBudsPayload(target: FindTarget, ring: Bool) -> [UInt8] {
        [target.byteValue, ring ? 0x01 : 0x00]
    }

    static func fitTestPayload(running: Bool) -> [UInt8] {
        [running ? 0x01 : 0x00]
    }

    static func gestureSetPayload(config: GestureConfig, template: Data?) -> [UInt8] {
        if let template = template, template.count >= 6 {
            var bytes = [UInt8](template)
            bytes[0] = config.leftDoubleTap.rawValue
            bytes[1] = config.leftTripleTap.rawValue
            bytes[2] = config.leftHold.rawValue
            bytes[3] = config.rightDoubleTap.rawValue
            bytes[4] = config.rightTripleTap.rawValue
            bytes[5] = config.rightHold.rawValue
            return bytes
        }
        return [
            config.leftDoubleTap.rawValue,
            config.leftTripleTap.rawValue,
            config.leftHold.rawValue,
            config.rightDoubleTap.rawValue,
            config.rightTripleTap.rawValue,
            config.rightHold.rawValue
        ]
    }

    // MARK: - Feature Payload Decoders

    static func parseBattery(_ payload: Data) -> BatterySnapshot? {
        let bytes = [UInt8](payload)
        guard !bytes.isEmpty else { return nil }

        func sanitize(_ value: UInt8) -> Int? {
            (value <= 100) ? Int(value) : nil
        }

        // Format A (compact 4-byte): [L, R, Case, flags]
        if bytes.count == 4 {
            let flags = bytes[3]
            return BatterySnapshot(
                leftLevel: sanitize(bytes[0]),
                rightLevel: sanitize(bytes[1]),
                caseLevel: sanitize(bytes[2]),
                leftCharging: (flags & 0x01) != 0,
                rightCharging: (flags & 0x02) != 0,
                caseCharging: (flags & 0x04) != 0,
                leftInEar: (flags & 0x08) != 0,
                rightInEar: (flags & 0x10) != 0,
                source: "0x0005"
            )
        }

        // Format B (6-byte pairs): [L, Lchg, R, Rchg, Case, Cchg]
        if bytes.count >= 6 {
            let inEarFlags = bytes.count >= 7 ? bytes[6] : 0
            return BatterySnapshot(
                leftLevel: sanitize(bytes[0]),
                rightLevel: sanitize(bytes[2]),
                caseLevel: sanitize(bytes[4]),
                leftCharging: bytes[1] != 0,
                rightCharging: bytes[3] != 0,
                caseCharging: bytes[5] != 0,
                leftInEar: bytes.count >= 7 ? (inEarFlags & 0x01) != 0 : nil,
                rightInEar: bytes.count >= 7 ? (inEarFlags & 0x02) != 0 : nil,
                source: "0x0005"
            )
        }

        // Format C (3-byte minimal): [L, R, Case]
        if bytes.count == 3 {
            return BatterySnapshot(
                leftLevel: sanitize(bytes[0]),
                rightLevel: sanitize(bytes[1]),
                caseLevel: sanitize(bytes[2]),
                leftCharging: nil,
                rightCharging: nil,
                caseCharging: nil,
                leftInEar: nil,
                rightInEar: nil,
                source: "0x0005"
            )
        }

        return nil
    }

    static func parseANC(_ payload: Data) -> (mode: ANCMode, subMode: ANCSubMode)? {
        let bytes = [UInt8](payload)
        guard let modeByte = bytes.first else { return nil }
        let subByte: UInt8 = bytes.count >= 2 ? bytes[1] : 0x00
        switch modeByte {
        case 0x00:
            return (.off, .standard)
        case 0x01:
            if subByte == 0x01 { return (.anc, .low) }
            if subByte == 0x03 { return (.anc, .adaptive) }
            return (.anc, .high)
        case 0x02:
            if subByte == 0x04 { return (.transparency, .voiceFocus) }
            return (.transparency, .standard)
        default:
            return nil
        }
    }

    static func parseEQ(_ payload: Data) -> (preset: EQPreset, gains: [Double])? {
        let bytes = [UInt8](payload)
        guard bytes.count == 173 else { return nil }
        let preset = EQPreset.from(hardwareIndex: bytes[0])
        var gains = [Double]()
        gains.reserveCapacity(10)
        for i in 0..<10 {
            let offset = 3 + (i * 17) + 5
            let raw = UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
            let floatVal = Float(bitPattern: raw)
            if floatVal.isFinite {
                gains.append(Double(min(max(floatVal, -12.0), 12.0)))
            } else {
                gains.append(0.0)
            }
        }
        return (preset, gains)
    }

    static func parseToggle(_ payload: Data) -> Bool? {
        guard let first = payload.first else { return nil }
        return first != 0x00
    }

    static func parseFitStatus(_ payload: Data) -> (left: FitResult, right: FitResult)? {
        let bytes = [UInt8](payload)
        guard bytes.count >= 2 else { return nil }
        return (FitResult.from(byte: bytes[0]), FitResult.from(byte: bytes[1]))
    }

    static func parseGestures(_ payload: Data) -> GestureConfig? {
        let bytes = [UInt8](payload)
        guard bytes.count >= 6 else { return nil }
        return GestureConfig(
            leftDoubleTap: GestureAction(rawValue: bytes[0]) ?? .playPause,
            leftTripleTap: GestureAction(rawValue: bytes[1]) ?? .nextTrack,
            leftHold: GestureAction(rawValue: bytes[2]) ?? .toggleANC,
            rightDoubleTap: GestureAction(rawValue: bytes[3]) ?? .playPause,
            rightTripleTap: GestureAction(rawValue: bytes[4]) ?? .previousTrack,
            rightHold: GestureAction(rawValue: bytes[5]) ?? .voiceAssistant
        )
    }

    private static func appendFloat32LE(_ value: Float, to bytes: inout [UInt8]) {
        let bits = value.bitPattern.littleEndian
        bytes.append(UInt8(bits & 0xFF))
        bytes.append(UInt8((bits >> 8) & 0xFF))
        bytes.append(UInt8((bits >> 16) & 0xFF))
        bytes.append(UInt8((bits >> 24) & 0xFF))
    }
}

// MARK: - Stream Reassembler / Parser

/// Reassembles fragmented 20-byte BLE notifications into `HEAD...TAIL` frames, bare core frames,
/// optional AES-decrypted frames, or reports raw opaque packets with entropy diagnostics.
final class MotoStreamParser {
    private var buffer = Data()
    private let maxBufferSize = 2048

    func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    func feed(_ chunk: Data, aesKey: Data?) -> [ParsedPacket] {
        var results = [ParsedPacket]()

        // 1. Check if buffer holds or continues a wrapped HEAD...TAIL frame.
        buffer.append(chunk)
        if buffer.count > maxBufferSize {
            buffer.removeFirst(buffer.count - maxBufferSize)
        }

        while !buffer.isEmpty {
            if let headRange = buffer.range(of: MotoBudsProtocol.headBytes) {
                if headRange.lowerBound > buffer.startIndex {
                    let prefix = Data(buffer[buffer.startIndex..<headRange.lowerBound])
                    results.append(classifyOrDecrypt(prefix, aesKey: aesKey))
                    buffer = Data(buffer[headRange.lowerBound...])
                }

                let start = buffer.startIndex
                // Wait until TAIL arrives (minimum wrapped frame = HEAD(4)+len(2)+core(8)+CRC(4)+TAIL(4) = 22 bytes).
                guard let tailRange = buffer.range(of: MotoBudsProtocol.tailBytes),
                      buffer.distance(from: start, to: tailRange.lowerBound) >= 18 else {
                    // Incomplete fragment — wait for next 20-byte notification.
                    break
                }

                let fullFrame = Data(buffer[start..<tailRange.upperBound])
                buffer = Data(buffer[tailRange.upperBound...])

                if let parsed = decodeWrappedFrame(fullFrame) {
                    results.append(.frame(parsed))
                } else {
                    results.append(classifyOrDecrypt(fullFrame, aesKey: aesKey))
                }
                continue
            }

            // 2. Check if this looks like a valid bare core packet (no HEAD/TAIL wrapper).
            if let coreFrame = tryDecodeStandaloneCore(buffer) {
                let consumed = 8 + coreFrame.payload.count
                buffer = Data(buffer.dropFirst(consumed))
                results.append(.frame(coreFrame))
                continue
            }

            // 3. No HEAD and not a valid core frame — emit immediately so diagnostics never stall.
            let pending = buffer
            buffer.removeAll(keepingCapacity: true)
            results.append(classifyOrDecrypt(pending, aesKey: aesKey))
        }

        return results
    }

    private func decodeWrappedFrame(_ frame: Data) -> MotoFrame? {
        guard frame.count >= 22 else { return nil }
        let lenData = frame.subdata(in: 4..<6)
        let crcStart = frame.count - 8
        let core = frame.subdata(in: 6..<crcStart)
        let crcBytes = [UInt8](frame.subdata(in: crcStart..<(crcStart + 4)))
        let receivedCRC = UInt32(crcBytes[0])
            | (UInt32(crcBytes[1]) << 8)
            | (UInt32(crcBytes[2]) << 16)
            | (UInt32(crcBytes[3]) << 24)

        let headPlusLenPlusCore = MotoBudsProtocol.headBytes + lenData + core
        let lenPlusCore = lenData + core

        let matchedScope: CRCScope?
        if CRC32.checksum(headPlusLenPlusCore) == receivedCRC {
            matchedScope = .headThroughCore
        } else if CRC32.checksum(lenPlusCore) == receivedCRC {
            matchedScope = .lengthThroughCore
        } else if CRC32.checksum(core) == receivedCRC {
            matchedScope = .coreOnly
        } else {
            matchedScope = nil
        }

        return MotoBudsProtocol.decodeCore(
            core,
            crcValid: matchedScope != nil,
            matchedCRCScope: matchedScope,
            wasWrapped: true
        )
    }

    private func tryDecodeStandaloneCore(_ data: Data) -> MotoFrame? {
        guard data.count >= 8 else { return nil }
        let bytes = [UInt8](data)
        let opcode = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        let type = bytes[2]
        let payloadLen = Int(UInt16(bytes[4]) | (UInt16(bytes[5]) << 8))
        guard MotoOpcode.allKnownRawValues.contains(opcode) else { return nil }
        guard type == 0x00 || type == 0x01 || type == 0x80 || type == 0x81 else { return nil }
        guard payloadLen <= 256, data.count >= 8 + payloadLen else { return nil }
        return MotoBudsProtocol.decodeCore(data, crcValid: nil, matchedCRCScope: nil, wasWrapped: false)
    }

    private func classifyOrDecrypt(_ data: Data, aesKey: Data?) -> ParsedPacket {
        if let key = aesKey, let hit = MotoCrypto.probeDecrypt(raw: data, key: key) {
            if let head = hit.plaintext.range(of: MotoBudsProtocol.headBytes),
               let tail = hit.plaintext.range(of: MotoBudsProtocol.tailBytes),
               tail.lowerBound >= head.upperBound + 14 {
                let candidate = hit.plaintext.subdata(in: head.lowerBound..<tail.upperBound)
                if let frame = decodeWrappedFrame(candidate) {
                    return .decryptedFrame(frame, hit.mode, hit.offset)
                }
            }
            if let frame = tryDecodeStandaloneCore(hit.plaintext) {
                return .decryptedFrame(frame, hit.mode, hit.offset)
            }
        }
        return .opaque(data, entropy: MotoCrypto.shannonEntropy(of: data))
    }
}
