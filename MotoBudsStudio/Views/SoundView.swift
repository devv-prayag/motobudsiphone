import SwiftUI

struct SoundView: View {
    @EnvironmentObject private var ble: MotoBudsBLEManager
    var onOpenScanner: () -> Void

    @State private var draftGains: [Double] = EQPreset.flat.gains
    @State private var selectedPreset: EQPreset = .flat

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                StatusBannerView(onConnectTap: onOpenScanner)

                presetPicker
                eqCurveCard
                slidersCard

                HStack(spacing: 12) {
                    Button("Reset Flat") {
                        selectedPreset = .flat
                        draftGains = EQPreset.flat.gains
                        ble.applyEQ(preset: .flat, gains: draftGains)
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)

                    Button("Apply EQ") {
                        ble.applyEQ(preset: selectedPreset, gains: draftGains)
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Equalizer")
        .onAppear {
            selectedPreset = ble.eqPreset
            draftGains = ble.eqGains
        }
        .onChange(of: ble.eqGains) { updated in
            draftGains = updated
        }
        .onChange(of: ble.eqPreset) { updated in
            selectedPreset = updated
        }
    }

    private var presetPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(EQPreset.allCases) { preset in
                    Button {
                        selectedPreset = preset
                        if preset != .custom {
                            draftGains = preset.gains
                        }
                        ble.applyEQ(preset: preset, gains: draftGains)
                    } label: {
                        Text(preset.rawValue)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(selectedPreset == preset ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground))
                            .foregroundStyle(selectedPreset == preset ? Color.white : Color.primary)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var eqCurveCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("10-Band Response")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("0x0305 / 0x0306 · 173B float32")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            EQCurveView(gains: draftGains)
                .frame(height: 120)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var slidersCard: some View {
        VStack(spacing: 10) {
            ForEach(0..<10, id: \.self) { index in
                HStack(spacing: 12) {
                    Text(EQPreset.bandLabels[index])
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { draftGains.indices.contains(index) ? draftGains[index] : 0 },
                            set: { value in
                                if draftGains.indices.contains(index) {
                                    draftGains[index] = value
                                    selectedPreset = .custom
                                }
                            }
                        ),
                        in: -12...12,
                        step: 0.5
                    )

                    Text(String(format: "%+.1f", draftGains.indices.contains(index) ? draftGains[index] : 0))
                        .font(.caption.monospacedDigit())
                        .frame(width: 40, alignment: .trailing)
                }
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct EQCurveView: View {
    let gains: [Double]

    var body: some View {
        Canvas { context, size in
            let midY = size.height / 2
            var zeroLine = Path()
            zeroLine.move(to: CGPoint(x: 0, y: midY))
            zeroLine.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(zeroLine, with: .color(.secondary.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

            guard gains.count >= 2 else { return }
            let stepX = size.width / CGFloat(gains.count - 1)
            let points: [CGPoint] = gains.enumerated().map { idx, gain in
                let normalized = CGFloat(max(-12, min(12, gain)) / 12.0)
                let y = midY - (normalized * (size.height * 0.42))
                return CGPoint(x: CGFloat(idx) * stepX, y: y)
            }

            var path = Path()
            path.move(to: points[0])
            for i in 1..<points.count {
                let prev = points[i - 1]
                let curr = points[i]
                let midX = (prev.x + curr.x) / 2
                path.addCurve(
                    to: curr,
                    control1: CGPoint(x: midX, y: prev.y),
                    control2: CGPoint(x: midX, y: curr.y)
                )
            }

            var fillPath = path
            fillPath.addLine(to: CGPoint(x: size.width, y: midY))
            fillPath.addLine(to: CGPoint(x: 0, y: midY))
            fillPath.closeSubpath()

            context.fill(fillPath, with: .color(.accentColor.opacity(0.18)))
            context.stroke(path, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

            for pt in points {
                let dot = Path(ellipseIn: CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6))
                context.fill(dot, with: .color(.accentColor))
            }
        }
    }
}
