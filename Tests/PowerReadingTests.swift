// swiftc battery/PowerReading.swift Tests/PowerReadingTests.swift -o /tmp/power-tests && /tmp/power-tests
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
        print("PowerReading tests passed")
    }
}
