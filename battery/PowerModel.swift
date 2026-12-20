import Foundation

/// The horizon-matched EWMA estimates SMC power; the GRU learns
/// log(mean power from now until 5 % / EWMA), the target of Stage 2's `gru-res-c5-g16`.
///
/// No discharge has to reach any level to be learned from. Each prediction is settled when
/// its stretch of measured discharge ends: at 5 %, at the adapter, at sleep, at a sampling
/// gap, or when the app quits. Two numbers come out of it:
///
/// - The **training target** completes the measured part to 5 %: the energy still above 5 %
///   is assumed to drain at the EWMA of the last row, calibrated like the panel's estimate
///   (see `target`). The example is weighted in the loss by its measured share, the
///   fraction of the time to 5 % that was really measured, so mostly-assumed labels barely
///   pull the network towards the EWMA.
/// - The **score** that decides whether the correction is used never contains the assumed
///   part: it compares the prediction with the mean power actually measured, weighted by the
///   same measured share (1 for a discharge that reached 5 %). So the GRU can't earn trust
///   by agreeing with the EWMA's own guess.
///
/// Discharges are counted between the adapter (or 5 %) and the next: sleep and gaps settle
/// what was measured but don't start a new discharge, unless the charge came back up while
/// the app wasn't looking (charged while asleep or quit).
nonisolated struct LearnedPower: Codable, Sendable {
    /// Bumped whenever the saved form or the meaning of its numbers changes; older saves start over.
    static let version = 6
    /// Measured discharge after a prediction needed to settle it, unless it reached 5 %.
    static let minimumMeasuredSeconds = 15 * 60.0
    static let reserve = 0.05
    static let step = 30.0
    /// Measured checks (each counted by its measured share) before the correction may be used.
    static let minimumChecks = 120.0
    static let minimumSessions = 2
    /// Measured checks before the weight may pass 0.5.
    static let fullTrustChecks = 720.0
    static let earlyWeightLimit = 0.5
    static let minimumImprovement = 0.05
    /// Fading factor for the running scores (about the last 100 measured checks count).
    static let fading = 0.99
    /// Steps of history the GRU reads (60 × 30 s = 30 minutes).
    static let sequenceLength = 60
    static let hidden = 16
    /// New labels per training round, and Adam steps per round (one per sample).
    static let roundSize = 120
    static let stepsPerRound = 10
    static let replayLimit = 4096
    static let labelLimit = 4096
    /// Predictions kept for settling, per stretch of discharge (34 hours).
    static let pendingLimit = 4096
    /// A charge this much higher than last seen means the Mac charged unseen.
    static let chargeRise = 0.03

    /// What ended a stretch of measured discharge.
    enum Ending: String, Codable, CaseIterable, Sendable {
        case reserve, adapter, sleep, gap, quit

        /// The adapter or 5 % ends a discharge; the rest only pause the measurement.
        var endsDischarge: Bool { self == .reserve || self == .adapter }
    }

    /// One 30-second row, for the local discharge log.
    struct Row: Sendable {
        let date: Date
        let model: UInt64
        let discharge: Int
        let stretch: Int
        /// The row's own measured span: seconds and SMC joules.
        let seconds: Double
        let joules: Double
        let factor: Double
        let watts: Double
        let charge: Double
        let leftWh: Double
        let temperature: Double?
        let spread: Double?
        let base: Double
        let served: Double
        let weight: Double
        let estimate: Double
    }

    /// One settlement, for the local discharge log.
    struct Settlement: Sendable {
        let date: Date
        let model: UInt64
        let discharge: Int
        let stretch: Int
        let factor: Double
        let ending: Ending
        let labels: Int
        let measuredShare: Double
        let measuredSeconds: Double
        let leftWh: Double
        /// Every prediction settled, with what really happened: enough to replay the score.
        let checks: [Check]
    }

    /// One settled prediction, for the local discharge log.
    struct Check: Sendable {
        /// When the prediction was made.
        let date: Date
        let base: Double
        let served: Double
        let weight: Double
        /// Mean SMC power measured from the prediction to the settlement, and over how long.
        let actualWatts: Double
        let measuredSeconds: Double
        /// The training target (completed to 5 %) and its measured share.
        let trainWatts: Double
        let share: Double
    }

    private(set) var network = GRUNetwork(inputs: Features.count, hidden: hidden)
    /// Predictions that have been settled.
    private(set) var checks = 0
    /// Settled predictions counted by measured share (a discharge to 5 % counts in full).
    private(set) var evidence = 0.0
    /// Discharges (adapter or 5 % to the next) that settled at least one prediction.
    private(set) var sessions = 0
    /// Settlements with at least one check, by what ended them.
    private var endings: [String: Int] = [:]
    /// The current discharge has already been counted in `sessions`.
    private var sessionCounted = false
    /// The charge at the last valid sample, to notice charging that happened unseen.
    private var lastCharge: Double?
    /// Numbers of the current discharge and stretch, for the log.
    private(set) var discharge = 1
    private(set) var stretch = 1
    private var dischargeHasRows = false
    /// Identifies this model and the last training data saved with it; the saved training
    /// data must carry both, so a model never pairs with another's or an older file.
    private(set) var id = UInt64.random(in: 1...UInt64.max)
    private(set) var trainingGeneration: UInt64 = 0
    /// The network or training data changed since the training data was last saved.
    private(set) var trainingDirty = false
    // Fading sums, each check weighted by its measured share: y the measured residual,
    // s the residual served for the estimate at prediction time, a the correction applied
    // then (w·s). Squared errors are in log terms; *Watts are absolute errors in watts.
    private var yy = 0.0
    private var sy = 0.0
    private var ss = 0.0
    private var modelSquared = 0.0
    private var appliedSquared = 0.0
    private var baselineWatts = 0.0
    private var appliedWatts = 0.0
    private var total = 0.0
    private(set) var baseline = HorizonEWMA()
    private(set) var estimatedWatts: Double?
    /// The EWMA behind `estimatedWatts` (before the learned correction).
    private(set) var estimatedBase: Double?

    // The current stretch of discharge: memory only, settled on quit and sleep.
    private var pending: [Pending] = []
    private var clock = 0.0
    private var energy = 0.0
    private var rowSeconds = 0.0
    private var rowEnergy = 0.0
    /// Energy left above reserve at the last sample, Wh; the EWMA at the last row, W; and
    /// the drain calibration then.
    private var lastLeftWh = 0.0
    private var lastBase = 0.0
    private var lastFactor = 1.0
    /// Feature rows of this stretch; `rows[0]` is row number `firstRow`.
    private var rows: [[Float]] = []
    private var firstRow = 0
    // Training data, saved apart from the model (see `trainingData`).
    private var labels: [Example] = []
    private var replay: [Example] = []
    private var updates = 0
    /// For the discharge log: counters that change with each row and settlement.
    private(set) var rowCount = 0
    private(set) var lastRow: Row?
    private(set) var settlementCount = 0
    private(set) var lastSettlement: Settlement?

    private struct Pending: Sendable {
        let time: Double
        let energy: Double
        let base: Double
        let row: Int
        let served: Double
        let weight: Double
        let applied: Double
        let date: Date
    }

    private struct Example: Sendable {
        /// `sequenceLength` × `Features.count` values, oldest row first.
        let sequence: [Float]
        let target: Float
        let weight: Float

        var unpacked: [[Double]] {
            stride(from: 0, to: sequence.count, by: Features.count).map { start in
                sequence[start..<start + Features.count].map(Double.init)
            }
        }
    }

    init() {}

    /// Settlements with at least one check that ended this way.
    func count(_ ending: Ending) -> Int { endings[ending.rawValue] ?? 0 }

    /// The weight that minimises the blended estimate's error, within the current limit.
    private var bestWeight: Double {
        guard ss > 0 else { return 0 }
        let limit = evidence >= Self.fullTrustChecks ? 1 : Self.earlyWeightLimit
        return min(max(sy / ss, 0), limit)
    }

    /// How much the model's correction counts, 0...1.
    var weight: Double {
        guard evidence >= Self.minimumChecks, sessions >= Self.minimumSessions else { return 0 }
        return expectedImprovement >= Self.minimumImprovement ? bestWeight : 0
    }

    /// Error reduction of the blended estimate at the best weight, against the EWMA alone,
    /// on measured power only.
    var expectedImprovement: Double {
        guard yy > 0 else { return 0 }
        let w = bestWeight
        return 1 - (yy - 2 * w * sy + w * w * ss) / yy
    }

    /// Error reduction the corrections actually applied have achieved so far (log terms).
    var appliedImprovement: Double { yy > 0 ? 1 - appliedSquared / yy : 0 }

    /// Mean absolute error against measured power: the EWMA alone, and as applied.
    var baselineMAE: Double? { total > 0 ? baselineWatts / total : nil }
    var appliedMAE: Double? { total > 0 ? appliedWatts / total : nil }

    /// Error reduction of the model's own predictions, as made at the time (for tests).
    var modelImprovement: Double { yy > 0 ? 1 - modelSquared / yy : 0 }

    var isTraining: Bool { labels.count >= Self.roundSize }
    /// Settled labels waiting for training, and kept for replay.
    var waitingLabels: Int { labels.count }
    var replayCount: Int { replay.count }
    /// Seconds of discharge measured in the current stretch (not yet settled).
    var measuringSeconds: Double { clock }
    /// Adam steps taken in the current training round (for tests).
    var roundProgress: Int { updates }

    /// `factor` is the drain calibration the panel's estimate uses (real drain / SMC power).
    mutating func add(
        _ reading: PowerReading, gap: Double, valid: Bool, spread: Double?, factor: Double = 1, date: Date
    ) {
        // Spread backpropagation over subsequent samples, including while plugged in.
        trainOneBatch()
        if reading.connected == true {
            // The adapter reading and the interval leading up to it are excluded.
            settle(.adapter, at: date)
            lastCharge = nil
            return
        }
        guard valid, let watts = reading.battery, watts.isFinite, watts < 0, let charge = reading.charge,
            let capacity = reading.capacityWh, gap > 0, gap.isFinite
        else {
            // What was measured still counts; nothing is extrapolated across the gap.
            settle(.gap, at: date)
            return
        }
        if clock == 0, let previous = lastCharge, charge > previous + Self.chargeRise {
            // First sample after sleep, a gap or a restart, and the charge came back up: it
            // charged while the app wasn't looking (the adapter was never seen), so this is
            // a new discharge. Within continuous sampling a jump is the gauge, not a charge.
            endDischarge()
        }
        lastCharge = charge
        clock += gap
        energy -= watts * gap
        lastFactor = factor.isFinite && factor > 0 ? factor : 1
        if charge <= Self.reserve {
            settle(.reserve, at: date)
            return
        }
        rowSeconds += gap
        rowEnergy -= watts * gap
        let left = (charge - Self.reserve) * capacity
        lastLeftWh = left
        guard rowSeconds >= Self.step else { return }
        let rowWatts = rowEnergy / rowSeconds
        let (spanSeconds, spanJoules) = (rowSeconds, rowEnergy)
        let base = baseline.add(power: rowWatts, seconds: rowSeconds, leftWh: left)
        lastBase = base
        rowSeconds = 0
        rowEnergy = 0
        dischargeHasRows = true
        let features = Features.make(
            base: base, baseline: baseline, spread: spread, charge: charge,
            temperature: reading.temperature, elapsed: clock, date: date)
        rows.append(features.map(Float.init))
        let index = firstRow + rows.count - 1
        let served = network.predict(sequence(endingAt: index))
        let applied = weight * served
        let estimate = base * exp(applied)
        estimatedWatts = estimate
        estimatedBase = base
        pending.append(
            Pending(
                time: clock, energy: energy, base: base, row: index, served: served, weight: weight, applied: applied,
                date: date))
        trimPending()
        rowCount += 1
        lastRow = Row(
            date: date, model: id, discharge: discharge, stretch: stretch, seconds: spanSeconds, joules: spanJoules,
            factor: lastFactor, watts: rowWatts, charge: charge, leftWh: left, temperature: reading.temperature,
            spread: spread, base: base, served: served, weight: weight, estimate: estimate)
    }

    /// Settles the current stretch now (the Mac is going to sleep, or the app is quitting).
    mutating func interrupt(_ ending: Ending, at date: Date) { settle(ending, at: date) }

    /// The GRU's input for the row numbered `index`: the 60 rows up to it, zeros before the stretch began.
    private func sequence(endingAt index: Int) -> [[Double]] {
        let zeros = [Double](repeating: 0, count: Features.count)
        return (index - Self.sequenceLength + 1...index).map { k in
            k >= firstRow && k - firstRow < rows.count ? rows[k - firstRow].map(Double.init) : zeros
        }
    }

    private func packed(endingAt index: Int) -> [Float] {
        let zeros = [Float](repeating: 0, count: Features.count)
        return (index - Self.sequenceLength + 1...index).flatMap { k in
            k >= firstRow && k - firstRow < rows.count ? rows[k - firstRow] : zeros
        }
    }

    private mutating func trimPending() {
        guard pending.count > Self.pendingLimit else { return }
        pending.removeFirst(pending.count - Self.pendingLimit)
        // Keep the rows the oldest prediction still reads; drop the rest in chunks.
        let keepFrom = pending[0].row - Self.sequenceLength + 1
        if keepFrom - firstRow >= 256 {
            rows.removeFirst(keepFrom - firstRow)
            firstRow = keepFrom
        }
    }

    /// The training target for one prediction: mean SMC power from it until 5 %, from
    /// `joules` measured over `seconds`, then `leftWh` of real energy still above reserve,
    /// assumed to drain at the calibrated `endWatts × factor`. Also the measured share, the
    /// fraction of the time to 5 % that was measured (1 with nothing left).
    static func target(joules: Double, seconds: Double, leftWh: Double, endWatts: Double, factor: Double = 1)
        -> (watts: Double, share: Double)
    {
        guard leftWh > 0, endWatts > 0, factor > 0 else { return (joules / seconds, 1) }
        // In SMC terms the battery holds leftWh / factor more, drained in that over endWatts.
        let unseenJoules = leftWh * 3600 / factor
        let unseenSeconds = unseenJoules / endWatts
        return ((joules + unseenJoules) / (seconds + unseenSeconds), seconds / (seconds + unseenSeconds))
    }

    private mutating func settle(_ ending: Ending, at date: Date) {
        var made = 0
        var share = 0.0
        var longest = 0.0
        var settled: [Check] = []
        let leftWh = ending == .reserve ? 0 : lastLeftWh
        for example in pending {
            let duration = clock - example.time
            let joules = energy - example.energy
            guard duration > 0, joules > 0, ending == .reserve || duration >= Self.minimumMeasuredSeconds else { continue }
            let target = Self.target(joules: joules, seconds: duration, leftWh: leftWh, endWatts: lastBase, factor: lastFactor)
            guard learn(example, trainWatts: target.watts, measuredWatts: joules / duration, share: target.share)
            else { continue }
            made += 1
            share += target.share
            longest = max(longest, duration)
            settled.append(
                Check(
                    date: example.date, base: example.base, served: example.served, weight: example.weight,
                    actualWatts: joules / duration, measuredSeconds: duration, trainWatts: target.watts,
                    share: target.share))
        }
        if made > 0 {
            endings[ending.rawValue, default: 0] += 1
            if !sessionCounted {
                sessions += 1
                sessionCounted = true
            }
        }
        if !pending.isEmpty {
            settlementCount += 1
            lastSettlement = Settlement(
                date: date, model: id, discharge: discharge, stretch: stretch, factor: lastFactor, ending: ending,
                labels: made,
                measuredShare: made > 0 ? share / Double(made) : 0, measuredSeconds: longest, leftWh: leftWh,
                checks: settled)
        }
        endStretch()
        if ending.endsDischarge { endDischarge() }
    }

    /// The adapter, 5 % or an unseen charge: the next valid sample starts a new discharge.
    private mutating func endDischarge() {
        sessionCounted = false
        if dischargeHasRows {
            discharge += 1
            dischargeHasRows = false
        }
    }

    private mutating func endStretch() {
        if !rows.isEmpty { stretch += 1 }
        pending.removeAll()
        rows.removeAll()
        firstRow = 0
        clock = 0
        energy = 0
        rowSeconds = 0
        rowEnergy = 0
        lastLeftWh = 0
        lastBase = 0
        estimatedWatts = nil
        estimatedBase = nil
    }

    /// Other apps quit and the power level was measured again at `watts`, `ratio` times the
    /// old smoothed level: the short averages jump to the new level, and the long ones,
    /// this Mac's habits, drop by the same ratio but never below the new level (see
    /// `HorizonEWMA.lowerLongWindows`). The EWMA a settlement completes with is refreshed at
    /// once, not at the next row: plugging in within those 30 s must not use the old level.
    mutating func resetLevel(to watts: Double, ratio: Double) {
        baseline.setShortWindows(to: watts)
        baseline.lowerLongWindows(by: ratio, floor: watts)
        if lastBase > 0, lastLeftWh > 0, let refreshed = baseline.value(leftWh: lastLeftWh) { lastBase = refreshed }
        estimatedWatts = nil
        estimatedBase = nil
        rowSeconds = 0
        rowEnergy = 0
    }

    /// Scores one prediction against measured power and queues its training example.
    private mutating func learn(_ example: Pending, trainWatts: Double, measuredWatts: Double, share: Double) -> Bool {
        guard trainWatts.isFinite, trainWatts > 0, measuredWatts.isFinite, measuredWatts > 0, share > 0 else { return false }
        let y = log(measuredWatts / example.base)
        let k = (1 - Self.fading) * min(share, 1)
        func blend(_ sum: inout Double, _ value: Double) { sum = sum * (1 - k) + value * k }
        blend(&yy, y * y)
        blend(&sy, example.served * y)
        blend(&ss, example.served * example.served)
        blend(&modelSquared, (example.served - y) * (example.served - y))
        blend(&appliedSquared, (example.applied - y) * (example.applied - y))
        blend(&baselineWatts, abs(example.base - measuredWatts))
        blend(&appliedWatts, abs(example.base * exp(example.applied) - measuredWatts))
        blend(&total, 1)
        checks += 1
        evidence += share
        trainingDirty = true
        labels.append(
            Example(
                sequence: packed(endingAt: example.row), target: Float(log(trainWatts / example.base)),
                weight: Float(share)))
        if labels.count > Self.labelLimit { labels.removeFirst(labels.count - Self.labelLimit) }
        return true
    }

    private mutating func trainOneBatch() {
        guard isTraining else { return }
        let fresh = labels.prefix(Self.roundSize).shuffled()
        var batch = Array(fresh.prefix(replay.count >= 16 ? 16 : 32))
        if replay.count >= 16 {
            for index in (0..<replay.count).shuffled().prefix(16) { batch.append(replay[index]) }
        }
        var gradient = Array(repeating: 0.0, count: network.parameterCount)
        for example in batch {
            let scale = Double(example.weight) / Double(batch.count)
            let g = network.gradient(example.unpacked, target: Double(example.target))
            for i in gradient.indices { gradient[i] += g[i] * scale }
        }
        network.apply(gradient)
        updates += 1
        trainingDirty = true
        if updates == Self.stepsPerRound {
            replay.append(contentsOf: labels.prefix(Self.roundSize))
            if replay.count > Self.replayLimit { replay.removeFirst(replay.count - Self.replayLimit) }
            labels.removeFirst(Self.roundSize)
            updates = 0
        }
    }

    // MARK: Training data

    private static let trainingMagic: UInt32 = 0x4254_5231  // "BTR1"
    private static let headerCount = 11

    /// A training save failed: the next save writes the training data again (under a new
    /// number), so its labels aren't dropped at the next restart.
    mutating func trainingSaveFailed() { trainingDirty = true }

    /// Marks the training data about to be saved as the one this model pairs with.
    mutating func beginTrainingSave() {
        trainingGeneration += 1
        trainingDirty = false
    }

    /// Labels waiting for training and the replay buffer, as Float32 (about 3.4 KB each, at
    /// most about 27 MB), with how far the current training round got and which model and
    /// save it belongs to, for a file next to the saved model: a restart neither loses
    /// labels nor trains on them twice.
    func trainingData() -> Data {
        let header: [UInt32] = [
            Self.trainingMagic, UInt32(Self.version), UInt32(Features.count), UInt32(Self.sequenceLength),
            UInt32(labels.count), UInt32(replay.count), UInt32(updates),
            UInt32(truncatingIfNeeded: id), UInt32(truncatingIfNeeded: id >> 32),
            UInt32(truncatingIfNeeded: trainingGeneration), UInt32(truncatingIfNeeded: trainingGeneration >> 32)
        ]
        var data = Data()
        data.reserveCapacity(header.count * 4 + (labels.count + replay.count) * Self.exampleSize * 4)
        header.withUnsafeBytes { data.append(contentsOf: $0) }
        for example in labels + replay {
            let values = [example.target, example.weight] + example.sequence
            values.withUnsafeBytes { data.append(contentsOf: $0) }
        }
        return data
    }

    private static var exampleSize: Int { 2 + sequenceLength * Features.count }

    /// Restores saved training data; anything that doesn't fit this version, this model or
    /// its last save is ignored (the labels are lost, but never trained on twice).
    @discardableResult
    mutating func restoreTraining(_ data: Data) -> Bool {
        let headerBytes = Self.headerCount * 4
        guard data.count >= headerBytes else { return false }
        let header = data.withUnsafeBytes { raw in
            (0..<Self.headerCount).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) }
        }
        let owner = UInt64(header[7]) | UInt64(header[8]) << 32
        let generation = UInt64(header[9]) | UInt64(header[10]) << 32
        guard header[0] == Self.trainingMagic, header[1] == UInt32(Self.version), header[2] == UInt32(Features.count),
            header[3] == UInt32(Self.sequenceLength), owner == id, generation == trainingGeneration
        else { return false }
        let labelCount = Int(header[4])
        let replayCount = Int(header[5])
        let progress = Int(header[6])
        guard labelCount <= Self.labelLimit, replayCount <= Self.replayLimit,
            progress < Self.stepsPerRound, progress == 0 || labelCount >= Self.roundSize,
            data.count == headerBytes + (labelCount + replayCount) * Self.exampleSize * 4
        else { return false }
        var values = [Float](repeating: 0, count: (labelCount + replayCount) * Self.exampleSize)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0, from: headerBytes..<data.count) }
        guard values.allSatisfy(\.isFinite) else { return false }
        let examples = stride(from: 0, to: values.count, by: Self.exampleSize).map { start in
            Example(
                sequence: Array(values[start + 2..<start + Self.exampleSize]), target: values[start],
                weight: min(max(values[start + 1], 0), 1))
        }
        labels = Array(examples.prefix(labelCount))
        replay = Array(examples.suffix(replayCount))
        updates = progress
        trainingDirty = false
        return true
    }

    // MARK: Saving

    private enum CodingKeys: String, CodingKey {
        case version, network, checks, evidence, sessions, endings, sessionCounted, yy, sy, ss, modelSquared
        case appliedSquared, baselineWatts, appliedWatts, total, baseline
        case lastCharge, discharge, stretch, dischargeHasRows, id, trainingGeneration
    }

    struct Incompatible: Error {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard try c.decode(Int.self, forKey: .version) == Self.version else { throw Incompatible() }
        network = try c.decode(GRUNetwork.self, forKey: .network)
        checks = try c.decode(Int.self, forKey: .checks)
        evidence = try c.decode(Double.self, forKey: .evidence)
        sessions = try c.decode(Int.self, forKey: .sessions)
        endings = try c.decode([String: Int].self, forKey: .endings)
        sessionCounted = try c.decode(Bool.self, forKey: .sessionCounted)
        yy = try c.decode(Double.self, forKey: .yy)
        sy = try c.decode(Double.self, forKey: .sy)
        ss = try c.decode(Double.self, forKey: .ss)
        modelSquared = try c.decode(Double.self, forKey: .modelSquared)
        appliedSquared = try c.decode(Double.self, forKey: .appliedSquared)
        baselineWatts = try c.decode(Double.self, forKey: .baselineWatts)
        appliedWatts = try c.decode(Double.self, forKey: .appliedWatts)
        total = try c.decode(Double.self, forKey: .total)
        baseline = try c.decode(HorizonEWMA.self, forKey: .baseline)
        lastCharge = try c.decodeIfPresent(Double.self, forKey: .lastCharge)
        discharge = try c.decode(Int.self, forKey: .discharge)
        stretch = try c.decode(Int.self, forKey: .stretch)
        dischargeHasRows = try c.decode(Bool.self, forKey: .dischargeHasRows)
        id = try c.decode(UInt64.self, forKey: .id)
        trainingGeneration = try c.decode(UInt64.self, forKey: .trainingGeneration)
        let sums = [yy, sy, ss, modelSquared, appliedSquared, baselineWatts, appliedWatts, total, evidence]
        guard network.inputs == Features.count, network.hidden == Self.hidden, checks >= 0, sessions >= 0,
            evidence >= 0, evidence <= Double(checks) + 1e-6,
            endings.allSatisfy({ Ending(rawValue: $0.key) != nil && $0.value >= 0 }),
            sums.allSatisfy(\.isFinite), yy >= 0, ss >= 0, total >= 0, baseline.valid, discharge >= 1, stretch >= 1,
            lastCharge.map({ (0...1.5).contains($0) }) ?? true
        else { throw Incompatible() }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.version, forKey: .version)
        try c.encode(network, forKey: .network)
        try c.encode(checks, forKey: .checks)
        try c.encode(evidence, forKey: .evidence)
        try c.encode(sessions, forKey: .sessions)
        try c.encode(endings, forKey: .endings)
        try c.encode(sessionCounted, forKey: .sessionCounted)
        try c.encode(yy, forKey: .yy)
        try c.encode(sy, forKey: .sy)
        try c.encode(ss, forKey: .ss)
        try c.encode(modelSquared, forKey: .modelSquared)
        try c.encode(appliedSquared, forKey: .appliedSquared)
        try c.encode(baselineWatts, forKey: .baselineWatts)
        try c.encode(appliedWatts, forKey: .appliedWatts)
        try c.encode(total, forKey: .total)
        try c.encode(baseline, forKey: .baseline)
        try c.encodeIfPresent(lastCharge, forKey: .lastCharge)
        try c.encode(discharge, forKey: .discharge)
        try c.encode(stretch, forKey: .stretch)
        try c.encode(dischargeHasRows, forKey: .dischargeHasRows)
        try c.encode(id, forKey: .id)
        try c.encode(trainingGeneration, forKey: .trainingGeneration)
    }
}

/// Horizon-matched EWMA (Stage 2's "c5"): a bank of bias-corrected exponentially weighted
/// moving averages of discharge power (5 to 720 minutes, over discharge time only, kept
/// across sessions). Each row it reads the bank at a time constant of twice the expected
/// time left to 5 %, interpolating between neighbouring averages in log space: a long
/// average while a long discharge lies ahead, a short one near the end.
nonisolated struct HorizonEWMA: Codable {
    static let windows: [Double] = [5, 10, 20, 30, 60, 120, 180, 240, 360, 480, 720]
    private var sums = Array(repeating: 0.0, count: windows.count)
    private var weights = Array(repeating: 0.0, count: windows.count)
    private var energy = 0.0
    private(set) var seconds = 0.0

    var valid: Bool {
        sums.count == Self.windows.count && weights.count == sums.count
            && seconds.isFinite && seconds >= 0 && energy.isFinite && energy >= 0
            && sums.allSatisfy { $0.isFinite && $0 >= 0 } && weights.allSatisfy { (0...1).contains($0) }
    }

    /// A heavy app quit: lowers each average longer than 30 minutes by `ratio` (0.2...1),
    /// but never below `floor`, the level measured after the quit, and never raises one.
    /// The ratio compares the 10-minute level before and after, so a long average that had
    /// barely felt the app would otherwise be cut far below what the Mac now draws, and
    /// again at every quit.
    mutating func lowerLongWindows(by ratio: Double, floor: Double) {
        guard ratio.isFinite, floor.isFinite, floor > 0 else { return }
        let factor = min(max(ratio, 0.2), 1)
        for (i, minutes) in Self.windows.enumerated() where minutes > 30 && weights[i] > 0 {
            sums[i] = min(sums[i], max(sums[i] * factor, floor * weights[i]))
        }
    }

    /// Puts the averages of 30 minutes and less at `watts` (measured after apps quit).
    mutating func setShortWindows(to watts: Double) {
        guard watts.isFinite, watts > 0 else { return }
        for (i, minutes) in Self.windows.enumerated() where minutes <= 30 && weights[i] > 0 {
            sums[i] = watts * weights[i]
        }
    }

    func mean(_ index: Int) -> Double { sums[index] / weights[index] }
    var historical: Double { energy / seconds }

    mutating func add(power: Double, seconds dt: Double, leftWh: Double) -> Double {
        seconds += dt
        energy += power * dt
        for (i, minutes) in Self.windows.enumerated() {
            let keep = exp(-dt / (60 * minutes))
            sums[i] = sums[i] * keep + power * (1 - keep)
            weights[i] = weights[i] * keep + (1 - keep)
        }
        return value(leftWh: leftWh) ?? power
    }

    /// The average read at twice the expected time left; nil before any data.
    func value(leftWh: Double) -> Double? {
        guard weights.allSatisfy({ $0 > 0 }), leftWh.isFinite else { return nil }
        // Twice the remaining minutes estimated using the 240-minute average.
        let tau = min(720, max(5, 120 * leftWh / mean(7)))
        let hi = Self.windows.firstIndex { $0 >= tau } ?? Self.windows.count - 1
        guard hi > 0 else { return mean(0) }
        let lo = hi - 1
        let fraction = log(tau / Self.windows[lo]) / log(Self.windows[hi] / Self.windows[lo])
        return exp(log(mean(lo)) * (1 - fraction) + log(mean(hi)) * fraction)
    }
}

nonisolated enum Features {
    static let count = 14

    static func make(
        base: Double, baseline: HorizonEWMA, spread: Double?, charge: Double, temperature: Double?,
        elapsed: Double, date: Date
    ) -> [Double] {
        func ratio(_ value: Double) -> Double { min(max(log(value / base), -1.5), 1.5) }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        let angle = (Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60) / 24 * 2 * .pi
        // 5, 10, 30, 60, 240 and 720 minutes, in the same order as Stage 2.
        return [0, 1, 3, 4, 7, 10].map { ratio(baseline.mean($0)) } + [
            ratio(baseline.historical), log(base) / 3, min(spread ?? 0, 2), charge * 2 - 1,
            temperature.map { min(max(($0 - 30) / 10, -2), 2) } ?? 0,
            min(elapsed / 3600, 1), sin(angle), cos(angle)
        ]
    }
}

/// A single-layer GRU (PyTorch's equations) with a tanh head squashed to ±1, trained
/// with backpropagation through time and Adam. Written out by hand: 1,553 weights for
/// 14 inputs and 16 hidden units.
///
///     r = σ(W_ir x + b_ir + W_hr h + b_hr)
///     z = σ(W_iz x + b_iz + W_hz h + b_hz)
///     n = tanh(W_in x + b_in + r ⊙ (W_hn h + b_hn))
///     h' = (1 − z) ⊙ n + z ⊙ h
///     y = tanh(w · h_T + b)
nonisolated struct GRUNetwork: Codable {
    let inputs: Int
    let hidden: Int
    /// All weights in one array; `Layout` gives the offsets.
    private(set) var weights: [Double]
    private var adamM: [Double]
    private var adamV: [Double]
    private var adamStep = 0
    static let learningRate = 0.001
    static let outputLimit = 1.0
    /// Errors beyond this count linearly (Huber loss), so one odd window can't swing it.
    static let huberDelta = 0.3

    private struct Layout {
        let inputs: Int
        let hidden: Int
        var gates: Int { 3 * hidden }
        // Gate order r, z, n, as in PyTorch.
        var inputWeights: Int { 0 }
        var hiddenWeights: Int { gates * inputs }
        var inputBias: Int { hiddenWeights + gates * hidden }
        var hiddenBias: Int { inputBias + gates }
        var head: Int { hiddenBias + gates }
        var headBias: Int { head + hidden }
        var count: Int { headBias + 1 }
    }

    private var layout: Layout { Layout(inputs: inputs, hidden: hidden) }

    init(inputs: Int, hidden: Int) {
        self.inputs = inputs
        self.hidden = hidden
        let layout = Layout(inputs: inputs, hidden: hidden)
        // PyTorch's default: uniform ±1/√hidden; fixed seed so runs are reproducible.
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        let bound = 1 / Double(hidden).squareRoot()
        weights = (0..<layout.count).map { _ in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Double(seed >> 11) / Double(1 << 53) * 2 - 1) * bound
        }
        // The head starts at zero: an untrained network changes nothing.
        for i in layout.head...layout.headBias { weights[i] = 0 }
        adamM = Array(repeating: 0, count: layout.count)
        adamV = Array(repeating: 0, count: layout.count)
    }

    var parameterCount: Int { weights.count }

    private enum CodingKeys: String, CodingKey { case inputs, hidden, weights, adamM, adamV, adamStep }

    /// Rejects a saved network whose shape or numbers don't fit, rather than crashing later.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputs = try c.decode(Int.self, forKey: .inputs)
        hidden = try c.decode(Int.self, forKey: .hidden)
        weights = try c.decode([Double].self, forKey: .weights)
        adamM = try c.decode([Double].self, forKey: .adamM)
        adamV = try c.decode([Double].self, forKey: .adamV)
        adamStep = try c.decode(Int.self, forKey: .adamStep)
        guard inputs > 0, hidden > 0, weights.count == Layout(inputs: inputs, hidden: hidden).count,
            adamM.count == weights.count, adamV.count == weights.count, adamStep >= 0,
            weights.allSatisfy(\.isFinite), adamM.allSatisfy(\.isFinite), adamV.allSatisfy({ $0.isFinite && $0 >= 0 })
        else { throw LearnedPower.Incompatible() }
    }

    /// Values kept from the forward pass for backpropagation.
    private struct Step {
        let x: [Double]
        let previous: [Double]
        let r: [Double]
        let z: [Double]
        let n: [Double]
        /// W_hn h + b_hn, before the reset gate.
        let hiddenCandidate: [Double]
    }

    private func forward(_ sequence: [[Double]]) -> (steps: [Step], output: Double, preOutput: Double) {
        let l = layout
        let units = hidden
        var h = [Double](repeating: 0, count: units)
        var steps: [Step] = []
        steps.reserveCapacity(sequence.count)
        for x in sequence {
            var gi = [Double](repeating: 0, count: 3 * units)
            var gh = [Double](repeating: 0, count: 3 * units)
            for g in 0..<(3 * units) {
                var a = weights[l.inputBias + g]
                let wi = l.inputWeights + g * inputs
                for i in 0..<inputs { a += weights[wi + i] * x[i] }
                gi[g] = a
                var b = weights[l.hiddenBias + g]
                let wh = l.hiddenWeights + g * units
                for j in 0..<units { b += weights[wh + j] * h[j] }
                gh[g] = b
            }
            var r = [Double](repeating: 0, count: units)
            var z = r
            var n = r
            var next = r
            for j in 0..<units {
                r[j] = 1 / (1 + exp(-(gi[j] + gh[j])))
                z[j] = 1 / (1 + exp(-(gi[units + j] + gh[units + j])))
                n[j] = tanh(gi[2 * units + j] + r[j] * gh[2 * units + j])
                next[j] = (1 - z[j]) * n[j] + z[j] * h[j]
            }
            steps.append(Step(x: x, previous: h, r: r, z: z, n: n, hiddenCandidate: Array(gh[(2 * units)...])))
            h = next
        }
        var pre = weights[l.headBias]
        for j in 0..<units { pre += weights[l.head + j] * h[j] }
        return (steps, Self.outputLimit * tanh(pre), pre)
    }

    /// Predicted residual ln(actual / EWMA) for this history, within ±1.
    func predict(_ sequence: [[Double]]) -> Double {
        sequence.isEmpty ? 0 : forward(sequence).output
    }

    /// Gradient of the Huber loss against every weight (backpropagation through time).
    func gradient(_ sequence: [[Double]], target: Double) -> [Double] {
        let l = layout
        let units = hidden
        var grad = [Double](repeating: 0, count: l.count)
        guard !sequence.isEmpty else { return grad }
        let (steps, output, pre) = forward(sequence)
        let error = min(max(output - target, -Self.huberDelta), Self.huberDelta)
        let squashed = tanh(pre)
        let dPre = error * Self.outputLimit * (1 - squashed * squashed)
        let last = steps[steps.count - 1]
        var dh = [Double](repeating: 0, count: units)
        for j in 0..<units {
            let hT = (1 - last.z[j]) * last.n[j] + last.z[j] * last.previous[j]
            grad[l.head + j] = dPre * hT
            dh[j] = dPre * weights[l.head + j]
        }
        grad[l.headBias] = dPre
        for step in steps.reversed() {
            var dGate = [Double](repeating: 0, count: 3 * units)  // pre-activation grads r, z, n
            var dCandidate = [Double](repeating: 0, count: units)  // grad of W_hn h + b_hn
            var dPrevious = [Double](repeating: 0, count: units)
            for j in 0..<units {
                let dn = dh[j] * (1 - step.z[j])
                let dz = dh[j] * (step.previous[j] - step.n[j])
                dPrevious[j] = dh[j] * step.z[j]
                let dnPre = dn * (1 - step.n[j] * step.n[j])
                let dr = dnPre * step.hiddenCandidate[j]
                dCandidate[j] = dnPre * step.r[j]
                dGate[j] = dr * step.r[j] * (1 - step.r[j])
                dGate[units + j] = dz * step.z[j] * (1 - step.z[j])
                dGate[2 * units + j] = dnPre
            }
            for g in 0..<(3 * units) {
                let dInput = dGate[g]
                let dHidden = g < 2 * units ? dGate[g] : dCandidate[g - 2 * units]
                grad[l.inputBias + g] += dInput
                grad[l.hiddenBias + g] += dHidden
                let wi = l.inputWeights + g * inputs
                for i in 0..<inputs { grad[wi + i] += dInput * step.x[i] }
                let wh = l.hiddenWeights + g * units
                for k in 0..<units {
                    grad[wh + k] += dHidden * step.previous[k]
                    dPrevious[k] += weights[wh + k] * dHidden
                }
            }
            dh = dPrevious
        }
        return grad
    }

    /// The Huber loss itself (for checking the gradient).
    func loss(_ sequence: [[Double]], target: Double) -> Double {
        let e = abs(predict(sequence) - target)
        return e <= Self.huberDelta ? 0.5 * e * e : Self.huberDelta * (e - 0.5 * Self.huberDelta)
    }

    /// One Adam step on this example.
    mutating func train(_ sequence: [[Double]], target: Double) {
        apply(gradient(sequence, target: target))
    }

    mutating func apply(_ grad: [Double]) {
        adamStep += 1
        let (beta1, beta2, epsilon) = (0.9, 0.999, 1e-8)
        let correction1 = 1 - pow(beta1, Double(adamStep))
        let correction2 = 1 - pow(beta2, Double(adamStep))
        for i in weights.indices {
            adamM[i] = beta1 * adamM[i] + (1 - beta1) * grad[i]
            adamV[i] = beta2 * adamV[i] + (1 - beta2) * grad[i] * grad[i]
            weights[i] -= Self.learningRate * (adamM[i] / correction1) / ((adamV[i] / correction2).squareRoot() + epsilon)
        }
    }

    /// For tests: a copy with one weight nudged.
    func nudged(_ index: Int, by delta: Double) -> Self {
        var copy = self
        copy.weights[index] += delta
        return copy
    }
}
