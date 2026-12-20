import Foundation

/// Files the on-device model keeps in Application Support: the model itself (`model.json`),
/// its training data (`training.bin`: labels waiting for training and the replay buffer)
/// and a CSV log of every 30-second discharge row, settled prediction and settlement.
/// Nothing leaves this Mac.
///
/// The model and its training data are saved as a pair, in order, on one background queue:
/// the training data first, then the model that names it (`LearnedPower.trainingGeneration`).
/// If the app dies between the two, or a write fails, the model on disk still names the
/// older training file, or the newer file names a model that never got saved; either way
/// `restoreTraining` refuses the mismatch instead of training twice.
nonisolated enum LearningStore {
    static var directory: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        let url = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "battery", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var modelURL: URL? { directory?.appendingPathComponent("model.json") }
    static var trainingURL: URL? { directory?.appendingPathComponent("training.bin") }
    static var logURL: URL? { directory?.appendingPathComponent("discharge-log.csv") }

    /// The saved model with its training data, or nil (none, another version, damaged).
    static func load() -> LearnedPower? {
        guard let url = modelURL, let data = try? Data(contentsOf: url),
            var learned = try? JSONDecoder().decode(LearnedPower.self, from: data)
        else { return nil }
        if let training = trainingURL.flatMap({ try? Data(contentsOf: $0) }) { learned.restoreTraining(training) }
        return learned
    }

    private static let queue = DispatchQueue(label: "battery.learning-store", qos: .utility)

    /// Saves a snapshot in the background (a copy-on-write value: taking it costs nothing
    /// on the main thread). With `training`, the training data (up to ~27 MB) is written
    /// first; the model is written only if that succeeded. Call `beginTrainingSave` on the
    /// model before taking the snapshot.
    /// `trainingFailed` runs on the main queue if the training data couldn't be written.
    static func save(
        _ learned: LearnedPower, training: Bool, trainingFailed: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        guard let modelURL, let trainingURL else { return }
        queue.async {
            if training {
                do {
                    try learned.trainingData().write(to: trainingURL, options: .atomic)
                } catch {
                    // Keep the older pair on disk; the model is written with the next save.
                    DispatchQueue.main.async { trainingFailed() }
                    return
                }
            }
            try? JSONEncoder().encode(learned).write(to: modelURL, options: .atomic)
        }
    }

    /// Waits for pending writes (before the app quits or the Mac sleeps).
    static func flush() { queue.sync {} }
}

/// Appends to `discharge-log.csv`, for checking the model against real use later:
///
/// - `row`: every 30-second row, with its own measured seconds and SMC joules.
/// - `check`: every settled prediction (time = when it was made) with the mean power really
///   measured from then to the settlement and over how long, the training target and its
///   measured share. With `ewma_w` and `estimate_w` this replays the score exactly.
/// - `end`: every settlement, with what ended it.
///
/// Writes happen on a background queue; past `limit` bytes the older half is dropped. A
/// log written with other columns is moved aside to `discharge-log-old.csv` first.
nonisolated final class DischargeLog: @unchecked Sendable {
    static let columns = [
        "kind", "time", "model_id", "model_version", "discharge", "stretch", "duration_s", "energy_j", "watts", "charge",
        "left_wh",
        "temperature_c", "spread", "factor", "ewma_w", "residual", "weight", "estimate_w", "actual_w", "train_w",
        "measured_share", "measured_s", "ending", "labels"
    ]
    static let header = columns.joined(separator: ",") + "\n"
    static let limit = 50 * 1024 * 1024

    private let url: URL?
    private let queue = DispatchQueue(label: "battery.discharge-log", qos: .utility)
    private let time = ISO8601DateFormatter()

    init(url: URL? = LearningStore.logURL) {
        self.url = url
        guard let url else { return }
        queue.async {
            // A log with other columns would mix formats: keep it apart, once.
            guard let handle = try? FileHandle(forReadingFrom: url) else { return }
            let start = (try? handle.read(upToCount: Self.header.utf8.count)) ?? Data()
            try? handle.close()
            guard start != Data(Self.header.utf8) else { return }
            let old = url.deletingLastPathComponent().appendingPathComponent("discharge-log-old.csv")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
    }

    private static func f(_ value: Double?, _ digits: Int) -> String {
        value.map { String(format: "%.\(digits)f", $0) } ?? ""
    }

    private static func line(_ fields: [String: String]) -> String {
        columns.map { fields[$0] ?? "" }.joined(separator: ",") + "\n"
    }

    /// Which model wrote a line: discharge and stretch numbers restart with a new model.
    private static func owner(_ model: UInt64) -> [String: String] {
        ["model_id": String(model, radix: 16), "model_version": String(LearnedPower.version)]
    }

    /// Values that enter the score keep six decimals, enough to replay it.
    static func line(_ row: LearnedPower.Row, time: String) -> String {
        line(
            owner(row.model).merging([
                "kind": "row", "time": time, "discharge": String(row.discharge), "stretch": String(row.stretch),
                "duration_s": f(row.seconds, 3), "energy_j": f(row.joules, 3), "watts": f(row.watts, 6),
                "charge": f(row.charge, 6), "left_wh": f(row.leftWh, 6), "temperature_c": f(row.temperature, 2),
                "spread": f(row.spread, 6), "factor": f(row.factor, 6), "ewma_w": f(row.base, 6),
                "residual": f(row.served, 6), "weight": f(row.weight, 6), "estimate_w": f(row.estimate, 6)
            ]) { $1 })
    }

    static func line(_ check: LearnedPower.Check, of settlement: LearnedPower.Settlement, time: String) -> String {
        line(
            owner(settlement.model).merging([
                "kind": "check", "time": time, "discharge": String(settlement.discharge),
                "stretch": String(settlement.stretch), "ewma_w": f(check.base, 6), "residual": f(check.served, 6),
                "weight": f(check.weight, 6), "estimate_w": f(check.base * exp(check.weight * check.served), 6),
                "actual_w": f(check.actualWatts, 6), "train_w": f(check.trainWatts, 6),
                "measured_share": f(check.share, 6), "measured_s": f(check.measuredSeconds, 3),
                "ending": settlement.ending.rawValue
            ]) { $1 })
    }

    static func line(_ settlement: LearnedPower.Settlement, time: String) -> String {
        line(
            owner(settlement.model).merging([
                "kind": "end", "time": time, "discharge": String(settlement.discharge),
                "stretch": String(settlement.stretch), "left_wh": f(settlement.leftWh, 6),
                "factor": f(settlement.factor, 6), "measured_share": f(settlement.measuredShare, 6),
                "measured_s": f(settlement.measuredSeconds, 3), "ending": settlement.ending.rawValue,
                "labels": String(settlement.labels)
            ]) { $1 })
    }

    func append(_ row: LearnedPower.Row) { write { Self.line(row, time: self.time.string(from: row.date)) } }

    /// A settlement can carry thousands of checks; they are formatted on the log's queue.
    func append(_ settlement: LearnedPower.Settlement) {
        write {
            var text = settlement.checks.map { Self.line($0, of: settlement, time: self.time.string(from: $0.date)) }
                .joined()
            text += Self.line(settlement, time: self.time.string(from: settlement.date))
            return text
        }
    }

    /// Waits for pending writes (before the app quits).
    func flush() { queue.sync {} }

    private func write(_ make: @escaping @Sendable () -> String) {
        guard let url else { return }
        queue.async {
            let text = make()
            if !FileManager.default.fileExists(atPath: url.path) {
                try? Data(Self.header.utf8).write(to: url)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            guard let end = try? handle.seekToEnd() else { return }
            try? handle.write(contentsOf: Data(text.utf8))
            if end > UInt64(Self.limit) { Self.trim(url) }
        }
    }

    /// Keeps the newer half of the file, cut at a line break, under the header.
    private static func trim(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        let half = data.index(data.startIndex, offsetBy: data.count / 2)
        guard let newline = data[half...].firstIndex(of: UInt8(ascii: "\n")) else { return }
        var kept = Data(header.utf8)
        kept.append(data[data.index(after: newline)...])
        try? kept.write(to: url, options: .atomic)
    }
}
