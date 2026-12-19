// swiftc battery/PowerReading.swift battery/PowerHistory.swift battery/SMC.swift battery/AppPower.swift Tests/PowerReadingTests.swift -o /tmp/power-tests && /tmp/power-tests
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
        print("PowerReading and PowerHistory tests passed")
    }
}
