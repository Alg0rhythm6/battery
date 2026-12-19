import SwiftUI
import Combine

@main
struct MyApp: App {
    @StateObject private var monitor = PowerMonitor()

    var body: some Scene {
        MenuBarExtra {
            ContentView(monitor: monitor)
        } label: {
            MenuBarLabel(reading: monitor.reading)
        }
        .menuBarExtraStyle(.window)
    }
}

final class PowerMonitor: ObservableObject {
    static let intervals: [Double] = [1, 2, 5, 10, 30]
    private static let intervalKey = "refreshInterval"
    private static let calibrationKey = "drainCalibration"

    @Published private(set) var reading: PowerReading
    private(set) var history = PowerHistory()
    /// Apps by power, highest first (empty until the second refresh).
    @Published private(set) var apps: [AppUsage] = []
    private let appSampler = AppPowerSampler()
    /// Walking every process runs here, off the main thread; only the result comes back.
    private let appQueue = DispatchQueue(label: "battery.app-power", qos: .utility)
    /// Seconds between reads; persisted and applied immediately.
    @Published var interval: Double {
        didSet {
            guard interval != oldValue else { return }
            UserDefaults.standard.set(interval, forKey: Self.intervalKey)
            schedule()
        }
    }
    private var timer: AnyCancellable?

    init() {
        reading = PowerReading.read()
        let saved = UserDefaults.standard.double(forKey: Self.intervalKey)
        interval = Self.intervals.contains(saved) ? saved : 2
        let savedFactor = UserDefaults.standard.double(forKey: Self.calibrationKey)
        if (0.7...1.5).contains(savedFactor) { history.calibration.factor = savedFactor }
        history.append(reading, interval: interval)
        sampleApps()
        schedule()
    }

    private func refresh() {
        let sample = PowerReading.read()
        let factor = history.calibration.factor
        history.append(sample, interval: interval)
        if let updated = history.calibration.factor, updated != factor {
            UserDefaults.standard.set(updated, forKey: Self.calibrationKey)
        }
        reading = sample
        sampleApps()
    }

    private func sampleApps() {
        // The task runs on the main actor; only the process walk hops to the serial queue.
        Task { [appSampler, appQueue] in
            let latest = await withCheckedContinuation { continuation in
                appQueue.async { continuation.resume(returning: appSampler.sample()) }
            }
            receive(latest)
        }
    }

    private func receive(_ latest: [AppUsage]) {
        // Apps that quit since the last sample: let the estimate follow real readings faster.
        let remaining = Set(latest.map(\.id))
        let quitWatts = apps.filter { !remaining.contains($0.id) }.reduce(0) { $0 + $1.averageWatts }
        if quitWatts > 0 { history.appsQuit(watts: quitWatts) }
        apps = latest
    }

    private func schedule() {
        timer?.cancel()
        timer = Timer.publish(every: interval, tolerance: interval * 0.15, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.refresh() }
    }
}
