import Foundation
import IOKit

struct PowerReading {
    let connected: Bool?
    let charging: Bool?
    let percent: Int?
    private(set) var input: Double?
    private(set) var load: Double?
    private(set) var battery: Double?
    let systemMinutes: Int?
    /// Energy left to use (on battery) or to add (while charging), Wh.
    let energyWh: Double?
    /// Energy of a full charge, Wh.
    let capacityWh: Double?
    /// Charge level as a fraction 0...1, from raw mAh (finer than the whole-number percent).
    let charge: Double?
    /// Raw remaining charge, mAh, and pack voltage, V (both from the gauge, ~30–40 s updates).
    let chargeMah: Double?
    let voltage: Double?
    let full: Bool
    /// When the battery gauge last refreshed these values (roughly every 30–40 s).
    let updated: Date?
    /// Battery temperature, °C.
    let temperature: Double?
    /// True when input, load and battery power came from the SMC (live, ~1 s)
    /// rather than the battery gauge.
    private(set) var realtime = false

    static func read() -> Self {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return Self([:]) }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS
        else { return Self([:]) }
        var reading = Self(properties?.takeRetainedValue() as? [String: Any] ?? [:])
        reading.applyRealtime(
            systemPower: SMC.shared.float(SMC.systemPower), adapterPower: SMC.shared.float(SMC.adapterPower))
        return reading
    }

    /// Replaces the gauge's slow power figures with live SMC readings when present.
    /// Battery net power is what the adapter delivers minus what the system draws;
    /// on battery that is simply minus the system power.
    mutating func applyRealtime(systemPower: Double?, adapterPower: Double?) {
        guard let system = systemPower, (0...500).contains(system), connected != nil else { return }
        // Plugged in, the adapter powers the system, so a near-zero PDTR is a reading that
        // hasn't caught up (just plugged in) rather than discharge; keep the gauge values then.
        let adapter = connected == true ? adapterPower.flatMap { (0.5...500).contains($0) ? $0 : nil } : 0
        guard let adapter else { return }
        input = adapter
        load = system
        battery = adapter - system
        realtime = true
    }

    init(_ values: [String: Any]) {
        connected = values["ExternalConnected"] as? Bool
        // IsCharging can lag behind ExternalConnected during unplugging.
        charging = connected == false ? false : values["IsCharging"] as? Bool
        // Apple silicon reports CurrentCapacity as a percentage (MaxCapacity = 100);
        // Intel Macs report both in mAh, so always scale by MaxCapacity.
        if let current = values["CurrentCapacity"] as? Int, current >= 0 {
            if let maximum = values["MaxCapacity"] as? Int {
                percent = maximum > 0 ? Int(min(100, Double(current) * 100 / Double(maximum))) : nil
            } else {
                percent = current <= 100 ? current : nil
            }
        } else {
            percent = nil
        }
        full = connected == true && ((values["FullyCharged"] as? Bool) ?? (percent == 100))
        let data = values["BatteryData"] as? [String: Any]
        let filling = charging == true && !full
        let key = filling ? "AvgTimeToFull" : "AvgTimeToEmpty"
        let times = [values[key], data?[key], values["TimeRemaining"]]
        systemMinutes =
            filling || connected == false
            ? times.compactMap { $0 as? Int }.first { (1...10080).contains($0) } : nil

        // Raw charge is in mAh. The displayed CurrentCapacity may be a percentage.
        func raw(_ name: String) -> Double? {
            ((values[name] ?? data?[name]) as? NSNumber)?.doubleValue
        }
        if let current = raw("AppleRawCurrentCapacity"), let maximum = raw("AppleRawMaxCapacity"),
            let voltage = raw("Voltage"), (1...50000).contains(maximum),
            (0...maximum).contains(current), (1000...30000).contains(voltage)
        {
            energyWh = (filling ? maximum - current : current) * voltage / 1_000_000
            capacityWh = maximum * voltage / 1_000_000
            charge = current / maximum
            chargeMah = current
            self.voltage = voltage / 1000
        } else {
            energyWh = nil
            capacityWh = nil
            charge = nil
            chargeMah = nil
            self.voltage = nil
        }
        // Cast per key so one non-numeric entry can't drop the whole dictionary.
        let telemetryValues = values["PowerTelemetryData"] as? [String: Any]
        func telemetry(_ key: String) -> NSNumber? { telemetryValues?[key] as? NSNumber }
        // IOKit can expose negative milliwatts and milliamps as unsigned integers.
        func watts(_ key: String) -> Double? {
            guard let number = telemetry(key), abs(Double(number.int64Value)) < 500_000 else { return nil }
            return Double(number.int64Value) / 1000
        }
        // The gauge only refreshes every 30–40 s. Right after unplugging, the first
        // snapshot can still carry the charging current: SystemLoad < 0 and battery
        // power > 0 while ExternalConnected is already false. Those numbers are stale,
        // so treat them as unknown instead of flipping their sign.
        let systemLoad = watts("SystemLoad")
        load = systemLoad.flatMap { $0 >= 0 ? $0 : nil }
        // Each source is checked on its own and the next one tried if it is missing or out
        // of range. Just after plugging in, SystemPowerIn reads a few milliwatts until the
        // next refresh; below 0.5 W counts as unknown rather than 0 W.
        func plausibleInput(_ value: Double?) -> Double? { value.flatMap { (0.5...500).contains($0) ? $0 : nil } }
        let measuredInput = telemetry("SystemVoltageIn").flatMap { mv in
            telemetry("SystemCurrentIn").map { mv.doubleValue * Double($0.int64Value) / 1_000_000 }
        }
        input = connected == false ? 0 : plausibleInput(watts("SystemPowerIn")) ?? plausibleInput(measuredInput)
        // Prefer voltage × current measured at the cell (instant, then averaged current),
        // then the telemetry figure.
        func plausibleNet(_ value: Double?) -> Double? { value.flatMap { abs($0) < 500 ? $0 : nil } }
        let cellVolts = (values["Voltage"] as? NSNumber).flatMap {
            (1000...30000).contains($0.doubleValue) ? $0.doubleValue : nil
        }
        func cellPower(_ key: String) -> Double? {
            guard let mv = cellVolts, let ma = values[key] as? NSNumber else { return nil }
            return mv * Double(ma.int32Value) / 1_000_000
        }
        let net =
            plausibleNet(cellPower("InstantAmperage")) ?? plausibleNet(cellPower("Amperage"))
            ?? plausibleNet(watts("BatteryPower"))
        battery = connected == false ? net.flatMap { $0 <= 0 ? $0 : nil } : net
        updated = (values["UpdateTime"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        // Reported in hundredths of a degree Celsius.
        temperature = (values["Temperature"] as? NSNumber).map { $0.doubleValue / 100 }.flatMap {
            (-20...80).contains($0) ? $0 : nil
        }
    }

    var status: String {
        if connected == false { return NSLocalizedString("使用电池", comment: "") }
        if full { return NSLocalizedString("已充满", comment: "") }
        if charging == true { return NSLocalizedString("正在充电", comment: "") }
        if connected == true { return NSLocalizedString("已接电源", comment: "") }
        return NSLocalizedString("暂无电源数据", comment: "")
    }

    /// SF Symbol that tracks the charge level, with a bolt while charging.
    var batterySymbol: String {
        if charging == true && !full { return "battery.100.bolt" }
        guard let percent else { return "battery.75" }
        switch percent {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }

    func format(_ value: Double?) -> String { Self.format(value) }

    static func format(_ value: Double?) -> String {
        guard let value else { return "— W" }
        let watts: Double = abs(value) < 0.05 ? 0.0 : value
        return String(format: "%.1f W", watts)
    }
}
