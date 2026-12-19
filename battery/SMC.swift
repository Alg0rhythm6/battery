import Foundation
import IOKit

/// Reads float sensors from the System Management Controller, the same source
/// tools like macmon use. Unlike the battery gauge (refreshed every 30–40 s),
/// these power keys update about once a second.
///
/// The app is not sandboxed (like macmon); inside the App Sandbox, opening AppleSMC
/// is refused and every read here returns nil, so readings fall back to the battery gauge.
final class SMC {
    static let shared = SMC()

    /// Total system power, watts.
    static let systemPower = "PSTR"
    /// Power delivered by the adapter, watts.
    static let adapterPower = "PDTR"

    private var connection: io_connect_t = 0
    private var infoCache: [UInt32: KeyInfo] = [:]
    private var lastAttempt: Date?
    /// How long to wait before trying to open AppleSMC again after a failure.
    static let retryInterval = 30.0

    private init() { open() }

    deinit { close() }

    private func open() {
        lastAttempt = Date()
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        if IOServiceOpen(service, mach_task_self_, 0, &connection) != KERN_SUCCESS {
            connection = 0
        }
    }

    /// Re-opens the connection if it failed earlier, at most every `retryInterval` seconds.
    private func ensureOpen() -> Bool {
        if connection == 0, lastAttempt.map({ -$0.timeIntervalSinceNow >= Self.retryInterval }) ?? true {
            open()
        }
        return connection != 0
    }

    /// Reads a 4-byte `flt ` key, or nil if it is missing, of another type, or not finite.
    func float(_ key: String) -> Double? {
        guard ensureOpen() else { return nil }
        let code = Self.fourCC(key)
        guard let info = keyInfo(code), info.size == 4, info.type == Self.fourCC("flt ") else { return nil }
        var input = Param()
        input.key = code
        input.info = info
        input.command = Command.readBytes
        guard let output = call(&input) else { return nil }
        var bytes = output.bytes
        let value = withUnsafeBytes(of: &bytes) { $0.load(as: Float.self) }
        return value.isFinite ? Double(value) : nil
    }

    private func keyInfo(_ code: UInt32) -> KeyInfo? {
        if let cached = infoCache[code] { return cached }
        var input = Param()
        input.key = code
        input.command = Command.readKeyInfo
        guard let output = call(&input) else { return nil }
        infoCache[code] = output.info
        return output.info
    }

    private func call(_ input: inout Param) -> Param? {
        var output = Param()
        var size = MemoryLayout<Param>.size
        let result = IOConnectCallStructMethod(
            connection, Command.handleEvent, &input, MemoryLayout<Param>.size, &output, &size)
        if result != KERN_SUCCESS {
            // The call itself failed (not just a missing key): the connection may be dead,
            // e.g. after sleep. Drop it so `ensureOpen` reconnects on the next retry.
            close()
            return nil
        }
        return output.result == 0 ? output : nil
    }

    private func close() {
        if connection != 0 { IOServiceClose(connection) }
        connection = 0
        infoCache.removeAll()
    }

    static func fourCC(_ text: String) -> UInt32 {
        text.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private enum Command {
        static let handleEvent: UInt32 = 2
        static let readBytes: UInt8 = 5
        static let readKeyInfo: UInt8 = 9
    }

    // Mirrors the kernel's 80-byte SMCParamStruct. Swift lays out fields by size,
    // not stride, so trailing padding is spelled out to keep C offsets.
    struct Version {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    struct PowerLimit {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpu: UInt32 = 0
        var gpu: UInt32 = 0
        var memory: UInt32 = 0
    }

    struct KeyInfo {
        var size: UInt32 = 0
        var type: UInt32 = 0
        var attributes: UInt8 = 0
        var padding: (UInt8, UInt8, UInt8) = (0, 0, 0)
    }

    struct Param {
        var key: UInt32 = 0
        var version = Version()
        var limit = PowerLimit()
        var info = KeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }
}
