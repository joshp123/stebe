import SwiftUI

struct DifficultyBadge: View {
    let difficulty: TrailDifficulty

    var body: some View {
        Text(difficulty.rawValue)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(difficulty.tintColor.opacity(0.15), in: Capsule())
            .foregroundStyle(difficulty.tintColor)
    }
}

struct MetricSummaryCard: View {
    let label: String
    let value: String
    let systemImage: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(label, systemImage: systemImage)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct ElevationLineShape: Shape {
    let samplesMeters: [Double]

    func path(in rect: CGRect) -> Path {
        var linePath = Path()
        guard samplesMeters.count >= 2 else { return linePath }
        let minVal = samplesMeters.min() ?? 0
        let maxVal = max(minVal + 1, samplesMeters.max() ?? 1)
        let insetY: CGFloat = 6
        let usableH = max(8, rect.height - insetY * 2)

        for (index, altitude) in samplesMeters.enumerated() {
            let x = rect.width * CGFloat(index) / CGFloat(samplesMeters.count - 1)
            let norm = CGFloat((altitude - minVal) / (maxVal - minVal))
            let y = rect.height - insetY - norm * usableH
            if index == 0 {
                linePath.move(to: CGPoint(x: x, y: y))
            } else {
                linePath.addLine(to: CGPoint(x: x, y: y))
            }
        }
        return linePath
    }
}

private struct ElevationAreaShape: Shape {
    let samplesMeters: [Double]

    func path(in rect: CGRect) -> Path {
        var areaPath = Path()
        guard samplesMeters.count >= 2 else { return areaPath }
        let minVal = samplesMeters.min() ?? 0
        let maxVal = max(minVal + 1, samplesMeters.max() ?? 1)
        let insetY: CGFloat = 6
        let usableH = max(8, rect.height - insetY * 2)

        for (index, altitude) in samplesMeters.enumerated() {
            let x = rect.width * CGFloat(index) / CGFloat(samplesMeters.count - 1)
            let norm = CGFloat((altitude - minVal) / (maxVal - minVal))
            let y = rect.height - insetY - norm * usableH
            if index == 0 {
                areaPath.move(to: CGPoint(x: x, y: rect.height))
                areaPath.addLine(to: CGPoint(x: x, y: y))
            } else {
                areaPath.addLine(to: CGPoint(x: x, y: y))
            }
        }
        areaPath.addLine(to: CGPoint(x: rect.width, y: rect.height))
        areaPath.closeSubpath()
        return areaPath
    }
}

struct ElevationSparkline: View {
    let samplesMeters: [Double]
    let tint: Color

    var body: some View {
        ZStack {
            ElevationAreaShape(samplesMeters: samplesMeters)
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(0.24), tint.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            ElevationLineShape(samplesMeters: samplesMeters)
                .stroke(tint, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 52)
        .accessibilityHidden(true)
    }
}

struct GearRequirementRow: View {
    let item: GearItem
    let onInspect: () -> Void

    var body: some View {
        Button(action: onInspect) {
            HStack(spacing: 12) {
                Image(systemName: item.isPacked ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(item.isPacked ? Color.green : Color.secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("\(item.category) · \(item.weightGrams) g")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.name)
    }
}
