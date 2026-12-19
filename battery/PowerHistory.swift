import Foundation

struct PowerHistory {
    struct Sample {
        let date: Date
        let watts: Double?
        let continuous: Bool
        let interval: Double
    }
    private(set) var samples: [Sample] = []

    mutating func append(_ reading: PowerReading, interval: Double, at date: Date = Date()) {
        let gap = samples.last.map { date.timeIntervalSince($0.date) } ?? 0
        if gap <= 0 { samples.removeAll() }
        let cutoff = date.addingTimeInterval(-3600)
        if let first = samples.first, first.date < cutoff {
            samples.removeFirst(samples.prefix { $0.date < cutoff }.count)
        }
        // Compare against the longer of the old and new interval, so switching
        // from 30 s to 1 s doesn't mark the first fast sample as a gap.
        let expected = max(interval, samples.last?.interval ?? interval)
        let continuous = gap > 0 && gap <= expected * 2
        samples.append(Sample(date: date, watts: reading.battery, continuous: continuous, interval: interval))
    }

    // Weight samples by elapsed time so changing the refresh interval doesn't bias the estimate.
    func estimatedMinutes(_ reading: PowerReading) -> Int? {
        if let minutes = reading.systemMinutes { return minutes }
        guard !reading.full, reading.connected == false || reading.charging == true,
            let energy = reading.energyWh, energy > 0, var next = samples.last
        else { return nil }
        var elapsed = 0.0
        var total = 0.0
        for previous in samples.dropLast().reversed() {
            guard next.continuous, let a = previous.watts, let b = next.watts,
                reading.charging == true ? (a > 0 && b > 0) : (a < 0 && b < 0)
            else { break }
            let dt = min(60 - elapsed, next.date.timeIntervalSince(previous.date))
            total += abs(a + b) * 0.5 * dt
            elapsed += dt
            if elapsed >= 60 { break }
            next = previous
        }
        guard elapsed >= 10, total / elapsed >= 0.5 else { return nil }
        let minutes = energy * 60 * elapsed / total
        return minutes <= 10080 ? max(1, Int(minutes.rounded())) : nil
    }

    func estimateText(_ reading: PowerReading) -> String {
        guard !reading.full, reading.charging == true || reading.connected == false else {
            if reading.full { return "电池已充满" }
            return reading.connected == true ? "当前未充电" : "暂无时间估算"
        }
        let title = reading.charging == true ? "预计充满" : "预计可用"
        guard let minutes = estimatedMinutes(reading) else { return title + " · 估算中…" }
        let hours = minutes / 60
        let rest = minutes % 60
        let duration =
            hours == 0 ? "\(minutes) 分钟" : rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分钟"
        return title + " · 约 " + duration
    }
}
