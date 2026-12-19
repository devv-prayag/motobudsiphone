import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var ble: MotoBudsBLEManager
    @State private var selectedTab = 0
    @State private var showScannerSheet = false

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                ControlView(
                    onOpenScanner: openScanner,
                    onOpenDiagnostics: { selectedTab = 3 }
                )
            }
            .tabItem {
                Label("Control", systemImage: "slider.horizontal.3")
            }
            .tag(0)

            NavigationStack {
                SoundView(onOpenScanner: openScanner)
            }
            .tabItem {
                Label("Sound", systemImage: "waveform")
            }
            .tag(1)

            NavigationStack {
                BudsView(onOpenScanner: openScanner)
            }
            .tabItem {
                Label("Buds", systemImage: "airpodspro")
            }
            .tag(2)

            NavigationStack {
                DiagnosticsView(onOpenScanner: openScanner)
            }
            .tabItem {
                Label("Diagnostics", systemImage: "ladybug")
            }
            .tag(3)
        }
        .sheet(isPresented: $showScannerSheet) {
            DeviceScannerSheet()
                .environmentObject(ble)
                .presentationDetents([.medium, .large])
        }
    }

    private func openScanner() {
        ble.startScanning()
        showScannerSheet = true
    }
}

struct DeviceScannerSheet: View {
    @EnvironmentObject private var ble: MotoBudsBLEManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Show all BLE devices", isOn: $ble.autoShowAllDevices)
                        .onChange(of: ble.autoShowAllDevices) { _ in
                            ble.startScanning()
                        }
                }

                Section(header: Text(ble.discoveredDevices.isEmpty ? "Nearby Devices" : "Tap to Connect")) {
                    if ble.discoveredDevices.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Searching for Moto Buds Bass…")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else {
                        ForEach(ble.discoveredDevices) { device in
                            Button {
                                ble.connect(to: device)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(device.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                        if !device.advertisedServices.isEmpty {
                                            Text(device.advertisedServices.joined(separator: ", "))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    if device.rssi != 0 {
                                        Text("\(device.rssi) dBm")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("Paired")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Connect Earbuds")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        ble.stopScanning()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Rescan") {
                        ble.startScanning()
                    }
                }
            }
        }
    }
}
