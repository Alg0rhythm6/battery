import SwiftUI
import AppKit

struct ContentView: View {
    /// Not observed: only used to report whether the panel is visible.
    let monitor: PowerMonitor
    @ObservedObject var panel: PanelState
    private var reading: PowerReading { panel.reading }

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
            Label(panel.history.estimateText(reading), systemImage: "clock")
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(
                    reading.charging == true
                        ? "充电时优先用 macOS 给的时间；没有时按当前充电功率估算，80% 以后按充电减速修正。"
                        : "按约 10 分钟平滑后的实时功率估算；刚插拔电源时先用 macOS 给的时间。")
            VStack(spacing: 11) {
                row("接口输入", "bolt.fill", reading.input, .orange)
                row("系统用电", "desktopcomputer", reading.load, .blue)
                row("电池净功率", reading.batterySymbol, reading.battery, .green)
            }
            .padding(12)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            if let caption = sourceCaption {
                Text(caption)
                    .font(.caption).foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, -6)
            }
            AppPowerList(apps: panel.apps, unavailable: panel.appsUnavailable, systemWatts: reading.realtime ? reading.load : nil)
            PowerChart(samples: panel.history.samples)
            Divider()
            HStack {
                Text("刷新").foregroundStyle(.secondary)
                // Segments instead of a pop-up menu: no extra menu window (and none of the
                // makeKeyWindow warnings it logs), and one click to change.
                SegmentedPicker(selection: $panel.interval, options: PowerMonitor.intervals, segmentWidth: 36) {
                    "\(Int($0))秒"
                }
                .help("面板打开时的刷新间隔。面板关着时，菜单栏至少每 5 秒、应用耗电至少每 30 秒更新一次；功率读数始终至少每 2 秒一次，预计时间不受影响。")
                Spacer()
                Button("退出") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(16)
        .frame(width: 340)
        // MenuBarExtra keeps this view alive while the panel is closed, so onAppear can't
        // tell; the window's occlusion state says whether it is actually on screen.
        .background(WindowVisibility { monitor.panelOpen = $0 })
    }

    /// Where the power figures come from: live SMC readings, or the slower battery gauge.
    private var sourceCaption: String? {
        if reading.realtime { return "功率为 SMC 实时读数 · 随刷新间隔更新" }
        guard let updated = reading.updated else { return nil }
        let age = max(0, Int(-updated.timeIntervalSinceNow))
        return "电池数据 \(age) 秒前更新 · 电池约每 30–40 秒更新一次"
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

/// The apps drawing the most power right now, plus what the rest of the system uses.
struct AppPowerList: View {
    let apps: [AppUsage]
    /// The process list can't be read right now; don't present the old list as current.
    var unavailable = false
    /// Total system power from the SMC, when available.
    let systemWatts: Double?
    static let limit = 5

    var body: some View {
        let top = unavailable ? [] : Array(apps.prefix(Self.limit))
        VStack(alignment: .leading, spacing: 7) {
            Text("耗电最多的应用").font(.caption).foregroundStyle(.secondary)
            if top.isEmpty {
                Text(unavailable ? "暂时无法获取应用功耗" : "正在统计…").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(top) { app in
                HStack(spacing: 8) {
                    Group {
                        if let icon = app.icon {
                            Image(nsImage: icon).resizable()
                        } else {
                            Image(systemName: "gearshape").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 16, height: 16)
                    Text(app.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(PowerReading.format(app.watts)).monospacedDigit()
                }
            }
            if let systemWatts, !top.isEmpty {
                // Everything not listed: other apps, the screen, the rest of the chip, system processes.
                let others = max(0, systemWatts - top.reduce(0) { $0 + $1.watts })
                HStack(spacing: 8) {
                    Image(systemName: "ellipsis.circle").foregroundStyle(.secondary).frame(width: 16, height: 16)
                    Text("其它应用、屏幕及系统").foregroundStyle(.secondary)
                    Spacer()
                    Text(PowerReading.format(others)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Reports whether the hosting window is visible on screen, and every change after.
struct WindowVisibility: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Tracker { Tracker(onChange: onChange) }
    func updateNSView(_ view: Tracker, context: Context) {}

    final class Tracker: NSView {
        private let onChange: (Bool) -> Void
        private var observer: NSObjectProtocol?

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else {
                onChange(false)
                return
            }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
            report()
        }

        private func report() { onChange(window?.occlusionState.contains(.visible) == true) }
    }
}
