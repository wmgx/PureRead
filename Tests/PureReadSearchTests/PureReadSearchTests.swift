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
                title: "青山行记：外传",
                author: "云川散人",
                sourceID: "low-quality",
                coverURL: nil,
                intro: "番外",
                latestChapter: "第1章"
            ),
            TestSearchHit(
                title: "青山行记",
                author: "云川散人",
                sourceID: "low-quality",
                coverURL: "https://img.example.com/cover.jpg",
                intro: "这是一段非常详细的完整作品简介内容，用来验证简介自动补齐逻辑。",
                latestChapter: "第950章 终局"
            ),
            TestSearchHit(
                title: "青山 行记",
                author: "云川散人",
                sourceID: "high-quality",
                coverURL: nil,
                intro: "短简介",
                latestChapter: nil
            )
        ])

        XCTAssertEqual(aggregator.count, 2)
        let results = aggregator.rankedResults(for: "青山行记")
        XCTAssertEqual(results.count, 2)

        // Exact title match comes first, promoted to high-quality source, with cover/intro/latestChapter backfilled
        let top = results[0]
        XCTAssertEqual(top.sourceID, "high-quality")
        XCTAssertEqual(top.originCount, 2)
        XCTAssertEqual(top.coverURL, "https://img.example.com/cover.jpg")
        XCTAssertEqual(top.latestChapter, "第950章 终局")
        XCTAssertTrue(top.intro?.contains("非常详细") == true)
    }

    func testSearchAggregatorFiltersHomepageNoiseAndOrdersRelevanceTiers() {
        var aggregator = PureReadSearchAggregator<TestSearchHit>(qualityScores: [
            "maojiuxs": 95,
            "spam-2": 90,
            "src-a": 60,
            "src-b": 70,
            "src-c": 50
        ])

        // 模拟失效/热门回退书源抢先返回大量完全无关的推荐书（即便多源重复或权重更高也不得进入有效结果）
        aggregator.ingest([
            TestSearchHit(title: "对不起，我不爱你了", author: "轶千", sourceID: "maojiuxs", intro: "迟来的深情，比草轻贱。"),
            TestSearchHit(title: "对不起，我不爱你了", author: "轶千", sourceID: "spam-2", intro: "迟来的深情，比草轻贱。"),
            TestSearchHit(title: "故作情深", author: "山七", sourceID: "maojiuxs", intro: "相恋三年男友的白月光回来了"),
            TestSearchHit(title: "桃色逢春", author: "月芫靥", sourceID: "maojiuxs", intro: "爱上一个真太监怎么办？"),
            TestSearchHit(title: "过继风波", author: "长安", sourceID: "maojiuxs", intro: "老公疼侄子超过女儿"),
            TestSearchHit(title: "朋友之上", author: "棉宝", sourceID: "maojiuxs", intro: "很久以前我很喜欢你"),
            TestSearchHit(title: "善用网暴", author: "路人", sourceID: "maojiuxs", intro: "都市短篇"),
            // 仅撞单字「大」，不应被视为关联结果
            TestSearchHit(title: "大奉打更人", author: "卖报小郎君", sourceID: "src-a", intro: "这个世界，有儒；有道；有佛")
        ])

        // 再混入不同关联度层级的真实候选书（故意打乱到达顺序，且弱关联热门书故意给更多书源）
        aggregator.ingest([
            TestSearchHit(title: "大唐双龙传", author: "黄易", sourceID: "src-a", intro: "隋末双龙"),
            TestSearchHit(title: "大唐双龙传", author: "黄易", sourceID: "src-b", intro: "隋末双龙"),
            TestSearchHit(title: "大唐双龙传", author: "黄易", sourceID: "src-c", intro: "隋末双龙"),
            TestSearchHit(title: "盛世烟火", author: "青衣", sourceID: "src-a", intro: "主角意外穿越，成了大唐贞观逆孙，从此逆转乾坤。"),
            TestSearchHit(title: "大唐之贞观逆孙", author: "清风", sourceID: "src-a", intro: "历史架空"),
            TestSearchHit(title: "穿越之大唐贞观逆孙", author: "明月", sourceID: "src-a", intro: "历史架空"),
            TestSearchHit(title: "大唐贞观逆孙（精校版）", author: "墨客", sourceID: "src-a", intro: "精校全本"),
            // 标点差异与繁体异形应归一化合并为同一精确命中条目
            TestSearchHit(title: "大唐：贞观逆孙", author: "墨客", sourceID: "src-a", intro: "短简介"),
            TestSearchHit(title: "大唐貞觀逆孫", author: "墨客", sourceID: "src-b", intro: "繁体书源版本")
        ])

        let partition = aggregator.rankedPartition(for: "大唐贞观逆孙")
        let relevantTitles = partition.relevant.map(\.title)
        let unrelatedTitles = Set(partition.unrelated.map(\.title))

        // 所有无关推荐书和单字误撞书均被分离到 unrelated
        XCTAssertEqual(unrelatedTitles, [
            "对不起，我不爱你了",
            "故作情深",
            "桃色逢春",
            "过继风波",
            "朋友之上",
            "善用网暴",
            "大奉打更人"
        ])

        // 有效结果严格按 精确 > 前缀 > 包含 > 强模糊(盖过多源弱关联) > 部分词组 > 简介命中 排序
        XCTAssertEqual(relevantTitles, [
            "大唐貞觀逆孫", // src-b 权重高于 src-a，与「大唐：贞观逆孙」合并为 2 源
            "大唐贞观逆孙（精校版）",
            "穿越之大唐贞观逆孙",
            "大唐之贞观逆孙",
            "大唐双龙传",
            "盛世烟火"
        ])
        XCTAssertEqual(partition.relevant.first?.originCount, 2)

        // 默认 rankedResults 不包含无关噪声；显式开启 includeUnrelated 时无关噪声排在有效结果之后
        XCTAssertEqual(aggregator.rankedResults(for: "大唐贞观逆孙").map(\.title), relevantTitles)
        let allWithNoise = aggregator.rankedResults(for: "大唐贞观逆孙", includeUnrelated: true)
        XCTAssertEqual(Array(allWithNoise.prefix(relevantTitles.count)).map(\.title), relevantTitles)
        XCTAssertEqual(allWithNoise.count, relevantTitles.count + unrelatedTitles.count)
    }

    func testSearchRelevanceHandlesPreciseMatchMultiTokenTypoShortAndLatinQueries() {
        // 1. 精准搜索支持繁简与去标点，拒绝模糊部分匹配与简介命中
        let exactPunct = TestSearchHit(title: "大唐：贞观逆孙", author: "墨客", sourceID: "s1")
        let exactTrad = TestSearchHit(title: "大唐貞觀逆孫", author: "墨客", sourceID: "s1")
        let strongPartial = TestSearchHit(title: "大唐之贞观逆孙", author: "墨客", sourceID: "s1")
        let introOnly = TestSearchHit(title: "盛世烟火", author: "青衣", sourceID: "s1", intro: "大唐贞观逆孙传奇")
        let noise = TestSearchHit(title: "对不起，我不爱你了", author: "轶千", sourceID: "s1")

        XCTAssertTrue(PureReadSearchAggregator.evaluateRelevance(hit: exactPunct, keyword: "大唐贞观逆孙").isPreciseMatch)
        XCTAssertTrue(PureReadSearchAggregator.evaluateRelevance(hit: exactTrad, keyword: "大唐贞观逆孙").isPreciseMatch)
        XCTAssertFalse(PureReadSearchAggregator.evaluateRelevance(hit: strongPartial, keyword: "大唐贞观逆孙").isPreciseMatch)
        XCTAssertTrue(PureReadSearchAggregator.evaluateRelevance(hit: strongPartial, keyword: "大唐贞观逆孙").isRelevant)
        XCTAssertFalse(PureReadSearchAggregator.evaluateRelevance(hit: introOnly, keyword: "大唐贞观逆孙").isPreciseMatch)
        XCTAssertTrue(PureReadSearchAggregator.evaluateRelevance(hit: introOnly, keyword: "大唐贞观逆孙").isRelevant)
        XCTAssertFalse(PureReadSearchAggregator.evaluateRelevance(hit: noise, keyword: "大唐贞观逆孙").isRelevant)

        // 2. 书名 + 作者多词组合精确优先
        var comboAgg = PureReadSearchAggregator<TestSearchHit>()
        comboAgg.ingest([
            TestSearchHit(title: "庆余年外传", author: "路人甲", sourceID: "s1"),
            TestSearchHit(title: "庆余年", author: "猫腻", sourceID: "s2"),
            TestSearchHit(title: "无关作品", author: "陌生人", sourceID: "s3")
        ])
        let comboRanked = comboAgg.rankedResults(for: "庆余年 猫腻")
        XCTAssertEqual(comboRanked.first?.title, "庆余年")
        XCTAssertEqual(comboRanked.first?.author, "猫腻")
        XCTAssertFalse(comboRanked.contains(where: { $0.title == "无关作品" }))

        // 3. 单字错别字容错（如「诡密之主」命中「诡秘之主」）
        let typoRel = PureReadSearchAggregator.evaluateRelevance(
            hit: TestSearchHit(title: "诡秘之主", author: "爱潜水的乌贼", sourceID: "s1"),
            keyword: "诡密之主"
        )
        XCTAssertEqual(typoRel.tier, .titleStrongPartial)

        // 4. 短词（1~2 字）不把单字误撞或单字简介拉入列表
        XCTAssertFalse(
            PureReadSearchAggregator.evaluateRelevance(
                hit: TestSearchHit(title: "大奉打更人", author: "卖报小郎君", sourceID: "s1"),
                keyword: "大唐"
            ).isRelevant
        )
        XCTAssertFalse(
            PureReadSearchAggregator.evaluateRelevance(
                hit: TestSearchHit(title: "都市情缘", author: "甲", sourceID: "s1", intro: "武汉的夏天"),
                keyword: "汉"
            ).isRelevant
        )

        // 5. 英文多词查询忽略过短虚词（如 "of"），防止无关英文书误命中
        let stopWordNoise = TestSearchHit(title: "Book of Secrets", author: "Alice", sourceID: "s1")
        let realEnglish = TestSearchHit(title: "A Game of Thrones", author: "George R. R. Martin", sourceID: "s2")
        XCTAssertFalse(PureReadSearchAggregator.evaluateRelevance(hit: stopWordNoise, keyword: "Game of Thrones").isRelevant)
        XCTAssertEqual(PureReadSearchAggregator.evaluateRelevance(hit: realEnglish, keyword: "Game of Thrones").tier, .titleContains)
    }
}
