import SwiftUI

struct ContentView: View {
    @EnvironmentObject var buds: BudsManager
    @State private var showDiag = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if !buds.btOn {
                        banner("Bluetooth is off", "Turn it on in Settings to connect.")
                    }
                    statusCard
                    if !buds.connected { deviceList }
                    noiseCard
                    batteryCard
                    togglesCard
                    eqCard
                    actionsCard
                    diagnosticsCard
                }.padding()
            }
            .navigationTitle("Moto Buds Bass")
            .toolbar {
                Button(buds.connected ? "Disconnect" : "Scan") {
                    if buds.connected { buds.disconnect() } else { buds.scan() }
                }
            }
        }
    }
    func banner(_ t: String, _ s: String) -> some View {
        VStack(alignment: .leading) { Text(t).bold(); Text(s).font(.subheadline) }
            .frame(maxWidth: .infinity, alignment: .leading).padding()
            .background(Color.orange.opacity(0.2)).cornerRadius(16)
    }
    var statusCard: some View {
        HStack {
            Circle().fill(buds.controlReady ? .green : .orange).frame(width: 12, height: 12)
            VStack(alignment: .leading) {
                Text(buds.status).bold()
                Text(buds.winning).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Button("Refresh") { buds.refresh() }.disabled(!buds.controlReady)
        }.padding().background(Color(.secondarySystemBackground)).cornerRadius(16)
    }
    var deviceList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nearby").bold()
            ForEach(buds.devices.prefix(8), id: \.id) { d in
                Button("\(d.name)  \(d.rssi) dBm") { buds.scan() }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Keep buds out of case, near phone.").font(.caption).foregroundColor(.secondary)
        }.padding().background(Color(.secondarySystemBackground)).cornerRadius(16)
    }
    var noiseCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Noise control").bold()
            HStack(spacing: 8) {
                ForEach([0, 1, 2], id: \.self) { mode in
                    let label = ["Off", "Quiet", "Aware"][mode]
                    Button(label) { buds.setANC(mode) }
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(buds.ancMode == mode ? Color.accentColor : Color(.tertiarySystemBackground))
                        .foregroundColor(buds.ancMode == mode ? .white : .primary)
                        .cornerRadius(12)
                }
            }
            if buds.ancMode == 1 {
                HStack {
                    Text("Strength")
                    ForEach(1...3, id: \.self) { s in
                        Button("\(s)") { buds.ancStrength = s; buds.setANC(1) }
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(buds.ancStrength == s ? Color.accentColor : Color(.tertiarySystemBackground))
                            .foregroundColor(buds.ancStrength == s ? .white : .primary).cornerRadius(8)
                    }
                }
            }
        }.padding().background(Color(.secondarySystemBackground)).cornerRadius(16)
    }
    func pill(_ label: String, _ v: Int?, _ sub: String? = nil) -> some View {
        VStack(spacing: 4) {
            Text(label).font(.caption).foregroundColor(.secondary)
            Text(v.map { "\($0)%" } ?? "--%").font(.title3).bold()
            if let sub { Text(sub).font(.caption2).foregroundColor(.secondary) }
        }.frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(Color(.tertiarySystemBackground)).cornerRadius(12)
    }
    var batteryCard: some View {
        VStack(alignment: .leading) {
            Text("Battery").bold()
            HStack { pill("Left", buds.batteryL); pill("Right", buds.batteryR)
                pill("Case", buds.batteryCase, buds.caseLastSeen.map { "last \($0)" }) }
        }.padding().background(Color(.secondarySystemBackground)).cornerRadius(16)
    }
    var togglesCard: some View {
        VStack(spacing: 4) {
            Toggle("Game mode", isOn: $buds.gameMode).onChange(of: buds.gameMode) { buds.setToggle(0x030F, $0) }
            Toggle("Volume boost", isOn: $buds.volumeBoost).onChange(of: buds.volumeBoost) { buds.setToggle(0x0314, $0) }
            Toggle("In-ear detection", isOn: $buds.inEar).onChange(of: buds.inEar) { buds.setToggle(0x0403, $0) }
            Toggle("Hi-Res / LDAC", isOn: $buds.hiRes).onChange(of: buds.hiRes) { buds.setToggle(0x030D, $0) }
        }.padding().background(Color(.secondarySystemBackground)).cornerRadius(16)
    }
    var eqCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Equaliser").bold()
            ForEach(0..<10, id: \.self) { i in
                HStack {
                    Text("\(i + 1)").font(.caption).frame(width: 20)
                    Slider(value: $buds.eqGains[i], in: -3...3, step: 0.1) { editing in
                        if !editing { buds.applyEQ() }
                    }
                    Text(String(format: "%.1f", buds.eqGains[i])).font(.caption).frame(width: 36)
                }
            }
        }.padding().background(Color(.secondarySystemBackground)).cornerRadius(16)
    }
    var actionsCard: some View {
        HStack {
            Button("Find buds") { buds.findBuds() }.frame(maxWidth: .infinity)
            Button("Fit test") { buds.fitTest() }.frame(maxWidth: .infinity)
        }.padding().background(Color(.secondarySystemBackground)).cornerRadius(16)
    }
    var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Diagnostics").bold(); Spacer()
                ShareLink(item: buds.report()) { Image(systemName: "square.and.arrow.up") }
            }
            Text("Valid \(buds.validRX) · Opaque \(buds.opaqueRX)").font(.caption)
            HStack {
                TextField("AES key 32 hex (from Windows tool)", text: $buds.aesKeyHex)
                    .font(.caption.monospaced()).textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                Button("Save") { buds.saveKeyAndRetry() }
            }
            ForEach(Array(buds.logLines.suffix(12).enumerated()), id: \.offset) { _, line in
                Text(line).font(.caption2.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding().background(Color(.secondarySystemBackground)).cornerRadius(16)
    }
}
