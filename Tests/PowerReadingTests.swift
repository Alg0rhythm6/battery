// swiftc battery/PowerReading.swift battery/PowerHistory.swift Tests/PowerReadingTests.swift -o /tmp/power-tests && /tmp/power-tests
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
        precondition(unplugged.input == 0 && unplugged.load == 3.97 && unplugged.battery == -3.97)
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
            "PowerTelemetryData": ["BatteryPower": 6000]
        ])
        let filling = PowerReading([
            "ExternalConnected": true, "IsCharging": true,
            "Voltage": 12000, "BatteryData": raw,
            "PowerTelemetryData": ["BatteryPower": 24000]
        ])
        history.append(draining, interval: 10, at: start)
        precondition(history.estimatedMinutes(draining) == nil)
        history.append(draining, interval: 10, at: start.addingTimeInterval(10))
        precondition(history.estimatedMinutes(draining) == 240)
        history.append(filling, interval: 10, at: start.addingTimeInterval(20))
        precondition(history.estimatedMinutes(filling) == nil)
        history.append(filling, interval: 10, at: start.addingTimeInterval(30))
        precondition(history.estimatedMinutes(filling) == 120)
        let timed = PowerReading(["IsCharging": true, "AvgTimeToFull": 61, "TimeRemaining": 65])
        precondition(history.estimatedMinutes(timed) == 61)
        let full = PowerReading(["ExternalConnected": true, "FullyCharged": true, "IsCharging": true, "TimeRemaining": 20])
        precondition(full.status == "已充满" && history.estimatedMinutes(full) == nil)
        precondition(
            history.estimatedMinutes(PowerReading(["ExternalConnected": true, "IsCharging": false, "TimeRemaining": 30])) == nil)
        history.append(filling, interval: 10, at: start.addingTimeInterval(300))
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
        print("PowerReading and PowerHistory tests passed")
    }
}
