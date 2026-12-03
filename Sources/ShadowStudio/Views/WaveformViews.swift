import SwiftUI

/// A labelled static waveform with an optional playhead.
struct WaveformCard: View {
    let title: String
    let systemImage: String
    let peaks: [Float]?
    let tint: Color
    /// 0…1 while this file is playing, nil otherwise.
    let progress: Double?
    let emptyText: String
    /// Controls shown at the right of the title row.
    var accessory: AnyView? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Label(title, systemImage: systemImage)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(tint)
                Spacer(minLength: 8)
                if let accessory { accessory }
            }
            ZStack {
                if let peaks, !peaks.isEmpty {
                    WaveformView(peaks: peaks, tint: tint, progress: progress)
                } else {
                    Text(emptyText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 56)
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Mirrored peak bars; the played part is drawn in full colour.
struct WaveformView: View {
    let peaks: [Float]
    let tint: Color
    let progress: Double?

    var body: some View {
        Canvas { context, size in
            let count = peaks.count
            guard count > 0 else { return }
            let mid = size.height / 2
            let step = size.width / CGFloat(count)
            let barWidth = max(1, step * 0.7)
            // Normalise so quiet recordings still read.
            let maxPeak = CGFloat(max(peaks.max() ?? 1, 0.05))
            let played = progress.map { CGFloat($0) * size.width } ?? -1

            var playedPath = Path()
            var restPath = Path()
            for (i, p) in peaks.enumerated() {
                let x = CGFloat(i) * step + (step - barWidth) / 2
                let h = max(1.5, CGFloat(p) / maxPeak * (size.height - 4))
                let rect = CGRect(x: x, y: mid - h / 2, width: barWidth, height: h)
                if x < played {
                    playedPath.addRoundedRect(in: rect, cornerSize: CGSize(width: barWidth / 2, height: barWidth / 2))
                } else {
                    restPath.addRoundedRect(in: rect, cornerSize: CGSize(width: barWidth / 2, height: barWidth / 2))
                }
            }
            context.fill(restPath, with: .color(tint.opacity(progress == nil ? 0.75 : 0.35)))
            context.fill(playedPath, with: .color(tint))
            if played >= 0 {
                context.fill(
                    Path(CGRect(x: played - 1, y: 0, width: 2, height: size.height)),
                    with: .color(.primary.opacity(0.8))
                )
            }
        }
        .accessibilityHidden(true)
    }
}

/// Horizontal input meter, −60 dBFS … 0 dBFS.
struct LevelMeterView: View {
    let level: Float
    let peak: Float
    let active: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                LinearGradient(
                    stops: [
                        .init(color: .green, location: 0),
                        .init(color: .green, location: 0.7),
                        .init(color: .yellow, location: 0.85),
                        .init(color: .red, location: 1),
                    ],
                    startPoint: .leading, endPoint: .trailing
                )
                .mask(alignment: .leading) {
                    Capsule().frame(width: w * CGFloat(active ? level : 0))
                }
                if active && peak > 0.01 {
                    Rectangle()
                        .fill(peak > 0.9 ? Color.red : Color.primary.opacity(0.7))
                        .frame(width: 2)
                        .offset(x: max(0, w * CGFloat(peak) - 2))
                }
            }
            .clipShape(Capsule())
        }
        .animation(.linear(duration: 0.05), value: level)
        .accessibilityLabel("Input level")
        .accessibilityValue(active ? "\(Int(level * 100)) percent" : "Not recording")
    }
}
