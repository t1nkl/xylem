//
//  UsageHistory.swift
//  Xylem
//
//  Usage of transcripts that are gone from disk. Claude Code deletes
//  transcripts older than `cleanupPeriodDays` (30 by default), so without
//  this "All Time" would only ever cover the last month. When a file that
//  UsageFileCache knew disappears, its `UsageRecord` - token counts per
//  day and pricing class, the session, the project and the model, nothing
//  about where reading stopped - moves here and keeps counting.
//
//  Kept small: LZFSE-compressed JSON, roughly 40 KB per month of heavy use
//  (709 transcripts). Written only when a transcript disappears or comes
//  back.
//
//  A live file always wins over its record: a transcript seen on disk again
//  (a folder that was briefly unreadable, CLAUDE_CONFIG_DIR switched back,
//  the projects folder moved) is counted from disk and its record is
//  dropped, so nothing counts twice. Records are keyed by the file's place
//  inside the projects folder for that reason.
//

import Foundation

/// What one transcript contributes to the dashboard: everything
/// `UsageAggregator.combine` needs, nothing about how it was read.
nonisolated struct UsageRecord: Codable, Hashable {
    let path: String
    let sessionID: String
    let projectPath: String
    /// Last model seen; the file's tokens go to it in By Model.
    let model: String
    let firstDate: Date?
    let buckets: [UsageBucket]

    /// A subagent transcript (`.../<session>/subagents/agent-*.jsonl`), not
    /// a session's own; folded into its parent session.
    var isSubagent: Bool { Self.isSubagent(path: path) }

    static func isSubagent(path: String) -> Bool {
        (path as NSString).deletingLastPathComponent.hasSuffix("/" + UsageAggregator.subagentsDirectoryName)
    }

    /// The file's place inside the projects folder (`<project folder>/<id>.jsonl`,
    /// `<project folder>/<session>/subagents/agent-*.jsonl`): the history's
    /// key. It stays the same when the projects folder itself moves (a
    /// symlinked `~/.claude`, another CLAUDE_CONFIG_DIR holding the same
    /// files), so a transcript is never counted from its record and from
    /// disk at once.
    static func historyKey(forPath path: String) -> String {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        let count = isSubagent(path: path) ? 4 : 2
        return components.suffix(count).joined(separator: "/")
    }
}

/// The history file as read.
nonisolated enum UsageHistoryLoad: Equatable {
    /// The records by `UsageRecord.historyKey`; empty when there is no
    /// file yet.
    case loaded([String: UsageRecord])
    /// A file is there but can't be read (damaged, or written by a newer
    /// Xylem). It must not be overwritten, so nothing is moved into it.
    case unavailable
}

/// Encodes and decodes the history file. The store reads and writes it.
nonisolated enum UsageHistoryCodec {
    /// Bump when the record shape (or `UsageBucket`'s) changes, and keep
    /// decoding the older versions here: history can't be read again from
    /// transcripts that are gone. An older Xylem leaves a newer file alone
    /// (`.unavailable`) instead of overwriting it.
    static let formatVersion = 1

    private struct Envelope: Codable {
        let version: Int
        let records: [UsageRecord]
    }

    static func encode(_ records: [String: UsageRecord]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        let list = records.sorted { $0.key < $1.key }.map(\.value)
        let json = try encoder.encode(Envelope(version: formatVersion, records: list))
        return try (json as NSData).compressed(using: .lzfse) as Data
    }

    /// nil when the bytes aren't a history file this version understands.
    static func decode(_ data: Data) -> [String: UsageRecord]? {
        guard let json = try? (data as NSData).decompressed(using: .lzfse) as Data else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let envelope = try? decoder.decode(Envelope.self, from: json),
              envelope.version <= formatVersion
        else { return nil }
        var map: [String: UsageRecord] = [:]
        for record in envelope.records { map[UsageRecord.historyKey(forPath: record.path)] = record }
        return map
    }

    /// Reads `url`; a missing file is an empty history.
    static func load(from url: URL) -> UsageHistoryLoad {
        guard FileManager.default.fileExists(atPath: url.path) else { return .loaded([:]) }
        guard let data = try? Data(contentsOf: url), let records = decode(data) else { return .unavailable }
        return .loaded(records)
    }

    static func save(_ records: [String: UsageRecord], to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encode(records).write(to: url, options: .atomic)
    }
}
