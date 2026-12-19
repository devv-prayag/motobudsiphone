import Foundation

// MARK: - Connection & Protocol Health

enum ConnectionState: Equatable {
    case bluetoothOff
    case unauthorized
    case idle
    case scanning
    case connecting(String)
    case discovering(String)
    case handshaking(String)
    case connected(String)
    case encryptedBlocked(String)
    case disconnected(String?)

    var title: String {
        switch self {
        case .bluetoothOff: return "Bluetooth Off"
        case .unauthorized: return "Permission Needed"
        case .idle: return "Ready"
        case .scanning: return "Scanning…"
        case .connecting(let name): return "Connecting to \(name)…"
        case .discovering(let name): return "Inspecting \(name)…"
        case .handshaking(let name): return "Handshaking \(name)…"
        case .connected(let name): return name
        case .encryptedBlocked(let name): return "\(name) · Encrypted RX"
        case .disconnected(let reason): return reason ?? "Disconnected"
        }
    }

    var isConnected: Bool {
        switch self {
        case .connected, .handshaking, .encryptedBlocked, .discovering:
            return true
        default:
            return false
        }
    }
}

enum ProtocolHealth: String {
    case unknown = "Awaiting RX"
    case plaintextHEAD = "HEAD+CRC OK"
    case plaintextCore = "Core OK"
    case aesDecrypted = "AES-128 OK"
    case standardBatteryOnly = "180F Only"
    case opaqueEncrypted = "Encrypted / Opaque RX"
}

// MARK: - Battery

struct BatterySnapshot: Equatable {
    var leftLevel: Int?
    var rightLevel: Int?
    var caseLevel: Int?
    var leftCharging: Bool?
    var rightCharging: Bool?
    var caseCharging: Bool?
    var leftInEar: Bool?
    var rightInEar: Bool?
    var source: String
    var updatedAt: Date = Date()

    static let empty = BatterySnapshot(
        leftLevel: nil,
        rightLevel: nil,
        caseLevel: nil,
        leftCharging: nil,
        rightCharging: nil,
        caseCharging: nil,
        leftInEar: nil,
        rightInEar: nil,
        source: "--"
    )
}

// MARK: - ANC

enum ANCMode: String, CaseIterable, Identifiable {
    case off = "Off"
    case anc = "ANC"
    case transparency = "Transparency"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .off: return "ear"
        case .anc: return "ear.trianglebadge.exclamationmark"
        case .transparency: return "waveform.badge.mic"
        }
    }
}

enum ANCSubMode: String, CaseIterable, Identifiable {
    case low = "Low"
    case high = "High"
    case adaptive = "Adaptive"
    case standard = "Natural"
    case voiceFocus = "Voice Focus"

    var id: String { rawValue }

    var ancByte: UInt8 {
        switch self {
        case .low: return 0x01
        case .high: return 0x02
        case .adaptive: return 0x03
        default: return 0x02
        }
    }

    var transparencyByte: UInt8 {
        switch self {
        case .voiceFocus: return 0x04
        default: return 0x00
        }
    }

    static var ancOptions: [ANCSubMode] { [.low, .high, .adaptive] }
    static var transparencyOptions: [ANCSubMode] { [.standard, .voiceFocus] }
}

// MARK: - Equalizer

enum EQPreset: String, CaseIterable, Identifiable {
    case flat = "Flat"
    case bassBoost = "Bass Boost"
    case treble = "Treble"
    case vocal = "Vocal"
    case classical = "Classical"
    case electronic = "Electronic"
    case acoustic = "Acoustic"
    case custom = "Custom"

    var id: String { rawValue }

    var hardwareIndex: UInt8 {
        switch self {
        case .flat: return 0x00
        case .bassBoost: return 0x01
        case .treble: return 0x02
        case .vocal: return 0x03
        case .classical: return 0x04
        case .electronic: return 0x05
        case .acoustic: return 0x06
        case .custom: return 0x07
        }
    }

    static func from(hardwareIndex: UInt8) -> EQPreset {
        allCases.first { $0.hardwareIndex == hardwareIndex } ?? .custom
    }

    var gains: [Double] {
        switch self {
        case .flat: return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .bassBoost: return [6, 5, 4, 2, 0, 0, 1, 2, 2, 1]
        case .treble: return [0, 0, 0, 1, 2, 3, 4, 5, 6, 6]
        case .vocal: return [-2, -2, -1, 1, 4, 5, 4, 2, 0, -1]
        case .classical: return [3, 2, 0, 0, 0, 1, 2, 3, 3, 2]
        case .electronic: return [5, 4, 2, 0, -1, 1, 2, 4, 5, 4]
        case .acoustic: return [3, 2, 1, 1, 2, 2, 2, 3, 2, 1]
        case .custom: return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        }
    }

    static let bandLabels = ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]
}

// MARK: - Gestures

enum GestureAction: UInt8, CaseIterable, Identifiable {
    case none = 0x00
    case playPause = 0x01
    case nextTrack = 0x02
    case previousTrack = 0x03
    case volumeUp = 0x04
    case volumeDown = 0x05
    case voiceAssistant = 0x06
    case toggleANC = 0x07
    case gameMode = 0x08

    var id: UInt8 { rawValue }

    var label: String {
        switch self {
        case .none: return "None"
        case .playPause: return "Play / Pause"
        case .nextTrack: return "Next Track"
        case .previousTrack: return "Previous Track"
        case .volumeUp: return "Volume Up"
        case .volumeDown: return "Volume Down"
        case .voiceAssistant: return "Voice Assistant"
        case .toggleANC: return "Cycle Noise Control"
        case .gameMode: return "Game Mode"
        }
    }
}

struct GestureConfig: Equatable {
    var leftDoubleTap: GestureAction = .playPause
    var leftTripleTap: GestureAction = .nextTrack
    var leftHold: GestureAction = .toggleANC
    var rightDoubleTap: GestureAction = .playPause
    var rightTripleTap: GestureAction = .previousTrack
    var rightHold: GestureAction = .voiceAssistant
}

// MARK: - Find & Fit

enum FindTarget: String, CaseIterable, Identifiable {
    case left = "Left"
    case right = "Right"
    case both = "Both"

    var id: String { rawValue }

    var byteValue: UInt8 {
        switch self {
        case .left: return 0x01
        case .right: return 0x02
        case .both: return 0x03
        }
    }
}

enum FitResult: String, Equatable {
    case unknown = "Not Tested"
    case good = "Good Seal"
    case adjust = "Adjust Tip"
    case poor = "Poor Seal"

    static func from(byte: UInt8) -> FitResult {
        switch byte {
        case 0x01: return .good
        case 0x02: return .adjust
        case 0x03: return .poor
        default: return .unknown
        }
    }
}

// MARK: - Discovery & Diagnostics

struct DiscoveredDevice: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
    let advertisedServices: [String]
}

struct GATTServiceInfo: Identifiable {
    let id: String
    let uuid: String
    let label: String
    var characteristics: [GATTCharacteristicInfo]
}

struct GATTCharacteristicInfo: Identifiable {
    let id: String
    let uuid: String
    let serviceUUID: String
    let properties: String
    var isNotifying: Bool
    var lastValueHex: String?
    var lastValueASCII: String?
}

enum LogDirection: String {
    case tx = "TX"
    case rx = "RX"
    case sys = "SYS"
    case warn = "WARN"
    case ok = "OK"
}

struct DiagnosticEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let direction: LogDirection
    let summary: String
    let detail: String?

    var formattedLine: String {
        let formatter = DiagnosticEntry.timeFormatter
        let t = formatter.string(from: timestamp)
        if let detail = detail, !detail.isEmpty {
            return "[\(t)] \(direction.rawValue) \(summary)\n    \(detail)"
        }
        return "[\(t)] \(direction.rawValue) \(summary)"
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}

struct NonceProbeSummary: Equatable {
    var firstRXHex: String?
    var secondRXHex: String?
    var conclusion: String?
}

struct AutoProbeStatus: Equatable {
    var phase: String = "Idle"
    var isRunning: Bool = false
    var winningConfig: String?
    var autoDecryptResult: String?
}
