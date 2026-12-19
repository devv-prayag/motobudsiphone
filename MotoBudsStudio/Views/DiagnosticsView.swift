import SwiftUI
import UIKit

struct DiagnosticsView: View {
    @EnvironmentObject private var ble: MotoBudsBLEManager
    var onOpenScanner: () -> Void

    @State private var aesKeyHexInput = ""
    @State private var rawHexInput = ""
    @State private var copiedBanner = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                StatusBannerView(onConnectTap: onOpenScanner)

                diagnosisSummaryCard
                probeControlsCard
                cryptoKeyCard
                framingConfigCard
                rawSenderCard
                gattBrowserCard
                packetLogCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Diagnostics")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: ble.exportDiagnosticReport()) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
    }

    // MARK: - Summary

    private var diagnosisSummaryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Encryption & Protocol Diagnosis")
                .font(.headline)

            LabeledContent("Protocol State", value: ble.protocolHealth.rawValue)
            LabeledContent("Valid / Opaque RX", value: "\(ble.validFrameCount) / \(ble.encryptedPacketCount)")
            LabeledContent("MTU (WResp / WNoResp)", value: "\(ble.mtuWithResponse.map(String.init) ?? "--") / \(ble.mtuWithoutResponse.map(String.init) ?? "--")")

            if let hex = ble.lastOpaqueHex, let entropy = ble.lastOpaqueEntropy {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "Last opaque RX (%.2f bits/byte entropy):", entropy))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(hex)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .foregroundStyle(.orange)
                }
                .padding(.top, 4)
            }

            if let conclusion = ble.nonceProbe.conclusion {
                Text("Nonce Probe: \(conclusion)")
                    .font(.caption)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.blue.opacity(0.1))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .font(.subheadline)
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Probes

    private var probeControlsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Automated Probes")
                .font(.headline)

            Button("Run Handshake & Sync (0x0000→0x0100)") {
                ble.runHandshakeAndSync()
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity)
            .disabled(!ble.connectionState.isConnected)

            HStack(spacing: 10) {
                Button("Nonce Probe") {
                    ble.runNonceProbe()
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)

                Button("Framing Matrix") {
                    ble.runFramingMatrixProbe()
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
            }
            .disabled(!ble.connectionState.isConnected)

            Text("Nonce Probe sends identical 0x0000 (seq=1) twice. Changing RX proves dynamic nonce/IV encryption; identical RX proves static ECB/error block.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Keychain AES-128 Key

    private var cryptoKeyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("AES-128 / Account Key (Keychain)")
                    .font(.headline)
                Spacer()
                if ble.hasSavedAESKey {
                    Image(systemName: "key.fill")
                        .foregroundStyle(.green)
                }
            }

            TextField("32 hex chars (16 bytes)", text: $aesKeyHexInput)
                .font(.caption.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 10) {
                Button("Save Key") {
                    if ble.saveAESKey(hexString: aesKeyHexInput) {
                        aesKeyHexInput = ""
                    }
                }
                .buttonStyle(.borderedProminent)

                Button("Clear Key", role: .destructive) {
                    ble.clearAESKey()
                }
                .buttonStyle(.bordered)
                .disabled(!ble.hasSavedAESKey)
            }

            Toggle("Encrypt outgoing TX with saved key", isOn: $ble.encryptTXWithKey)
                .font(.caption)
                .disabled(!ble.hasSavedAESKey)

            if let mode = ble.matchedCipherMode, let offset = ble.matchedCipherOffset {
                Text("Matched cipher: \(mode.rawValue) at offset +\(offset)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            }

            if let ak = ble.accountKeyHexFromDevice {
                Text("Device 0x0010 key: \(ak)")
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Framing Config

    private var framingConfigCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("TX Framing Options")
                .font(.headline)

            Picker("Framing", selection: $ble.framingVariant) {
                ForEach(FramingVariant.allCases) { v in
                    Text(v.rawValue).tag(v)
                }
            }
            .pickerStyle(.menu)

            Picker("CRC32 Scope", selection: $ble.crcScope) {
                ForEach(CRCScope.allCases) { s in
                    Text(s.rawValue).tag(s)
                }
            }
            .pickerStyle(.segmented)

            Toggle("Write With Response", isOn: $ble.useWriteWithResponse)
                .font(.subheadline)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Raw Hex Sender

    private var rawSenderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Raw Hex TX → FC9D0002")
                .font(.headline)

            HStack {
                TextField("e.g. 48454144...", text: $rawHexInput)
                    .font(.caption.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)

                Button("Send") {
                    ble.sendRawHex(rawHexInput)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!ble.connectionState.isConnected || rawHexInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - GATT Browser

    private var gattBrowserCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("GATT Services (\(ble.gattServices.count))")
                .font(.headline)

            if ble.gattServices.isEmpty {
                Text("Connect to inspect FC9D, FE2C, 01000100, 180F, and 180A.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(ble.gattServices) { svc in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(svc.uuid)
                                .font(.caption.monospaced().weight(.semibold))
                            Spacer()
                            Text(svc.label)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(svc.characteristics) { ch in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(ch.uuid)
                                        .font(.caption2.monospaced())
                                        .lineLimit(1)
                                    Spacer()
                                    Text(ch.properties)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                                HStack(spacing: 8) {
                                    if ch.properties.contains("R") {
                                        Button("Read") { ble.readCharacteristic(uuid: ch.uuid) }
                                            .font(.caption2)
                                            .buttonStyle(.bordered)
                                    }
                                    if ch.properties.contains("N") || ch.properties.contains("I") {
                                        Button(ch.isNotifying ? "Unsubscribe" : "Notify") {
                                            ble.toggleNotify(uuid: ch.uuid)
                                        }
                                        .font(.caption2)
                                        .buttonStyle(.bordered)
                                    }
                                    if let hex = ch.lastValueHex {
                                        Text(hex)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .padding(8)
                            .background(Color.secondary.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Live Packet Log

    private var packetLogCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Packet Log (\(ble.logs.count))")
                    .font(.headline)
                Spacer()
                Button(copiedBanner ? "Copied" : "Copy") {
                    UIPasteboard.general.string = ble.exportDiagnosticReport()
                    copiedBanner = true
                    HapticsManager.shared.notify(.success)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copiedBanner = false
                    }
                }
                .font(.caption.weight(.semibold))

                Button("Clear", role: .destructive) {
                    ble.clearLogs()
                }
                .font(.caption.weight(.semibold))
            }

            if ble.logs.isEmpty {
                Text("No packets yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(ble.logs.reversed()) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.summary)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(logColor(entry.direction))
                            if let detail = entry.detail {
                                Text(detail)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .background(Color.secondary.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func logColor(_ direction: LogDirection) -> Color {
        switch direction {
        case .tx: return .blue
        case .rx: return .purple
        case .ok: return .green
        case .warn: return .orange
        case .sys: return .secondary
        }
    }
}
