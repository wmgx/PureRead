import Foundation
import XCTest
@testable import PureReadModels
@testable import PureReadRuleEngine

final class PureReadSourceDeduplicationTests: XCTestCase {
    private func makeSource(
        url: String,
        name: String,
        enabled: Bool = true,
        customOrder: Int = 0,
        searchUrl: String? = "/search?q={{key}}"
    ) -> PureReadBookSource {
        PureReadBookSource(
            bookSourceUrl: url,
            bookSourceName: name,
            enabled: enabled,
            customOrder: customOrder,
            searchUrl: searchUrl
        )
    }

    func testExtractHostAndDisplayHostHandleLegadoFragmentsAndOptions() {
        XCTAssertEqual(
            PureReadSourceDeduplication.extractHost(from: "https://www.ddxs.com#顶点优"),
            "www.ddxs.com"
        )
        XCTAssertEqual(
            PureReadSourceDeduplication.extractHost(from: #"https://API.DDXS.COM/search,{"method":"POST"}"#),
            "api.ddxs.com"
        )
        XCTAssertEqual(
            PureReadSourceDeduplication.extractHost(from: "http://127.0.0.1:8080/books"),
            "127.0.0.1"
        )

        let placeholderSource = makeSource(
            url: "dingdian_placeholder",
            name: "顶点小说",
            searchUrl: "https://m.23us.so/search.php?q={{key}}"
        )
        XCTAssertEqual(PureReadSourceDeduplication.displayHost(for: placeholderSource), "m.23us.so")
    }

    func testNormalizedSiteKeyMergesCommonWebPrefixesWithoutOverColliding() {
        let urls = [
            "https://www.ddxs.com",
            "http://m.ddxs.com/",
            "https://wap.ddxs.com#备用",
            "https://mobile.ddxs.com",
            "https://www2.ddxs.com",
            "https://ddxs.com"
        ]
        for url in urls {
            let src = makeSource(url: url, name: "顶点小说")
            XCTAssertEqual(PureReadSourceDeduplication.normalizedSiteKey(for: src), "ddxs.com", "URL: \(url)")
        }

        // 二级公共后缀不被误截断
        XCTAssertEqual(
            PureReadSourceDeduplication.normalizedSiteKey(for: makeSource(url: "https://www.biquge.com.cn", name: "笔趣阁")),
            "biquge.com.cn"
        )
        XCTAssertEqual(
            PureReadSourceDeduplication.normalizedSiteKey(for: makeSource(url: "https://m.biquge.com.cn", name: "笔趣阁")),
            "biquge.com.cn"
        )
        XCTAssertEqual(
            PureReadSourceDeduplication.normalizedSiteKey(for: makeSource(url: "https://m.cn", name: "短域")),
            "m.cn"
        )

        // 托管平台独立子域保持隔离
        XCTAssertNotEqual(
            PureReadSourceDeduplication.normalizedSiteKey(for: makeSource(url: "https://alice.github.io", name: "A")),
            PureReadSourceDeduplication.normalizedSiteKey(for: makeSource(url: "https://bob.github.io", name: "B"))
        )
    }

    func testNormalizedNameKeyHandlesTagsSymbolsAndPreservesDistinctBrands() {
        let variants = [
            "顶点小说",
            "顶点小说（优）",
            "顶点小说(2)",
            "【精品】顶点小说",
            "🔥顶点小说①",
            "顶点小说-3",
            " 顶 点 小 说 "
        ]
        for raw in variants {
            XCTAssertEqual(
                PureReadSourceDeduplication.normalizedNameKey(for: raw, mode: .smartNormalized),
                "顶点小说",
                "raw: \(raw)"
            )
        }

        // 严格模式仅做空白与全半角归一化
        XCTAssertEqual(
            PureReadSourceDeduplication.normalizedNameKey(for: " 顶 点 小 说 ", mode: .exactNormalized),
            "顶点小说"
        )
        XCTAssertNotEqual(
            PureReadSourceDeduplication.normalizedNameKey(for: "顶点小说（优）", mode: .exactNormalized),
            "顶点小说"
        )

        // 不误伤品牌差异与数字品牌名
        XCTAssertNotEqual(
            PureReadSourceDeduplication.normalizedNameKey(for: "顶点小说网", mode: .smartNormalized),
            "顶点小说"
        )
        XCTAssertEqual(
            PureReadSourceDeduplication.normalizedNameKey(for: "69书吧", mode: .smartNormalized),
            "69书吧"
        )
        XCTAssertEqual(
            PureReadSourceDeduplication.normalizedNameKey(for: "17K小说", mode: .smartNormalized),
            "17k小说"
        )

        // 纯括号/符号名回退不产生空键
        XCTAssertFalse(
            PureReadSourceDeduplication.normalizedNameKey(for: "(1)", mode: .smartNormalized).isEmpty
        )
    }

    func testPlanSameSiteDisableRanksByInUseThenHealthThenScore() {
        let sUnhealthy = makeSource(url: "https://www.ddxs.com", name: "顶点1", customOrder: 1)
        let sHealthyFast = makeSource(url: "https://m.ddxs.com", name: "顶点2", customOrder: 2)
        let sHealthySlow = makeSource(url: "http://wap.ddxs.com/", name: "顶点3", customOrder: 3)
        let sInUse = makeSource(url: "https://ddxs.com#inuse", name: "顶点4", customOrder: 4)
        let sDisabled = makeSource(url: "https://mobile.ddxs.com", name: "顶点5", enabled: false, customOrder: 0)

        let evals: [String: PureReadSourceDuplicateEvaluation] = [
            sUnhealthy.bookSourceUrl: .init(sourceURL: sUnhealthy.bookSourceUrl, healthGrade: .unhealthy, priorityScore: 100, isInUse: false, customOrder: 1),
            sHealthyFast.bookSourceUrl: .init(sourceURL: sHealthyFast.bookSourceUrl, healthGrade: .healthy, priorityScore: 900, isInUse: false, customOrder: 2),
            sHealthySlow.bookSourceUrl: .init(sourceURL: sHealthySlow.bookSourceUrl, healthGrade: .slow, priorityScore: 600, isInUse: false, customOrder: 3),
            sInUse.bookSourceUrl: .init(sourceURL: sInUse.bookSourceUrl, healthGrade: .unassessed, priorityScore: 500, isInUse: true, customOrder: 4)
        ]

        let plan = PureReadSourceDeduplication.planDuplicateDisable(
            sources: [sUnhealthy, sHealthyFast, sHealthySlow, sInUse, sDisabled],
            kind: .sameSite,
            keepPerGroup: 1,
            skipInUse: true,
            requireAssessedAnchor: false,
            evaluations: evals
        )

        XCTAssertEqual(plan.totalDuplicateGroupCount, 1)
        XCTAssertEqual(plan.totalDuplicateSourceCount, 4)
        XCTAssertEqual(plan.keptURLs, [sInUse.bookSourceUrl])
        XCTAssertEqual(Set(plan.urlsToDisable), [sHealthyFast.bookSourceUrl, sHealthySlow.bookSourceUrl, sUnhealthy.bookSourceUrl])
    }

    func testPlanSameNameDisableSupportsKeepTopKInUseProtectionAndUnassessedGuard() {
        // 组 1：「顶点小说」有 1 条健康锚点 + 1 条偏慢 + 1 条未测 + 1 条不可用 + 1 条在用（验证在用保护与 Top-1/Top-2）
        let dd1 = makeSource(url: "https://a.ddxs.example", name: "顶点小说", customOrder: 1)
        let dd2 = makeSource(url: "https://b.ddxs.example", name: "顶点小说（优）", customOrder: 2)
        let dd3 = makeSource(url: "https://c.ddxs.example", name: "顶点小说", customOrder: 3)
        let dd4 = makeSource(url: "https://d.ddxs.example", name: "顶点小说", customOrder: 4)
        let dd5 = makeSource(url: "https://e.ddxs.example", name: "顶点小说", customOrder: 5)

        // 组 2：「笔趣阁」全部无确认可用源（2 未测 + 1 不可用）-> 安全模式下应跳过整组并列出未测待检源
        let bq1 = makeSource(url: "https://a.biquge.example", name: "笔趣阁", customOrder: 1)
        let bq2 = makeSource(url: "https://b.biquge.example", name: "笔趣阁(1)", customOrder: 2)
        let bq3 = makeSource(url: "https://c.biquge.example", name: "笔趣阁", customOrder: 3)

        // 组 3：「飘天文学」全部已检测且均异常（1 波动 + 2 不可用）-> 并非未测组，安全模式下也应留最优 1 条
        let pt1 = makeSource(url: "https://a.ptwx.example", name: "飘天文学", customOrder: 1)
        let pt2 = makeSource(url: "https://b.ptwx.example", name: "飘天文学", customOrder: 2)
        let pt3 = makeSource(url: "https://c.ptwx.example", name: "飘天文学", customOrder: 3)

        let allSources = [dd1, dd2, dd3, dd4, dd5, bq1, bq2, bq3, pt1, pt2, pt3]
        let evals: [String: PureReadSourceDuplicateEvaluation] = [
            dd1.bookSourceUrl: .init(sourceURL: dd1.bookSourceUrl, healthGrade: .healthy, priorityScore: 900, isInUse: true, customOrder: 1),
            dd2.bookSourceUrl: .init(sourceURL: dd2.bookSourceUrl, healthGrade: .healthy, priorityScore: 850, isInUse: true, customOrder: 2),
            dd3.bookSourceUrl: .init(sourceURL: dd3.bookSourceUrl, healthGrade: .slow, priorityScore: 650, isInUse: false, customOrder: 3),
            dd4.bookSourceUrl: .init(sourceURL: dd4.bookSourceUrl, healthGrade: .unassessed, priorityScore: 500, isInUse: false, customOrder: 4),
            dd5.bookSourceUrl: .init(sourceURL: dd5.bookSourceUrl, healthGrade: .unhealthy, priorityScore: 100, isInUse: false, customOrder: 5),

            bq1.bookSourceUrl: .init(sourceURL: bq1.bookSourceUrl, healthGrade: .unassessed, priorityScore: 500, isInUse: false, customOrder: 1),
            bq2.bookSourceUrl: .init(sourceURL: bq2.bookSourceUrl, healthGrade: .unassessed, priorityScore: 480, isInUse: false, customOrder: 2),
            bq3.bookSourceUrl: .init(sourceURL: bq3.bookSourceUrl, healthGrade: .unhealthy, priorityScore: 100, isInUse: false, customOrder: 3),

            pt1.bookSourceUrl: .init(sourceURL: pt1.bookSourceUrl, healthGrade: .flaky, priorityScore: 300, isInUse: false, customOrder: 1),
            pt2.bookSourceUrl: .init(sourceURL: pt2.bookSourceUrl, healthGrade: .unhealthy, priorityScore: 200, isInUse: false, customOrder: 2),
            pt3.bookSourceUrl: .init(sourceURL: pt3.bookSourceUrl, healthGrade: .unhealthy, priorityScore: 150, isInUse: false, customOrder: 3)
        ]

        // 1. 安全模式留 Top-1：
        // - 顶点小说：保留 dd1(Top-1) + dd2(在用保护)，停用 dd3/dd4/dd5
        // - 笔趣阁：跳过（1 组未测，2 条未测待检）
        // - 飘天文学：已全测，保留 pt1(flaky)，停用 pt2/pt3
        let top1Safe = PureReadSourceDeduplication.planDuplicateDisable(
            sources: allSources,
            kind: .sameName,
            keepPerGroup: 1,
            skipInUse: true,
            requireAssessedAnchor: true,
            evaluations: evals
        )
        XCTAssertEqual(top1Safe.totalDuplicateGroupCount, 3)
        XCTAssertEqual(top1Safe.groupsAffected, 2)
        XCTAssertEqual(top1Safe.skippedInUseCount, 1)
        XCTAssertEqual(top1Safe.skippedUnassessedGroupCount, 1)
        XCTAssertEqual(Set(top1Safe.unassessedURLsToCheck), [bq1.bookSourceUrl, bq2.bookSourceUrl])
        XCTAssertEqual(
            Set(top1Safe.urlsToDisable),
            [dd3.bookSourceUrl, dd4.bookSourceUrl, dd5.bookSourceUrl, pt2.bookSourceUrl, pt3.bookSourceUrl]
        )

        // 2. 安全模式留 Top-2：
        // - 顶点小说：Top-2 恰好是 dd1 & dd2（无需额外跳过计数），停用 dd3/dd4/dd5
        // - 飘天文学：保留 pt1 & pt2，停用 pt3
        let top2Safe = PureReadSourceDeduplication.planDuplicateDisable(
            sources: allSources,
            kind: .sameName,
            keepPerGroup: 2,
            skipInUse: true,
            requireAssessedAnchor: true,
            evaluations: evals
        )
        XCTAssertEqual(top2Safe.skippedUnassessedGroupCount, 1)
        XCTAssertEqual(
            Set(top2Safe.urlsToDisable),
            [dd3.bookSourceUrl, dd4.bookSourceUrl, dd5.bookSourceUrl, pt3.bookSourceUrl]
        )

        // 3. 强制模式（含未测组）留 Top-1：笔趣阁也保留 bq1，停用 bq2/bq3
        let top1Force = PureReadSourceDeduplication.planDuplicateDisable(
            sources: allSources,
            kind: .sameName,
            keepPerGroup: 1,
            skipInUse: true,
            requireAssessedAnchor: false,
            evaluations: evals
        )
        XCTAssertEqual(top1Force.skippedUnassessedGroupCount, 0)
        XCTAssertEqual(top1Force.groupsAffected, 3)
        XCTAssertTrue(top1Force.urlsToDisable.contains(bq2.bookSourceUrl))
        XCTAssertTrue(top1Force.urlsToDisable.contains(bq3.bookSourceUrl))
        XCTAssertFalse(top1Force.urlsToDisable.contains(bq1.bookSourceUrl))
    }
}
