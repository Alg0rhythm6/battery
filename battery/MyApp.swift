import AppKit
import Combine
import SwiftUI

@main
struct MyApp: App {
    @StateObject private var monitor = PowerMonitor()

    var body: some Scene {
        MenuBarExtra {
            // The panel observes its own state, which is only updated while it is visible.
            ContentView(monitor: monitor, panel: monitor.panel)
        } label: {
            // Equatable: skips re-rendering the image unless the shown text changes.
            MenuBarLabel(reading: monitor.reading, minutes: monitor.minutes).equatable()
        }
        .menuBarExtraStyle(.window)
    }
}

/// What the panel shows. Kept apart from `PowerMonitor` so that, while the panel is
/// closed, nothing it observes changes and SwiftUI doesn't redraw it.
final class PanelState: ObservableObject {
    @Published fileprivate(set) var reading: PowerReading
    @Published fileprivate(set) var history: PowerHistory
    @Published fileprivate(set) var apps: [AppUsage] = []
    /// The process list has failed to read several times in a row.
    @Published fileprivate(set) var appsUnavailable = false
    /// Refresh interval while the panel is open; the picker writes it.
    @Published var interval: Double {
        didSet { if interval != oldValue { onIntervalChange?(interval) } }
    }
    fileprivate var onIntervalChange: ((Double) -> Void)?

    fileprivate init(reading: PowerReading, history: PowerHistory, interval: Double) {
        self.reading = reading
        self.history = history
        self.interval = interval
    }
}

/// Reads power on a fixed schedule and updates each consumer only as often as it needs:
///
/// | | panel open | panel closed |
/// |---|---|---|
/// | power reading, chart, estimate | 2 s (or the interval, if shorter) | same |
/// | menu bar | interval | interval, at least 5 s |
/// | per-app power | interval | interval, at least 30 s |
/// | panel | interval | not updated |
final class PowerMonitor: ObservableObject {
    static let intervals: [Double] = [1, 2, 5, 10, 30]
    private static let intervalKey = "refreshInterval"
    private static let calibrationKey = "drainCalibration"
    private static let learnedKey = "learnedPowerGRU"
    /// Power is read at least this often, whatever is on screen: the estimate and the
    /// chart need steady data, and a reading is cheap (redrawing is what costs).
    static let maxSampleInterval = 2.0
    /// With the panel closed only the menu bar is visible; it updates at least this slowly.
    static let closedLabelInterval = 5.0
    /// With the panel closed processes are walked only this often (still enough to notice
    /// apps quitting for the estimate).
    static let closedAppInterval = 30.0

    /// Drives the menu bar label (the only thing observing this object).
    @Published private(set) var reading: PowerReading
    /// Estimated minutes left, shown in the menu bar on battery (refreshed with `reading`).
    @Published private(set) var minutes: Int?
    let panel: PanelState
    private var history = PowerHistory()
    /// The most recent reading (the menu bar's may be older while the panel is closed).
    private var latest: PowerReading
    /// Last app list, for noticing apps that quit.
    private var apps: [AppUsage] = []
    private let appSampler = AppPowerSampler()
    private let dischargeLog = DischargeLog()
    /// Walking every process runs here, off the main thread; only the result comes back.
    private let appQueue = DispatchQueue(label: "battery.app-power", qos: .utility)
    /// Refresh interval while the panel is open (the setting); persisted.
    private var interval: Double
    private var sampleInterval: Double { min(interval, Self.maxSampleInterval) }
    private var timer: AnyCancellable?
    /// Menu bar updates; while the panel is open it drives the panel too, so both always
    /// show the same reading.
    private var displayCadence = Cadence()
    private var appCadence = Cadence()
    private let clock = ContinuousClock()
    /// When `latest` was read, for deciding whether it is fresh enough on panel open.
    private var latestAt: ContinuousClock.Instant
    /// Process walks that failed in a row; after a few the panel says so instead of
    /// showing an ever older list.
    private var appFailures = 0
    static let appFailureLimit = 2
    /// A process walk is in flight; skip starting another so they never pile up.
    private var sampling = false
    /// Set by the panel's window visibility; opening it refreshes everything at once.
    var panelOpen = false {
        didSet {
            guard panelOpen != oldValue else { return }
            if panelOpen {
                // Show current data right away, the same in the panel and the menu bar.
                restartCadences()
            } else {
                // The slower closed-panel periods start now, not after the open-panel ones.
                displayCadence.schedule(from: clock.now, after: .seconds(displayPeriod))
                appCadence.schedule(from: clock.now, after: .seconds(appPeriod))
            }
        }
    }

    init() {
        let first = PowerReading.read()
        reading = first
        latest = first
        latestAt = ContinuousClock.now
        let saved = UserDefaults.standard.double(forKey: Self.intervalKey)
        let interval = Self.intervals.contains(saved) ? saved : 2
        self.interval = interval
        let savedFactor = UserDefaults.standard.double(forKey: Self.calibrationKey)
        if (0.7...1.5).contains(savedFactor) { history.calibration.factor = savedFactor }
        // The model and its training data live in Application Support (older versions kept
        // the model in the defaults; that copy is from an incompatible version).
        UserDefaults.standard.removeObject(forKey: Self.learnedKey)
        if let learned = LearningStore.load() { history.learned = learned }
        history.append(first, interval: min(interval, Self.maxSampleInterval))
        minutes = history.shownMinutes(first)
        panel = PanelState(reading: first, history: history, interval: interval)
        panel.onIntervalChange = { [weak self] in self?.setInterval($0) }
        _ = displayCadence.isDue(at: clock.now, every: .seconds(interval))
        _ = appCadence.isDue(at: clock.now, every: .seconds(interval))
        sampleApps()
        schedule()
        // A saved model that doesn't decode or fit (another version, damaged) is ignored above
        // and the app starts learning afresh. Quitting and sleeping settle what was measured,
        // so neither loses the current discharge's predictions.
        let quit: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.interruptLearning(.quit) }
        }
        let sleep: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.interruptLearning(.sleep) }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main, using: quit)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: sleep)
    }

    private func setInterval(_ value: Double) {
        guard value != interval else { return }
        interval = value
        UserDefaults.standard.set(value, forKey: Self.intervalKey)
        schedule()
        // The new interval applies now, not after the old period runs out.
        restartCadences()
    }

    /// Updates everything shown at once with a fresh reading and restarts all cadences
    /// from now (the panel opened, or the interval changed).
    private func restartCadences() {
        if clock.now - latestAt > .milliseconds(500) { take() }
        displayCadence.reset()
        appCadence.reset()
        showReading(at: clock.now)
        if appCadence.isDue(at: clock.now, every: .seconds(appPeriod)) { sampleApps() }
    }

    private var displayPeriod: Double { panelOpen ? interval : max(interval, Self.closedLabelInterval) }
    private var appPeriod: Double { panelOpen ? interval : max(interval, Self.closedAppInterval) }

    /// What decides whether the time on screen is stale beyond its refresh interval: the
    /// power state, whose estimate it is (macOS's or ours), and whether there is one at all.
    private struct ShownKind: Equatable {
        let state: PowerHistory.PowerState
        let fromSystem: Bool?
        let hasTime: Bool
    }

    private func shownKind(_ reading: PowerReading) -> ShownKind {
        ShownKind(
            state: PowerHistory.PowerState(reading), fromSystem: history.shownBasis(reading)?.fromSystem,
            hasTime: history.shownMinutes(reading) != nil)
    }

    private var displayedKind: ShownKind?

    /// Puts the latest reading in the menu bar, and in the panel when it is open. Plugging,
    /// unplugging, a first estimate, or ours replacing macOS's show at once; everything
    /// else waits for the refresh interval.
    private func showReading(at now: ContinuousClock.Instant) {
        let kind = shownKind(latest)
        if kind != displayedKind { displayCadence.reset() }
        guard displayCadence.isDue(at: now, every: .seconds(displayPeriod)) else { return }
        reading = latest
        minutes = history.shownMinutes(latest)
        displayedKind = kind
        if panelOpen { publishPanel() }
    }

    /// Reads power and feeds the history (the estimate and chart).
    private func take() {
        let sample = PowerReading.read()
        let now = clock.now
        let elapsed = (now - latestAt) / .seconds(1)
        latest = sample
        latestAt = now
        let factor = history.calibration.factor
        let before = history.learned.baseline.seconds
        let waiting = history.learned.waitingLabels
        let marks = logMarks
        history.append(sample, interval: sampleInterval, elapsed: elapsed)
        if let updated = history.calibration.factor, updated != factor {
            UserDefaults.standard.set(updated, forKey: Self.calibrationKey)
        }
        logLearning(since: marks)
        // Every discharge updates the EWMA bank, even before any label is due. Training data
        // (up to ~15 MB) is written when labels arrive and when the training backlog clears.
        let after = history.learned.waitingLabels
        let round = LearnedPower.roundSize
        let trainingChanged = after > waiting || (waiting >= round && after < round)
        if Int(before / 600) != Int(history.learned.baseline.seconds / 600) || trainingChanged {
            saveLearned(training: trainingChanged)
        }
    }

    private var logMarks: (rows: Int, settlements: Int) {
        (history.learned.rowCount, history.learned.settlementCount)
    }

    private func logLearning(since marks: (rows: Int, settlements: Int)) {
        if history.learned.rowCount != marks.rows, let row = history.learned.lastRow { dischargeLog.append(row) }
        if history.learned.settlementCount != marks.settlements, let settlement = history.learned.lastSettlement {
            dischargeLog.append(settlement)
        }
    }

    private func interruptLearning(_ ending: LearnedPower.Ending) {
        let marks = logMarks
        history.learned.interrupt(ending, at: Date())
        logLearning(since: marks)
        saveLearned(training: true)
        LearningStore.flush()
        dischargeLog.flush()
    }

    /// Saves the model; with its training data too when asked, or whenever the network or
    /// the data changed since they were last saved together, so the pair on disk always fits.
    private func saveLearned(training: Bool = false) {
        guard history.learned.baseline.seconds > 0 else { return }
        let withTraining = training || history.learned.trainingDirty
        if withTraining { history.learned.beginTrainingSave() }
        LearningStore.save(history.learned, training: withTraining) { [weak self] in
            self?.history.learned.trainingSaveFailed()
        }
    }

    private func refresh() {
        take()
        let now = clock.now
        showReading(at: now)
        if appCadence.isDue(at: now, every: .seconds(appPeriod)) { sampleApps() }
    }

    private func publishPanel() {
        panel.reading = latest
        panel.history = history
        panel.apps = apps
        panel.appsUnavailable = appFailures >= Self.appFailureLimit
    }

    private func sampleApps() {
        guard !sampling else { return }
        sampling = true
        // The task runs on the main actor; only the process walk hops to the serial queue.
        Task { [appSampler, appQueue] in
            let latest = await withCheckedContinuation { continuation in
                appQueue.async { continuation.resume(returning: appSampler.sample()) }
            }
            sampling = false
            receive(latest)
        }
    }

    private func receive(_ latest: [AppUsage]?) {
        guard let latest else {
            // The process list couldn't be read: keep the last list for quit detection,
            // but after a few failures stop showing it as current.
            appFailures += 1
            if panelOpen { panel.appsUnavailable = appFailures >= Self.appFailureLimit }
            return
        }
        appFailures = 0
        if panelOpen { panel.appsUnavailable = false }
        // Apps that quit since the last sample: let the estimate follow real readings faster.
        let remaining = Set(latest.map(\.id))
        let quitWatts = apps.filter { !remaining.contains($0.id) }.reduce(0) { $0 + $1.averageWatts }
        if quitWatts > 0 { history.appsQuit(watts: quitWatts) }
        apps = latest
        if panelOpen { panel.apps = latest }
    }

    private func schedule() {
        timer?.cancel()
        timer = Timer.publish(every: sampleInterval, tolerance: sampleInterval * 0.15, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.refresh() }
    }
}
