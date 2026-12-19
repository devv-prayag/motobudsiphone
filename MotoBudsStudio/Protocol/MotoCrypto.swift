import Foundation
import CommonCrypto

enum AESCipherMode: String, CaseIterable, Identifiable {
    case ecbNoPadding = "AES-128-ECB"
    case cbcZeroIV = "AES-128-CBC (IV=0)"

    var id: String { rawValue }
}

/// Native CommonCrypto AES-128 helper for diagnosing and handling optional encrypted BLE payloads.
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

        // Zero-pad to 16-byte AES block boundary if needed.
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

    /// Computes Shannon entropy (bits per byte). Uniform random / encrypted 16-byte blocks sit near ~3.6–4.0 bits/byte.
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

    /// Attempts to decrypt a candidate payload using a 16-byte key across ECB/CBC and common prefix offsets (0, 2, 4).
    static func probeDecrypt(raw: Data, key: Data) -> (mode: AESCipherMode, offset: Int, plaintext: Data)? {
        guard key.count == kCCKeySizeAES128 else { return nil }
        let offsets = [0, 4, 2]
        for offset in offsets where raw.count >= offset + 16 {
            let slice = raw.subdata(in: offset..<raw.count)
            let alignedCount = (slice.count / 16) * 16
            guard alignedCount >= 16 else { continue }
            let aligned = slice.subdata(in: 0..<alignedCount)
            for mode in AESCipherMode.allCases {
                guard let decrypted = decryptAES128(data: aligned, key: key, mode: mode) else { continue }
                if looksLikeMotoPlaintext(decrypted) {
                    return (mode, offset, decrypted)
                }
            }
        }
        return nil
    }

    static func looksLikeMotoPlaintext(_ data: Data) -> Bool {
        if data.range(of: MotoBudsProtocol.headBytes) != nil {
            return true
        }
        if data.range(of: MotoBudsProtocol.tailBytes) != nil {
            return true
        }
        guard data.count >= 8 else { return false }
        let bytes = [UInt8](data)
        let opcode = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
        let type = bytes[2]
        let payloadLen = UInt16(bytes[4]) | (UInt16(bytes[5]) << 8)
        let validOpcode = MotoOpcode.allKnownRawValues.contains(opcode)
        let validType = (type == 0x00 || type == 0x01 || type == 0x80 || type == 0x81)
        let validLen = payloadLen <= 256 && Int(payloadLen) + 8 <= data.count + 16
        return validOpcode && validType && validLen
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
