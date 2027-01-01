import Foundation
import XCTest
@testable import PureReadFoundation
@testable import PureReadLibrary
@testable import PureReadLocalBook
@testable import PureReadModels
@testable import PureReadRuleEngine
@testable import PureReadSearch
@testable import PureReadStorage

private final class MockSubscriptionTransport: PureReadHTTPTransport, @unchecked Sendable {
    struct Stub: Sendable {
        var statusCode: Int
        var data: Data
        var headers: [String: String]
    }

    private let handler: @Sendable (PureReadHTTPRequest) throws -> Stub
    private let capturedRequestsBox = LockedBox<[PureReadHTTPRequest]>([])

    init(handler: @escaping @Sendable (PureReadHTTPRequest) throws -> Stub) {
        self.handler = handler
    }

    var capturedRequests: [PureReadHTTPRequest] { capturedRequestsBox.value }

    func send(_ request: PureReadHTTPRequest) async throws -> PureReadHTTPResponse {
        capturedRequestsBox.withLock { $0.append(request) }
        let stub = try handler(request)
        return PureReadHTTPResponse(
            data: stub.data,
            statusCode: stub.statusCode,
            headers: stub.headers,
            finalURL: request.urlRequest.url ?? URL(string: "https://example.com")!
        )
    }
}

final class PureReadSourceSubscriptionTests: XCTestCase {
    private func makeTempStore() throws -> (PureReadLibraryStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PureReadSubTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("library.sqlite3")
        let store = try PureReadLibraryStore(url: dbURL, readerCount: 2)
        return (store, dir)
    }

    private func makeSource(
        url: String,
        name: String,
        group: String? = "默认",
        enabled: Bool = true,
        weight: Int = 0,
        header: String? = nil,
        searchRule: String = "div.item",
        contentRule: String = "#content@html"
    ) -> PureReadBookSource {
        PureReadBookSource(
            bookSourceUrl: url,
            bookSourceName: name,
            bookSourceGroup: group,
            enabled: enabled,
            weight: weight,
            header: header,
            searchUrl: "/search?q={{key}}",
            ruleSearch: PureReadSearchRule(bookList: searchRule, name: "a@text", bookUrl: "a@href"),
            ruleContent: PureReadContentRule(content: contentRule)
        )
    }

    func testExtraFieldsLosslessEncodeDecodeRoundTrip() throws {
        let rawJSON = """
        {
          "bookSourceUrl": "https://extra.example.com",
          "bookSourceName": "扩展字段源",
          "enabled": true,
          "loginUi": "[{\\"name\\":\\"账号\\",\\"type\\":\\"text\\"}]",
          "variableComment": "填写邀请码",
          "respondTime": 320,
          "lastUpdateTime": 1700000000000
        }
        """
        let decoded = try JSONDecoder().decode(PureReadBookSource.self, from: Data(rawJSON.utf8))
        XCTAssertEqual(decoded.extraFields["variableComment"]?.stringValue, "填写邀请码")
        XCTAssertEqual(decoded.extraFields["respondTime"]?.doubleValue, 320)
        XCTAssertNotNil(decoded.extraFields["loginUi"])

        let reEncoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(PureReadBookSource.self, from: reEncoded)
        XCTAssertEqual(roundTripped.bookSourceUrl, decoded.bookSourceUrl)
        XCTAssertEqual(roundTripped.extraFields["variableComment"]?.stringValue, "填写邀请码")
        XCTAssertEqual(roundTripped.extraFields["respondTime"]?.doubleValue, 320)
        XCTAssertEqual(roundTripped.extraFields["loginUi"]?.stringValue, decoded.extraFields["loginUi"]?.stringValue)
    }

    func testHeaderSanitizerMergesAndPreservesLocalCookieCaseInsensitively() {
        let localHeader = #"{"Cookie":"sid=secret123","User-Agent":"OldAgent"}"#
        let remoteHeader = #"{"cookie":"","User-Agent":"NewAgent","Referer":"https://site.example"}"#

        let merged = PureReadSourceHeaderSanitizer.mergingHeaders(remoteRaw: remoteHeader, localRaw: localHeader)
        let parsed = PureReadSourceHeaderSanitizer.parseHeaders(merged)

        XCTAssertEqual(parsed["Cookie"], "sid=secret123")
        XCTAssertNil(parsed["cookie"])
        XCTAssertEqual(parsed["User-Agent"], "NewAgent")
        XCTAssertEqual(parsed["Referer"], "https://site.example")

        let sanitized = PureReadSourceHeaderSanitizer.removingSensitiveHeaders(from: merged)
        let sanitizedDict = PureReadSourceHeaderSanitizer.parseHeaders(sanitized)
        XCTAssertNil(sanitizedDict["Cookie"])
        XCTAssertEqual(sanitizedDict["User-Agent"], "NewAgent")
        XCTAssertEqual(sanitizedDict["Referer"], "https://site.example")
    }

    func testSmartMergePreservesLocalPreferencesCookieAndDetectsThreeWayConflict() throws {
        let sub = PureReadSourceSubscription(
            id: "sub-1",
            name: "主力源",
            url: "https://repo.example/sources.json",
            enabled: true,
            autoEnableNewSources: true,
            removedSourcePolicy: .delete
        )

        // 源 A：本地改过启停、权重锁定、Cookie，但未改规则 -> 远端规则更新应快进合并并保留本地偏好
        let localA = makeSource(
            url: "https://a.example",
            name: "站点A旧名",
            enabled: false,
            weight: 88,
            header: #"{"Cookie":"uid=keepme","User-Agent":"Old"}"#,
            contentRule: "#old@html"
        )
        let remoteA = makeSource(
            url: "https://a.example",
            name: "站点A新名",
            enabled: true,
            weight: 0,
            header: #"{"User-Agent":"NewUA"}"#,
            contentRule: "#new@html"
        )

        // 源 B：本地手动改过规则，远端未变 -> 不应误报冲突
        let localB = makeSource(url: "https://b.example", name: "站点B", contentRule: "#custom-b@html")
        let remoteB = makeSource(url: "https://b.example", name: "站点B", contentRule: "#orig-b@html")
        let remoteBHash = remoteB.remoteSyncFingerprint()

        // 源 C：本地手动改过规则，远端也发布了新版 -> 真实三方冲突，保留本地，写入 pendingRemoteSource
        let localC = makeSource(url: "https://c.example", name: "站点C", contentRule: "#custom-c@html")
        let oldRemoteC = makeSource(url: "https://c.example", name: "站点C", contentRule: "#v1-c@html")
        let newRemoteC = makeSource(url: "https://c.example", name: "站点C", contentRule: "#v2-c@html")

        // 源 D（在用书架孤儿）与 源 E（未在用孤儿）：远端已移除
        let localD = makeSource(url: "https://d.example", name: "在用书源D")
        let localE = makeSource(url: "https://e.example", name: "未用书源E")

        // 源 F：全新书源
        let remoteF = makeSource(url: "https://f.example", name: "新书源F")

        let existingSources = [localA, localB, localC, localD, localE]
        let existingByURL = Dictionary(uniqueKeysWithValues: existingSources.map { ($0.bookSourceUrl, $0) })
        let localStates: [String: PureReadSourceLocalState] = [
            localA.bookSourceUrl: PureReadSourceLocalState(
                sourceURL: localA.bookSourceUrl,
                isStandaloneLocal: false,
                userEnabled: false,
                customGroupOverride: "我的精选",
                isWeightLocked: true,
                isRuleLocallyModified: false,
                lastSyncedRuleHash: localA.remoteSyncFingerprint()
            ),
            localB.bookSourceUrl: PureReadSourceLocalState(
                sourceURL: localB.bookSourceUrl,
                isStandaloneLocal: false,
                userEnabled: true,
                isRuleLocallyModified: true,
                lastSyncedRuleHash: remoteBHash
            ),
            localC.bookSourceUrl: PureReadSourceLocalState(
                sourceURL: localC.bookSourceUrl,
                isStandaloneLocal: false,
                userEnabled: true,
                isRuleLocallyModified: true,
                lastSyncedRuleHash: oldRemoteC.remoteSyncFingerprint()
            ),
            localD.bookSourceUrl: PureReadSourceLocalState(
                sourceURL: localD.bookSourceUrl,
                isStandaloneLocal: false,
                userEnabled: true
            ),
            localE.bookSourceUrl: PureReadSourceLocalState(
                sourceURL: localE.bookSourceUrl,
                isStandaloneLocal: false,
                userEnabled: true
            )
        ]

        let memberships = [localA, localB, localC, localD, localE].map {
            PureReadSubscriptionMembership(
                subscriptionID: sub.id,
                sourceURL: $0.bookSourceUrl,
                remoteRuleHash: $0.remoteSyncFingerprint()
            )
        }

        let plan = try PureReadSourceSubscriptionService.computeSyncPlan(
            subscription: sub,
            remoteSources: [remoteA, remoteB, newRemoteC, remoteF],
            existingSourcesByURL: existingByURL,
            existingLocalStates: localStates,
            allMemberships: memberships,
            inUseBookSourceURLs: [localD.bookSourceUrl]
        )

        XCTAssertEqual(plan.summary.addedCount, 1)
        XCTAssertEqual(plan.summary.updatedCount, 1)
        XCTAssertEqual(plan.summary.unchangedCount, 1)
        XCTAssertEqual(plan.summary.conflictCount, 1)
        XCTAssertEqual(plan.summary.removedDeletedCount, 1)
        XCTAssertEqual(plan.summary.protectedInUseCount, 1)

        // 校验源 A 快进更新同时保留本地 Cookie、权重与关闭状态
        let mergedA = try XCTUnwrap(plan.sourcesToUpsert.first { $0.bookSourceUrl == localA.bookSourceUrl })
        XCTAssertEqual(mergedA.bookSourceName, "站点A新名")
        XCTAssertEqual(mergedA.ruleContent?.content, "#new@html")
        XCTAssertEqual(mergedA.weight, 88)
        XCTAssertFalse(mergedA.enabled)
        let mergedAHeaders = PureReadSourceHeaderSanitizer.parseHeaders(mergedA.header)
        XCTAssertEqual(mergedAHeaders["Cookie"], "uid=keepme")
        XCTAssertEqual(mergedAHeaders["User-Agent"], "NewUA")

        // 校验源 C 冲突不覆盖本地，写入待决快照
        XCTAssertFalse(plan.sourcesToUpsert.contains { $0.bookSourceUrl == localC.bookSourceUrl })
        let stateC = try XCTUnwrap(plan.localStatesToUpsert.first { $0.sourceURL == localC.bookSourceUrl })
        XCTAssertEqual(stateC.pendingRemoteSource?.ruleContent?.content, "#v2-c@html")
        XCTAssertEqual(stateC.pendingRemoteSubscriptionID, sub.id)

        // 校验源 D 书架在用豁免转为本地，源 E 删除
        XCTAssertEqual(plan.sourceURLsToDelete, [localE.bookSourceUrl])
        let stateD = try XCTUnwrap(plan.localStatesToUpsert.first { $0.sourceURL == localD.bookSourceUrl })
        XCTAssertTrue(stateD.isStandaloneLocal)
    }

    func testEmptyRemoteListTriggersCircuitBreaker() {
        let sub = PureReadSourceSubscription(name: "空源", url: "https://empty.example/s.json")
        XCTAssertThrowsError(
            try PureReadSourceSubscriptionService.computeSyncPlan(
                subscription: sub,
                remoteSources: [],
                existingSourcesByURL: [:],
                existingLocalStates: [:],
                allMemberships: [],
                inUseBookSourceURLs: []
            )
        ) { error in
            guard case PureReadSourceSubscriptionError.emptyRemoteList = error else {
                XCTFail("期望 emptyRemoteList，实际：\(error)")
                return
            }
        }
    }

    func testMultiSubscriptionEffectiveEnabledMaterializationAndConflictResolution() async throws {
        let (store, dir) = try makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let subA = PureReadSourceSubscription(id: "sub-a", name: "主力包", url: "https://a.repo/s.json", enabled: true)
        let subB = PureReadSourceSubscription(id: "sub-b", name: "备用包", url: "https://b.repo/s.json", enabled: true)

        let shared = makeSource(url: "https://shared.example", name: "共享源")
        let onlyB = makeSource(url: "https://onlyb.example", name: "B独占源")
        let offB = makeSource(url: "https://offb.example", name: "B手动关源")

        let planA = try PureReadSourceSubscriptionService.computeSyncPlan(
            subscription: subA,
            remoteSources: [shared],
            existingSourcesByURL: [:],
            existingLocalStates: [:],
            allMemberships: [],
            inUseBookSourceURLs: []
        )
        try await store.applySubscriptionSync(
            subscription: planA.updatedSubscription,
            sourcesToUpsert: planA.sourcesToUpsert,
            localStatesToUpsert: planA.localStatesToUpsert,
            newMemberships: planA.newMemberships,
            sourceURLsToDelete: planA.sourceURLsToDelete
        )

        let allAfterA = try await store.loadSources()
        let statesAfterA = try await store.loadSourceLocalStates()
        let membershipsAfterA = try await store.loadSubscriptionMemberships()

        let planB = try PureReadSourceSubscriptionService.computeSyncPlan(
            subscription: subB,
            remoteSources: [shared, onlyB, offB],
            existingSourcesByURL: Dictionary(uniqueKeysWithValues: allAfterA.map { ($0.bookSourceUrl, $0) }),
            existingLocalStates: statesAfterA,
            allMemberships: membershipsAfterA,
            inUseBookSourceURLs: []
        )
        try await store.applySubscriptionSync(
            subscription: planB.updatedSubscription,
            sourcesToUpsert: planB.sourcesToUpsert,
            localStatesToUpsert: planB.localStatesToUpsert,
            newMemberships: planB.newMemberships,
            sourceURLsToDelete: planB.sourceURLsToDelete
        )

        // 用户单独关掉 offB
        try await store.setSourceUserEnabled(sourceURL: offB.bookSourceUrl, enabled: false)

        // 停用 subB：shared 仍归属启用的 subA 应保持开启；onlyB 应静音；offB 仍关闭
        try await store.setSubscriptionEnabled(id: subB.id, enabled: false)

        let enabledOnly = try await store.loadSources(enabledOnly: true)
        XCTAssertEqual(Set(enabledOnly.map(\.bookSourceUrl)), [shared.bookSourceUrl])

        let allWhileBMuted = try await store.loadSources(enabledOnly: false)
        let byURLMuted = Dictionary(uniqueKeysWithValues: allWhileBMuted.map { ($0.bookSourceUrl, $0) })
        XCTAssertTrue(byURLMuted[shared.bookSourceUrl]?.enabled == true)
        XCTAssertTrue(byURLMuted[onlyB.bookSourceUrl]?.enabled == false)
        XCTAssertTrue(byURLMuted[offB.bookSourceUrl]?.enabled == false)

        // 重新启用 subB：onlyB 自动恢复开启，手动关闭的 offB 依然保持关闭
        try await store.setSubscriptionEnabled(id: subB.id, enabled: true)
        let enabledAfterRestore = try await store.loadSources(enabledOnly: true)
        XCTAssertEqual(Set(enabledAfterRestore.map(\.bookSourceUrl)), [shared.bookSourceUrl, onlyB.bookSourceUrl])

        // 模拟用户手改 onlyB 规则并带 Cookie，然后 subB 同步远端新版产生冲突，最后选择采用远端
        var editedOnlyB = onlyB
        editedOnlyB.ruleContent?.content = "#local-custom@html"
        editedOnlyB.header = #"{"Cookie":"keep=yes"}"#
        try await store.saveEditedSource(editedOnlyB)

        let stateAfterEdit = try await store.loadSourceLocalStates()[onlyB.bookSourceUrl]
        XCTAssertEqual(stateAfterEdit?.isRuleLocallyModified, true)

        var remoteOnlyBV2 = onlyB
        remoteOnlyBV2.ruleContent?.content = "#remote-v2@html"
        let currentSources = try await store.loadSources()
        let currentStates = try await store.loadSourceLocalStates()
        let currentMemberships = try await store.loadSubscriptionMemberships()

        let planBV2 = try PureReadSourceSubscriptionService.computeSyncPlan(
            subscription: subB,
            remoteSources: [shared, remoteOnlyBV2, offB],
            existingSourcesByURL: Dictionary(uniqueKeysWithValues: currentSources.map { ($0.bookSourceUrl, $0) }),
            existingLocalStates: currentStates,
            allMemberships: currentMemberships,
            inUseBookSourceURLs: []
        )
        try await store.applySubscriptionSync(
            subscription: planBV2.updatedSubscription,
            sourcesToUpsert: planBV2.sourcesToUpsert,
            localStatesToUpsert: planBV2.localStatesToUpsert,
            newMemberships: planBV2.newMemberships,
            sourceURLsToDelete: planBV2.sourceURLsToDelete
        )

        let conflictState = try await store.loadSourceLocalStates()[onlyB.bookSourceUrl]
        XCTAssertEqual(conflictState?.hasPendingConflict, true)

        // 采用远端新版：规则更新为 #remote-v2@html，Cookie 依旧完好保留
        try await store.resolveSourceConflict(sourceURL: onlyB.bookSourceUrl, adoptRemote: true)
        let resolvedSources = Dictionary(uniqueKeysWithValues: (try await store.loadSources()).map { ($0.bookSourceUrl, $0) })
        XCTAssertEqual(resolvedSources[onlyB.bookSourceUrl]?.ruleContent?.content, "#remote-v2@html")
        XCTAssertEqual(
            PureReadSourceHeaderSanitizer.parseHeaders(resolvedSources[onlyB.bookSourceUrl]?.header)["Cookie"],
            "keep=yes"
        )
        let clearedState = try await store.loadSourceLocalStates()[onlyB.bookSourceUrl]
        XCTAssertEqual(clearedState?.hasPendingConflict, false)
        XCTAssertEqual(clearedState?.isRuleLocallyModified, false)
    }

    func testFetchRemoteSupports304AndZipAndMalformedSkip() async throws {
        let validSource = makeSource(url: "https://zip.example", name: "压缩包源")
        let validJSON = try JSONEncoder().encode([validSource])
        let zipData = try PureReadZipArchive.createArchive(files: [("sources.json", validJSON)], compress: true)

        let transport = MockSubscriptionTransport { req in
            if req.urlRequest.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"" {
                return .init(statusCode: 304, data: Data(), headers: ["ETag": "\"v1\""])
            }
            if req.urlRequest.url?.path == "/zip" {
                return .init(statusCode: 200, data: zipData, headers: ["ETag": "\"zip-v1\""])
            }
            let mixed = """
            [
              {"bookSourceUrl":"https://ok.example","bookSourceName":"正常源"},
              {"broken": true},
              {"bookSourceUrl":"","bookSourceName":"空地址"}
            ]
            """
            return .init(statusCode: 200, data: Data(mixed.utf8), headers: ["ETag": "\"v1\""])
        }
        let service = PureReadSourceSubscriptionService(transport: transport)

        // 1. 宽容解析跳过坏条目
        let first = try await service.fetchRemote(rawURL: "https://repo.example/mixed.json")
        guard case .fetched(let payload) = first else {
            return XCTFail("期望 fetched")
        }
        XCTAssertEqual(payload.sources.count, 1)
        XCTAssertEqual(payload.skippedMalformedCount, 2)
        XCTAssertEqual(payload.etag, "\"v1\"")

        // 2. 携带 ETag 命中 304
        let second = try await service.fetchRemote(rawURL: "https://repo.example/mixed.json", etag: "\"v1\"")
        guard case .notModified = second else {
            return XCTFail("期望 304 notModified")
        }

        // 3. 远程 ZIP 压缩包解析
        let third = try await service.fetchRemote(rawURL: "https://repo.example/zip")
        guard case .fetched(let zipPayload) = third else {
            return XCTFail("期望 zip fetched")
        }
        XCTAssertEqual(zipPayload.sources.first?.bookSourceUrl, "https://zip.example")
    }

    func testHealthSummaryFusionCombinesReportAndTelemetry() {
        let now = Date()
        let oldHealthyReport = PureReadSourceHealthReport(
            sourceID: "https://s.example",
            mode: .quick,
            status: .healthy,
            searchLatencyMs: 400,
            totalLatencyMs: 400,
            hitCount: 5,
            detail: "搜索命中 5 条",
            checkedAt: now.addingTimeInterval(-3600)
        )

        var zombieTelemetry = PureReadSourceTelemetry(sourceID: "https://s.example")
        for _ in 0..<5 {
            zombieTelemetry.record(succeeded: false, latencySeconds: 2.0, resultCount: 0, now: now.addingTimeInterval(-60))
        }
        let zombieSummary = PureReadSourceSubscriptionService.evaluateHealthSummary(
            report: oldHealthyReport,
            telemetry: zombieTelemetry,
            now: now
        )
        XCTAssertEqual(zombieSummary.grade, .unhealthy)

        var flakyTelemetry = PureReadSourceTelemetry(sourceID: "https://s.example")
        flakyTelemetry.record(succeeded: true, latencySeconds: 0.5, resultCount: 4, now: now.addingTimeInterval(-120))
        flakyTelemetry.record(succeeded: false, latencySeconds: 1.0, resultCount: 0, now: now.addingTimeInterval(-60))
        flakyTelemetry.record(succeeded: false, latencySeconds: 1.0, resultCount: 0, now: now.addingTimeInterval(-30))
        let flakySummary = PureReadSourceSubscriptionService.evaluateHealthSummary(
            report: oldHealthyReport,
            telemetry: flakyTelemetry,
            now: now
        )
        XCTAssertEqual(flakySummary.grade, .flaky)

        let unassessed = PureReadSourceSubscriptionService.evaluateHealthSummary(report: nil, telemetry: nil, now: now)
        XCTAssertEqual(unassessed.grade, .unassessed)
    }

    func testHealthSummaryNeverMarksZeroPercentOrLowSuccessRateAsHealthy() {
        let now = Date()

        // 1. 单次失败（0/1，即使响应极快 120ms）也绝不可标为 .healthy
        var singleFail = PureReadSourceTelemetry(sourceID: "https://fail1.example")
        singleFail.record(succeeded: false, latencySeconds: 0.12, resultCount: 0, now: now.addingTimeInterval(-30))
        let singleFailSummary = PureReadSourceSubscriptionService.evaluateHealthSummary(
            report: nil,
            telemetry: singleFail,
            now: now
        )
        XCTAssertNotEqual(singleFailSummary.grade, .healthy)
        XCTAssertEqual(singleFailSummary.grade, .flaky)
        XCTAssertEqual(singleFailSummary.successRate, 0.0)

        // 2. 连续 2 次失败且从未成功（0/2）应直接判定为 .unhealthy
        var twoFails = PureReadSourceTelemetry(sourceID: "https://fail2.example")
        twoFails.record(succeeded: false, latencySeconds: 0.15, resultCount: 0, now: now.addingTimeInterval(-120))
        twoFails.record(succeeded: false, latencySeconds: 0.15, resultCount: 0, now: now.addingTimeInterval(-60))
        let twoFailsSummary = PureReadSourceSubscriptionService.evaluateHealthSummary(
            report: nil,
            telemetry: twoFails,
            now: now
        )
        XCTAssertEqual(twoFailsSummary.grade, .unhealthy)
        XCTAssertEqual(twoFailsSummary.successRate, 0.0)

        // 3. 超过 7 天前的多次 0% 失败记录同样不可回退为 .healthy
        var oldZeroSuccess = PureReadSourceTelemetry(sourceID: "https://oldzero.example")
        for i in 0..<3 {
            oldZeroSuccess.record(
                succeeded: false,
                latencySeconds: 0.2,
                resultCount: 0,
                now: now.addingTimeInterval(-Double(10 + i) * 86_400)
            )
        }
        let oldZeroSummary = PureReadSourceSubscriptionService.evaluateHealthSummary(
            report: nil,
            telemetry: oldZeroSuccess,
            now: now
        )
        XCTAssertEqual(oldZeroSummary.grade, .unhealthy)

        // 4. 少量样本但成功率 < 50%（1/3 = 33%，仅 1 次连续失败）应标为 .flaky 而非 .healthy
        var lowRate = PureReadSourceTelemetry(sourceID: "https://lowrate.example")
        lowRate.record(succeeded: false, latencySeconds: 0.2, resultCount: 0, now: now.addingTimeInterval(-180))
        lowRate.record(succeeded: true, latencySeconds: 0.2, resultCount: 3, now: now.addingTimeInterval(-120))
        lowRate.record(succeeded: false, latencySeconds: 0.2, resultCount: 0, now: now.addingTimeInterval(-60))
        let lowRateSummary = PureReadSourceSubscriptionService.evaluateHealthSummary(
            report: nil,
            telemetry: lowRate,
            now: now
        )
        XCTAssertEqual(lowRateSummary.grade, .flaky)

        // 5. 真正有成功记录且成功率良好（2/2，快响应）才评为 .healthy
        var goodTelemetry = PureReadSourceTelemetry(sourceID: "https://good.example")
        goodTelemetry.record(succeeded: true, latencySeconds: 0.2, resultCount: 5, now: now.addingTimeInterval(-120))
        goodTelemetry.record(succeeded: true, latencySeconds: 0.25, resultCount: 4, now: now.addingTimeInterval(-60))
        let goodSummary = PureReadSourceSubscriptionService.evaluateHealthSummary(
            report: nil,
            telemetry: goodTelemetry,
            now: now
        )
        XCTAssertEqual(goodSummary.grade, .healthy)
    }
}
