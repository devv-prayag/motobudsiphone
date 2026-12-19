import SwiftUI
import UIKit

enum Haptics {
    static func tick() { let g = UISelectionFeedbackGenerator(); g.prepare(); g.selectionChanged() }
    static func tap() { let g = UIImpactFeedbackGenerator(style: .light); g.prepare(); g.impactOccurred(intensity: 0.7) }
    static func thump() { let g = UIImpactFeedbackGenerator(style: .medium); g.prepare(); g.impactOccurred(intensity: 0.9) }
    static func softTap() { let g = UIImpactFeedbackGenerator(style: .soft); g.prepare(); g.impactOccurred(intensity: 0.8) }
    static func success() { let g = UINotificationFeedbackGenerator(); g.prepare(); g.notificationOccurred(.success) }
    static func warning() { let g = UINotificationFeedbackGenerator(); g.prepare(); g.notificationOccurred(.warning) }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.65), value: configuration.isPressed)
    }
}

/// Full-screen 3D stage UI. The real-time 3D buds are the interface:
/// battery arcs flank them, noise control is a big bottom dock, and
/// Sound / Gestures / More open as glass sheets. Direct BLE only.
struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct ContentView: View {
    @EnvironmentObject var m: BudsManager
    @State private var appeared = false
    @State private var sheet: SheetKind?
    @State private var findPulse = false
    @State private var eqGains: [Double] = Array(repeating: 0, count: 10)
    @State private var scrollY: CGFloat = 0

    enum SheetKind: String, Identifiable {
        case sound, gestures, more
        var id: String { rawValue }
    }

    private var ancLabel: String {
        switch m.ancMode {
        case 1: return "Quiet · ANC on"
        case 2: return "Transparency"
        case 0: return "Noise control off"
        default: return "Not connected"
        }
    }

    var body: some View {
        ZStack {
            Color(red: 0.071, green: 0.039, blue: 0.055).ignoresSafeArea()
            LinearGradient(colors: [Color(red: 0.373, green: 0.114, blue: 0.169).opacity(0.55),
                                    Color(red: 0.071, green: 0.039, blue: 0.055)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    if m.bluetoothState != .poweredOn {
                        VStack(spacing: 10) {
                            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                                .font(.system(size: 28))
                            Text(m.bluetoothState == .unauthorized
                                 ? "Bluetooth permission is off for this app"
                                 : "Bluetooth is off")
                                .font(.headline)
                            Text("Turn Bluetooth on to connect to your buds.")
                                .font(.subheadline).foregroundStyle(.white.opacity(0.65))
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 26).padding(.vertical, 13)
                            .background(Color.yellow, in: Capsule())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(22)
                        .background(Color(red: 0.373, green: 0.114, blue: 0.169),
                                    in: RoundedRectangle(cornerRadius: 32))
                    }
                    headerRow
                    metadataRow
                    heroCard
                    bottomTiles
                }
                .padding(.horizontal, 22)
                .padding(.top, 14)
                .padding(.bottom, 30)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 26)
            }
        }
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .onAppear {
            Haptics.softTap()
            withAnimation(.spring(response: 0.85, dampingFraction: 0.8)) { appeared = true }
            m.startScan()
        }
        .onChange(of: m.controlReady) { ready in if ready { Haptics.success() } }
        .onChange(of: m.eqBands.map { $0.gainDb }) { gains in
            if gains.count == 10 { eqGains = gains }
        }
        .sheet(item: $sheet) { kind in
            sheetContent(kind)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var headerRow: some View {
        HStack {
            Circle()
                .fill(Color(red: 0.980, green: 0.976, blue: 0.969))
                .frame(width: 50, height: 50)
                .overlay(Image(systemName: "person.fill")
                    .foregroundStyle(Color(red: 0.071, green: 0.039, blue: 0.055)))
            Spacer()
            HStack(spacing: 8) {
                Image(systemName: "music.note")
                Text("moto buds bass").font(.system(size: 16, weight: .semibold))
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            .background(.black, in: Capsule())
            Spacer()
            Button {
                Haptics.tap()
                if m.connectedName != nil { m.disconnect() } else { m.startScan() }
            } label: {
                Circle()
                    .fill(Color(red: 0.980, green: 0.976, blue: 0.969))
                    .frame(width: 50, height: 50)
                    .overlay(Image(systemName: m.controlReady ? "bell.fill" : "antenna.radiowaves.left.and.right")
                        .foregroundStyle(Color(red: 0.071, green: 0.039, blue: 0.055)))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Connection")
        }
    }

    private var metadataRow: some View {
        HStack {
            Text(m.controlReady ? "Connected" : "Searching for buds")
            Spacer()
            Text(m.controlReady
                 ? "L \(m.batteryLeft.map(String.init) ?? "--")% · R \(m.batteryRight.map(String.init) ?? "--")% · Case \((m.batteryCase ?? m.batteryCaseLast).map(String.init) ?? "--")%"
                 : "Case open · LED pulsing")
        }
        .font(.system(size: 14))
        .foregroundStyle(.white.opacity(0.55))
    }

    private var heroCard: some View {
        VStack(spacing: 16) {
            ZStack {
                // Dashed orbit ring
                Circle()
                    .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [5, 7]))
                    .foregroundStyle(.white.opacity(0.35))
                    .frame(width: 300, height: 300)
                // Frosted orb ring around the 3D buds
                Circle()
                    .stroke(.white.opacity(0.55), lineWidth: 16)
                    .frame(width: 252, height: 252)
                    .blur(radius: 1)
                Circle()
                    .fill(LinearGradient(colors: [.cyan.opacity(0.35), .pink.opacity(0.35),
                                                  .orange.opacity(0.35)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 236, height: 236)
                    .blur(radius: 26)
                stage
                    .frame(height: 300)
            }
            Text(m.controlReady ? "⚡ Direct control, no PC" : "⚡ Open the case to connect")
                .font(.system(size: 21, weight: .semibold).italic())
                .foregroundStyle(.yellow)
            noiseDock
            bassCard
            if !m.controlReady {
                connectionPanel
            }
        }
        .padding(22)
        .background(LinearGradient(colors: [Color(red: 0.373, green: 0.114, blue: 0.169),
                                            Color(red: 0.071, green: 0.039, blue: 0.055)],
                                   startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 40))
        .overlay(RoundedRectangle(cornerRadius: 40).strokeBorder(.white.opacity(0.08)))
    }

    private var connectionPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                gradientButton(m.scanning ? "Scanning…" : "Scan now") { m.startScan() }
                gradientButton(m.probing ? "Finding…" : "Auto-find") { m.autoFindBuds() }
            }
            ForEach(m.devices) { d in
                Button {
                    Haptics.tap(); m.connect(to: d)
                } label: {
                    HStack {
                        Text(d.name)
                        if d.likelyBuds {
                            Text("LIKELY BUDS").font(.caption2.bold())
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(Color.yellow.opacity(0.3), in: Capsule())
                        }
                        Spacer()
                        Text("\(d.rssi) dBm").font(.caption).foregroundStyle(.white.opacity(0.55))
                    }
                    .padding(14)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 20))
                }
                .buttonStyle(PressableStyle())
            }
            ForEach(Array(m.logLines.suffix(6).enumerated()), id: \.offset) { _, line in
                Text(line).font(.caption2.monospaced()).foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private var bottomTiles: some View {
        HStack(spacing: 16) {
            tile(icon: "slider.vertical.3", size: 58, yellow: false) { sheet = .sound }
            tile(icon: m.ancMode == 1 ? "pause.fill" : "play.fill", size: 74, yellow: true) {
                Haptics.thump()
                m.setANC(mode: m.ancMode == 1 ? 2 : 1)
            }
            tile(icon: "ellipsis", size: 58, yellow: false) { sheet = .more }
        }
        .padding(.top, 6)
    }

    private func tile(icon: String, size: CGFloat, yellow: Bool,
                      action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap(); action()
        } label: {
            RoundedRectangle(cornerRadius: size * 0.36)
                .fill(yellow ? Color.yellow : Color(red: 0.980, green: 0.976, blue: 0.969))
                .frame(width: size, height: size)
                .overlay(Image(systemName: icon)
                    .font(.system(size: size * 0.34, weight: .semibold))
                    .foregroundStyle(.black))
                .shadow(color: yellow ? .yellow.opacity(0.45) : .clear, radius: 16, y: 6)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(icon)
    }

    private func gradientButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap(); action()
        } label: {
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .foregroundStyle(.black)
                .background(Color.yellow, in: Capsule())
        }
        .buttonStyle(PressableStyle())
    }

    private var backdrop: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.102, green: 0.102, blue: 0.180),
                                    Color(red: 0.086, green: 0.129, blue: 0.243),
                                    Color(red: 0.059, green: 0.204, blue: 0.376)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            // Far layer: giant word drifts least.
            Text("BASS")
                .font(.system(size: 190, weight: .black))
                .foregroundStyle(.white.opacity(0.05))
                .offset(y: -scrollY * 0.08)
            // Mid layer: rose glow drifts more.
            Circle()
                .fill(Color(red: 0.914, green: 0.271, blue: 0.376).opacity(0.20))
                .frame(width: 420, height: 420)
                .blur(radius: 110)
                .offset(x: 150, y: -260 - scrollY * 0.22)
            Circle()
                .fill(Color(red: 0.953, green: 0.612, blue: 0.071).opacity(0.13))
                .frame(width: 360, height: 360)
                .blur(radius: 120)
                .offset(x: -160, y: 320 - scrollY * 0.16)
        }
    }

    private var topBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("MOTO BUDS BASS")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(4)
                    .foregroundStyle(Color(red: 0.914, green: 0.271, blue: 0.376))
                HStack(spacing: 7) {
                    Circle().fill(m.controlReady ? Color.green : Color.orange)
                        .frame(width: 9, height: 9)
                        .shadow(color: m.controlReady ? .green : .orange, radius: 6)
                    Text(m.controlReady
                         ? "Connected · L \(m.batteryLeft.map(String.init) ?? "--")% · R \(m.batteryRight.map(String.init) ?? "--")% · Case \((m.batteryCase ?? m.batteryCaseLast).map(String.init) ?? "--")%"
                         : (m.scanning ? "Searching for your buds…" : "Not connected"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                Haptics.tap()
                if m.connectedName != nil { m.disconnect() } else { m.startScan() }
            } label: {
                Image(systemName: m.connectedName != nil
                      ? "antenna.radiowaves.left.and.right.slash"
                      : "antenna.radiowaves.left.and.right")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.16)))
            }
            .buttonStyle(PressableStyle())
        }
    }

    private var stage: some View {
        Buds3DView(ancMode: m.ancMode,
                   bassPulse: (eqGains.first ?? 0) > 0.8,
                   shaking: findPulse,
                   connected: m.controlReady)
            .frame(height: 400)
            .scaleEffect(appeared ? 1 : 0.78)
            .overlay(alignment: .bottom) {
                Text(ancLabel)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .padding(.horizontal, 16).padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.18)))
                    .offset(y: 6)
            }
    }

    private var batteryArcs: some View {
        HStack(spacing: 14) {
            arc("L", m.batteryLeft, Color(red: 0.914, green: 0.271, blue: 0.376), m.inEarLeft == true)
            arc("CASE", m.batteryCase ?? m.batteryCaseLast, Color(red: 0.98, green: 0.72, blue: 0.66), false)
            arc("R", m.batteryRight, Color(red: 0.914, green: 0.271, blue: 0.376), m.inEarRight == true)
        }
        .padding(.top, 22)
    }

    private func arc(_ label: String, _ pct: Int?, _ color: Color, _ inEar: Bool) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(.white.opacity(0.65), lineWidth: 9)
                Circle()
                    .trim(from: 0, to: CGFloat(pct ?? 0) / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: color.opacity(0.7), radius: 7)
                    .animation(.spring(response: 0.8, dampingFraction: 0.85), value: pct)
                Text(pct.map { "\($0)%" } ?? "--")
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
            }
            .frame(width: 86, height: 86)
            Text(label + (inEar ? " · in ear" : ""))
                .font(.caption.bold()).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var bassCard: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Bass").font(.system(size: 16, weight: .bold, design: .rounded))
                Spacer()
                Text(String(format: "%+.1f dB", eqGains.first ?? 0))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Slider(value: Binding(
                get: { eqGains.first ?? 0 },
                set: { v in
                    if eqGains.count == 10 { eqGains[0] = v; eqGains[1] = v * 0.8 }
                }), in: -3...3, step: 0.25) { editing in
                if !editing {
                    Haptics.success()
                    if eqGains.count == 10 { m.applyEQ(gains: eqGains) }
                }
            }
            .tint(Color(red: 0.914, green: 0.271, blue: 0.376))
            .disabled(!m.controlReady || m.eqBands.isEmpty)
        }
        .padding(18)
        .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 28))
        .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(.white.opacity(0.7)))
        .padding(.bottom, 12)
    }

    private var noiseDock: some View {
        HStack(spacing: 8) {
            noiseButton("Off", icon: "speaker.slash.fill", mode: 0)
            noiseButton("Quiet", icon: "waveform.slash", mode: 1)
            noiseButton("Aware", icon: "ear.fill", mode: 2)
        }
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30))
        .overlay(RoundedRectangle(cornerRadius: 30).strokeBorder(.white.opacity(0.14)))
    }

    private func noiseButton(_ title: String, icon: String, mode: Int) -> some View {
        let active = m.ancMode == mode
        return Button {
            Haptics.thump()
            withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) {
                m.setANC(mode: mode)
            }
        } label: {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 19, weight: .semibold))
                Text(title).font(.system(size: 14, weight: .bold, design: .rounded))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .foregroundStyle(active ? .white : Color(red: 0.16, green: 0.10, blue: 0.11))
            .background(active ? AnyShapeStyle(LinearGradient(
                colors: [Color(red: 0.914, green: 0.271, blue: 0.376), Color(red: 0.953, green: 0.612, blue: 0.071)], startPoint: .topLeading, endPoint: .bottomTrailing))
                : AnyShapeStyle(Color.white.opacity(0.55)),
                        in: RoundedRectangle(cornerRadius: 23))
            .shadow(color: active ? Color(red: 0.914, green: 0.271, blue: 0.376).opacity(0.55) : .clear, radius: 12, y: 4)
        }
        .buttonStyle(PressableStyle())
        .disabled(!m.controlReady)
        .opacity(m.controlReady ? 1 : 0.45)
    }

    private var dockButtons: some View {
        HStack(spacing: 12) {
            dockButton("Device", "circle.fill") { Haptics.tick() }
            dockButton("Sound", "slider.vertical.3") { sheet = .sound }
            dockButton("More", "ellipsis.circle.fill") { sheet = .more }
        }
        .padding(.top, 14)
    }

    private func dockButton(_ title: String, _ icon: String,
                            action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap(); action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                Text(title).font(.system(size: 15, weight: .semibold, design: .rounded))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.13)))
        }
        .buttonStyle(PressableStyle())
    }

    @ViewBuilder
    private func sheetContent(_ kind: SheetKind) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                switch kind {
                case .sound: soundSheet
                case .gestures: gesturesSheet
                case .more: moreSheet
                }
            }
            .padding(22)
        }
        .background(Color(red: 1.0, green: 0.965, blue: 0.945))
        .foregroundStyle(Color(red: 0.10, green: 0.09, blue: 0.08))
        .preferredColorScheme(.light)
    }

    private func sheetTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 25, weight: .bold, design: .rounded))
    }

    private var soundSheet: some View {
        VStack(alignment: .leading, spacing: 22) {
            sheetTitle("Sound")
            if m.eqBands.isEmpty {
                Text("Connect to the buds to load the 10-band EQ.")
                    .foregroundStyle(.secondary)
            } else {
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(Array(m.eqBands.enumerated()), id: \.offset) { i, band in
                        VStack(spacing: 6) {
                            Text(String(format: "%+.0f", eqGains[i]))
                                .font(.caption2.bold()).foregroundStyle(Color(red: 0.914, green: 0.271, blue: 0.376))
                            Slider(value: $eqGains[i], in: -3...3, step: 0.25) { editing in
                                if !editing { Haptics.tick() }
                            }
                            .rotationEffect(.degrees(-90))
                            .frame(width: 150, height: 34)
                            Text(freqLabel(band.freqHz))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 230)
                HStack(spacing: 10) {
                    presetButton("Flat", Array(repeating: 0, count: 10))
                    presetButton("Bass+", [3, 2.5, 1.5, 0.5, 0, 0, 0.5, 1, 1, 0.5])
                    presetButton("Vocal", [-1, -0.5, 0, 1, 2, 2.5, 2, 1, 0.5, 0])
                    presetButton("Treble", [0, 0, -0.5, 0, 0.5, 1, 1.5, 2.5, 3, 3])
                }
                Button {
                    Haptics.success(); m.applyEQ(gains: eqGains)
                } label: {
                    Text("Apply EQ to buds")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .frame(maxWidth: .infinity).padding(.vertical, 15)
                        .foregroundStyle(.black)
                        .background(LinearGradient(colors: [Color(red: 0.914, green: 0.271, blue: 0.376), Color(red: 0.953, green: 0.612, blue: 0.071)],
                                                   startPoint: .leading, endPoint: .trailing),
                                    in: RoundedRectangle(cornerRadius: 20))
                }
                .buttonStyle(PressableStyle())
            }
            toggleRow("Game mode", "Low latency for gaming", m.gameMode, "game_mode")
            toggleRow("Volume boost", "Extra loudness", m.volumeBoost, "volume_boost")
            toggleRow("In-ear detection", "Pause when a bud is removed",
                      m.inEarDetection, "in_ear_detection")
            toggleRow("Hi-Res / LDAC", "Reconnects Bluetooth; iPhone has no LDAC",
                      m.hiRes, "hi_res")
        }
    }

    private func presetButton(_ title: String, _ gains: [Double]) -> some View {
        Button {
            Haptics.tick()
            withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { eqGains = gains }
        } label: {
            Text(title).font(.system(size: 14, weight: .semibold, design: .rounded))
                .frame(maxWidth: .infinity).padding(.vertical, 11)
                .background(.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PressableStyle())
    }

    private func freqLabel(_ hz: Int) -> String {
        hz >= 1000 ? "\(hz / 1000)k" : "\(hz)"
    }

    private func toggleRow(_ title: String, _ desc: String,
                           _ value: Bool, _ key: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .semibold, design: .rounded))
                Text(desc).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { value },
                set: { on in Haptics.tap(); m.setToggle(key, on) }))
                .labelsHidden().tint(Color(red: 0.914, green: 0.271, blue: 0.376))
        }
        .padding(16)
        .background(.white.opacity(0.75), in: RoundedRectangle(cornerRadius: 20))
    }

    private var gesturesSheet: some View {
        VStack(alignment: .leading, spacing: 22) {
            sheetTitle("Gestures")
            gestureGroup(earbud: 0, title: "Left bud", values: m.gesturesLeft)
            gestureGroup(earbud: 1, title: "Right bud", values: m.gesturesRight)
        }
    }

    private func gestureGroup(earbud: Int, title: String,
                              values: [Int: Int]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            ForEach([1, 2, 3], id: \.self) { type in
                HStack {
                    Text(type == 1 ? "Double tap" : (type == 2 ? "Triple tap" : "Press & hold"))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { values[type] ?? 0 },
                        set: { fn in Haptics.tick(); m.setGesture(earbud: earbud, type: type, func: fn) })) {
                        Text("None").tag(0)
                        Text("Play / pause").tag(1)
                        Text("Previous").tag(2)
                        Text("Next").tag(3)
                        Text("Voice assistant").tag(4)
                        Text("Noise control").tag(10)
                    }
                    .pickerStyle(.menu).tint(Color(red: 0.914, green: 0.271, blue: 0.376))
                }
                .padding(16)
                .background(.white.opacity(0.75), in: RoundedRectangle(cornerRadius: 20))
            }
        }
    }

    private var moreSheet: some View {
        VStack(alignment: .leading, spacing: 22) {
            sheetTitle("More")
            VStack(alignment: .leading, spacing: 12) {
                Text("Find my buds").font(.headline)
                HStack(spacing: 10) {
                    findButton("Ring left") { findPulse = true; m.findBuds(left: true, right: false) }
                    findButton("Ring right") { findPulse = true; m.findBuds(left: false, right: true) }
                    findButton("Stop") { findPulse = false; m.findBuds(left: false, right: false) }
                }
                Text("Ringing can be loud if a bud is in your ear. The 3D buds shake while ringing.")
                    .font(.caption).foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Ear-tip fit test").font(.headline)
                HStack(spacing: 10) {
                    findButton("Start") { m.fitTest(start: true) }
                    findButton("Stop") { m.fitTest(start: false) }
                }
                Text(m.fitResult).font(.subheadline).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Connection").font(.headline)
                Text("Direct Bluetooth only — no PC, no bridge. The app auto-connects when it sees “moto buds bass”. If nothing connects, open the case near the phone or hold the case button until the LED pulses.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    findButton(m.scanning ? "Scanning…" : "Scan") { m.startScan() }
                    findButton(m.probing ? "Finding…" : "Auto-find") { m.autoFindBuds() }
                    if m.connectedName != nil {
                        findButton("Disconnect") { m.disconnect() }
                    }
                }
                ForEach(m.devices) { d in
                    Button {
                        Haptics.tap(); m.connect(to: d)
                    } label: {
                        HStack {
                            Text(d.name)
                            if d.likelyBuds {
                                Text("LIKELY BUDS").font(.caption2.bold())
                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(Color(red: 0.914, green: 0.271, blue: 0.376).opacity(0.35), in: Capsule())
                            }
                            Spacer()
                            Text("\(d.rssi) dBm").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .background(.white.opacity(0.75), in: RoundedRectangle(cornerRadius: 18))
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            if !m.logLines.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Diagnostics").font(.headline)
                    ForEach(Array(m.logLines.suffix(14).enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption2.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func findButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap(); action()
        } label: {
            Text(title).font(.system(size: 15, weight: .semibold, design: .rounded))
                .frame(maxWidth: .infinity).padding(.vertical, 13)
                .background(.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(PressableStyle())
    }
}
