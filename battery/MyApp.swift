import SwiftUI
import Combine

@main
struct MyApp: App {
    @StateObject private var monitor = PowerMonitor()
    @AppStorage("menuBarMode") private var mode = MenuBarMode.compact

    var body: some Scene {
        MenuBarExtra {
            ContentView(reading: monitor.reading, mode: $mode, interval: $monitor.interval)
        } label: {
            MenuBarLabel(reading: monitor.reading, mode: mode)
        }
        .menuBarExtraStyle(.window)
    }
}

final class PowerMonitor: ObservableObject {
    static let intervals: [Double] = [1, 2, 5, 10, 30]
    private static let intervalKey = "refreshInterval"

    @Published private(set) var reading = PowerReading.read()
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
        let saved = UserDefaults.standard.double(forKey: Self.intervalKey)
        interval = Self.intervals.contains(saved) ? saved : 2
        schedule()
    }

    private func schedule() {
        reading = PowerReading.read()
        timer = Timer.publish(every: interval, tolerance: interval * 0.15, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.reading = PowerReading.read() }
    }
}
