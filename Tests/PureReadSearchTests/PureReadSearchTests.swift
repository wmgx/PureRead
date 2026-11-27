import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadStorage
@testable import PureReadSearch

private struct TestSearchHit: PureReadMergeableSearchHit, Equatable {
    var title: String
    var author: String
    var sourceID: String
    var coverURL: String?
    var intro: String?
    var latestChapter: String?
    var originCount: Int = 1
}

final class PureReadSearchTests: XCTestCase {
    func testTelemetryStoreTracksEWMARanksAndPersistsToKV() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadSearchTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let stack = try PureReadStorageStack(url: tmpDir.appendingPathComponent("search.sqlite3"), readerCount: 2)
        defer { stack.pool.close() }

        let now = Date()
        let store = PureReadTelemetryStore(backingStore: stack.kv, flushDelayNanoseconds: 50_000_000)

        await store.record(sourceID: "slow", succeeded: true, latencySeconds: 5.0, resultCount: 4, now: now)
        await store.record(sourceID: "fast", succeeded: true, latencySeconds: 0.25, resultCount: 10, now: now)
        await store.record(sourceID: "broken", succeeded: false, latencySeconds: 1.0, resultCount: 0, now: now)
        await store.record(sourceID: "broken", succeeded: false, latencySeconds: 1.0, resultCount: 0, now: now)
        await store.flush()

        // Hydrate in a brand-new instance from SQLite KV
        let hydrated = PureReadTelemetryStore(backingStore: stack.kv)
        let ranked = await hydrated.ranked(["broken", "slow", "fast"], id: { $0 }, now: now.addingTimeInterval(5))
        XCTAssertEqual(ranked, ["fast", "slow", "broken"])

        let preferredRanked = await hydrated.ranked(
            ["broken", "slow", "fast"],
            id: { $0 },
            preferred: ["slow"],
            now: now.addingTimeInterval(5)
        )
        XCTAssertEqual(preferredRanked.first, "slow")
    }

    func testHostInterleavingPreventsSameHostBursts() {
        let items = [
            ("a1", "alpha.com"),
            ("a2", "alpha.com"),
            ("a3", "alpha.com"),
            ("b1", "beta.com"),
            ("b2", "beta.com"),
            ("c1", "gamma.com")
        ]
        let interleaved = PureReadAdaptiveSearchScheduler.interleaveByHost(items) { $0.1 }
        XCTAssertEqual(interleaved.map(\.0), ["a1", "b1", "c1", "a2", "b2", "a3"])
    }

    func testAdaptiveSchedulerIsolatesSlowSourcesAndFeedsTelemetry() async {
        let store = PureReadTelemetryStore()
        let scheduler = PureReadAdaptiveSearchScheduler(
            configuration: .init(maxConcurrency: 4, maxSlowSourceConcurrency: 1, interleaveByHost: true),
            telemetryStore: store
        )

        let descriptors = [
            PureReadSearchTaskDescriptor(sourceID: "slow-1", host: "s1.com", isComplexOrSlow: true),
            PureReadSearchTaskDescriptor(sourceID: "slow-2", host: "s2.com", isComplexOrSlow: true),
            PureReadSearchTaskDescriptor(sourceID: "fast-1", host: "f1.com", isComplexOrSlow: false),
            PureReadSearchTaskDescriptor(sourceID: "fast-2", host: "f2.com", isComplexOrSlow: false),
            PureReadSearchTaskDescriptor(sourceID: "fast-3", host: "f3.com", isComplexOrSlow: false)
        ]

        let activeSlow = LockedBox(0)
        let peakSlow = LockedBox(0)
        var finishedOrder: [String] = []

        let stream = scheduler.runStream(
            items: descriptors,
            descriptor: { $0 },
            execute: { desc in
                if desc.isComplexOrSlow {
                    let current = activeSlow.withLock { c -> Int in
                        c += 1
                        return c
                    }
                    peakSlow.withLock { $0 = max($0, current) }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    activeSlow.withLock { $0 -= 1 }
                    return (payload: desc.sourceID, resultCount: 2, succeeded: true)
                } else {
                    try? await Task.sleep(nanoseconds: 5_000_000)
                    return (payload: desc.sourceID, resultCount: 5, succeeded: true)
                }
            }
        )

        for await outcome in stream {
            finishedOrder.append(outcome.sourceID)
        }

        XCTAssertEqual(finishedOrder.count, 5)
        XCTAssertLessThanOrEqual(peakSlow.value, 1, "Slow sources must respect maxSlowSourceConcurrency")
        // Fast sources should complete first before the serialized slow sources finish
        XCTAssertTrue(Set(finishedOrder.prefix(3)) == Set(["fast-1", "fast-2", "fast-3"]))

        let fastTelemetry = await store.telemetry(for: "fast-1")
        XCTAssertEqual(fastTelemetry?.successCount, 1)
        XCTAssertEqual(fastTelemetry?.lastResultCount, 5)
    }

    func testSearchAggregatorMergesDuplicatesBackfillsMetadataAndRanksExactMatchFirst() {
        var aggregator = PureReadSearchAggregator<TestSearchHit>(qualityScores: [
            "low-quality": 20,
            "high-quality": 90
        ])

        aggregator.ingest([
            TestSearchHit(
                title: "家父汉高祖：外传",
                author: "历史系之狼",
                sourceID: "low-quality",
                coverURL: nil,
                intro: "番外",
                latestChapter: "第1章"
            ),
            TestSearchHit(
                title: "家父汉高祖",
                author: "历史系之狼",
                sourceID: "low-quality",
                coverURL: "https://img.example.com/cover.jpg",
                intro: "这是一段非常详细的完整作品简介内容，用来验证简介自动补齐逻辑。",
                latestChapter: "第950章 终局"
            ),
            TestSearchHit(
                title: "家父 汉高祖",
                author: "历史系之狼",
                sourceID: "high-quality",
                coverURL: nil,
                intro: "短简介",
                latestChapter: nil
            )
        ])

        XCTAssertEqual(aggregator.count, 2)
        let results = aggregator.rankedResults(for: "家父汉高祖")
        XCTAssertEqual(results.count, 2)

        // Exact title match comes first, promoted to high-quality source, with cover/intro/latestChapter backfilled
        let top = results[0]
        XCTAssertEqual(top.sourceID, "high-quality")
        XCTAssertEqual(top.originCount, 2)
        XCTAssertEqual(top.coverURL, "https://img.example.com/cover.jpg")
        XCTAssertEqual(top.latestChapter, "第950章 终局")
        XCTAssertTrue(top.intro?.contains("非常详细") == true)
    }
}
