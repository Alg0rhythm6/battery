/// Decides when a slower consumer (menu bar, panel, app list) takes a reading from the
/// faster sampling timer. It keeps a planned next time and advances it by the period,
/// so with 2 s ticks a 5 s period alternates 4 s and 6 s and averages exactly 5 s,
/// instead of always rounding down to 4 s.
///
/// Uses a monotonic clock: setting the system clock back doesn't stall updates.
nonisolated struct Cadence {
    typealias Instant = ContinuousClock.Instant

    private var next: Instant?

    /// True when `period` has come due at `now`; then plans the next time.
    /// A tick up to `slack` early still counts, so timer jitter doesn't skip a beat.
    mutating func isDue(at now: Instant, every period: Duration, slack: Duration = .milliseconds(100)) -> Bool {
        guard let planned = next else {
            next = now + period
            return true
        }
        guard now >= planned - slack else { return false }
        // Stay on the planned grid; after sleep (far behind), restart from now.
        let advanced = planned + period
        next = advanced > now ? advanced : now + period
        return true
    }

    /// Makes the next call due right away (e.g. when the panel opens).
    mutating func reset() { next = nil }

    /// Plans the next time `period` from `now`, without firing (e.g. when the panel closes
    /// and a longer period takes over).
    mutating func schedule(from now: Instant, after period: Duration) { next = now + period }
}
