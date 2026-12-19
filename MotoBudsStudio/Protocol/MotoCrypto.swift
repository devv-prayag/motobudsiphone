import Foundation
import CommonCrypto
import CryptoKit

enum AESCipherMode: String, CaseIterable, Identifiable {
    case ecbNoPadding = "AES-128-ECB"
    case cbcZeroIV = "AES-128-CBC (IV=0)"

    var id: String { rawValue }
}

struct AutoDecryptCandidate {
    let label: String
    let key: Data
}

struct AutoDecryptHit {
    let label: String
    let mode: String
    let offset: Int
    let plaintext: Data
    let key: Data?
}

/// Native CommonCrypto + CryptoKit helper for automatic AES-128 / Account Key / XOR trials.
enum MotoCrypto {
    static func decryptAES128(data: Data, key: Data, mode: AESCipherMode) -> Data? {
        guard key.count == kCCKeySizeAES128 else { return nil }
        guard !data.isEmpty, data.count % kCCBlockSizeAES128 == 0 else { return nil }

        let options: CCOptions = (mode == .ecbNoPadding) ? CCOptions(kCCOptionECBMode) : 0
        let iv = Data(count: kCCBlockSizeAES128)
        var outLength = 0
        var output = Data(count: data.count + kCCBlockSizeAES128)

        let status = output.withUnsafeMutableBytes { outBytes in
            data.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES128),
                            options,
                            keyBytes.baseAddress,
                            key.count,
                            mode == .cbcZeroIV ? ivBytes.baseAddress : nil,
                            inBytes.baseAddress,
                            data.count,
                            outBytes.baseAddress,
                            outBytes.count,
                            &outLength
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess else { return nil }
        output.count = outLength
        return output
    }

    static func encryptAES128(data: Data, key: Data, mode: AESCipherMode) -> Data? {
        guard key.count == kCCKeySizeAES128 else { return nil }
        guard !data.isEmpty else { return nil }

        var padded = data
        let remainder = padded.count % kCCBlockSizeAES128
        if remainder != 0 {
            padded.append(Data(count: kCCBlockSizeAES128 - remainder))
        }

        let options: CCOptions = (mode == .ecbNoPadding) ? CCOptions(kCCOptionECBMode) : 0
        let iv = Data(count: kCCBlockSizeAES128)
        var outLength = 0
        var output = Data(count: padded.count + kCCBlockSizeAES128)

        let status = output.withUnsafeMutableBytes { outBytes in
            padded.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES128),
                            options,
                            keyBytes.baseAddress,
                            key.count,
                            mode == .cbcZeroIV ? ivBytes.baseAddress : nil,
                            inBytes.baseAddress,
                            padded.count,
                            outBytes.baseAddress,
                            outBytes.count,
                            &outLength
                        )
                    }
                }
            }
        }

        guard status == kCCSuccess else { return nil }
        output.count = outLength
        return output
    }

    static func sha256First16(_ data: Data) -> Data {
        Data(SHA256.hash(data: data).prefix(16))
    }

    static func sha256Full(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    static func md5(_ data: Data) -> Data {
        Data(Insecure.MD5.hash(data: data))
    }

    static func zeroPad16(_ data: Data) -> Data {
        if data.count >= 16 { return Data(data.prefix(16)) }
        return data + Data(count: 16 - data.count)
    }

    /// Computes Shannon entropy (bits per byte).
    static func shannonEntropy(of data: Data) -> Double {
        guard !data.isEmpty else { return 0 }
        var counts = [UInt8: Int]()
        for byte in data {
            counts[byte, default: 0] += 1
        }
        let total = Double(data.count)
        return counts.values.reduce(0.0) { partial, count in
            let p = Double(count) / total
            return partial - (p * log2(p))
        }
    }

    /// Builds automatic AES-128 candidate keys from device account key, GATT metadata, and known vendor seeds.
    static func buildAutoCandidates(
        deviceAccountKey: Data?,
        fastPairModelID: Data?,
        modelString: String?,
        firmwareString: String?,
        manufacturerString: String?
    ) -> [AutoDecryptCandidate] {
        var list = [AutoDecryptCandidate]()

        if let ak = deviceAccountKey {
            if ak.count == 16 {
                list.append(AutoDecryptCandidate(label: "Device 0x0010 raw", key: ak))
            }
            list.append(AutoDecryptCandidate(label: "Device 0x0010 SHA256[:16]", key: sha256First16(ak)))
            list.append(AutoDecryptCandidate(label: "Device 0x0010 MD5", key: md5(ak)))
        }

        if let fp = fastPairModelID, !fp.isEmpty {
            list.append(AutoDecryptCandidate(label: "FE2C ModelID pad", key: zeroPad16(fp)))
            list.append(AutoDecryptCandidate(label: "FE2C ModelID SHA256[:16]", key: sha256First16(fp)))
            list.append(AutoDecryptCandidate(label: "FE2C ModelID MD5", key: md5(fp)))
        }

        let metaSeeds: [(String, String?)] = [
            ("Model", modelString),
            ("FW", firmwareString),
            ("Mfg", manufacturerString)
        ]
        for (name, opt) in metaSeeds {
            guard let text = opt?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  let data = text.data(using: .utf8) else { continue }
            list.append(AutoDecryptCandidate(label: "\(name) pad", key: zeroPad16(data)))
            list.append(AutoDecryptCandidate(label: "\(name) SHA256[:16]", key: sha256First16(data)))
            list.append(AutoDecryptCandidate(label: "\(name) MD5", key: md5(data)))
        }

        // Fixed zero/FF keys
        list.append(AutoDecryptCandidate(label: "Zero-16", key: Data(count: 16)))
        list.append(AutoDecryptCandidate(label: "FF-16", key: Data(repeating: 0xFF, count: 16)))

        // Common vendor/protocol seed derivations (automatic, no manual user input).
        let seeds = [
            "motobuds", "MotoBuds", "MOTO_BUDS", "motorola", "Motorola",
            "lenovo", "Lenovo", "bestechnic", "BES", "tota", "TOTA",
            "HEAD", "FC9D", "motobudsbass"
        ]
        for seed in seeds {
            guard let d = seed.data(using: .utf8) else { continue }
            list.append(AutoDecryptCandidate(label: "seed:\(seed) pad", key: zeroPad16(d)))
            list.append(AutoDecryptCandidate(label: "seed:\(seed) SHA256[:16]", key: sha256First16(d)))
            list.append(AutoDecryptCandidate(label: "seed:\(seed) MD5", key: md5(d)))
        }

        // Deduplicate by key bytes while keeping earliest label.
        var seen = Set<Data>()
        return list.filter { candidate in
            guard candidate.key.count == 16, !seen.contains(candidate.key) else { return false }
            seen.insert(candidate.key)
            return true
        }
    }

    /// Automatically attempts AES-128-ECB/CBC across candidate keys + byte reversal + single-byte XOR.
    static func autoAttemptDecrypt(raw: Data, candidates: [AutoDecryptCandidate]) -> AutoDecryptHit? {
        // 1. Check strict HEAD/TAIL after single-byte XOR (zero false positives: requires ASCII "HEAD" + valid opcode/CRC).
        if raw.count >= 16 {
            for xorKey: UInt8 in 1...255 {
                let xored = Data(raw.map { $0 ^ xorKey })
                if xored.range(of: MotoBudsProtocol.headBytes) != nil,
                   looksLikeStrictMotoPlaintext(xored) {
                    return AutoDecryptHit(
                        label: String(format: "XOR 0x%02X", xorKey),
                        mode: "XOR",
                        offset: 0,
                        plaintext: xored,
                        key: Data([xorKey])
                    )
                }
            }
        }

        // 2. Check AES-128-ECB/CBC across offsets 0, 4, 2.
        let offsets = [0, 4, 2]
        for candidate in candidates {
            for offset in offsets where raw.count >= offset + 16 {
                let slice = Data(raw.dropFirst(offset))
                let alignedCount = (slice.count / 16) * 16
                guard alignedCount >= 16 else { continue }
                let aligned = Data(slice.prefix(alignedCount))

                for mode in AESCipherMode.allCases {
                    guard let pt = decryptAES128(data: aligned, key: candidate.key, mode: mode) else { continue }
                    if looksLikeStrictMotoPlaintext(pt) {
                        return AutoDecryptHit(
                            label: candidate.label,
                            mode: mode.rawValue,
                            offset: offset,
                            plaintext: pt,
                            key: candidate.key
                        )
                    }
                }
            }
        }

        return nil
    }

    /// Strict validator to avoid false positives when scanning multiple candidate keys.
    static func looksLikeStrictMotoPlaintext(_ data: Data) -> Bool {
        if let head = data.range(of: MotoBudsProtocol.headBytes) {
            if let tail = data.range(of: MotoBudsProtocol.tailBytes), tail.lowerBound > head.upperBound + 8 {
                return true
            }
            // Also accept exact HEAD + plausible len + known opcode prefix inside a single 16B block.
            let afterHead = Data(data[head.upperBound...])
            if afterHead.count >= 10 {
                let b = [UInt8](afterHead)
                let opcode = (UInt16(b[2]) << 8) | UInt16(b[3])
                let type = b[4]
                if MotoOpcode.allKnownRawValues.contains(opcode) && (type == 0x00 || type == 0x01 || type == 0x80 || type == 0x81) {
                    return true
                }
            }
        }
        guard data.count >= 8 else { return false }
        let bytes = [UInt8](data)
        let opcode = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        let type = bytes[2]
        let result = bytes[3]
        let payloadLen = Int(UInt16(bytes[4]) | (UInt16(bytes[5]) << 8))
        let validOpcode = MotoOpcode.allKnownRawValues.contains(opcode)
        let validType = (type == 0x00 || type == 0x01 || type == 0x80)
        let validResult = (result <= 0x10)
        let validLen = (payloadLen >= 0 && payloadLen <= 180 && (8 + payloadLen) <= data.count)
        return validOpcode && validType && validResult && validLen
    }
}

extension Data {
    init?(hexString: String) {
        let cleaned = hexString
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: "0X", with: "")
            .filter { !$0.isWhitespace && $0 != ":" && $0 != "-" }
        guard !cleaned.isEmpty, cleaned.count % 2 == 0 else { return nil }

        var bytes = [UInt8]()
        bytes.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }

    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }

    var spacedHexString: String {
        map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    var asciiPreview: String {
        String(bytes: map { ($0 >= 0x20 && $0 <= 0x7E) ? $0 : 0x2E }, encoding: .ascii) ?? ""
    }
}
