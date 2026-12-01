//
//  UsageCombineTests.swift
//  XylemTests
//
//  `UsageAggregator.combine` rows: By Model and By Project sum their files'
//  tokens and cost and count each session once per row.
//

import Testing
import Foundation

struct UsageCombineTests {

    private func record(_ path: String, session: String, project: String, model: String,
                        input: Int) -> UsageRecord {
        var bucket = UsageBucket(key: .init(day: Date(timeIntervalSince1970: 1_790_000_000),
                                            model: model, isFast: false, isLongPrompt: false))
        bucket.add(MessageTokenUsage(input: input))
        return UsageRecord(path: path, sessionID: session, projectPath: project, model: model,
                           firstDate: nil, buckets: [bucket])
    }

    @Test func rowsSumFilesAndCountSessionsOnce() {
        let files = [
            record("/p/-a/s1.jsonl", session: "s1", project: "/a", model: "claude-opus-5-5", input: 1_000_000),
            record("/p/-a/s1/subagents/agent-x.jsonl", session: "s1", project: "/a", model: "claude-opus-5-5", input: 1_000_000),
            record("/p/-a/s2.jsonl", session: "s2", project: "/a", model: "claude-haiku-4-5", input: 1_000_000),
            record("/p/-b/s3.jsonl", session: "s3", project: "/b", model: "claude-opus-7", input: 1_000_000)
        ]
        let dataset = UsageAggregator.combine(files: files, cutoff: nil)
        #expect(dataset.totals.sessionCount == 3)
        #expect(dataset.totals.totalTokens == 4_000_000)

        let models = Dictionary(uniqueKeysWithValues: dataset.byModel.map { ($0.model, $0) })
        #expect(models["claude-opus-5-5"]?.sessionCount == 1)
        #expect(models["claude-opus-5-5"]?.inputTokens == 2_000_000)
        #expect(models["claude-haiku-4-5"]?.sessionCount == 1)
        #expect(models["claude-opus-7"]?.hasEstimatedCost == true)
        #expect(models["claude-opus-5-5"]?.hasEstimatedCost == nil)

        let projects = Dictionary(uniqueKeysWithValues: dataset.byProject.map { ($0.projectPath, $0) })
        #expect(projects["/a"]?.sessionCount == 2)
        #expect(projects["/a"]?.totalTokens == 3_000_000)
        #expect(projects["/b"]?.sessionCount == 1)
        let rowCost = dataset.byProject.reduce(0) { $0 + $1.totalCostUSD }
        #expect(abs(rowCost - dataset.totals.totalCostUSD) < 1e-9)
    }
}
