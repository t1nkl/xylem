//
//  UsageHistoryTests.swift
//  XylemTests
//
//  Transcripts Claude Code deletes keep counting from the history; a file
//  seen on disk again is counted once; an unreadable history is never
//  overwritten; the daily background refresh's "is it due" rule. Every
//  file lives in its own temp folder.
//

import Testing
import Foundation

struct UsageHistoryTests {

    /// A temp folder with `projects/-tmp-proj/` and the cache inside it;
    /// the history lands beside the cache (`cache.json.history`).
    private struct Tree {
        let root: URL
        var projects: URL { root.appending(path: "projects", directoryHint: .isDirectory) }
        var folder: URL { projects.appending(path: "-tmp-proj", directoryHint: .isDirectory) }
        var cache: UsageFileCache { UsageFileCache(cacheURL: root.appending(path: "cache.json")) }
        var aggregator: UsageAggregator { UsageAggregator(projectsDirectory: projects, fileCache: cache) }

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appending(path: "xylem-usage-history-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(
                at: root.appending(path: "projects/-tmp-proj", directoryHint: .isDirectory),
                withIntermediateDirectories: true
            )
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        @discardableResult
        func write(_ name: String, id: String, input: Int, output: Int, day: String = "2026-10-01") throws -> URL {
            let file = folder.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let line = #"{"type":"assistant","timestamp":"\#(day)T10:00:00.000Z","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}}"#
            try Data((line + "\n").utf8).write(to: file)
            return file
        }
    }

    // MARK: - Codec

    @Test func historyRoundTripsCompressed() throws {
        var bucket = UsageBucket(key: .init(day: Date(timeIntervalSince1970: 1_790_000_000),
                                            model: "claude-opus-5-5", isFast: false, isLongPrompt: false))
        bucket.add(MessageTokenUsage(input: 10, output: 2, cacheWrite5m: 3, cacheWrite1h: 4, cacheRead: 5))
        let record = UsageRecord(path: "/p/s.jsonl", sessionID: "s", projectPath: "/proj",
                                 model: "claude-opus-5-5", firstDate: Date(timeIntervalSince1970: 1_790_000_123.456),
                                 buckets: [bucket])
        let records = Dictionary(uniqueKeysWithValues: (0..<200).map { i in
            let r = UsageRecord(path: "/p/\(i).jsonl", sessionID: "\(i)", projectPath: record.projectPath,
                                model: record.model, firstDate: record.firstDate, buckets: record.buckets)
            return (UsageRecord.historyKey(forPath: r.path), r)
        })
        let data = try UsageHistoryCodec.encode(records)
        #expect(UsageHistoryCodec.decode(data) == records)
        // Compressed: far smaller than the JSON it holds.
        let json = try JSONEncoder().encode(Array(records.values))
        #expect(data.count * 5 < json.count)
    }

    @Test func damagedOrNewerHistoryIsUnavailable() throws {
        let tree = try Tree()
        defer { tree.remove() }
        #expect(UsageHistoryCodec.load(from: tree.cache.historyURL) == .loaded([:]))
        try Data("not lzfse".utf8).write(to: tree.cache.historyURL)
        #expect(UsageHistoryCodec.load(from: tree.cache.historyURL) == .unavailable)
        let newer = try (Data(#"{"version":99,"records":[]}"#.utf8) as NSData).compressed(using: .lzfse) as Data
        try newer.write(to: tree.cache.historyURL)
        #expect(UsageHistoryCodec.load(from: tree.cache.historyURL) == .unavailable)
    }

    // MARK: - Through the aggregator

    /// A deleted transcript (Claude Code's cleanup) keeps counting: same
    /// totals, session, project, model and day; it leaves the file cache.
    @Test func deletedTranscriptKeepsCounting() async throws {
        let tree = try Tree()
        defer { tree.remove() }
        let old = try tree.write("old.jsonl", id: "a", input: 1_000, output: 10)
        try tree.write("new.jsonl", id: "b", input: 500, output: 5, day: "2026-11-30")
        let before = await tree.aggregator.aggregate(in: .allTime)
        #expect(before.totals.totalTokens == 1_515)

        try FileManager.default.removeItem(at: old)
        let after = await tree.aggregator.aggregate(in: .allTime)
        #expect(after == before)
        #expect(tree.cache.load().count == 1)
        guard case let .loaded(history) = tree.cache.loadHistory() else { Issue.record("history unreadable"); return }
        #expect(history.count == 1)
        #expect(history.values.first?.sessionID == "old")
        // Later scans don't add it again, and give exactly the same dataset
        // (records summed in a fixed order: history comes from a dictionary).
        for _ in 0..<10 {
            #expect(await tree.aggregator.aggregate(in: .allTime) == before)
        }
    }

    /// The same path on disk again counts from the file, once, and leaves
    /// the history.
    @Test func transcriptBackOnDiskCountsOnce() async throws {
        let tree = try Tree()
        defer { tree.remove() }
        let file = try tree.write("s.jsonl", id: "a", input: 1_000, output: 10)
        _ = await tree.aggregator.aggregate(in: .allTime)
        let moved = tree.root.appending(path: "s.jsonl.away")
        try FileManager.default.moveItem(at: file, to: moved)
        #expect((await tree.aggregator.aggregate(in: .allTime)).totals.totalTokens == 1_010)

        try FileManager.default.moveItem(at: moved, to: file)
        #expect((await tree.aggregator.aggregate(in: .allTime)).totals.totalTokens == 1_010)
        #expect(tree.cache.loadHistory() == .loaded([:]))
    }

    /// The projects folder moved (a symlinked `~/.claude`, another
    /// CLAUDE_CONFIG_DIR with the same files): the old paths are gone, the
    /// same transcripts are on disk under new ones. Counted once.
    @Test func movedProjectsFolderCountsOnce() async throws {
        let tree = try Tree()
        defer { tree.remove() }
        try tree.write("s.jsonl", id: "a", input: 1_000, output: 10)
        try tree.write("s/subagents/agent-x.jsonl", id: "b", input: 200, output: 2)
        let before = await tree.aggregator.aggregate(in: .allTime)
        let elsewhere = tree.root.appending(path: "moved-projects", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: tree.projects, to: elsewhere)
        let moved = UsageAggregator(projectsDirectory: elsewhere, fileCache: tree.cache)
        #expect(await moved.aggregate(in: .allTime) == before)
        #expect(await moved.aggregate(in: .allTime) == before)
        #expect(tree.cache.loadHistory() == .loaded([:]))
    }

    /// A history that can't be written: the deleted file keeps counting
    /// from the file cache, and the cache (read positions) is still saved.
    @Test func failedHistorySaveKeepsTheCacheGoing() async throws {
        let tree = try Tree()
        defer { tree.remove() }
        let gone = try tree.write("gone.jsonl", id: "a", input: 1_000, output: 10)
        let kept = try tree.write("kept.jsonl", id: "b", input: 100, output: 1)
        let failing = FailingHistoryCache(base: tree.cache)
        let aggregator = UsageAggregator(projectsDirectory: tree.projects, fileCache: failing)
        _ = await aggregator.aggregate(in: .allTime)

        try FileManager.default.removeItem(at: gone)
        let handle = try FileHandle(forWritingTo: kept)
        try handle.seekToEnd()
        let line = #"{"type":"assistant","timestamp":"2026-10-01T10:00:00.000Z","message":{"id":"c","model":"claude-opus-5-5","usage":{"input_tokens":50,"output_tokens":0}}}"#
        try handle.write(contentsOf: Data((line + "\n").utf8))
        try handle.close()

        #expect((await aggregator.aggregate(in: .allTime)).totals.totalTokens == 1_161)
        let cached = tree.cache.load()
        #expect(cached.count == 2)
        // The appended line's position was saved despite the failure.
        let keptEntry = try #require(cached.values.first { $0.path.hasSuffix("kept.jsonl") })
        #expect(keptEntry.parsedBytes == (try FileManager.default.attributesOfItem(atPath: kept.path)[.size] as? UInt64))
    }

    nonisolated final class FailingHistoryCache: UsageFileCaching {
        let base: UsageFileCache
        init(base: UsageFileCache) { self.base = base }
        func load() -> [String: FileUsageAggregate] { base.load() }
        func save(_ entries: [String: FileUsageAggregate]) throws { try base.save(entries) }
        func loadHistory() -> UsageHistoryLoad { base.loadHistory() }
        func saveHistory(_ records: [String: UsageRecord]) throws { throw CocoaError(.fileWriteNoPermission) }
    }

    /// An older history format is still read (history can't be rebuilt).
    @Test func olderHistoryVersionIsRead() throws {
        let json = Data(#"{"version":0,"records":[{"path":"/x/p/s.jsonl","sessionID":"s","projectPath":"/p","model":"m","buckets":[]}]}"#.utf8)
        let data = try (json as NSData).compressed(using: .lzfse) as Data
        #expect(UsageHistoryCodec.decode(data)?["p/s.jsonl"]?.sessionID == "s")
    }

    @Test func historyKeyIsThePlaceInsideTheProjectsFolder() {
        #expect(UsageRecord.historyKey(forPath: "/a/b/.claude/projects/-p/s.jsonl") == "-p/s.jsonl")
        #expect(UsageRecord.historyKey(forPath: "/other/projects/-p/s/subagents/agent-x.jsonl") == "-p/s/subagents/agent-x.jsonl")
    }

    /// A deleted subagent transcript still counts under its parent session
    /// and as subagent spend.
    @Test func deletedSubagentStaysASubagent() async throws {
        let tree = try Tree()
        defer { tree.remove() }
        try tree.write("s.jsonl", id: "a", input: 100, output: 1)
        let agent = try tree.write("s/subagents/agent-x.jsonl", id: "b", input: 200, output: 2)
        let before = await tree.aggregator.aggregate(in: .allTime)
        #expect(before.totals.sessionCount == 1)
        #expect(before.totals.subagentCostUSD > 0)

        try FileManager.default.removeItem(at: agent)
        #expect(await tree.aggregator.aggregate(in: .allTime) == before)
    }

    /// An unreadable history is left alone: the deleted transcript stays in
    /// the file cache and keeps counting from there.
    @Test func unreadableHistoryIsNeverOverwritten() async throws {
        let tree = try Tree()
        defer { tree.remove() }
        let file = try tree.write("s.jsonl", id: "a", input: 1_000, output: 10)
        _ = await tree.aggregator.aggregate(in: .allTime)
        let garbage = Data("written by a newer Xylem".utf8)
        try garbage.write(to: tree.cache.historyURL)

        try FileManager.default.removeItem(at: file)
        #expect((await tree.aggregator.aggregate(in: .allTime)).totals.totalTokens == 1_010)
        #expect(try Data(contentsOf: tree.cache.historyURL) == garbage)
        #expect(tree.cache.load().count == 1)
    }

    /// Without a projects folder at all the history still counts.
    @Test func historyCountsWithoutProjectsFolder() async throws {
        let tree = try Tree()
        defer { tree.remove() }
        try tree.write("s.jsonl", id: "a", input: 1_000, output: 10)
        _ = await tree.aggregator.aggregate(in: .allTime)
        try FileManager.default.removeItem(at: tree.folder)
        _ = await tree.aggregator.aggregate(in: .allTime)   // moves it
        try FileManager.default.removeItem(at: tree.projects)
        #expect((await tree.aggregator.aggregate(in: .allTime)).totals.totalTokens == 1_010)
    }

    /// Range cutoffs apply to history like to live files.
    @Test func historyHonoursDateRanges() async throws {
        let tree = try Tree()
        defer { tree.remove() }
        let file = try tree.write("s.jsonl", id: "a", input: 1_000, output: 10, day: "2026-01-01")
        _ = await tree.aggregator.aggregate(in: .allTime)
        try FileManager.default.removeItem(at: file)
        let all = await tree.aggregator.aggregateAll()
        #expect(all[.allTime]?.totals.totalTokens == 1_010)
        #expect(all[.last7]?.totals.totalTokens == 0)
    }

    // MARK: - One scan at a time

    /// Operations asked for while one runs wait for it; none overlap.
    @Test func scanGateRunsOneAtATime() async {
        let gate = UsageScanGate()
        let log = ScanLog()
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<5 {
                group.addTask {
                    _ = await gate.run {
                        await log.begin(i)
                        try? await Task.sleep(for: .milliseconds(20))
                        await log.end(i)
                        return i
                    }
                }
            }
        }
        let events = await log.events
        #expect(events.count == 10)
        // Every begin is followed by its own end: no operation starts
        // before the previous one ended.
        var ran = Set<Int>()
        for index in stride(from: 0, to: events.count, by: 2) {
            let id = events[index].dropFirst("begin ".count)
            #expect(events[index].hasPrefix("begin "))
            #expect(events[index + 1] == "end \(id)")
            if let number = Int(id) { ran.insert(number) }
        }
        #expect(ran == Set(0..<5))
    }

    actor ScanLog {
        var events: [String] = []
        func begin(_ i: Int) { events.append("begin \(i)") }
        func end(_ i: Int) { events.append("end \(i)") }
    }

    // MARK: - Background refresh

    @Test func backgroundRefreshIsDueAfterADay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(UsageBackgroundRefresh.isDue(lastScan: nil, now: now))
        #expect(!UsageBackgroundRefresh.isDue(lastScan: now.addingTimeInterval(-3_600), now: now))
        #expect(!UsageBackgroundRefresh.isDue(lastScan: now.addingTimeInterval(-86_399), now: now))
        #expect(UsageBackgroundRefresh.isDue(lastScan: now.addingTimeInterval(-86_400), now: now))
        // The clock was set back: don't wait for it to catch up.
        #expect(UsageBackgroundRefresh.isDue(lastScan: now.addingTimeInterval(3_600), now: now))
    }

    @Test func lastSavedAtFollowsTheSavedFile() throws {
        let tree = try Tree()
        defer { tree.remove() }
        let cache = UsageCache(cacheURL: tree.root.appending(path: "usage-cache.json"))
        #expect(cache.lastSavedAt() == nil)
        try cache.saveAll([])
        let saved = try #require(cache.lastSavedAt())
        #expect(abs(saved.timeIntervalSinceNow) < 60)
    }
}
