import SwiftUI

struct StatusBannerView: View {
    @EnvironmentObject private var ble: MotoBudsBLEManager
    var onConnectTap: () -> Void
    var onDiagnosticsTap: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)

                VStack(alignment: .leading, spacing: 2) {
                    Text(ble.connectionState.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(ble.protocolHealth.rawValue)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(healthColor)

                        if let rssi = ble.rssi, ble.connectionState.isConnected {
                            Text("· \(rssi) dBm")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                if ble.connectionState.isConnected {
                    Button("Disconnect") {
                        ble.disconnect()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                } else {
                    Button("Connect") {
                        onConnectTap()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            if case .encryptedBlocked = ble.connectionState {
                Button {
                    onDiagnosticsTap?()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("Earbuds returned opaque/encrypted BLE packets. Tap to run Nonce Probe or enter Account/AES key.")
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(Color.orange.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            } else if let pending = ble.unconfirmedWriteOpcode, ble.connectionState.isConnected {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                    Text("Awaiting earbud ACK for \(pending)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private var statusColor: Color {
        switch ble.connectionState {
        case .connected: return .green
        case .handshaking, .discovering, .connecting, .scanning: return .blue
        case .encryptedBlocked: return .orange
        case .bluetoothOff, .unauthorized: return .red
        case .idle, .disconnected: return .secondary
        }
    }

    private var healthColor: Color {
        switch ble.protocolHealth {
        case .plaintextHEAD, .plaintextCore, .aesDecrypted: return .green
        case .opaqueEncrypted: return .orange
        case .standardBatteryOnly: return .blue
        case .unknown: return .secondary
        }
    }
}
