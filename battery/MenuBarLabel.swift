import SwiftUI
import AppKit

enum MenuBarMode: String, CaseIterable {
    case compact, input, battery

    var title: String {
        switch self {
        case .compact: "双行"
        case .input: "接口输入"
        case .battery: "电池净功率"
        }
    }
}

/// Menu bar label. The compact mode stacks two lines like a network-speed meter;
/// MenuBarExtra only shows a single line of text, so that mode is rendered to a template image.
struct MenuBarLabel: View {
    let reading: PowerReading
    let mode: MenuBarMode

    var body: some View {
        switch mode {
        case .compact:
            Image(nsImage: Self.render(CompactPowerView(reading: reading)))
        case .input, .battery:
            let useBattery = mode == .battery || reading.connected == false || reading.input == nil
            Text(reading.format(useBattery ? reading.battery : reading.input))
                .monospacedDigit()
        }
    }

    private static func render(_ view: some View) -> NSImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        // Template images follow the menu bar's light/dark appearance automatically.
        image.isTemplate = true
        return image
    }
}

/// Two lines: power coming in (or system load when unplugged), then battery net power.
struct CompactPowerView: View {
    let reading: PowerReading

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if reading.connected == false {
                line("desktopcomputer", reading.load)
            } else {
                line("bolt.fill", reading.input)
            }
            line(reading.batterySymbol, reading.battery)
        }
        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
        .foregroundStyle(.black)
        .frame(height: 22)
    }

    private func line(_ symbol: String, _ value: Double?) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 8, weight: .semibold))
                .frame(width: 12)
            // Natural width hugs the text; monospaced digits keep it steady
            // unless the number of characters changes (e.g. 9.9 W → 10.0 W).
            Text(Self.short(value))
                .fixedSize()
        }
        .frame(height: 11)
    }

    /// Drops the decimal at 100 W and above to keep the label narrow.
    static func short(_ value: Double?) -> String {
        guard let value, abs(value) >= 99.95 else { return PowerReading.format(value) }
        return String(format: "%.0f W", value)
    }
}
