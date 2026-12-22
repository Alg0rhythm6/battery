import SwiftUI

struct PowerChart: View {
    let samples: [PowerHistory.Sample]
    @AppStorage("chartMinutes") private var minutes = 15

    static let ranges = [5, 15, 60]
    private static let axisWidth: CGFloat = 46
    private static let chartHeight: CGFloat = 120

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Label("充电", systemImage: "circle.fill").foregroundStyle(.green)
                Label("放电", systemImage: "circle.fill").foregroundStyle(.orange)
                Spacer()
                SegmentedPicker(selection: $minutes, options: Self.ranges) {
                    String(format: NSLocalizedString("%lld 分", comment: ""), $0)
                }
            }
            .font(.callout)
            // Always reserve the chart's space so the panel never changes height.
            let end = samples.last?.date ?? Date()
            let span = Double(minutes) * 60
            let start = end.addingTimeInterval(-span)
            let visible = samples.filter { $0.date >= start }
            let values = visible.compactMap(\.watts)
            let scale = Scale(values: values)
            Canvas { context, size in
                draw(visible, scale: scale, start: start, span: span, in: &context, size: size)
            }
            .frame(height: Self.chartHeight)
            .overlay {
                if values.isEmpty {
                    Text("暂无功率数据").font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("最近 \(minutes) 分钟电池净功率")
            HStack {
                Text(start, format: .dateTime.hour().minute())
                Spacer()
                Text("现在")
            }
            .padding(.leading, Self.axisWidth).font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// Y range on a round step (5, 10, 20, 50 or 100 W), always including 0 W.
    /// A coarser step for wider ranges keeps the axis from rescaling on every small change.
    struct Scale {
        let high: Double
        let low: Double

        init(values: [Double]) {
            let top = max(0, values.max() ?? 0)
            let bottom = min(0, values.min() ?? 0)
            let range = max(top - bottom, 5)
            let step = [5.0, 10, 20, 50].first { range / $0 <= 6 } ?? 100
            var high = ceil(top / step) * step
            var low = floor(bottom / step) * step
            if high == low {
                if high == 0 {
                    low = -step
                } else {
                    high += step
                }
            }
            self.high = high
            self.low = low
        }
    }

    private func draw(
        _ visible: [PowerHistory.Sample], scale: Scale, start: Date, span: Double,
        in context: inout GraphicsContext, size: CGSize
    ) {
        let left = Self.axisWidth
        let width = size.width - left - 4
        let height = size.height - 16
        func y(_ watts: Double) -> Double { 8 + (scale.high - watts) * height / (scale.high - scale.low) }
        func x(_ date: Date) -> Double { left + width * date.timeIntervalSince(start) / span }
        let zero = y(0)

        // Grid and axis labels.
        let levels = scale.high == 0 || scale.low == 0 ? [scale.high, scale.low] : [scale.high, 0, scale.low]
        for level in levels {
            let row = y(level)
            var grid = Path()
            grid.move(to: CGPoint(x: left, y: row))
            grid.addLine(to: CGPoint(x: size.width, y: row))
            context.stroke(grid, with: .color(.secondary.opacity(level == 0 ? 0.5 : 0.18)), lineWidth: 1)
            // Skip the 0 W label when it would collide with the top or bottom label.
            if level == 0, levels.count == 3, min(abs(row - y(scale.high)), abs(row - y(scale.low))) < 14 { continue }
            context.draw(
                Text(verbatim: "\(Int(level)) W").font(.caption2).foregroundColor(.secondary),
                at: CGPoint(x: left - 6, y: row), anchor: .trailing)
        }

        // Split the series at zero crossings so each piece has one colour and
        // the line stays continuous where charging turns into discharging.
        var lines: [Color: Path] = [:]
        var fills: [Color: Path] = [:]
        var lonePoints: [(CGPoint, Color)] = []
        var previous: (point: CGPoint, watts: Double)?
        var runLength = 0

        func color(_ watts: Double) -> Color { watts > 0 ? .green : watts < 0 ? .orange : .secondary }
        func segment(_ a: CGPoint, _ b: CGPoint, _ tint: Color) {
            var line = lines[tint] ?? Path()
            if line.currentPoint != a { line.move(to: a) }
            line.addLine(to: b)
            lines[tint] = line
            var fill = fills[tint] ?? Path()
            fill.move(to: CGPoint(x: a.x, y: zero))
            fill.addLine(to: a)
            fill.addLine(to: b)
            fill.addLine(to: CGPoint(x: b.x, y: zero))
            fill.closeSubpath()
            fills[tint] = fill
        }
        func endRun() {
            if runLength == 1, let previous { lonePoints.append((previous.point, color(previous.watts))) }
            runLength = 0
        }

        // Average into fixed time slots (about 2 px wide). Slots are aligned to the
        // clock, not the screen, so points already drawn don't reshape as the window slides.
        // The last slot is still filling; end the line on the actual latest reading so the
        // dot matches the numbers above (a 60-minute slot spans almost 30 s).
        var points = PowerHistory.bucketed(visible, seconds: span * 2 / max(width, 1))
        if let latest = visible.last, let tail = points.last, latest.date > tail.date {
            points.append(
                PowerHistory.Sample(
                    date: latest.date, watts: latest.watts, continuous: tail.watts != nil && latest.continuous,
                    interval: latest.interval))
        }
        for sample in points {
            guard let watts = sample.watts else {
                endRun()
                previous = nil
                continue
            }
            let point = CGPoint(x: x(sample.date), y: y(watts))
            if let from = previous, sample.continuous {
                if from.watts * watts < 0 {
                    let t = from.watts / (from.watts - watts)
                    let cross = CGPoint(x: from.point.x + (point.x - from.point.x) * t, y: zero)
                    segment(from.point, cross, color(from.watts))
                    segment(cross, point, color(watts))
                } else {
                    segment(from.point, point, color(watts != 0 ? watts : from.watts))
                }
                runLength += 1
            } else {
                endRun()
                runLength = 1
            }
            previous = (point, watts)
        }
        endRun()

        for (tint, fill) in fills {
            context.fill(fill, with: .color(tint.opacity(0.18)))
        }
        let style = StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round)
        for (tint, line) in lines {
            context.stroke(line, with: .color(tint), style: style)
        }
        for (point, tint) in lonePoints {
            context.fill(Path(ellipseIn: CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5)), with: .color(tint))
        }
        // Mark the latest reading.
        if let last = previous {
            let tint = color(last.watts)
            let dot = CGRect(x: last.point.x - 4, y: last.point.y - 4, width: 8, height: 8)
            context.fill(Path(ellipseIn: dot.insetBy(dx: -2, dy: -2)), with: .color(tint.opacity(0.25)))
            context.fill(Path(ellipseIn: dot), with: .color(tint))
        }
    }
}

/// Segmented control with equal, fixed-width segments, so switching never resizes the
/// highlight the way the native control does with "5" vs "15".
struct SegmentedPicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [Value]
    var segmentWidth: CGFloat = 50
    let label: (Value) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .monospacedDigit()
                        .frame(width: segmentWidth, height: 22)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6).fill(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .fixedSize()
    }
}
