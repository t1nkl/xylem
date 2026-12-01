//
//  UsageBackgroundRefresh.swift
//  Xylem
//
//  Brings the saved usage numbers up to date about once a day while Xylem
//  runs, without the dashboard: the same incremental scan, so the history
//  (UsageHistory.swift) catches every transcript before Claude Code deletes
//  it even if Usage is never opened, and the dashboard opens on numbers at
//  most a day old.
//
//  Scheduled with NSBackgroundActivityScheduler at background priority: the
//  system picks the moment (power, thermal state, load), runs it on the
//  efficiency cores where there are any, and throttles its disk reads. It
//  wakes about once an hour; unless the last scan (the saved numbers' file
//  date, a single stat) is a day old, it ends there. A scan that is due
//  reads only what was appended since the last one. Settings → Updates &
//  Privacy → "Refresh usage in the background" turns it off.
//

import Foundation

nonisolated final class UsageBackgroundRefresh: @unchecked Sendable {
    /// How old the saved numbers may get.
    static let maximumAge: TimeInterval = 24 * 60 * 60
    /// How often the system is asked to wake us to check.
    static let checkInterval: TimeInterval = 60 * 60

    private let scheduler: NSBackgroundActivityScheduler
    private let aggregator: UsageAggregating
    private let cache: UsageCacheStoring
    private let isEnabled: @Sendable () -> Bool

    init(
        identifier: String,
        aggregator: UsageAggregating = UsageAggregator(),
        cache: UsageCacheStoring = UsageCache(),
        isEnabled: @escaping @Sendable () -> Bool
    ) {
        self.scheduler = NSBackgroundActivityScheduler(identifier: identifier)
        self.aggregator = aggregator
        self.cache = cache
        self.isEnabled = isEnabled
    }

    /// The saved numbers are a day old, or there are none. A date in the
    /// future (the clock was set back) counts as due, else nothing would run
    /// until the clock caught up.
    static func isDue(lastScan: Date?, now: Date) -> Bool {
        guard let lastScan else { return true }
        let age = now.timeIntervalSince(lastScan)
        return age < 0 || age >= maximumAge
    }

    func start() {
        scheduler.repeats = true
        scheduler.interval = Self.checkInterval
        scheduler.tolerance = Self.checkInterval / 2
        scheduler.qualityOfService = .background
        scheduler.schedule { [self] completion in
            guard isEnabled(), Self.isDue(lastScan: cache.lastSavedAt(), now: Date()) else {
                completion(.finished)
                return
            }
            if scheduler.shouldDefer {
                completion(.deferred)
                return
            }
            let aggregator = UncheckedSendable(aggregator)
            let cache = UncheckedSendable(cache)
            let done = UncheckedSendable(completion)
            Task.detached(priority: .background) {
                _ = await UsageDashboardViewModel.scanAndSave(aggregator: aggregator, cache: cache)
                done.value(.finished)
            }
        }
    }
}
