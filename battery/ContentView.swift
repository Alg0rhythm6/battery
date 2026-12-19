import SwiftUI
import AppKit

struct ContentView: View {
    @ObservedObject var monitor: PowerMonitor
    private var reading: PowerReading { monitor.reading }
    @Binding var mode: MenuBarMode

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label(reading.status, systemImage: reading.batterySymbol)
                    .font(.headline)
                Spacer()
                if let percent = reading.percent {
                    Text("\(percent)%").monospacedDigit()
                }
            }
            if let percent = reading.percent {
                ProgressView(value: Double(percent), total: 100)
                    .tint(percent <= 20 && reading.charging != true ? .red : .green)
            }
            Label(monitor.history.estimateText(reading), systemImage: "clock")
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(reading.systemMinutes == nil ? "系统未提供时间时，按最近一分钟的功率估算。充电降速和负载变化会影响结果。" : "由 macOS 提供预计时间")
            VStack(spacing: 11) {
                row("接口输入", "bolt.fill", reading.input, .orange)
                row("系统用电", "desktopcomputer", reading.load, .blue)
                row("电池净功率", reading.batterySymbol, reading.battery, .green)
            }
            .padding(12)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            PowerChart(samples: monitor.history.samples)
            Divider()
            Picker("菜单栏显示", selection: $mode) {
                ForEach(MenuBarMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text("双行：上为接口输入（拔电时为系统用电），下为电池净功率。负值表示放电。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            HStack {
                Text("刷新间隔").foregroundStyle(.secondary)
                Picker("刷新间隔", selection: $monitor.interval) {
                    ForEach(PowerMonitor.intervals, id: \.self) { Text("\(Int($0)) 秒").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button("退出") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    private func row(_ title: String, _ symbol: String, _ value: Double?, _ color: Color) -> some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 22)
            Text(title)
            Spacer()
            Text(reading.format(value)).monospacedDigit().fontWeight(.medium)
        }
    }
}
