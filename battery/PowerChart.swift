import SwiftUI

struct PowerChart: View {
    let samples: [PowerHistory.Sample]
    @AppStorage("chartMinutes") private var minutes = 15

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Label("充电", systemImage: "circle.fill").foregroundStyle(.green)
                Label("放电", systemImage: "circle.fill").foregroundStyle(.orange)
                Spacer()
                Picker("时间范围", selection: $minutes) {
                    ForEach([5, 15, 60], id: \.self) { Text("\($0) 分").tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 160)
            }
            .font(.callout)
            if let end = samples.last?.date {
                let span = Double(minutes) * 60
                let start = end.addingTimeInterval(-span)
                let visible = samples.filter { $0.date >= start }
                let values = visible.compactMap(\.watts)
                let high = max(0, ceil((values.max() ?? 0) / 5) * 5)
                let low = min(high == 0 ? -5 : 0, floor((values.min() ?? 0) / 5) * 5)
                Canvas { context, size in
                    let width = size.width - 50
                    let height = size.height - 20
                    func y(_ watts: Double) -> Double { 10 + (high - watts) * height / (high - low) }
                    for level in (high == 0 || low == 0 ? [high, low] : [high, 0, low]) {
                        let row = y(level)
                        var grid = Path()
                        grid.move(to: CGPoint(x: 46, y: row))
                        grid.addLine(to: CGPoint(x: size.width, y: row))
                        context.stroke(grid, with: .color(.secondary.opacity(level == 0 ? 0.6 : 0.2)), lineWidth: 0.8)
                        if level != 0 || high == 0 || low == 0 || min(row, size.height - row) > 23 {
                            context.draw(
                                Text("\(Int(level)) W").font(.caption2).foregroundColor(.secondary),
                                at: CGPoint(x: 40, y: row), anchor: .trailing)
                        }
                    }
                    var previous: (point: CGPoint, watts: Double)?
                    var positive = Path()
                    var negative = Path()
                    var idle = Path()
                    for sample in visible {
                        guard let watts = sample.watts else {
                            previous = nil
                            continue
                        }
                        let point = CGPoint(x: 46 + width * sample.date.timeIntervalSince(start) / span, y: y(watts))
                        let from = sample.continuous ? previous : nil
                        let color: Color = watts > 0 ? .green : watts < 0 ? .orange : .secondary
                        if let from, from.watts * watts >= 0 {
                            if watts > 0 || from.watts > 0 {
                                positive.move(to: from.point)
                                positive.addLine(to: point)
                            } else if watts < 0 || from.watts < 0 {
                                negative.move(to: from.point)
                                negative.addLine(to: point)
                            } else {
                                idle.move(to: from.point)
                                idle.addLine(to: point)
                            }
                        } else {
                            context.fill(
                                Path(ellipseIn: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)), with: .color(color))
                        }
                        if sample.date == end {
                            context.fill(
                                Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)), with: .color(color))
                        }
                        previous = (point, watts)
                    }
                    let style = StrokeStyle(lineWidth: 1.8, lineCap: .round)
                    context.stroke(idle, with: .color(.secondary), style: style)
                    context.stroke(positive, with: .color(.green), style: style)
                    context.stroke(negative, with: .color(.orange), style: style)
                }
                .frame(height: 100)
                .overlay { if values.isEmpty { Text("暂无功率数据").font(.caption) } }
                .accessibilityLabel("最近 \(minutes) 分钟电池净功率")
                HStack {
                    Text(start, format: .dateTime.hour().minute())
                    Spacer()
                    Text("现在")
                }
                .padding(.leading, 46).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}
