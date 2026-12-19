import Foundation

struct PowerHistory {
    struct Sample {
        let date: Date
        let watts: Double?
        let continuous: Bool
        let interval: Double
    }
    private(set) var samples: [Sample] = []
    private(set) var smoothing = Smoothing()
    var calibration = DrainCalibration()

    /// `elapsed` is the time since the previous reading on a monotonic clock. When given and
    /// the wall clock jumped (set back or forward), the stored samples are shifted by the jump
    /// so the chart and the estimate carry on instead of starting over.
    mutating func append(_ reading: PowerReading, interval: Double, at date: Date = Date(), elapsed: Double? = nil) {
        var gap = samples.last.map { date.timeIntervalSince($0.date) } ?? 0
        var clockJumped = false
        if let elapsed, let last = samples.last, elapsed > 0, gap <= 0 || abs(gap - elapsed) > 2 {
            let shift = date.timeIntervalSince(last.date) - elapsed
            samples = samples.map {
                Sample(
                    date: $0.date.addingTimeInterval(shift), watts: $0.watts, continuous: $0.continuous,
                    interval: $0.interval)
            }
            gap = elapsed
            clockJumped = true
        }
        if gap <= 0 {
            samples.removeAll()
            smoothing = Smoothing()
        }
        let cutoff = date.addingTimeInterval(-3600)
        if let first = samples.first, first.date < cutoff {
            samples.removeFirst(samples.prefix { $0.date < cutoff }.count)
        }
        // Compare against the longer of the old and new interval, so switching
        // from 30 s to 1 s doesn't mark the first fast sample as a gap.
        let expected = max(interval, samples.last?.interval ?? interval)
        let continuous = gap > 0 && gap <= expected * 2
        samples.append(Sample(date: date, watts: reading.battery, continuous: continuous, interval: interval))
        smoothing.add(reading.battery, after: gap, continuous: continuous, realtime: reading.realtime)
        // The calibration span is measured in wall-clock dates; after a jump, start it over.
        calibration.add(reading, at: date, gap: gap, continuous: continuous && !clockJumped)
    }

    /// Apps that quit had been contributing `watts` to the 10-minute average. Rather than
    /// subtracting a guess, let the next minute of real readings correct the estimate quickly,
    /// and only when the departed apps mattered (at least 0.1 W and 3 % of the level).
    mutating func appsQuit(watts: Double) {
        guard smoothing.charging == false, let level = smoothing.watts, watts >= max(0.1, level * 0.03) else { return }
        smoothing.hurry()
    }

    /// Battery power smoothed for the time estimate.
    ///
    /// A slow average (time constant 10 minutes, stretched up to 20 when the load keeps
    /// swinging) carries the estimate, so spikes barely move it. A fast average (1 minute)
    /// watches for a real change of level: if the two stay more than 30 % apart for a
    /// minute, the slow one jumps to the new level instead of creeping there for 10 minutes.
    /// Everything restarts when charging flips to discharging (or back), after a gap, or on a
    /// missing reading, which also drops the stale reading right after unplugging.
    struct Smoothing {
        static let slowTimeConstant = 600.0
        static let fastTimeConstant = 60.0
        static let shiftThreshold = 0.3
        static let shiftHold = 60.0
        /// After `hurry()`, measure at least this long and this many readings before
        /// replacing the level, so a 30 s refresh interval still gets enough new data.
        static let hurryDuration = 60.0
        static let hurrySamples = 5

        /// Direction of the current run: true while charging, false while discharging.
        private(set) var charging: Bool?
        /// Seconds of continuous same-direction data folded in.
        private(set) var elapsed = 0.0
        private var slow = Average()
        private var fast = Average()
        private var shiftedFor = 0.0
        private var hurrying = false
        private var hurrySeconds = 0.0
        private var hurryCount = 0
        private var sinceHurry = Average()
        private var last: Double?
        /// Whether this run is SMC data; switching source restarts, so the two never mix.
        private(set) var realtime = false

        /// Smoothed magnitude of battery power in watts, or nil before any data.
        var watts: Double? { slow.mean }

        mutating func add(_ watts: Double?, after gap: Double, continuous: Bool, realtime: Bool = false) {
            guard let watts, watts != 0 else {
                self = Smoothing()
                return
            }
            let direction = watts > 0
            guard continuous, direction == charging, realtime == self.realtime, let last else {
                self = Smoothing()
                charging = direction
                self.realtime = realtime
                self.last = watts
                return
            }
            let mean = abs(last + watts) / 2
            // Noisy load (high relative spread) gets a longer memory, up to double.
            let spread = slow.relativeSpread ?? 0
            slow.add(mean, over: gap, timeConstant: Self.slowTimeConstant * (1 + min(spread, 1)))
            if hurrying {
                // The first reading after the quit still averages in the old level; skip it.
                if hurryCount > 0 { sinceHurry.addEvenly(watts.magnitude, over: gap) }
                hurrySeconds += gap
                hurryCount += 1
                if hurrySeconds >= Self.hurryDuration, hurryCount > Self.hurrySamples, let measured = sinceHurry.mean {
                    // Real readings since the apps quit replace the old level.
                    slow.reset(to: measured)
                    fast.reset(to: measured)
                    hurrying = false
                }
            }
            fast.add(mean, over: gap, timeConstant: Self.fastTimeConstant)
            if let slowMean = slow.mean, let fastMean = fast.mean, slowMean > 0,
                abs(fastMean - slowMean) / slowMean > Self.shiftThreshold
            {
                shiftedFor += gap
                if shiftedFor >= Self.shiftHold {
                    slow.reset(to: fastMean)
                    shiftedFor = 0
                }
            } else {
                shiftedFor = 0
            }
            elapsed += gap
            self.last = watts
        }

        /// Measures the next minute on its own; after it, that plain average becomes the new
        /// level, so a change in load (an app quitting) shows up from real readings within a
        /// minute instead of creeping in over 10.
        /// A measurement already running is left alone, so a stream of short-lived processes
        /// exiting can't keep postponing it.
        mutating func hurry() {
            guard !hurrying else { return }
            hurrying = true
            hurrySeconds = 0
            hurryCount = 0
            sinceHurry = Average()
        }

        /// Bias-corrected exponential average, so it is a proper mean even before
        /// a full time constant of data has been seen.
        struct Average {
            private var sum = 0.0
            private var squares = 0.0
            private var weight = 0.0

            var mean: Double? { weight > 0 ? sum / weight : nil }

            /// Standard deviation relative to the mean.
            var relativeSpread: Double? {
                guard let mean, mean > 0 else { return nil }
                return max(0, squares / weight - mean * mean).squareRoot() / mean
            }

            mutating func add(_ value: Double, over seconds: Double, timeConstant: Double) {
                let keep = exp(-seconds / timeConstant)
                sum = sum * keep + value * (1 - keep)
                squares = squares * keep + value * value * (1 - keep)
                weight = weight * keep + (1 - keep)
            }

            /// Adds `value` with weight proportional to `seconds`, without decay.
            mutating func addEvenly(_ value: Double, over seconds: Double) {
                sum += value * seconds
                squares += value * value * seconds
                weight += seconds
            }

            mutating func reset(to value: Double) {
                guard weight > 0 else { return }
                sum = value * weight
                squares = value * value * weight
            }
        }
    }

    /// How the battery really drains compared with the SMC's system power: conversion
    /// losses and parts the SMC doesn't count. Measured on battery from the gauge's charge
    /// (mAh × V) dropping over at least 5 minutes, against the SMC energy over the same span.
    struct DrainCalibration {
        static let minimumSpan = 300.0
        static let minimumDropWh = 0.3

        /// Ratio of real drain to SMC power, 0.7...1.5; nil until first measured.
        var factor: Double?
        private var anchorDate: Date?
        private var anchorMah: Double?
        private var anchorVolts: Double?
        private var smcJoules = 0.0
        /// The gauge's charge when valid discharge began; the span starts once it changes,
        /// i.e. on a fresh gauge update (it otherwise lags up to 40 s).
        private var waitingMah: Double?
        /// The gauge's charge at the previous reading, to tell when it just refreshed.
        private var lastMah: Double?

        mutating func add(_ reading: PowerReading, at date: Date, gap: Double, continuous: Bool) {
            // Only continuous SMC discharge counts; anything else (charging, unplugging,
            // gauge fallback, a gap) drops the span, so no anchor is ever taken from it.
            guard reading.connected == false, reading.realtime, continuous, let watts = reading.battery, watts < 0,
                let mah = reading.chargeMah, reading.voltage != nil
            else {
                self = DrainCalibration(factor: factor)
                return
            }
            guard let anchorDate, let anchorMah, let anchorVolts, let volts = reading.voltage else {
                if let waitingMah, mah != waitingMah {
                    anchor(reading, at: date)
                } else if waitingMah == nil {
                    waitingMah = mah
                }
                return
            }
            smcJoules += -watts * gap
            // End the span only on a fresh gauge update too, so both ends are current.
            let refreshed = mah != lastMah
            lastMah = mah
            guard refreshed else { return }
            let span = date.timeIntervalSince(anchorDate)
            let dropWh = (anchorMah - mah) / 1000 * (anchorVolts + volts) / 2
            guard span >= Self.minimumSpan, dropWh >= Self.minimumDropWh, smcJoules > 0 else { return }
            let ratio = min(max(dropWh * 3600 / smcJoules, 0.7), 1.5)
            factor = factor.map { $0 * 0.7 + ratio * 0.3 } ?? ratio
            // The drop just showed up, so this reading is a fresh gauge update: anchor here.
            anchor(reading, at: date)
        }

        private mutating func anchor(_ reading: PowerReading, at date: Date) {
            anchorDate = date
            anchorMah = reading.chargeMah
            anchorVolts = reading.voltage
            smcJoules = 0
            waitingMah = nil
            lastMah = reading.chargeMah
        }
    }

    /// Seconds of steady data needed before our own estimate is shown. Right after
    /// plugging or unplugging, readings are still settling.
    static let minimumElapsed = 30.0

    /// On battery our estimate comes first: it follows the live SMC power every reading and
    /// doesn't jump when the gauge's figure appears. While charging the gauge knows the real
    /// charge curve, so its time to full wins and our taper model only fills in.
    func estimatedMinutes(_ reading: PowerReading) -> Int? {
        guard !reading.full, reading.connected == false || reading.charging == true else { return nil }
        if reading.charging == true { return reading.systemMinutes ?? ownEstimate(reading) }
        return ownEstimate(reading) ?? reading.systemMinutes
    }

    private func ownEstimate(_ reading: PowerReading) -> Int? {
        let charging = reading.charging == true
        guard smoothing.charging == charging, smoothing.elapsed >= Self.minimumElapsed,
            let power = smoothing.watts, power >= 0.5, let energy = reading.energyWh, energy > 0
        else { return nil }
        let minutes: Double
        if charging, let level = reading.charge, let capacity = reading.capacityWh {
            minutes = Self.minutesToFull(charge: level, capacityWh: capacity, watts: power)
        } else {
            // On battery, scale SMC power by how fast the battery has really been draining.
            // The factor corrects SMC readings only; gauge-measured power needs no correction.
            let factor = smoothing.realtime ? (calibration.factor ?? 1) : 1
            minutes = energy / (power * factor) * 60
        }
        guard minutes.isFinite, minutes <= 10080 else { return nil }
        // Past an hour, round to 5 minutes; finer steps only add flicker.
        return minutes >= 60 ? Int((minutes / 5).rounded()) * 5 : max(1, Int(minutes.rounded()))
    }

    /// Lithium cells charge at roughly constant power up to about 80 %, then switch to
    /// constant voltage and taper. The taper is modelled as power falling linearly from
    /// its 80 % value down to 10 % of it at 100 %. `watts` is the current charging power.
    static func minutesToFull(charge: Double, capacityWh: Double, watts: Double) -> Double {
        let knee = 0.8
        let floor = 0.1
        let level = min(max(charge, 0), 1)
        func factor(_ s: Double) -> Double { s <= knee ? 1 : 1 - (1 - floor) * (s - knee) / (1 - knee) }
        let kneeWatts = watts / factor(level)
        var hours = 0.0
        if level < knee { hours += (knee - level) * capacityWh / kneeWatts }
        // ∫ capacity ds / (kneeWatts × factor(s)) from max(level, knee) to 100 %.
        let start = max(level, knee)
        hours += capacityWh * (1 - knee) / (kneeWatts * (1 - floor)) * log(factor(start) / floor)
        return hours * 60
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

    /// Averages samples into fixed time slots aligned to the clock, so a long view of
    /// 1-second readings draws a clean line, and the same samples always land in the
    /// same slot however the visible window moves. Slots never span a gap or a missing reading.
    static func bucketed(_ samples: [Sample], seconds: Double) -> [Sample] {
        guard seconds > 0 else { return samples }
        var result: [Sample] = []
        var bucket: [Sample] = []
        var slot = Int.min

        func flush() {
            guard let first = bucket.first else { return }
            let watts = bucket.compactMap(\.watts)
            let mean = watts.isEmpty ? nil : watts.reduce(0, +) / Double(watts.count)
            let time = bucket.map { $0.date.timeIntervalSinceReferenceDate }.reduce(0, +) / Double(bucket.count)
            result.append(
                Sample(
                    date: Date(timeIntervalSinceReferenceDate: time), watts: mean,
                    continuous: first.continuous, interval: first.interval))
            bucket.removeAll()
        }

        for sample in samples {
            let key = Int((sample.date.timeIntervalSinceReferenceDate / seconds).rounded(.down))
            // Never average charging with discharging: +10 W and −10 W would read as 0 W.
            // Zero sits with either side, so compare against the bucket's first nonzero value
            // (+10, 0, −10 must not share a slot).
            let sign = bucket.lazy.compactMap(\.watts).first { $0 != 0 } ?? 0
            let compatible = sample.watts.flatMap { w in bucket.last?.watts.map { _ in sign * w >= 0 } }
            let joins = key == slot && sample.continuous && compatible == true
            if !joins { flush() }
            bucket.append(sample)
            slot = key
        }
        flush()
        return result
    }
}
