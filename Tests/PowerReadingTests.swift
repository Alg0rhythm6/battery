// swiftc battery/PowerReading.swift battery/PowerHistory.swift battery/SMC.swift battery/AppPower.swift battery/Cadence.swift battery/PowerModel.swift battery/LearningStore.swift Tests/PowerReadingTests.swift -o /tmp/power-tests && /tmp/power-tests
import Foundation

@main
struct PowerReadingTests {
    static func main() {
        let unplugged = PowerReading([
            "ExternalConnected": false, "IsCharging": true, "CurrentCapacity": 40,
            "PowerTelemetryData": [
                "SystemLoad": UInt64.max - 3969, "BatteryPower": 3970,
                "SystemVoltageIn": 19709, "SystemCurrentIn": 4437
            ] as [String: Any]
        ])
        precondition(unplugged.status == "使用电池" && unplugged.batterySymbol == "battery.50")
        // Stale charging snapshot right after unplugging: unknown, not sign-flipped.
        precondition(unplugged.input == 0 && unplugged.load == nil && unplugged.battery == nil)
        let staleCell = PowerReading([
            "ExternalConnected": false, "Voltage": 12524, "InstantAmperage": 4479, "UpdateTime": 1_797_712_357,
            "PowerTelemetryData": ["SystemLoad": UInt64.max - 56093, "BatteryPower": 56094] as [String: Any]
        ])
        precondition(staleCell.load == nil && staleCell.battery == nil)
        precondition(staleCell.updated == Date(timeIntervalSince1970: 1_797_712_357))
        // Fresh discharge: load from telemetry, battery from the cell's V × I.
        let discharging = PowerReading([
            "ExternalConnected": false, "Voltage": 11988, "InstantAmperage": UInt64.max - 678,
            "PowerTelemetryData": ["SystemLoad": 7571, "BatteryPower": -7571] as [String: Any]
        ])
        precondition(discharging.load == 7.571 && abs(discharging.battery! + 8.140) < 0.001)
        // Just plugged in: a few milliwatts of input is a stale reading.
        let justPlugged = PowerReading([
            "ExternalConnected": true, "PowerTelemetryData": ["SystemPowerIn": 3, "BatteryPower": -13533]
        ])
        precondition(justPlugged.input == nil && justPlugged.battery == -13.533)
        precondition(unplugged.format(-0.049) == "0.0 W" && unplugged.format(nil) == "— W")

        let plugged = PowerReading([
            "ExternalConnected": true, "IsCharging": true,
            "PowerTelemetryData": ["SystemLoad": 14451, "SystemPowerIn": 86596, "BatteryPower": 72145]
        ])
        precondition(plugged.input == 86.596 && plugged.load == 14.451 && plugged.battery == 72.145)
        precondition(plugged.status == "正在充电" && plugged.batterySymbol.contains("bolt"))

        let fallback = PowerReading([
            "ExternalConnected": true, "IsCharging": false, "Voltage": 12000,
            "InstantAmperage": "invalid", "Amperage": UInt32.max - 499,
            "PowerTelemetryData": ["SystemPowerIn": -1, "SystemVoltageIn": 20000, "SystemCurrentIn": 1000]
        ])
        precondition(fallback.input == 20 && fallback.battery == -6)
        precondition(PowerReading(["CurrentCapacity": 2400, "MaxCapacity": 4800]).percent == 50)
        precondition(PowerReading(["CurrentCapacity": 2400]).percent == nil)
        precondition(PowerReading(["CurrentCapacity": Int.max, "MaxCapacity": Int.max]).percent == 100)
        precondition(PowerReading(["CurrentCapacity": 80, "MaxCapacity": 0]).percent == nil)
        precondition(PowerReading([:]).status == "暂无电源数据")
        var history = PowerHistory()
        let start = Date(timeIntervalSince1970: 0)
        let raw = ["AppleRawMaxCapacity": 6000, "AppleRawCurrentCapacity": 2000]
        let draining = PowerReading([
            "ExternalConnected": false, "AvgTimeToEmpty": 65535,
            "Voltage": 12000, "BatteryData": raw,
            "PowerTelemetryData": ["BatteryPower": -6000]
        ])
        let filling = PowerReading([
            "ExternalConnected": true, "IsCharging": true,
            "Voltage": 12000, "BatteryData": raw,
            "PowerTelemetryData": ["BatteryPower": 24000]
        ])
        // Needs 30 s of steady data before estimating.
        for second in stride(from: 0.0, through: 20, by: 10) {
            history.append(draining, interval: 10, at: start.addingTimeInterval(second))
            precondition(history.estimatedMinutes(draining) == nil)
        }
        history.append(draining, interval: 10, at: start.addingTimeInterval(30))
        precondition(history.estimatedMinutes(draining) == 240)
        for second in stride(from: 40.0, through: 60, by: 10) {
            history.append(filling, interval: 10, at: start.addingTimeInterval(second))
            precondition(history.estimatedMinutes(filling) == nil)
        }
        history.append(filling, interval: 10, at: start.addingTimeInterval(70))
        // 33 % → 80 % at 24 W is 84 min, then the taper to 100 % adds about 92 min.
        precondition(history.estimatedMinutes(filling) == 175)
        let timed = PowerReading(["IsCharging": true, "AvgTimeToFull": 61, "TimeRemaining": 65])
        precondition(history.estimatedMinutes(timed) == 61)
        let full = PowerReading(["ExternalConnected": true, "FullyCharged": true, "IsCharging": true, "TimeRemaining": 20])
        precondition(full.status == "已充满" && history.estimatedMinutes(full) == nil)
        precondition(
            history.estimatedMinutes(PowerReading(["ExternalConnected": true, "IsCharging": false, "TimeRemaining": 30])) == nil)
        history.append(filling, interval: 10, at: start.addingTimeInterval(320))
        precondition(history.estimatedMinutes(filling) == nil)
        history.append(filling, interval: 10, at: start.addingTimeInterval(4000))
        precondition(history.samples.count == 1)
        history.append(draining, interval: 10, at: start)
        precondition(history.samples.count == 1)
        // Switching from a 30 s to a 1 s interval keeps the next sample continuous.
        var switching = PowerHistory()
        switching.append(draining, interval: 30, at: start)
        switching.append(draining, interval: 1, at: start.addingTimeInterval(20))
        precondition(switching.samples.last?.continuous == true)
        switching.append(draining, interval: 1, at: start.addingTimeInterval(30))
        precondition(switching.samples.last?.continuous == false)
        let fourHours = PowerReading(["ExternalConnected": false, "AvgTimeToEmpty": 240])
        precondition(switching.estimateText(fourHours) == "预计可用 · 约 4 小时")
        let longer = PowerReading(["ExternalConnected": false, "AvgTimeToEmpty": 125])
        precondition(switching.estimateText(longer) == "预计可用 · 约 2 小时 5 分钟")
        // A short load spike moves the smoothed power only a little:
        // 6 W alone gives 240 min, a 60 W spike alone would give 24 min.
        var spiky = PowerHistory()
        for second in stride(from: 0.0, through: 290, by: 10) {
            spiky.append(draining, interval: 10, at: start.addingTimeInterval(second))
        }
        let spike = PowerReading([
            "ExternalConnected": false, "Voltage": 12000, "BatteryData": raw,
            "PowerTelemetryData": ["BatteryPower": -60000]
        ])
        spiky.append(spike, interval: 10, at: start.addingTimeInterval(300))
        let afterSpike = spiky.estimatedMinutes(spike)!
        precondition((200...235).contains(afterSpike), "spike gave \(afterSpike)")
        // On battery our estimate wins over the gauge's; while charging the gauge's wins.
        let gaugeSays = PowerReading([
            "ExternalConnected": false, "AvgTimeToEmpty": 100, "Voltage": 12000, "BatteryData": raw,
            "PowerTelemetryData": ["BatteryPower": -6000]
        ])
        precondition(spiky.estimatedMinutes(gaugeSays) == afterSpike)
        var charger = PowerHistory()
        let chargingGauge = PowerReading([
            "ExternalConnected": true, "IsCharging": true, "AvgTimeToFull": 47, "Voltage": 12000,
            "BatteryData": raw, "PowerTelemetryData": ["BatteryPower": 24000]
        ])
        for second in stride(from: 0.0, through: 60, by: 10) {
            charger.append(chargingGauge, interval: 10, at: start.addingTimeInterval(second))
        }
        precondition(charger.estimatedMinutes(chargingGauge) == 47)
        precondition(charger.estimatedMinutes(filling) == 175)
        // Taper model: past 80 % it takes longer per percent than below.
        let below = PowerHistory.minutesToFull(charge: 0.5, capacityWh: 70, watts: 35)
        let lower = PowerHistory.minutesToFull(charge: 0.8, capacityWh: 70, watts: 35)
        precondition(abs(below - lower - 36) < 0.001)  // 30 % at constant 35 W of 70 Wh = 36 min
        precondition(lower > 36 && abs(PowerHistory.minutesToFull(charge: 1, capacityWh: 70, watts: 5)) < 0.001)
        // Live SMC power replaces the gauge: battery = adapter − system.
        var live = PowerReading(["ExternalConnected": true, "IsCharging": true])
        live.applyRealtime(systemPower: 13.1, adapterPower: 72.7)
        precondition(live.realtime && live.input == 72.7 && live.load == 13.1)
        precondition(abs(live.battery! - 59.6) < 0.0001)
        var onBattery = PowerReading(["ExternalConnected": false])
        onBattery.applyRealtime(systemPower: 18.8, adapterPower: 3)
        precondition(onBattery.input == 0 && onBattery.load == 18.8 && onBattery.battery == -18.8)
        // No SMC (sandbox without the exception) keeps the gauge values.
        var gaugeOnly = discharging
        gaugeOnly.applyRealtime(systemPower: nil, adapterPower: nil)
        precondition(!gaugeOnly.realtime && gaugeOnly.load == 7.571)
        var unknownState = PowerReading([:])
        unknownState.applyRealtime(systemPower: 10, adapterPower: 0)
        precondition(!unknownState.realtime && unknownState.load == nil)
        // Buckets are aligned to the clock: dropping older samples (the window sliding)
        // leaves the remaining averaged points unchanged.
        var steady = PowerHistory()
        for second in 0..<120 {
            let watts = Double(second % 7) * 1000
            steady.append(
                PowerReading(["ExternalConnected": true, "PowerTelemetryData": ["BatteryPower": watts]]),
                interval: 1, at: Date(timeIntervalSinceReferenceDate: Double(second)))
        }
        let whole = PowerHistory.bucketed(steady.samples, seconds: 4)
        let slid = PowerHistory.bucketed(Array(steady.samples.dropFirst(13)), seconds: 4)
        precondition(whole.count == 30 && slid.count == 27)
        precondition(zip(whole.suffix(26), slid.suffix(26)).allSatisfy { $0.date == $1.date && $0.watts == $1.watts })
        // Calibration: SMC says 10 W, but the gauge drops as if 12 W were drawn.
        var calibrated = PowerHistory()
        for second in stride(from: 0.0, through: 600, by: 10) {
            // 12 W for `second` seconds at 12 V is 12 × second / 3600 Wh = second / 3.6 mAh.
            let mah = 3000 - second / 3.6
            var reading = PowerReading([
                "ExternalConnected": false, "Voltage": 12000,
                "BatteryData": ["AppleRawMaxCapacity": 6000, "AppleRawCurrentCapacity": mah]
            ])
            reading.applyRealtime(systemPower: 10, adapterPower: 0)
            calibrated.append(reading, interval: 10, at: start.addingTimeInterval(second))
        }
        precondition(abs(calibrated.calibration.factor! - 1.2) < 0.01)
        // 36 Wh left (2833 mAh × 12 V ≈ 34 Wh) at 10 W × 1.2 is about 170 min, not 205.
        var last = PowerReading([
            "ExternalConnected": false, "Voltage": 12000,
            "BatteryData": ["AppleRawMaxCapacity": 6000, "AppleRawCurrentCapacity": 2833.3]
        ])
        last.applyRealtime(systemPower: 10, adapterPower: 0)
        precondition(calibrated.estimatedMinutes(last) == 170)
        // A lasting change of level is followed within a couple of minutes, not ten.
        var shifting = PowerHistory()
        func draw(_ watts: Double) -> PowerReading {
            var r = PowerReading(["ExternalConnected": false, "Voltage": 12000, "BatteryData": raw])
            r.applyRealtime(systemPower: watts, adapterPower: 0)
            return r
        }
        for second in 0...600 { shifting.append(draw(6), interval: 1, at: start.addingTimeInterval(Double(second))) }
        for second in 601...720 { shifting.append(draw(12), interval: 1, at: start.addingTimeInterval(Double(second))) }
        precondition(abs(shifting.smoothing.watts! - 12) < 1.5, "after shift \(shifting.smoothing.watts!)")
        // Helpers nested in an app count towards the outer app.
        precondition(
            AppPowerSampler.bundlePath(
                "/Applications/Bili.app/Contents/Frameworks/Bili Helper (Renderer).app/Contents/MacOS/Bili Helper")
                == "/Applications/Bili.app")
        precondition(AppPowerSampler.bundlePath("/usr/libexec/logd") == nil)
        // Review fixes.
        // 1. The SMC calibration factor is not applied to gauge-measured power.
        var gaugeRun = PowerHistory()
        gaugeRun.calibration.factor = 1.2
        for second in stride(from: 0.0, through: 60, by: 10) {
            gaugeRun.append(draining, interval: 10, at: start.addingTimeInterval(second))
        }
        precondition(!draining.realtime && gaugeRun.estimatedMinutes(draining) == 240)
        // 2. Review scenario: 10 min at 6 W, an extra 6 W app for 10 s, then it quits.
        //    The estimate must stay near 4 h, not double.
        var quitting = PowerHistory()
        let level = PowerReading(["ExternalConnected": false, "Voltage": 12000, "BatteryData": raw])
        func at(_ watts: Double) -> PowerReading {
            var r = level
            r.applyRealtime(systemPower: watts, adapterPower: 0)
            return r
        }
        for second in 0...600 { quitting.append(at(6), interval: 1, at: start.addingTimeInterval(Double(second))) }
        for second in 601...610 { quitting.append(at(12), interval: 1, at: start.addingTimeInterval(Double(second))) }
        // Its share of a 10-minute average: 6 W × (1 − e^(−10/600)) ≈ 0.1 W.
        let shortAppShare = 6 * (1 - exp(-10.0 / 600))
        quitting.appsQuit(watts: shortAppShare)
        for second in 611...700 { quitting.append(at(6), interval: 1, at: start.addingTimeInterval(Double(second))) }
        let afterQuit = quitting.estimatedMinutes(at(6))!
        precondition((225...245).contains(afterQuit), "after short app quit \(afterQuit)")
        //    A heavy app that ran long (contributing 3 W) quits and load really halves:
        //    within about a minute and a half the estimate has followed real readings.
        var heavy = PowerHistory()
        for second in 0...900 { heavy.append(at(6), interval: 1, at: start.addingTimeInterval(Double(second))) }
        heavy.appsQuit(watts: 3)
        for second in 901...990 { heavy.append(at(3), interval: 1, at: start.addingTimeInterval(Double(second))) }
        precondition(abs(heavy.smoothing.watts! - 3) < 0.5, "after heavy quit \(heavy.smoothing.watts!)")
        // 3. Plugged in with the SMC reporting ~0 W from the adapter: keep the gauge values.
        var stalePlug = PowerReading([
            "ExternalConnected": true, "IsCharging": true, "PowerTelemetryData": ["SystemPowerIn": 60000, "BatteryPower": 45000]
        ])
        stalePlug.applyRealtime(systemPower: 15, adapterPower: 0)
        precondition(!stalePlug.realtime && stalePlug.battery == 45 && stalePlug.input == 60)
        // 4. Charging and discharging in one chart slot stay separate instead of averaging to 0 W.
        let flip = [
            PowerHistory.Sample(date: Date(timeIntervalSinceReferenceDate: 0), watts: 10, continuous: false, interval: 1),
            PowerHistory.Sample(date: Date(timeIntervalSinceReferenceDate: 1), watts: -10, continuous: true, interval: 1)
        ]
        let flipped = PowerHistory.bucketed(flip, seconds: 4)
        precondition(flipped.map(\.watts) == [10, -10])
        // Second review.
        // A. Charging before unplugging, and a gauge that lags: the span starts on battery, at a
        //    fresh gauge update, so a true 10 W drain calibrates to 1.0 (was about 0.9).
        var chargedFirst = PowerHistory()
        func gauge(_ mah: Double, connected: Bool) -> PowerReading {
            var r = PowerReading([
                "ExternalConnected": connected, "IsCharging": connected, "Voltage": 12000,
                "BatteryData": ["AppleRawMaxCapacity": 6000, "AppleRawCurrentCapacity": mah]
            ])
            r.applyRealtime(systemPower: 10, adapterPower: connected ? 40 : 0)
            return r
        }
        for second in stride(from: 0.0, through: 300, by: 5) {
            chargedFirst.append(gauge(2900 + second / 12, connected: true), interval: 5, at: start.addingTimeInterval(second))
        }
        // Unplugged at 300 s; the gauge refreshes only every 40 s, from 330 s on.
        for second in stride(from: 305.0, through: 1500, by: 5) {
            let refreshed = second < 330 ? 300 : 330 + ((second - 330) / 40).rounded(.down) * 40
            let mah = 2925 - max(0, refreshed - 300) * 10 / 12 / 3.6
            chargedFirst.append(gauge(mah, connected: false), interval: 5, at: start.addingTimeInterval(second))
        }
        precondition(abs(chargedFirst.calibration.factor! - 1) < 0.03, "calibration \(chargedFirst.calibration.factor!)")
        // B. Review scenario at a 30 s display interval: power is still sampled every 5 s, so
        //    90 s after a heavy app quits (6 W → 3 W, 24 Wh left) the estimate is about 8 h.
        var slowUI = PowerHistory()
        for second in stride(from: 0, through: 600, by: 5) {
            slowUI.append(at(6), interval: 5, at: start.addingTimeInterval(Double(second)))
        }
        slowUI.appsQuit(watts: 3)
        for second in stride(from: 605, through: 690, by: 5) {
            slowUI.append(at(3), interval: 5, at: start.addingTimeInterval(Double(second)))
        }
        let slowUIMinutes = slowUI.estimatedMinutes(at(3))!
        precondition((460...480).contains(slowUIMinutes), "30 s display interval \(slowUIMinutes)")
        // C. Short-lived processes exiting every second don't keep postponing the reset.
        var churn = PowerHistory()
        for second in 0...600 { churn.append(at(6), interval: 1, at: start.addingTimeInterval(Double(second))) }
        for second in 601...690 {
            churn.appsQuit(watts: 3)
            churn.append(at(3), interval: 1, at: start.addingTimeInterval(Double(second)))
        }
        precondition(abs(churn.smoothing.watts! - 3) < 0.3, "churn \(churn.smoothing.watts!)")
        // D. A 0 W reading between charging and discharging doesn't bridge them into one slot.
        let bridged = PowerHistory.bucketed(
            [10, 0, -10].enumerated().map {
                PowerHistory.Sample(
                    date: Date(timeIntervalSinceReferenceDate: Double($0.offset)), watts: $0.element,
                    continuous: $0.offset > 0, interval: 1)
            }, seconds: 4)
        precondition(bridged.compactMap(\.watts).allSatisfy { $0 != 0 } || bridged.count == 3, "bridged \(bridged.map(\.watts))")
        precondition(!bridged.contains { $0.watts == 0 && bridged.count == 1 })
        // Third review: a 5 s period on 2 s ticks averages 5 s (not 4 s), and late ticks
        // or a far-behind restart don't drift.
        var cadence = Cadence()
        let origin = ContinuousClock.now
        var updates = 0
        for tick in stride(from: 0, through: 3600, by: 2) {
            if cadence.isDue(at: origin + .seconds(tick), every: .seconds(5)) { updates += 1 }
        }
        precondition(updates == 721, "5 s cadence on 2 s ticks: \(updates) per hour")
        var jittery = Cadence()
        var jitterUpdates = 0
        for tick in stride(from: 0, through: 3600, by: 2) {
            // Ticks run up to 15 % late, as the timer's tolerance allows.
            let late = Double(tick % 7) * 0.04
            if jittery.isDue(at: origin + .seconds(Double(tick) + late), every: .seconds(5)) { jitterUpdates += 1 }
        }
        precondition((715...725).contains(jitterUpdates), "jittery cadence \(jitterUpdates)")
        var waking = Cadence()
        _ = waking.isDue(at: origin, every: .seconds(5))
        precondition(waking.isDue(at: origin + .seconds(3600), every: .seconds(5)))
        precondition(!waking.isDue(at: origin + .seconds(3602), every: .seconds(5)))
        // Fourth review: setting the clock back a minute keeps the chart and the estimate.
        var setBack = PowerHistory()
        for second in 0...120 { setBack.append(at(6), interval: 1, at: start.addingTimeInterval(Double(second)), elapsed: 1) }
        let before = setBack.samples.count
        setBack.append(at(6), interval: 1, at: start.addingTimeInterval(61), elapsed: 1)
        precondition(setBack.samples.count == before + 1 && setBack.samples.last!.continuous)
        precondition(zip(setBack.samples, setBack.samples.dropFirst()).allSatisfy { $0.date < $1.date })
        precondition(setBack.estimatedMinutes(at(6)) == 240)
        // Fifth review.
        // An out-of-range instant current falls back to the averaged one, then to telemetry.
        let badInstant = PowerReading([
            "ExternalConnected": false, "Voltage": 12000, "InstantAmperage": -50000, "Amperage": -500,
            "PowerTelemetryData": ["BatteryPower": -6000]
        ])
        precondition(badInstant.battery == -6, "bad instant current \(String(describing: badInstant.battery))")
        let badCurrents = PowerReading([
            "ExternalConnected": false, "Voltage": 12000, "InstantAmperage": -50000, "Amperage": -60000,
            "PowerTelemetryData": ["BatteryPower": -7000]
        ])
        precondition(badCurrents.battery == -7)
        // A bogus SystemPowerIn falls back to input voltage × current.
        let badInput = PowerReading([
            "ExternalConnected": true,
            "PowerTelemetryData": ["SystemPowerIn": 900_000, "SystemVoltageIn": 20000, "SystemCurrentIn": 3000]
        ])
        precondition(badInput.input == 60)
        // Setting the clock back 1–2 s keeps the history too.
        for back in [1.0, 2.0] {
            var nudged = PowerHistory()
            for second in 0...60 { nudged.append(at(6), interval: 1, at: start.addingTimeInterval(Double(second)), elapsed: 1) }
            nudged.append(at(6), interval: 1, at: start.addingTimeInterval(60 + 1 - back - 1), elapsed: 1)
            precondition(nudged.samples.count == 62 && nudged.estimatedMinutes(at(6)) == 240, "clock back \(back) s")
        }
        // Closing the panel: the next run waits the full new period.
        var closing = Cadence()
        _ = closing.isDue(at: origin, every: .seconds(2))
        closing.schedule(from: origin + .seconds(8), after: .seconds(30))
        precondition(!closing.isDue(at: origin + .seconds(10), every: .seconds(30)))
        precondition(closing.isDue(at: origin + .seconds(38), every: .seconds(30)))
        // Learned correction (test-then-train on this Mac).
        var levels: [Double: PowerReading] = [:]
        func atLevel(_ watts: Double) -> PowerReading {
            if let cached = levels[watts] { return cached }
            let reading = at(watts)
            levels[watts] = reading
            return reading
        }
        // A gap settles what was measured before it (no level has to be reached), and the
        // reading after the gap adds nothing to those labels, even at reserve.
        var modelHistory = PowerHistory()
        var tick = 0
        func feed(_ watts: Double, _ charge: Double, gap: Int = 30) {
            tick += gap
            var sample = PowerReading([
                "ExternalConnected": false, "Voltage": 12000,
                "BatteryData": ["AppleRawMaxCapacity": 5000, "AppleRawCurrentCapacity": charge * 5000]
            ])
            sample.applyRealtime(systemPower: watts, adapterPower: 0)
            modelHistory.append(sample, interval: 30, at: start.addingTimeInterval(Double(tick)), elapsed: Double(gap))
        }
        for _ in 0...130 { feed(6, 0.8) }
        precondition(modelHistory.learned.checks == 0 && modelHistory.learned.weight == 0)
        precondition(abs(modelHistory.learned.estimatedWatts! - 6) < 1e-8)
        feed(6, 0.05, gap: 600)
        precondition(modelHistory.learned.checks == 100 && modelHistory.learned.sessions == 1)
        precondition(modelHistory.learned.count(.gap) == 1 && modelHistory.learned.count(.adapter) == 0)
        precondition(modelHistory.learned.baseline.seconds == 3900 && modelHistory.learned.baselineMAE! < 1e-6)
        precondition(modelHistory.learned.evidence > 0 && modelHistory.learned.evidence < 100)
        // Sleep and more gaps settle too, but the discharge goes on: still one discharge.
        for _ in 0...60 { feed(6, 0.7) }
        modelHistory.learned.interrupt(.sleep, at: start)
        for _ in 0...60 { feed(6, 0.65, gap: 30) }
        feed(6, 0.6, gap: 900)
        precondition(modelHistory.learned.count(.sleep) == 1 && modelHistory.learned.count(.gap) == 2)
        precondition(modelHistory.learned.sessions == 1 && modelHistory.learned.weight == 0)
        // The other apps quitting moves only the short averages to the new level.
        var horizon = HorizonEWMA()
        _ = horizon.add(power: 5, seconds: 36000, leftWh: 50)
        horizon.setShortWindows(to: 20)
        precondition(abs(horizon.mean(0) - 20) < 1e-9 && abs(horizon.mean(3) - 20) < 1e-9)
        precondition(abs(horizon.mean(10) - 5) < 1e-9 && HorizonEWMA().value(leftWh: 10) == nil)
        // Daily use, never below 50%. Ignore the last 15 minutes of predictions
        // and all adapter energy. Repeated plugged-in samples cannot score twice.
        modelHistory = PowerHistory()
        let adapter = PowerReading([
            "ExternalConnected": true, "IsCharging": true,
            "PowerTelemetryData": ["BatteryPower": 60000]
        ])
        func plugIn() {
            tick += 30
            modelHistory.append(adapter, interval: 30, at: start.addingTimeInterval(Double(tick)), elapsed: 30)
        }
        for _ in 0...29 { feed(6, 0.8) }
        plugIn()
        precondition(modelHistory.learned.sessions == 0)
        let initial = modelHistory.learned.network.weights
        for session in 1...3 {
            feed(6, 0.8)
            for row in 1...150 {
                feed(row <= 90 ? 6 : 15, 0.8 - Double(row) / 500)
            }
            precondition(modelHistory.learned.checks == (session - 1) * 120)
            plugIn()
            precondition(modelHistory.learned.checks == session * 120)
            precondition(modelHistory.learned.count(.adapter) == session && modelHistory.learned.sessions == session)
            precondition(modelHistory.learned.estimatedWatts == nil)
            for _ in 0..<10 { plugIn() }
            precondition(modelHistory.learned.network.weights != initial && !modelHistory.learned.isTraining)
        }
        let partialData = try! JSONEncoder().encode(modelHistory.learned)
        let partial = try! JSONDecoder().decode(LearnedPower.self, from: partialData)
        precondition(partial.count(.adapter) == 3 && partial.checks == 360 && partial.evidence < 360)
        print("Partial sessions: checks \(partial.checks), evidence \(partial.evidence), weight \(partial.weight)")
        // 45 minutes on battery a day, quitting the app each time: settled at quit, the labels
        // and replay are saved with the model, and training happens across restarts.
        var daily = LearnedPower()
        let untrained = daily.network.weights
        for day in 0..<5 {
            modelHistory = PowerHistory()
            modelHistory.learned = daily
            feed(6, 0.8, gap: 600)
            for row in 0..<90 { feed(row % 10 < 3 ? 12 : 6, 0.8 - Double(row) / 1000) }
            modelHistory.learned.interrupt(.quit, at: start)
            var restored = try! JSONDecoder().decode(
                LearnedPower.self, from: JSONEncoder().encode(modelHistory.learned))
            precondition(restored.restoreTraining(modelHistory.learned.trainingData()))
            precondition(restored.waitingLabels == modelHistory.learned.waitingLabels)
            precondition(restored.replayCount == modelHistory.learned.replayCount)
            daily = restored
            // Each day starts back at 80 %: charged overnight, so each is a new discharge.
            precondition(daily.count(.quit) == day + 1 && daily.sessions == day + 1)
        }
        precondition(daily.checks == 300 && daily.network.weights != untrained && daily.replayCount > 0)
        // Quitting in the middle of a training round resumes it instead of starting it over.
        modelHistory = PowerHistory()
        feed(6, 0.8, gap: 600)
        for row in 0..<170 { feed(row % 10 < 3 ? 12 : 6, 0.8 - Double(row) / 1000) }
        modelHistory.learned.interrupt(.quit, at: start)
        let queued = modelHistory.learned.waitingLabels
        precondition(queued >= LearnedPower.roundSize && modelHistory.learned.roundProgress == 0)
        for _ in 0..<9 { plugIn() }
        precondition(modelHistory.learned.roundProgress == 9)
        var resumed = try! JSONDecoder().decode(LearnedPower.self, from: JSONEncoder().encode(modelHistory.learned))
        precondition(resumed.restoreTraining(modelHistory.learned.trainingData()))
        precondition(resumed.roundProgress == 9 && resumed.waitingLabels == queued)
        modelHistory = PowerHistory()
        modelHistory.learned = resumed
        plugIn()
        precondition(modelHistory.learned.roundProgress == 0)
        precondition(modelHistory.learned.waitingLabels == queued - LearnedPower.roundSize)
        var corrupt = daily.trainingData()
        corrupt[corrupt.count / 2] ^= 0xFF
        corrupt.removeLast()
        precondition(!daily.restoreTraining(corrupt) && !daily.restoreTraining(Data([1, 2, 3])))
        // Training data pairs only with the model and save it was written with.
        let stranger = LearnedPower()
        var fresh = LearnedPower()
        precondition(!fresh.restoreTraining(daily.trainingData()) && fresh.waitingLabels == 0)
        var newer = daily
        newer.beginTrainingSave()
        precondition(!newer.restoreTraining(daily.trainingData()))
        precondition(stranger.id != daily.id)
        // Charged while asleep (the adapter never seen): the next stretch is a new discharge.
        modelHistory = PowerHistory()
        feed(6, 0.8, gap: 600)
        for row in 0..<60 { feed(6, 0.8 - Double(row) / 1000) }
        modelHistory.learned.interrupt(.sleep, at: start)
        let firstDischarge = modelHistory.learned.discharge
        precondition(modelHistory.learned.sessions == 1)
        feed(6, 0.95, gap: 8 * 3600)
        for row in 0..<60 { feed(6, 0.95 - Double(row) / 1000) }
        modelHistory.learned.interrupt(.sleep, at: start)
        precondition(modelHistory.learned.sessions == 2 && modelHistory.learned.discharge == firstDischarge + 1)
        // A small rise (gauge noise) is not a charge.
        feed(6, 0.89, gap: 600)
        for row in 0..<60 { feed(6, 0.89 - Double(row) / 1000) }
        modelHistory.learned.interrupt(.sleep, at: start)
        precondition(modelHistory.learned.sessions == 2)
        // A gauge jump during continuous sampling is not a charge.
        modelHistory = PowerHistory()
        feed(6, 0.75, gap: 600)
        for row in 0..<60 { feed(6, 0.75 - Double(row) / 1000) }
        let jumpDischarge = modelHistory.learned.discharge
        for row in 0..<60 { feed(6, 0.75 - Double(row) / 1000) }
        modelHistory.learned.interrupt(.sleep, at: start)
        precondition(modelHistory.learned.discharge == jumpDischarge && modelHistory.learned.count(.gap) == 0)
        // Log lines keep one column per header field, and checks carry what was measured.
        let row = LearnedPower.Row(
            date: start, model: 1, discharge: 1, stretch: 1, seconds: 30, joules: 180, factor: 1, watts: 6, charge: 0.5,
            leftWh: 30, temperature: nil, spread: 0.1, base: 6, served: 0, weight: 0, estimate: 6)
        let columns = DischargeLog.columns.count
        func count(_ line: String) -> Int { line.split(separator: ",", omittingEmptySubsequences: false).count }
        precondition(count(DischargeLog.line(row, time: "t")) == columns)
        let settlement = modelHistory.learned.lastSettlement!
        precondition(!settlement.checks.isEmpty && settlement.checks.count == settlement.labels)
        precondition(settlement.checks.allSatisfy { abs($0.actualWatts - 6) < 1e-6 })
        precondition(count(DischargeLog.line(settlement.checks[0], of: settlement, time: "t")) == columns)
        precondition(count(DischargeLog.line(settlement, time: "t")) == columns)
        // Review case: 2 h at 6 W, 10 min at 18 W, the app quits, 3 min at 6 W, three times.
        // The long averages must not be cut below the 6 W the Mac really draws.
        var quits = PowerHistory()
        var wattHours = 0.98 * 60
        var second = 0
        func drain(_ watts: Double, for seconds: Int) {
            for _ in stride(from: 0, to: seconds, by: 5) {
                second += 5
                wattHours -= watts * 5 / 3600
                var sample = PowerReading([
                    "ExternalConnected": false, "Voltage": 12000,
                    "BatteryData": ["AppleRawMaxCapacity": 5000, "AppleRawCurrentCapacity": wattHours / 60 * 5000]
                ])
                sample.applyRealtime(systemPower: watts, adapterPower: 0)
                quits.append(sample, interval: 5, at: start.addingTimeInterval(Double(second)), elapsed: 5)
            }
        }
        for round in 0..<3 {
            drain(6, for: 7200)
            drain(18, for: 600)
            quits.appsQuit(watts: 12)
            drain(6, for: 180)
            var probe = PowerReading([
                "ExternalConnected": false, "Voltage": 12000,
                "BatteryData": ["AppleRawMaxCapacity": 5000, "AppleRawCurrentCapacity": wattHours / 60 * 5000]
            ])
            probe.applyRealtime(systemPower: 6, adapterPower: 0)
            let minutes = Double(quits.estimatedMinutes(probe)!)
            let theory = probe.energyWh! / 6 * 60
            print("App quit \(round + 1): estimate \(Int(minutes)) min, at 6 W \(Int(theory)) min")
            precondition(abs(minutes / theory - 1) < 0.15, "after quit \(round + 1): \(minutes) vs \(theory)")
        }
        // Plugging in right after the level was measured again completes the labels with the
        // new level, not the 18 W from before the quit. (A fresh battery: the one above is
        // nearly empty by now.)
        quits = PowerHistory()
        wattHours = 0.98 * 60
        drain(6, for: 3600)
        drain(18, for: 2400)
        quits.appsQuit(watts: 12)
        var waited = 0
        while quits.smoothing.remeasured == nil && waited < 600 {
            drain(6, for: 5)
            waited += 5
        }
        precondition(quits.smoothing.remeasured != nil)
        second += 5
        quits.append(adapter, interval: 5, at: start.addingTimeInterval(Double(second)), elapsed: 5)
        let lastCheck = quits.learned.lastSettlement!.checks.last!
        print("Plug-in after quit: target \(lastCheck.trainWatts) W, share \(lastCheck.share)")
        precondition(lastCheck.trainWatts < 9, "target after quit \(lastCheck.trainWatts)")
        modelHistory = PowerHistory()
        // First prediction at 6 W, then 12 W until reserve. Only future readings enter the label.
        var firstRun = modelHistory.learned.network.weights
        feed(6, 0.06, gap: 600)
        feed(6, 0.055)
        feed(12, 0.05)
        precondition(modelHistory.learned.checks == 1 && modelHistory.learned.sessions == 1)
        precondition(abs(modelHistory.learned.baselineMAE! - 6) < 1e-8 && modelHistory.learned.weight == 0)
        feed(12, 0.04)
        precondition(modelHistory.learned.checks == 1 && modelHistory.learned.estimatedWatts == nil)
        for session in 0..<3 {
            feed(6, 0.3, gap: 600)
            for row in 0..<240 {
                feed(row % 20 < 4 ? 20 : 6, 0.05 + Double(240 - row) / 1000)
            }
            precondition(modelHistory.learned.checks == 1 + session * 240)
            if session == 0 { precondition(modelHistory.learned.network.weights == firstRun) }
            feed(6, 0.05)
            precondition(modelHistory.learned.sessions == session + 2)
            for _ in 0..<20 { feed(6, 0.04) }
            precondition(modelHistory.learned.network.weights != firstRun)
            firstRun = modelHistory.learned.network.weights
        }
        let learned = modelHistory.learned
        precondition(learned.checks == 721 && (0...1).contains(learned.weight))
        // A label completes the measured part to 5 % at the end power, weighted by time.
        // Its measured share is the measured fraction of the time to 5 %; calibration scales the rest.
        let reached = LearnedPower.target(joules: 6 * 3600, seconds: 3600, leftWh: 0, endWatts: 12)
        precondition(reached.watts == 6 && reached.share == 1)
        let half = LearnedPower.target(joules: 6 * 3600, seconds: 3600, leftWh: 12, endWatts: 12)
        precondition(abs(half.watts - 9) < 1e-12 && abs(half.share - 0.5) < 1e-12)
        let scaled = LearnedPower.target(joules: 6 * 3600, seconds: 3600, leftWh: 12, endWatts: 12, factor: 2)
        precondition(abs(scaled.watts - 8) < 1e-12 && abs(scaled.share - 2.0 / 3) < 1e-12)
        // Check both ends of the adaptive window and interpolation in log space.
        var ewma = HorizonEWMA()
        _ = ewma.add(power: 5, seconds: 300, leftWh: 10)
        let short = ewma.add(power: 20, seconds: 300, leftWh: 0.01)
        precondition(short == ewma.mean(0) && short > ewma.mean(10))
        let long = ewma.add(power: 20, seconds: 300, leftWh: 500)
        precondition(abs(long - ewma.mean(10)) < 1e-8)
        let middle = ewma.add(power: 20, seconds: 300, leftWh: 10)
        precondition(middle > ewma.mean(10) && middle < ewma.mean(0))
        var timing = learned.network
        let longest = (0..<LearnedPower.sequenceLength).map { t in
            (0..<Features.count).map { i in sin(Double(t * 5 + i)) * 0.5 }
        }
        let began = ContinuousClock.now
        for _ in 0..<50 { timing.train(longest, target: 0.1) }
        print("training step: \((ContinuousClock.now - began) / 50)")
        // The hand-written backpropagation through time matches numerical gradients.
        let gru = GRUNetwork(inputs: Features.count, hidden: 16)
        var trained = gru
        let sequence = (0..<12).map { t in (0..<Features.count).map { i in sin(Double(t * 7 + i * 3)) * 0.8 } }
        for _ in 0..<20 { trained.train(sequence, target: 0.2) }  // move the head off zero
        let analytic = trained.gradient(sequence, target: 0.1)
        var worst = 0.0
        for index in stride(from: 0, to: trained.parameterCount, by: 37) {
            let h = 1e-6
            let numeric =
                (trained.nudged(index, by: h).loss(sequence, target: 0.1)
                    - trained.nudged(index, by: -h).loss(sequence, target: 0.1)) / (2 * h)
            worst = max(worst, abs(numeric - analytic[index]) / max(1e-6, abs(numeric) + abs(analytic[index])))
        }
        precondition(gru.parameterCount == 1553 && worst < 1e-4, "GRU gradient check \(worst)")
        // Saved and restored, the model keeps what it learned.
        let saved = try! JSONEncoder().encode(learned)
        let restored = try! JSONDecoder().decode(LearnedPower.self, from: saved)
        precondition(restored.checks == learned.checks && restored.weight == learned.weight)
        precondition(restored.baseline.seconds == learned.baseline.seconds && restored.network.weights == learned.network.weights)
        // Exercise both trust limits without depending on random replay batches.
        func scored(checks: Int, sessions: Int, cross: Double) -> LearnedPower {
            var state = try! JSONSerialization.jsonObject(with: saved) as! [String: Any]
            state["checks"] = checks
            state["evidence"] = Double(checks)
            state["sessions"] = sessions
            state["yy"] = 1.0
            state["ss"] = 1.0
            state["sy"] = cross
            return try! JSONDecoder().decode(LearnedPower.self, from: JSONSerialization.data(withJSONObject: state))
        }
        precondition(scored(checks: 119, sessions: 2, cross: 1).weight == 0)
        precondition(scored(checks: 720, sessions: 1, cross: 1).weight == 0)
        precondition(scored(checks: 120, sessions: 2, cross: 1).weight == 0.5)
        precondition(scored(checks: 720, sessions: 2, cross: 0.1).weight == 0)
        precondition(scored(checks: 720, sessions: 2, cross: 1).weight == 1)
        // A damaged or older save is rejected instead of crashing later.
        var damaged = try! JSONSerialization.jsonObject(with: saved) as! [String: Any]
        var network = damaged["network"] as! [String: Any]
        network["weights"] = [0.5]
        damaged["network"] = network
        precondition((try? JSONDecoder().decode(LearnedPower.self, from: JSONSerialization.data(withJSONObject: damaged))) == nil)
        var older = try! JSONSerialization.jsonObject(with: saved) as! [String: Any]
        older["version"] = 5
        precondition((try? JSONDecoder().decode(LearnedPower.self, from: JSONSerialization.data(withJSONObject: older))) == nil)
        // The shown estimate refreshes at once when the power state changes, even between
        // two states that are both "not charging" (plugged in idle, then on battery).
        var shown = PowerHistory()
        for step in 0..<60 { shown.append(atLevel(6), interval: 2, at: start.addingTimeInterval(Double(step * 2)), elapsed: 2) }
        let idle = PowerReading(["ExternalConnected": true, "IsCharging": false, "CurrentCapacity": 80, "MaxCapacity": 100])
        shown.append(idle, interval: 2, at: start.addingTimeInterval(122), elapsed: 2)
        precondition(shown.shownText(idle) == "当前未充电")
        let unplugAgain = PowerReading(["ExternalConnected": false, "IsCharging": false, "TimeRemaining": 60])
        shown.append(unplugAgain, interval: 2, at: start.addingTimeInterval(124), elapsed: 2)
        precondition(shown.shownText(unplugAgain) == shown.estimateText(unplugAgain), shown.shownText(unplugAgain))
        // Right after unplugging macOS's time fills in, and ours takes over as soon as it is
        // ready (30 s), not at the next once-a-minute refresh.
        var unplug = PowerHistory()
        var unplugged30 = PowerReading([
            "ExternalConnected": false, "TimeRemaining": 274, "Voltage": 12000,
            "BatteryData": ["AppleRawMaxCapacity": 5000, "AppleRawCurrentCapacity": 2500]
        ])
        unplugged30.applyRealtime(systemPower: 6, adapterPower: 0)
        for second in 0...5 { unplug.append(unplugged30, interval: 1, at: start.addingTimeInterval(Double(second)), elapsed: 1) }
        precondition(unplug.shownBasis(unplugged30) == .system && unplug.shownMinutes(unplugged30) == 274)
        for second in 6...40 { unplug.append(unplugged30, interval: 1, at: start.addingTimeInterval(Double(second)), elapsed: 1) }
        if case .battery = unplug.shownBasis(unplugged30) {} else { preconditionFailure("still macOS at 40 s") }
        precondition(unplug.shownMinutes(unplugged30) == 300)
        // And back: when ours goes away (no SMC power), macOS's takes over after 10 s, not at
        // the next minute; a single failed reading changes nothing.
        let lost = PowerReading(["ExternalConnected": false, "TimeRemaining": 180])
        unplug.append(lost, interval: 1, at: start.addingTimeInterval(41), elapsed: 1)
        unplug.append(unplugged30, interval: 1, at: start.addingTimeInterval(42), elapsed: 1)
        precondition(unplug.shownMinutes(unplugged30) == 300)
        for second in 43...50 {
            unplug.append(unplugged30, interval: 1, at: start.addingTimeInterval(Double(second)), elapsed: 1)
        }
        // Readings are good again but ours is warming up: no flip to macOS meanwhile.
        precondition(unplug.shownMinutes(unplugged30) == 300)
        for second in 51...62 { unplug.append(lost, interval: 1, at: start.addingTimeInterval(Double(second)), elapsed: 1) }
        precondition(unplug.shownMinutes(lost) == 180 && unplug.shownBasis(lost) == .system)
        // The panel's one-line explanation of the estimate.
        precondition(PowerHistory.explanation(.system) == "macOS 给出的时间")
        // The line is energy ÷ the power it is divided by; the steps are in its tooltip.
        let corrected = PowerHistory.Basis.battery(
            energyWh: 40, average: 10, watts: 10 * 0.81 * 1.05, correction: 0.81, factor: 1.05)
        let line = PowerHistory.explanation(corrected)
        precondition(line == "剩余 40.0 Wh ÷ 预测功耗 8.5 W", line)
        let detail = PowerHistory.explanationDetail(corrected, minutes: 280, charging: false)
        precondition(detail.contains("× 0.81") && detail.contains("× 1.05") && detail.contains("≈ 4.70 小时"), detail)
        let early = PowerHistory.explanation(.battery(energyWh: 40, average: nil, watts: 6, correction: 1, factor: 1))
        precondition(early == "剩余 40.0 Wh ÷ 预测功耗 6.0 W", early)
        let smoothedBasis = PowerHistory.Basis.battery(energyWh: 40, average: nil, watts: 7.2, correction: 1, factor: 1.2)
        precondition(PowerHistory.explanation(smoothedBasis) == "剩余 40.0 Wh ÷ 预测功耗 7.2 W")
        let fallbackDetail = PowerHistory.explanationDetail(smoothedBasis, minutes: 330, charging: false)
        precondition(fallbackDetail.contains("平滑功耗　6.0 W") && fallbackDetail.contains("预测功耗　7.2 W"), fallbackDetail)
        precondition(
            PowerHistory.explanationDetail(.system, minutes: 90, charging: true).hasPrefix("充电时优先")
                && PowerHistory.explanationDetail(.system, minutes: 90, charging: false).hasPrefix("刚拔掉电源"))
        print("PowerReading and PowerHistory tests passed")
    }
}
