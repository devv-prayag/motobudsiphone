import SwiftUI
import UIKit

/// Soft, layered haptics: selection ticks for pickers, light taps for
/// toggles, a firmer thump for ANC/find, success/warning for connection.
enum Haptics {
    private static let selection = UISelectionFeedbackGenerator()
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let soft = UIImpactFeedbackGenerator(style: .soft)
    private static let notify = UINotificationFeedbackGenerator()
    static func tick() { selection.prepare(); selection.selectionChanged() }
    static func tap() { light.prepare(); light.impactOccurred(intensity: 0.7) }
    static func thump() { medium.prepare(); medium.impactOccurred(intensity: 0.9) }
    static func softTap() { soft.prepare(); soft.impactOccurred(intensity: 0.8) }
    static func success() { notify.prepare(); notify.notificationOccurred(.success) }
    static func warning() { notify.prepare(); notify.notificationOccurred(.warning) }
}

/// Buttons gently compress under the finger, like native iOS controls.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7),
                       value: configuration.isPressed)
    }
}

/// Glossy 3D-style earbud drawn with gradients, shadow and highlight.
struct BudView: View {
    var flip: Bool
    var glow: Color
    var body: some View {
        ZStack {
            Circle().fill(glow.opacity(0.35)).frame(width: 150, height: 150)
                .blur(radius: 28)
            // stem
            RoundedRectangle(cornerRadius: 26)
                .fill(LinearGradient(colors: [.white, Color(red: 0.78, green: 0.83, blue: 0.92)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 46, height: 118)
                .rotationEffect(.degrees(flip ? -14 : 14))
                .offset(x: flip ? -34 : 34, y: 62)
                .shadow(color: .black.opacity(0.45), radius: 10, x: 0, y: 8)
            // head sphere
            Circle()
                .fill(RadialGradient(colors: [.white, Color(red: 0.85, green: 0.89, blue: 0.97),
                                             Color(red: 0.62, green: 0.68, blue: 0.82)],
                                     center: UnitPoint(x: 0.35, y: 0.3),
                                     startRadius: 8, endRadius: 95))
                .frame(width: 132, height: 132)
                .shadow(color: glow.opacity(0.55), radius: 22, x: 0, y: 10)
            // inner ear
            Circle().fill(Color(red: 0.09, green: 0.11, blue: 0.19))
                .frame(width: 46, height: 46)
                .offset(x: flip ? -30 : 30)
            Circle().fill(Color(red: 0.18, green: 0.23, blue: 0.37))
                .frame(width: 22, height: 22)
                .offset(x: flip ? -30 : 30)
            // specular highlight
            Ellipse().fill(Color.white.opacity(0.75))
                .frame(width: 44, height: 24)
                .rotationEffect(.degrees(-28))
                .offset(x: -32, y: -42)
                .blur(radius: 3)
        }
        .frame(width: 170, height: 215)
    }
}

struct HeroBuds: View {
    @State private var float = false
    var body: some View {
        HStack(spacing: -18) {
            BudView(flip: false, glow: .teal)
                .offset(y: float ? -7 : 5)
                .rotation3DEffect(.degrees(float ? 5 : -4), axis: (x: 0, y: 1, z: 0))
            BudView(flip: true, glow: .purple)
                .offset(y: float ? 5 : -7)
                .rotation3DEffect(.degrees(float ? -5 : 4), axis: (x: 0, y: 1, z: 0))
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) {
                float = true
            }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var m: BudsManager
    @State private var eqGains: [Double] = []
    @State private var eqDirty = false
    @State private var showFindWarning = false
    @State private var appeared = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    HeroBuds()
                        .scaleEffect(appeared ? 1 : 0.72)
                        .opacity(appeared ? 1 : 0)
                        .rotationEffect(.degrees(appeared ? 0 : -4))
                    header
                    modePicker
                    if m.mode == .direct { directCard } else { bridgeCard }
                    batteryCard
                    noiseCard
                    togglesCard
                    eqCard
                    gesturesCard
                    findFitCard
                    diagnosticsCard
                }
                .padding()
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 26)
            }
            .onAppear {
                Haptics.softTap()
                withAnimation(.spring(response: 0.75, dampingFraction: 0.78)) {
                    appeared = true
                }
            }
            .background(
                ZStack {
                    Color(red: 0.04, green: 0.05, blue: 0.08)
                    Circle().fill(Color.teal.opacity(0.18))
                        .frame(width: 320).blur(radius: 90)
                        .offset(x: -140, y: -320)
                    Circle().fill(Color.purple.opacity(0.16))
                        .frame(width: 320).blur(radius: 90)
                        .offset(x: 150, y: -240)
                }.ignoresSafeArea()
            )
            .navigationTitle("Moto Buds Studio")
            .toolbar {
                Button("Sync") { Haptics.tap(); m.refresh() }
            }
        }
        .onChange(of: isConnected) { connected in
            if connected { Haptics.success() } else { Haptics.warning() }
        }
        .onChange(of: m.eqBands.map { $0.gainDb }) { gains in
            if !eqDirty { eqGains = gains }
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack {
            Circle()
                .fill(isConnected ? Color.green : Color.red)
                .frame(width: 10, height: 10)
                .shadow(color: (isConnected ? Color.green : Color.red).opacity(0.8),
                        radius: 6)
                .animation(.easeInOut(duration: 0.35), value: isConnected)
            Text(statusText).font(.subheadline)
            Spacer()
            Text(m.connectedName ?? "Moto Buds Bass")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var isConnected: Bool {
        m.mode == .direct ? m.controlReady : m.bridgeConnected
    }

    private var statusText: String {
        if m.mode == .direct {
            return m.controlReady ? "Connected (BLE control)"
                 : (m.connectedName != nil ? "Connected, checking services…" : "Not connected")
        }
        return m.bridgeConnected ? "Connected via Windows" : "Bridge offline"
    }

    private var modePicker: some View {
        Picker("Mode", selection: $m.mode) {
            ForEach(BudsManager.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .onChange(of: m.mode) { _ in Haptics.tick() }
    }

    private var directCard: some View {
        card("Direct BLE") {
            Text("No PC needed: open the case near the phone (buds in pairing mode works best - hold the case button until the LED pulses), tap Scan, then Auto-find buds. It probes unnamed devices until it finds the buds control service.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(m.scanning ? "Scanning…" : "Scan") { Haptics.tap(); m.startScan() }
                    .buttonStyle(.borderedProminent)
                    .disabled(m.scanning || !m.bluetoothReady)
                Button(m.probing ? "Finding buds…" : "Auto-find buds") {
                    Haptics.thump(); m.autoFindBuds()
                }
                .buttonStyle(.bordered)
                .disabled(m.probing || m.devices.isEmpty)
                if m.connectedName != nil {
                    Button("Disconnect") { Haptics.softTap(); m.disconnect() }.buttonStyle(.bordered)
                }
            }
            ForEach(m.devices) { d in
                Button {
                    Haptics.tap()
                    m.connect(to: d)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(d.name).foregroundStyle(.primary)
                                if d.likelyBuds {
                                    Text("LIKELY BUDS").font(.caption2.bold())
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Color.teal.opacity(0.3))
                                        .clipShape(Capsule())
                                }
                            }
                            if !d.services.isEmpty {
                                Text(d.services).font(.caption2.monospaced())
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        Text("\(d.rssi) dBm").foregroundStyle(.secondary).font(.caption)
                    }
                }
                .buttonStyle(PressableStyle())
                .padding(.vertical, 2)
            }
        }
    }

    private var bridgeCard: some View {
        card("Windows bridge") {
            Text("On your PC open Start Menu > 'Moto Buds Studio (iPhone Bridge)', then enter the PC Wi-Fi IP here (same network). The iPhone then controls the buds through Windows.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("PC IP, e.g. 192.168.1.20", text: $m.bridgeHost)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.decimalPad)
                    .autocapitalization(.none)
                Button("Connect") { Haptics.tap(); m.connectBridge() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var batteryCard: some View {
        card("Battery") {
            HStack(spacing: 12) {
                batteryBox("Left", m.batteryLeft, m.inEarLeft)
                batteryBox("Right", m.batteryRight, m.inEarRight)
                batteryBox(m.caseLabel, m.batteryCase ?? m.batteryCaseLast, nil)
            }
        }
    }

    private func batteryBox(_ label: String, _ pct: Int?, _ inEar: Bool?) -> some View {
        VStack(spacing: 4) {
            Text(pct.map { "\($0)%" } ?? "--").font(.title2.bold())
                .contentTransition(.numericText())
            Text(label + (inEar == true ? " · in ear" : "")).font(.caption)
                .foregroundStyle(.secondary)
            ProgressView(value: Double(pct ?? 0), total: 100)
                .tint(.teal)
                .animation(.spring(response: 0.6, dampingFraction: 0.85), value: pct)
        }
        .frame(maxWidth: .infinity)
        .padding(10)
        .background(Color.white.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var noiseCard: some View {
        card("Noise control") {
            Picker("Mode", selection: Binding(
                get: { m.ancMode ?? 0 },
                set: { Haptics.thump(); m.setANC(mode: $0) }
            )) {
                Text("Off").tag(0)
                Text("ANC").tag(1)
                Text("Transparency").tag(2)
            }
            .pickerStyle(.segmented)

            HStack {
                Text("ANC strength")
                Spacer()
                Picker("Strength", selection: $m.ancSub) {
                    Text("Light").tag(1)
                    Text("Medium").tag(2)
                    Text("Strong").tag(3)
                }
                .pickerStyle(.menu)
                .onChange(of: m.ancSub) { _ in
                    Haptics.tick()
                    if m.ancMode == 1 { m.setANC(mode: 1) }
                }
            }
        }
    }

    private var togglesCard: some View {
        card("Settings") {
            toggleRow("Game mode", "Lower latency", m.gameMode) {
                m.gameMode = $0; m.setToggle("game_mode", $0)
            }
            toggleRow("Volume boost", "Extra loudness headroom", m.volumeBoost) {
                m.volumeBoost = $0; m.setToggle("volume_boost", $0)
            }
            toggleRow("In-ear detection", "Auto pause on removal", m.inEarDetection) {
                m.inEarDetection = $0; m.setToggle("in_ear_detection", $0)
            }
            toggleRow("Hi-Res / LDAC", "Reconnects Bluetooth; iPhone does not play LDAC", m.hiRes) {
                m.hiRes = $0; m.setToggle("hi_res", $0)
            }
        }
    }

    private func toggleRow(_ title: String, _ desc: String, _ value: Bool,
                           _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { value }, set: { Haptics.tap(); set($0) })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(desc).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var eqCard: some View {
        card("Equalizer · 10-band hardware EQ") {
            if m.eqBands.isEmpty {
                Text("EQ will appear after the buds sync.").font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(m.eqBands.enumerated()), id: \.element.id) { i, band in
                    HStack {
                        Text(freqLabel(band.freqHz))
                            .font(.caption).frame(width: 56, alignment: .trailing)
                            .foregroundStyle(.secondary)
                        Slider(value: Binding(
                            get: { i < eqGains.count ? eqGains[i] : band.gainDb },
                            set: { v in
                                if eqGains.count != m.eqBands.count {
                                    eqGains = m.eqBands.map { $0.gainDb }
                                }
                                eqGains[i] = v
                                eqDirty = true
                            }
                        ), in: -3...3, step: 0.1, onEditingChanged: { editing in if !editing { Haptics.tick() } })
                        Text(String(format: "%.1f dB", i < eqGains.count ? eqGains[i] : band.gainDb))
                            .font(.caption.monospacedDigit()).frame(width: 58)
                    }
                }
                HStack {
                    Button("Apply EQ") {
                        Haptics.success()
                        m.applyEQ(gains: eqGains)
                        eqDirty = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(eqGains.count != 10)
                    Menu("Presets") {
                        Button("Flat") { loadPreset([0,0,0,0,0,0,0,0,0,0]) }
                        Button("Bass+") { loadPreset([3,3,2.4,1.2,0,0,0.4,0.6,0.6,0.4]) }
                        Button("Vocal") { loadPreset([-1,-1,-0.4,0.8,2.2,2.8,2.4,1.4,0.6,0.2]) }
                        Button("Treble") { loadPreset([-0.6,-0.6,-0.3,0,1.5,2.5,2.2,1.5,1.8,2.4]) }
                        Button("Gaming") { loadPreset([1.5,1.8,1.2,0.6,1.8,2.6,2.4,1.8,1.2,0.8]) }
                    }
                    .buttonStyle(.bordered)
                }
                Text("EQ is stored on the buds, so it also applies on PC.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func loadPreset(_ gains: [Double]) {
        Haptics.tick()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) {
            eqGains = gains
        }
        eqDirty = true
    }

    private func freqLabel(_ hz: Int) -> String {
        hz >= 1000 ? "\(hz / 1000)k Hz" : "\(hz) Hz"
    }

    private var gesturesCard: some View {
        card("Touch gestures") {
            gestureRows(earbud: 0, title: "Left earbud", values: m.gesturesLeft)
            Divider()
            gestureRows(earbud: 1, title: "Right earbud", values: m.gesturesRight)
        }
    }

    private func gestureRows(earbud: Int, title: String, values: [Int: Int]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach([1, 2, 3], id: \.self) { type in
                let label = type == 1 ? "Double tap" : (type == 2 ? "Triple tap" : "Press & hold")
                HStack {
                    Text(label)
                    Spacer()
                    Picker(label, selection: Binding(
                        get: { values[type] ?? 0 },
                        set: { Haptics.tick(); m.setGesture(earbud: earbud, type: type, func: $0) }
                    )) {
                        Text("None").tag(0)
                        Text("Play / Pause").tag(1)
                        Text("Previous track").tag(2)
                        Text("Next track").tag(3)
                        Text("Voice assistant").tag(4)
                        Text("Noise control").tag(10)
                    }
                    .pickerStyle(.menu)
                }
            }
        }
    }

    private var findFitCard: some View {
        card("Find & fit") {
            HStack {
                Button("Ring left") { Haptics.warning(); m.findBuds(left: true, right: false) }
                Button("Ring right") { Haptics.warning(); m.findBuds(left: false, right: true) }
                Button("Stop") { Haptics.softTap(); m.findBuds(left: false, right: false) }
            }
            .buttonStyle(.bordered)
            Text("Ringing can be loud if a bud is in your ear.")
                .font(.caption).foregroundStyle(.orange)
            HStack {
                Button("Start fit test") { Haptics.thump(); m.fitTest(start: true) }
                Button("Stop") { Haptics.softTap(); m.fitTest(start: false) }
            }
            .buttonStyle(.bordered)
            Text("Fit test: \(m.fitResult)").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var diagnosticsCard: some View {
        card("Diagnostics") {
            if !m.servicesInfo.isEmpty {
                ForEach(Array(m.servicesInfo.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption2.monospaced()).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(m.logLines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
        }
    }

    private func card<Content: View>(_ title: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.caption.bold()).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16)
            .stroke(Color.white.opacity(0.07), lineWidth: 1))
    }
}
