import AppKit
import Darwin

/// Power drawn by one app, with its helper processes folded in.
nonisolated struct AppUsage: Identifiable, @unchecked Sendable {
    let id: String
    let name: String
    /// Recent power (a few seconds of smoothing), for display.
    let watts: Double
    /// This app's share of a 10-minute average of system power: an exponential average
    /// that counts the time before the app started as zero, so an app that ran for 10 s
    /// at 6 W contributes about 0.1 W, not 6 W.
    let averageWatts: Double
    let icon: NSImage?
}

/// Per-app power, the way macmon computes per-process power: each process's
/// cumulative energy counter (`proc_pid_rusage`, `ri_energy_nj`) is read every refresh,
/// and the difference over the elapsed time is its power.
///
/// Only processes of the current user can be read without root; system daemons are
/// skipped, as in macmon ("own processes only"). This needs the app to be unsandboxed.
/// A process that quits simply drops out, so a closed app disappears from the list.
///
/// Not tied to the main actor: `PowerMonitor` calls it only from its own serial queue,
/// which is what makes the unchecked Sendable conformance safe.
nonisolated final class AppPowerSampler: @unchecked Sendable {
    /// Smoothing time constant for each app's watts, so the ranking doesn't reshuffle every second.
    static let timeConstant = 3.0
    /// Time constant of the long average reported as `averageWatts`.
    static let longTimeConstant = 600.0

    private struct Process {
        let start: UInt64
        let energy: UInt64
        let group: String
    }

    private struct Group {
        let name: String
        let icon: NSImage?
    }

    private var processes: [pid_t: Process] = [:]
    private var groups: [String: Group] = [:]
    private var smoothed: [String: Double] = [:]
    /// Long exponential average per app, starting from zero (not bias-corrected).
    private var long: [String: Double] = [:]
    private var lastSample: ContinuousClock.Instant?

    /// Returns apps sorted by power, highest first: empty on the first call, which only
    /// sets the baseline, and nil when the process list couldn't be read.
    /// Elapsed time is measured on a monotonic clock, so a clock change can't break it.
    func sample(at now: ContinuousClock.Instant = .now) -> [AppUsage]? {
        let pids = Self.allPIDs()
        guard !pids.isEmpty else { return nil }
        var current: [pid_t: Process] = [:]
        var joules: [String: Double] = [:]
        for pid in pids {
            guard let usage = Self.usage(pid) else { continue }
            let previous = processes[pid]
            // A reused pid has a different start time; treat it as a new process.
            let known = previous?.start == usage.start ? previous : nil
            let group = known?.group ?? resolveGroup(pid)
            current[pid] = Process(start: usage.start, energy: usage.energy, group: group)
            if let known, usage.energy >= known.energy {
                joules[group, default: 0] += Double(usage.energy - known.energy) / 1e9
            }
        }
        // Every read failed (not "every app quit"): keep the previous state and report no data.
        guard !current.isEmpty else { return nil }
        processes = current
        defer { lastSample = now }
        guard let lastSample else { return [] }
        let elapsed = Double((now - lastSample).components.seconds) + Double((now - lastSample).components.attoseconds) / 1e18
        guard elapsed > 0 else { return [] }

        let keep = exp(-elapsed / Self.timeConstant)
        let keepLong = exp(-elapsed / Self.longTimeConstant)
        var next: [String: Double] = [:]
        var nextLong: [String: Double] = [:]
        let alive = Set(current.values.map(\.group))
        for group in alive {
            let watts = (joules[group] ?? 0) / elapsed
            next[group] = smoothed[group].map { $0 * keep + watts * (1 - keep) } ?? watts
            nextLong[group] = (long[group] ?? 0) * keepLong + watts * (1 - keepLong)
        }
        // Apps whose processes all quit are dropped right away.
        smoothed = next
        long = nextLong
        groups = groups.filter { alive.contains($0.key) }
        return smoothed.compactMap { key, watts in
            guard let group = groups[key] else { return nil }
            let average = long[key] ?? 0
            return AppUsage(id: key, name: group.name, watts: watts, averageWatts: average, icon: group.icon)
        }
        .sorted { $0.watts > $1.watts }
    }

    private func resolveGroup(_ pid: pid_t) -> String {
        let path = Self.path(pid)
        let key = path.flatMap(Self.bundlePath) ?? path ?? Self.name(pid) ?? "pid \(pid)"
        if groups[key] == nil {
            if let bundle = path.flatMap(Self.bundlePath) {
                let name = FileManager.default.displayName(atPath: bundle)
                groups[key] = Group(
                    name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name,
                    icon: NSWorkspace.shared.icon(forFile: bundle))
            } else {
                groups[key] = Group(name: path.map { ($0 as NSString).lastPathComponent } ?? key, icon: nil)
            }
        }
        return key
    }

    /// The outermost `.app` bundle containing `path`, so helpers nested inside an app
    /// (Frameworks/…/Helper.app) count towards that app.
    nonisolated static func bundlePath(_ path: String) -> String? {
        guard let range = path.range(of: ".app/") ?? (path.hasSuffix(".app") ? path.range(of: ".app") : nil) else {
            return nil
        }
        return String(path[..<range.upperBound]).replacingOccurrences(of: ".app/", with: ".app")
    }

    private static func allPIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(Int(max(filled, 0)))).filter { $0 > 0 }
    }

    private static func usage(_ pid: pid_t) -> (energy: UInt64, start: UInt64)? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        return result == 0 ? (info.ri_energy_nj, info.ri_proc_start_abstime) : nil
    }

    private static func path(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }

    private static func name(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }
}
