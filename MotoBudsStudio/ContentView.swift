import SwiftUI

struct Glass: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.08), .white.opacity(0.35)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
    }
}
extension View { func glass() -> some View { modifier(Glass()) } }

struct ContentView: View {
    @EnvironmentObject var b: BridgeManager
    let labels = ["Off", "Quiet", "Aware"]
    let freqs = ["20", "50", "160", "500", "1.8k", "3.5k", "4.6k", "6k", "10k", "16k"]

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.07, blue: 0.18),
                                    Color(red: 0.25, green: 0.08, blue: 0.35),
                                    Color(red: 0.55, green: 0.15, blue: 0.25)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            Circle().fill(Color.cyan.opacity(0.35)).frame(width: 320).blur(radius: 90)
                .offset(x: -130, y: -320)
            Circle().fill(Color.pink.opacity(0.35)).frame(width: 300).blur(radius: 90)
                .offset(x: 140, y: 300)

            ScrollView {
                VStack(spacing: 18) {
                    header
                    batteryCard
                    noiseCard
                    togglesCard
                    eqCard
                    actionsCard
                    bridgeCard
                }
                .padding(20)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { b.start() }
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Moto Buds Bass").font(.system(size: 34, weight: .bold, design: .rounded))
            HStack(spacing: 8) {
                Circle().fill(b.connected ? Color.green : Color.orange).frame(width: 10, height: 10)
                    .shadow(color: b.connected ? .green : .orange, radius: 6)
                Text(b.status).font(.subheadline).foregroundStyle(.white.opacity(0.85))
                Spacer()
                Button { b.sync() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.bordered).tint(.white)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22).glass()
    }

    func pill(_ t: String, _ v: Int?) -> some View {
        VStack(spacing: 4) {
            Text(t).font(.caption).foregroundStyle(.white.opacity(0.7))
            Text(v.map { "\($0)%" } ?? "--%").font(.title3.bold())
        }.frame(maxWidth: .infinity).padding(.vertical, 12).glass()
    }
    var batteryCard: some View {
        HStack(spacing: 12) {
            pill("Left", b.batteryL); pill("Right", b.batteryR); pill("Case", b.batteryCase)
        }
    }

    var noiseCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Noise control").font(.headline)
            HStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { i in
                    Button(labels[i]) { b.setANC(i) }
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(b.ancMode == i ? AnyShapeStyle(LinearGradient(colors: [.cyan, .purple], startPoint: .leading, endPoint: .trailing)) : AnyShapeStyle(.ultraThinMaterial),
                                    in: Capsule())
                        .foregroundStyle(.white)
                }
            }
            if b.ancMode == 1 {
                HStack(spacing: 10) {
                    ForEach(1..<4, id: \.self) { s in
                        Button("Level \(s)") { b.setStrength(s) }
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                            .background(b.ancSub == s ? Color.white.opacity(0.35) : Color.white.opacity(0.12), in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
            }
        }.padding(20).glass()
    }

    func toggleRow(_ t: String, _ name: String, _ v: Binding<Bool>) -> some View {
        Toggle(t, isOn: v).onChange(of: v.wrappedValue) { nv in b.toggle(name, nv) }
    }
    var togglesCard: some View {
        VStack(spacing: 14) {
            toggleRow("Game mode", "game_mode", $b.gameMode)
            toggleRow("Volume boost", "volume_boost", $b.volumeBoost)
            toggleRow("In-ear detection", "in_ear_detection", $b.inEar)
            toggleRow("Hi-Res / LDAC", "hi_res", $b.hiRes)
        }.padding(20).glass()
    }

    var eqCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Equalizer").font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    presetBtn("Flat", [0,0,0,0,0,0,0,0,0,0])
                    presetBtn("Bass+", [2.5,2.5,1.5,0.5,0,0,0,0,0,0])
                    presetBtn("Bass Max", [3,3,2,1,0,0,0,0,0.5,0.5])
                    presetBtn("Vocal", [-1,-1,0,1,2,2,1.5,1,0.5,0])
                    presetBtn("Treble", [0,0,0,0,0.5,1,1.5,2,2.5,3])
                    presetBtn("V-Shape", [2.5,2,0.5,-1,-1,0,1,1.5,2,2.5])
                    presetBtn("Podcast", [-2,-1.5,-0.5,1,2,2,1,0,-0.5,-1])
                }
            }
            ForEach(0..<10, id: \.self) { i in
                HStack {
                    Text(freqs[i]).font(.caption.monospaced()).frame(width: 42, alignment: .leading)
                    Slider(value: $b.eqGains[i], in: -3...3, step: 0.1) { editing in
                        if !editing { b.applyEQ() }
                    }.tint(.cyan)
                    Text(String(format: "%+.1f", b.eqGains[i])).font(.caption.monospaced()).frame(width: 40)
                }
            }
        }.padding(20).glass()
    }

    func presetBtn(_ name: String, _ gains: [Double]) -> some View {
        Button(name) { b.preset(gains) }
            .font(.caption.bold()).padding(.horizontal, 14).padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule()).foregroundStyle(.white)
            .overlay(Capsule().stroke(.white.opacity(0.35)))
    }
    var actionsCard: some View {
        HStack(spacing: 12) {
            if b.finding {
                Button("Stop ringing") { b.stopFind() }.frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(LinearGradient(colors: [.red, .pink], startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 28))
            } else {
                Button("Find buds") { b.find() }.frame(maxWidth: .infinity).padding(.vertical, 14).glass()
            }
            Button("Fit test") { b.fit() }.frame(maxWidth: .infinity).padding(.vertical, 14).glass()
        }.foregroundStyle(.white).font(.headline)
    }

    var bridgeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Windows bridge").font(.headline)
            Text("PC app must run in LAN mode, same Wi-Fi. Enter PC IP (example 192.168.1.5).")
                .font(.caption).foregroundStyle(.white.opacity(0.75))
            HStack {
                TextField("PC IP address", text: $b.host)
                    .keyboardType(.decimalPad).autocorrectionDisabled()
                    .padding(12).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                Button("Connect") { b.saveHost() }
                    .font(.headline).padding(.horizontal, 16).padding(.vertical, 12)
                    .background(LinearGradient(colors: [.cyan, .purple], startPoint: .leading, endPoint: .trailing), in: Capsule())
                    .foregroundStyle(.white)
            }
        }.padding(20).glass()
    }
}
