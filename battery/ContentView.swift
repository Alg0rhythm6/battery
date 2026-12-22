import SwiftUI
import AppKit
import ServiceManagement

struct ContentView: View {
    /// Not observed: only used to report whether the panel is visible.
    let monitor: PowerMonitor
    @ObservedObject var panel: PanelState
    private var reading: PowerReading { panel.reading }
    /// Counts panel openings, so the login item switch rereads the system's state each time.
    @State private var openings = 0

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label(reading.status, systemImage: reading.batterySymbol)
                    .font(.headline)
                Spacer()
                if let percent = reading.percent {
                    Text(verbatim: "\(percent)%").monospacedDigit()
                }
            }
            if let percent = reading.percent {
                ProgressView(value: Double(percent), total: 100)
                    .tint(percent <= 20 && reading.charging != true ? .red : .green)
            }
            Label(panel.history.shownText(reading), systemImage: "clock")
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(
                    reading.charging == true
                        ? "充电时优先用 macOS 给的时间；没有时按当前充电功率估算，80% 以后按充电减速修正。"
                        : "剩余时间 = 剩余电量 ÷ 预测功耗。预测功耗是按剩余时间选择窗口的平均功耗（剩得多看长期平均，快没电看最近），学习满足条件后再乘以模型修正，最后乘以耗电校准系数。刚插拔电源或数据不足时先用 macOS 给的时间。"
                )
            if let basis = panel.history.shownBasis(reading) {
                Text(PowerHistory.explanation(basis))
                    .font(.caption).foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, -8)
                    .help(
                        PowerHistory.explanationDetail(
                            basis, minutes: panel.history.shownMinutes(reading), charging: reading.charging == true))
            }
            if let learning = learningCaption {
                Text(learning)
                    .font(.caption).foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, -8)
                    .help(learningHelp)
            }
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
            LoginItemToggle(openings: openings)
            LanguagePicker(openings: openings)
            HStack {
                Text("刷新").foregroundStyle(.secondary)
                // Segments instead of a pop-up menu: no extra menu window (and none of the
                // makeKeyWindow warnings it logs), and one click to change.
                SegmentedPicker(selection: $panel.interval, options: PowerMonitor.intervals, segmentWidth: 36) {
                    String(format: NSLocalizedString("%lld秒", comment: ""), Int($0))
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
        .background(
            WindowVisibility { visible in
                monitor.panelOpen = visible
                if visible { openings += 1 }
            })
    }

    /// What the on-device model has learned so far, once it has seen any discharge.
    private var learningCaption: String? {
        // Only the model's own state: where the time above came from is the line under it.
        let learned = panel.history.learned
        let measuring = Int(learned.measuringSeconds / 60)
        guard learned.checks > 0 else {
            guard learned.estimatedWatts != nil else { return nil }
            return measuring > 0
                ? String(format: NSLocalizedString("自学习中 · 本段已采集 %lld 分钟", comment: ""), measuring)
                : NSLocalizedString("自学习中 · 正在收集放电数据", comment: "")
        }
        // Progress against the thresholds, never past them; rounded down like the check
        // itself (119.6 is not yet 120).
        let needed = Int(LearnedPower.minimumChecks)
        let evidence = min(Int(learned.evidence.rounded(.down)), needed)
        let sessions = min(learned.sessions, LearnedPower.minimumSessions)
        guard learned.weight > 0 else {
            let ready = learned.evidence >= LearnedPower.minimumChecks && learned.sessions >= LearnedPower.minimumSessions
            return ready
                ? NSLocalizedString("自学习中 · 预测改善尚未达到 5%", comment: "")
                : String(
                    format: NSLocalizedString("自学习中 · 有效检验 %lld/%lld · 放电 %lld/%lld 段", comment: ""),
                    evidence, needed, sessions, LearnedPower.minimumSessions)
        }
        // The correction only enters the estimate on battery, with live SMC readings.
        let active = reading.connected == false && learned.estimatedWatts != nil
        var text = String(
            format: active
                ? NSLocalizedString("自学习修正 · 权重 %lld%%", comment: "")
                : NSLocalizedString("自学习修正已就绪（用电池时生效）· 权重 %lld%%", comment: ""),
            Int((learned.weight * 100).rounded()))
        // The real track record of what was applied: observed power error, in watts.
        if let applied = learned.appliedMAE, let smoothing = learned.baselineMAE {
            text += String(format: NSLocalizedString(" · 功率误差 %.1f W（仅 EWMA %.1f W）", comment: ""), applied, smoothing)
        }
        return text
    }

    /// How the model learns, with its own record so far.
    private var learningHelp: String {
        let learned = panel.history.learned
        return [
            NSLocalizedString(
                "每 30 秒记录一次预测：从此刻到电量 5% 的平均功耗。不要求放电到任何电量：到 5%、插电、睡眠、采样中断或退出 app 时，才检验已有的预测（每条预测之后至少要有 15 分钟实测，到 5% 除外）。所以连续用电池时，要等这些时刻才会出现检验次数。",
                comment: ""),
            NSLocalizedString("训练目标：实测部分加上按当时 EWMA（已校准）补全到 5% 的部分，样本按实测占比加权。", comment: ""),
            NSLocalizedString(
                "启用判断只看实测功耗，按实测占比计入有效检验。有效检验满 120 次、覆盖 2 段放电（插电、到 5%，或睡眠和退出期间电量回升 3% 以上，才算一段结束），且预计误差降低至少 5%，才修正 EWMA。",
                comment: ""),
            String(
                format: NSLocalizedString(
                    "已检验 %lld 次，有效检验 %.1f 次，%lld 段放电；结算：到 5%% %lld，插电 %lld，睡眠 %lld，采样中断 %lld，退出 %lld。待训练 %lld 条，回放 %lld 条。",
                    comment: ""),
                learned.checks, learned.evidence, learned.sessions, learned.count(.reserve), learned.count(.adapter),
                learned.count(.sleep), learned.count(.gap), learned.count(.quit), learned.waitingLabels, learned.replayCount),
            NSLocalizedString("数据和放电日志仅保存在本机。", comment: "")
        ].joined(separator: "\n")
    }

    /// Where the power figures come from: live SMC readings, or the slower battery gauge.
    private var sourceCaption: String? {
        if reading.realtime { return NSLocalizedString("功率为 SMC 实时读数 · 随刷新间隔更新", comment: "") }
        guard let updated = reading.updated else { return nil }
        let age = max(0, Int(-updated.timeIntervalSinceNow))
        return String(format: NSLocalizedString("电池数据 %lld 秒前更新 · 电池约每 30–40 秒更新一次", comment: ""), age)
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, _ value: Double?, _ color: Color) -> some View {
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

/// Start at login, through the system's own login items (off unless the user turns it on).
/// The switch always shows the system's state, so turning it off in System Settings shows here.
private struct LoginItemToggle: View {
    let openings: Int
    @State private var status = SMAppService.mainApp.status
    @State private var failure: String?

    /// Registered from anywhere else (Downloads, a build folder), the login item breaks as
    /// soon as the app is moved, so it only offers itself from an Applications folder.
    private var installed: Bool {
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().path
        return folder == "/Applications" || folder.hasSuffix("/Applications")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { status == .enabled || status == .requiresApproval }, set: set)) {
                Text("开机时启动").foregroundStyle(.secondary)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!installed && status != .enabled)
            .help("登录 Mac 时自动打开 battery。也可以在「系统设置 › 通用 › 登录项」里管理。")
            if let note {
                HStack(spacing: 6) {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                    if status == .requiresApproval {
                        Button("打开系统设置") { SMAppService.openSystemSettingsLoginItems() }
                            .controlSize(.small)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The panel's view stays alive while it is closed: reread on every opening, in case
        // the login item was changed in System Settings meanwhile.
        .onChange(of: openings) {
            status = SMAppService.mainApp.status
            failure = nil
        }
    }

    private var note: String? {
        if let failure { return failure }
        if status == .requiresApproval { return NSLocalizedString("需要在系统设置的登录项里允许", comment: "") }
        if !installed && status != .enabled { return NSLocalizedString("先把 battery.app 移到「应用程序」文件夹再开启", comment: "") }
        return nil
    }

    private func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            failure = nil
        } catch {
            failure = String(
                format: on ? NSLocalizedString("开启失败：%@", comment: "") : NSLocalizedString("关闭失败：%@", comment: ""),
                error.localizedDescription)
        }
        status = SMAppService.mainApp.status
    }
}
