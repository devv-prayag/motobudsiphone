import SwiftUI

struct ControlView: View {
    @EnvironmentObject private var ble: MotoBudsBLEManager
    var onOpenScanner: () -> Void
    var onOpenDiagnostics: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                StatusBannerView(
                    onConnectTap: onOpenScanner,
                    onDiagnosticsTap: onOpenDiagnostics
                )

                batterySection
                noiseControlSection
                audioTogglesSection

                if !ble.connectionState.isConnected {
                    reconnectCard
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Moto Buds Studio")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    ble.refreshBattery()
                    ble.runHandshakeAndSync()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(!ble.connectionState.isConnected)
            }
        }
    }

    // MARK: - Battery

    private var batterySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Battery")
                    .font(.headline)
                Spacer()
                if ble.battery.source != "--" {
                    Text(ble.battery.source)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                BatteryCard(
                    title: "Left",
                    level: ble.battery.leftLevel,
                    charging: ble.battery.leftCharging,
                    inEar: ble.battery.leftInEar,
                    symbol: "l.circle.fill",
                    subtitle: nil
                )
                BatteryCard(
                    title: "Right",
                    level: ble.battery.rightLevel,
                    charging: ble.battery.rightCharging,
                    inEar: ble.battery.rightInEar,
                    symbol: "r.circle.fill",
                    subtitle: nil
                )
                BatteryCard(
                    title: "Case",
                    level: ble.battery.caseLevel ?? ble.lastSeenCaseBattery,
                    charging: ble.battery.caseCharging,
                    inEar: nil,
                    symbol: "shippingbox",
                    subtitle: ble.battery.caseLevel == nil && ble.lastSeenCaseBattery != nil ? "Last seen" : nil
                )
            }
        }
    }

    // MARK: - Noise Control

    private var noiseControlSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Noise Control")
                .font(.headline)

            Picker("Noise Control", selection: Binding(
                get: { ble.ancMode },
                set: { newMode in
                    let sub: ANCSubMode = (newMode == .transparency) ? .standard : .high
                    ble.setANC(mode: newMode, subMode: sub)
                }
            )) {
                ForEach(ANCMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if ble.ancMode == .anc {
                HStack(spacing: 8) {
                    ForEach(ANCSubMode.ancOptions) { sub in
                        modeChip(sub: sub, selected: ble.ancSubMode == sub)
                    }
                }
            } else if ble.ancMode == .transparency {
                HStack(spacing: 8) {
                    ForEach(ANCSubMode.transparencyOptions) { sub in
                        modeChip(sub: sub, selected: ble.ancSubMode == sub)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func modeChip(sub: ANCSubMode, selected: Bool) -> some View {
        Button {
            ble.setANC(mode: ble.ancMode, subMode: sub)
        } label: {
            Text(sub.rawValue)
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(selected ? Color.accentColor : Color.secondary.opacity(0.12))
                .foregroundStyle(selected ? Color.white : Color.primary)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Toggles

    private var audioTogglesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Features")
                .font(.headline)
                .padding(.bottom, 6)

            toggleRow(
                title: "Hi-Res Audio (LDAC)",
                subtitle: "0x030C / 0x030D",
                icon: "hifispeaker",
                isOn: Binding(
                    get: { ble.hiResEnabled },
                    set: { ble.setHiRes($0) }
                )
            )
            Divider()
            toggleRow(
                title: "Game Mode",
                subtitle: "Low latency · 0x030E / 0x030F",
                icon: "gamecontroller",
                isOn: Binding(
                    get: { ble.gameModeEnabled },
                    set: { ble.setGameMode($0) }
                )
            )
            Divider()
            toggleRow(
                title: "Volume Boost",
                subtitle: "0x0313 / 0x0314",
                icon: "speaker.wave.3",
                isOn: Binding(
                    get: { ble.volumeBoostEnabled },
                    set: { ble.setVolumeBoost($0) }
                )
            )
            Divider()
            toggleRow(
                title: "In-Ear Detection",
                subtitle: "Auto pause/resume · 0x0402 / 0x0403",
                icon: "ear",
                isOn: Binding(
                    get: { ble.inEarDetectionEnabled },
                    set: { ble.setInEarDetection($0) }
                )
            )
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func toggleRow(title: String, subtitle: String, icon: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .frame(width: 22)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private var reconnectCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Direct BLE Connection")
                    .font(.subheadline.weight(.semibold))
                Text("No bridge or demo mode. Connects directly to FC9D on Moto Buds Bass.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Scan") {
                onOpenScanner()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct BatteryCard: View {
    let title: String
    let level: Int?
    let charging: Bool?
    let inEar: Bool?
    let symbol: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if charging == true {
                    Image(systemName: "bolt.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }

            Text(level.map { "\($0)%" } ?? "--")
                .font(.title2.weight(.semibold).monospacedDigit())
                .foregroundStyle(level == nil ? .secondary : .primary)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.16))
                    if let level = level {
                        Capsule()
                            .fill(barColor(for: level))
                            .frame(width: geo.size.width * CGFloat(max(0, min(level, 100))) / 100.0)
                    }
                }
            }
            .frame(height: 5)

            if let subtitle = subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if inEar == true {
                Text("In ear")
                    .font(.caption2)
                    .foregroundStyle(.green)
            } else {
                Text(" ")
                    .font(.caption2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func barColor(for level: Int) -> Color {
        if level <= 20 { return .red }
        if level <= 40 { return .orange }
        return .green
    }
}
