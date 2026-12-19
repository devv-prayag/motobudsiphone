import SwiftUI

struct BudsView: View {
    @EnvironmentObject private var ble: MotoBudsBLEManager
    var onOpenScanner: () -> Void

    @State private var draftGestures = GestureConfig()
    @State private var showRingAlert = false
    @State private var pendingRingTarget: FindTarget = .both

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                StatusBannerView(onConnectTap: onOpenScanner)

                findMyBudsSection
                fitTestSection
                gesturesSection
                deviceInfoSection
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Buds")
        .onAppear { draftGestures = ble.gestures }
        .onChange(of: ble.gestures) { updated in draftGestures = updated }
        .alert("Ring Earbuds?", isPresented: $showRingAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Ring \(pendingRingTarget.rawValue)", role: .destructive) {
                ble.triggerFindMyBuds(target: pendingRingTarget, ring: true)
            }
        } message: {
            Text("Make sure the earbuds are out of your ears before playing the high-volume alert tone.")
        }
    }

    // MARK: - Find My Buds

    private var findMyBudsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Find My Buds")
                    .font(.headline)
                Spacer()
                Text("0x0405")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                ForEach(FindTarget.allCases) { target in
                    let isActive = ble.activeRingTarget == target
                    Button {
                        if isActive {
                            ble.triggerFindMyBuds(target: target, ring: false)
                        } else {
                            pendingRingTarget = target
                            showRingAlert = true
                        }
                    } label: {
                        Label(isActive ? "Stop" : target.rawValue, systemImage: isActive ? "stop.fill" : "speaker.wave.2")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(isActive ? Color.red : Color.secondary.opacity(0.12))
                            .foregroundStyle(isActive ? Color.white : Color.primary)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Ear Tip Fit Test

    private var fitTestSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Ear Tip Fit Test")
                    .font(.headline)
                Spacer()
                Text("0x0400 / 0x0401")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                fitBadge(side: "Left", result: ble.leftFitResult)
                fitBadge(side: "Right", result: ble.rightFitResult)
            }

            Button {
                ble.setFitTest(running: !ble.isFitTesting)
            } label: {
                HStack {
                    if ble.isFitTesting {
                        ProgressView()
                            .tint(.white)
                    }
                    Text(ble.isFitTesting ? "Stop Fit Test" : "Start Fit Test")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func fitBadge(side: String, result: FitResult) -> some View {
        VStack(spacing: 4) {
            Text(side)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(result.rawValue)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(fitColor(result))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(fitColor(result).opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func fitColor(_ result: FitResult) -> Color {
        switch result {
        case .good: return .green
        case .adjust: return .orange
        case .poor: return .red
        case .unknown: return .secondary
        }
    }

    // MARK: - Touch Gestures

    private var gesturesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Touch Gestures")
                    .font(.headline)
                Spacer()
                Text("0x0100 / 0x0102")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Text("Left Earbud")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            gesturePicker(title: "Double Tap", selection: $draftGestures.leftDoubleTap)
            gesturePicker(title: "Triple Tap", selection: $draftGestures.leftTripleTap)
            gesturePicker(title: "Press & Hold", selection: $draftGestures.leftHold)

            Divider().padding(.vertical, 4)

            Text("Right Earbud")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            gesturePicker(title: "Double Tap", selection: $draftGestures.rightDoubleTap)
            gesturePicker(title: "Triple Tap", selection: $draftGestures.rightTripleTap)
            gesturePicker(title: "Press & Hold", selection: $draftGestures.rightHold)

            Button("Save Gestures") {
                ble.saveGestures(draftGestures)
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func gesturePicker(title: String, selection: Binding<GestureAction>) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer()
            Picker(title, selection: selection) {
                ForEach(GestureAction.allCases) { action in
                    Text(action.label).tag(action)
                }
            }
            .pickerStyle(.menu)
        }
    }

    // MARK: - Device Info & Preferences

    private var deviceInfoSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Device & App")
                .font(.headline)

            LabeledContent("Manufacturer", value: ble.manufacturer ?? "--")
            LabeledContent("Model", value: ble.modelNumber ?? "--")
            LabeledContent("Firmware", value: ble.firmwareVersion ?? "--")
            LabeledContent("Hardware", value: ble.hardwareVersion ?? "--")
            LabeledContent("Fast Pair ID", value: ble.fastPairModelID ?? "--")
            LabeledContent("Bundle ID", value: "com.prayag.motobudsstudio")

            Divider()

            Toggle("Haptic Feedback", isOn: $ble.hapticsEnabled)
        }
        .font(.subheadline)
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
