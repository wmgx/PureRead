import PureReadFoundation
import PureReadModels
import PureReadRuleEngine
import SwiftUI

/// 书源管理中心：
/// - 顶栏收敛为 `+`（统一添加）与 `...`（批量与开发工具）；
/// - 顶部「书源 / 订阅」双视图切换；
/// - 紧凑健康概览卡 + 后台可持续体检（离开页面不中断）+ 书架在用保护治理；
/// - 3 胶囊紧凑下拉筛选（状态 / 来源与分组层级选择 / 智能推荐排序），告别满屏脏标签；
/// - 点击书源行进入「书源详情页」，高级规则编辑与原始 JSON 双向编辑作为二级入口。
struct PureReadSourcesView: View {
    enum MainTab: String, CaseIterable, Identifiable {
        case sources = "书源"
        case subscriptions = "订阅"
        var id: String { rawValue }
    }

    enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case enabled = "已启用"
        case disabled = "已停用"
        case inUse = "书架在用"
        case abnormal = "异常或偏慢"
        case needsLogin = "需登录"
        case requiresWebView = "需 WebView"
        case incompatible = "不兼容扩展"
        case conflict = "规则冲突"
        case duplicate = "同站重复"
        case duplicateName = "同名重复"
        var id: String { rawValue }
    }

    struct DuplicateNameGovernancePrompt {
        let top1Safe: PureReadSourceDuplicatePlan
        let top2Safe: PureReadSourceDuplicatePlan
        let top1Force: PureReadSourceDuplicatePlan
    }

    enum OriginFilter: Hashable {
        case all
        case subscription(String)
        case standaloneLocal
        case customGroup(String)
        case rawGroup(String)
    }

    enum SortMode: String, CaseIterable, Identifiable {
        case smart = "智能推荐"
        case inUseFirst = "书架优先"
        case fastest = "速度最快"
        case enabledFirst = "启用优先"
        case name = "按名称"
        case order = "默认顺序"
        var id: String { rawValue }
    }

    @EnvironmentObject private var container: PureReadAppContainer

    @State private var activeTab: MainTab = .sources
    @State private var searchText = ""
    @State private var statusFilter: StatusFilter = .all
    @State private var originFilter: OriginFilter = .all
    @State private var sortMode: SortMode = .smart

    @State private var isSelecting = false
    @State private var selectedURLs: Set<String> = []

    @State private var showAddSheet = false
    @State private var showOriginFilterSheet = false
    @State private var showExpressionDebugger = false
    @State private var showBatchGroupSheet = false
    @State private var batchGroupName = ""

    @State private var showBatchDeleteConfirm = false
    @State private var pendingDeleteSource: PureReadBookSource? = nil
    @State private var pendingMutedToggleSource: PureReadBookSource? = nil
    @State private var pendingDisableUnhealthyPrompt: (all: [String], inUse: [String])? = nil
    @State private var pendingDuplicateNamePrompt: DuplicateNameGovernancePrompt? = nil
    @State private var debuggingSource: PureReadBookSource? = nil
    @State private var loginSource: PureReadBookSource? = nil

    /// 供「找书」等其他视图复用的书源分组令牌切分工具。
    static func parseGroupTokens(from raw: String?) -> [String] {
        PureReadSourceManager.parseGroupTokens(from: raw)
    }

    var body: some View {
        PureReadSourcesHubBody(
            manager: container.sourceManager,
            activeTab: $activeTab,
            searchText: $searchText,
            statusFilter: $statusFilter,
            originFilter: $originFilter,
            sortMode: $sortMode,
            isSelecting: $isSelecting,
            selectedURLs: $selectedURLs,
            showAddSheet: $showAddSheet,
            showOriginFilterSheet: $showOriginFilterSheet,
            showExpressionDebugger: $showExpressionDebugger,
            showBatchGroupSheet: $showBatchGroupSheet,
            batchGroupName: $batchGroupName,
            showBatchDeleteConfirm: $showBatchDeleteConfirm,
            pendingDeleteSource: $pendingDeleteSource,
            pendingMutedToggleSource: $pendingMutedToggleSource,
            pendingDisableUnhealthyPrompt: $pendingDisableUnhealthyPrompt,
            pendingDuplicateNamePrompt: $pendingDuplicateNamePrompt,
            debuggingSource: $debuggingSource,
            loginSource: $loginSource
        )
    }
}

/// 拆分出独立观察 `PureReadSourceManager` 的主视图体，避免订阅/体检局部刷新引发无关容器重绘。
private struct PureReadSourcesHubBody: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @ObservedObject var manager: PureReadSourceManager

    @Binding var activeTab: PureReadSourcesView.MainTab
    @Binding var searchText: String
    @Binding var statusFilter: PureReadSourcesView.StatusFilter
    @Binding var originFilter: PureReadSourcesView.OriginFilter
    @Binding var sortMode: PureReadSourcesView.SortMode

    @Binding var isSelecting: Bool
    @Binding var selectedURLs: Set<String>

    @Binding var showAddSheet: Bool
    @Binding var showOriginFilterSheet: Bool
    @Binding var showExpressionDebugger: Bool
    @Binding var showBatchGroupSheet: Bool
    @Binding var batchGroupName: String

    @Binding var showBatchDeleteConfirm: Bool
    @Binding var pendingDeleteSource: PureReadBookSource?
    @Binding var pendingMutedToggleSource: PureReadBookSource?
    @Binding var pendingDisableUnhealthyPrompt: (all: [String], inUse: [String])?
    @Binding var pendingDuplicateNamePrompt: PureReadSourcesView.DuplicateNameGovernancePrompt?
    @Binding var debuggingSource: PureReadBookSource?
    @Binding var loginSource: PureReadBookSource?

    private func computeFilteredSources(
        duplicateHostURLs: Set<String>,
        duplicateNameURLs: Set<String>
    ) -> [PureReadBookSource] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        let filtered = manager.sources.filter { src in
            let url = src.bookSourceUrl
            switch statusFilter {
            case .all: break
            case .enabled: guard src.enabled else { return false }
            case .disabled: guard !src.enabled else { return false }
            case .inUse: guard manager.isSourceInUse(url) else { return false }
            case .abnormal:
                let g = manager.healthSummary(for: url).grade
                guard g == .unhealthy || g == .flaky || g == .slow else { return false }
            case .needsLogin:
                guard PureReadSourceCompatibilityAnalyzer.analyze(src).requiresAuth else { return false }
            case .requiresWebView:
                guard PureReadSourceCompatibilityAnalyzer.analyze(src).usesWebView else { return false }
            case .incompatible:
                guard PureReadSourceCompatibilityAnalyzer.analyze(src).usesRhinoJVM else { return false }
            case .conflict:
                guard manager.localState(for: url)?.hasPendingConflict == true else { return false }
            case .duplicate:
                guard duplicateHostURLs.contains(url) else { return false }
            case .duplicateName:
                guard duplicateNameURLs.contains(url) else { return false }
            }

            switch originFilter {
            case .all: break
            case .subscription(let subID):
                guard (manager.subscriptionIDsBySourceURL[url] ?? []).contains(subID) else { return false }
            case .standaloneLocal:
                guard manager.isStandaloneLocal(sourceURL: url)
                    || (manager.subscriptionIDsBySourceURL[url] ?? []).isEmpty else { return false }
            case .customGroup(let g):
                guard manager.localState(for: url)?.customGroupOverride?.trimmingCharacters(in: .whitespacesAndNewlines) == g else {
                    return false
                }
            case .rawGroup(let g):
                guard PureReadSourceManager.parseGroupTokens(from: src.bookSourceGroup).contains(g) else { return false }
            }

            guard !q.isEmpty else { return true }
            let customGrp = manager.localState(for: url)?.customGroupOverride ?? ""
            let subNames = manager.subscriptions(for: url).map(\.name).joined(separator: " ")
            let displayHost = manager.displayHost(for: src)
            return src.bookSourceName.localizedCaseInsensitiveContains(q)
                || src.bookSourceUrl.localizedCaseInsensitiveContains(q)
                || displayHost.localizedCaseInsensitiveContains(q)
                || (src.bookSourceGroup?.localizedCaseInsensitiveContains(q) ?? false)
                || customGrp.localizedCaseInsensitiveContains(q)
                || subNames.localizedCaseInsensitiveContains(q)
        }

        return filtered.sorted { lhs, rhs in
            switch sortMode {
            case .smart:
                let ls = manager.smartPriorityScore(for: lhs)
                let rs = manager.smartPriorityScore(for: rhs)
                if abs(ls - rs) > 0.01 { return ls > rs }
                return lhs.bookSourceName.localizedStandardCompare(rhs.bookSourceName) == .orderedAscending
            case .inUseFirst:
                let lCount = manager.totalBookCountUsing(sourceURL: lhs.bookSourceUrl)
                let rCount = manager.totalBookCountUsing(sourceURL: rhs.bookSourceUrl)
                if lCount != rCount { return lCount > rCount }
                if lhs.enabled != rhs.enabled { return lhs.enabled }
                return lhs.bookSourceName.localizedStandardCompare(rhs.bookSourceName) == .orderedAscending
            case .fastest:
                let lMs = manager.healthSummary(for: lhs.bookSourceUrl).latencyMs ?? Int.max
                let rMs = manager.healthSummary(for: rhs.bookSourceUrl).latencyMs ?? Int.max
                if lMs != rMs { return lMs < rMs }
                return lhs.bookSourceName.localizedStandardCompare(rhs.bookSourceName) == .orderedAscending
            case .enabledFirst:
                if lhs.enabled != rhs.enabled { return lhs.enabled }
                return lhs.bookSourceName.localizedStandardCompare(rhs.bookSourceName) == .orderedAscending
            case .name:
                return lhs.bookSourceName.localizedStandardCompare(rhs.bookSourceName) == .orderedAscending
            case .order:
                if lhs.customOrder != rhs.customOrder { return lhs.customOrder < rhs.customOrder }
                return lhs.bookSourceName.localizedStandardCompare(rhs.bookSourceName) == .orderedAscending
            }
        }
    }

    private var originFilterLabel: String {
        switch originFilter {
        case .all: return "来源: 全部"
        case .subscription(let id):
            let name = manager.subscriptions.first(where: { $0.id == id })?.name ?? "订阅"
            return "订阅: \(name)"
        case .standaloneLocal: return "来源: 本地独立"
        case .customGroup(let g): return "分组: \(g)"
        case .rawGroup(let g): return "标签: \(g)"
        }
    }

    private var hasActiveFilter: Bool {
        statusFilter != .all || originFilter != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let dupHostGroups = manager.duplicateEnabledHostGroups()
        let dupHostURLs = Set(dupHostGroups.flatMap(\.sourceURLs))
        let dupNameGroups = manager.duplicateEnabledNameGroups()
        let dupNameURLs = Set(dupNameGroups.flatMap(\.sourceURLs))
        let currentList = computeFilteredSources(
            duplicateHostURLs: dupHostURLs,
            duplicateNameURLs: dupNameURLs
        )
        let conflicts = manager.conflictCount()

        VStack(spacing: 0) {
            if !isSelecting {
                Picker("视图", selection: $activeTab) {
                    Text("书源 (\(manager.sources.count))").tag(PureReadSourcesView.MainTab.sources)
                    Text(conflicts > 0 ? "订阅 (\(manager.subscriptions.count)) · \(conflicts)冲突" : "订阅 (\(manager.subscriptions.count))")
                        .tag(PureReadSourcesView.MainTab.subscriptions)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, PRSpacing.md)
                .padding(.vertical, PRSpacing.xs)
                .background(ReadingTheme.surface)
            }

            if activeTab == .subscriptions && !isSelecting {
                PureReadSourceSubscriptionsView(
                    manager: manager,
                    onAddSubscription: { showAddSheet = true },
                    onInspectSubscriptionSources: { subID, conflictsOnly in
                        originFilter = .subscription(subID)
                        statusFilter = conflictsOnly ? .conflict : .all
                        withAnimation(PRMotion.snappy) {
                            activeTab = .sources
                        }
                    },
                    onInspectStandaloneSources: {
                        originFilter = .standaloneLocal
                        statusFilter = .all
                        withAnimation(PRMotion.snappy) {
                            activeTab = .sources
                        }
                    }
                )
            } else {
                sourcesMainBody(
                    filtered: currentList,
                    duplicateHostGroups: dupHostGroups,
                    duplicateNameGroups: dupNameGroups
                )
            }

            if isSelecting {
                batchActionBar(filtered: currentList)
            }
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle(isSelecting ? "已选 \(selectedURLs.count) 条" : "书源管理")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await manager.refreshTelemetry()
            await manager.syncSubscriptions(isOnWiFi: container.isOnWiFi, forceAll: false)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if isSelecting {
                    Button("完成") {
                        isSelecting = false
                        selectedURLs.removeAll()
                    }
                    .font(.subheadline.weight(.semibold))
                } else {
                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加书源")

                    Menu {
                        if !manager.sources.isEmpty {
                            Button {
                                activeTab = .sources
                                isSelecting = true
                                selectedURLs.removeAll()
                            } label: {
                                Label("批量管理 / 启停 / 改分组", systemImage: "checkmark.circle")
                            }
                            Button {
                                exportSourcesToClipboard(manager.sources)
                            } label: {
                                Label("导出全部书源 JSON（已脱敏）", systemImage: "square.and.arrow.up")
                            }
                            Divider()
                        }
                        Button {
                            showExpressionDebugger = true
                        } label: {
                            Label("表达式规则调试台", systemImage: "wrench.and.screwdriver")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            PureReadSourceAddSheet(manager: manager) { switchedToSub in
                if switchedToSub {
                    activeTab = .subscriptions
                }
            }
            .environmentObject(container)
        }
        .sheet(isPresented: $showOriginFilterSheet) {
            PureReadSourceOriginFilterSheet(manager: manager, selection: $originFilter)
        }
        .sheet(isPresented: $showExpressionDebugger) {
            PureReadExpressionDebuggerSheet()
                .environmentObject(container)
        }
        .sheet(isPresented: $showBatchGroupSheet) {
            batchGroupSheet
        }
        .sheet(item: $debuggingSource) { src in
            PureReadSourceDebugSheet(source: src)
                .environmentObject(container)
        }
        .sheet(item: $loginSource) { src in
            PureReadSourceLoginSheet(source: src) { cookieHeader in
                var updated = src
                updated.header = PureReadSourceHeaderSanitizer.mergingHeaders(
                    remoteRaw: src.header,
                    localRaw: PureReadSourceHeaderSanitizer.encodeHeaders(["Cookie": cookieHeader])
                )
                Task {
                    try? await manager.saveEditedSource(updated)
                    Toast.show("已保存书源登录 Cookie")
                }
            }
        }
        .confirmationDialog(
            "删除书源",
            isPresented: Binding(
                get: { pendingDeleteSource != nil },
                set: { if !$0 { pendingDeleteSource = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingDeleteSource {
                Button("删除「\(target.bookSourceName)」", role: .destructive) {
                    Task {
                        await manager.deleteSources(urls: [target.bookSourceUrl])
                        pendingDeleteSource = nil
                        Toast.show("已删除书源")
                    }
                }
            }
            Button("取消", role: .cancel) { pendingDeleteSource = nil }
        } message: {
            if let target = pendingDeleteSource {
                Text(deleteMessage(for: [target.bookSourceUrl]))
            }
        }
        .confirmationDialog("批量删除书源", isPresented: $showBatchDeleteConfirm, titleVisibility: .visible) {
            Button("删除所选 \(selectedURLs.count) 条书源", role: .destructive) {
                let urls = Array(selectedURLs)
                Task {
                    await manager.deleteSources(urls: urls)
                    isSelecting = false
                    selectedURLs.removeAll()
                    Toast.show("已删除 \(urls.count) 条书源")
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(deleteMessage(for: Array(selectedURLs)))
        }
        .confirmationDialog(
            "所属订阅已停用",
            isPresented: Binding(
                get: { pendingMutedToggleSource != nil },
                set: { if !$0 { pendingMutedToggleSource = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingMutedToggleSource {
                Button("仅单独启用此书源（转为本地独立）") {
                    Task {
                        try? await manager.setSourceUserEnabled(
                            sourceURL: target.bookSourceUrl,
                            enabled: true,
                            promoteToStandaloneIfMuted: true
                        )
                        pendingMutedToggleSource = nil
                        Toast.show("已单独启用「\(target.bookSourceName)」")
                    }
                }
                if let firstSub = manager.subscriptions(for: target.bookSourceUrl).first {
                    Button("同时重新启用订阅「\(firstSub.name)」") {
                        Task {
                            try? await manager.setSubscriptionEnabled(id: firstSub.id, enabled: true)
                            try? await manager.setSourceUserEnabled(sourceURL: target.bookSourceUrl, enabled: true)
                            pendingMutedToggleSource = nil
                            Toast.show("已重新启用订阅「\(firstSub.name)」")
                        }
                    }
                }
            }
            Button("取消", role: .cancel) { pendingMutedToggleSource = nil }
        } message: {
            Text("该书源所属订阅当前处于停用状态，请选择启用方式。")
        }
        .confirmationDialog(
            "发现不可用书源中有书架在用源",
            isPresented: Binding(
                get: { pendingDisableUnhealthyPrompt != nil },
                set: { if !$0 { pendingDisableUnhealthyPrompt = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let info = pendingDisableUnhealthyPrompt {
                let safeCount = info.all.count - info.inUse.count
                if safeCount > 0 {
                    Button("跳过在用源，停用其余 \(safeCount) 条（推荐）") {
                        Task {
                            let res = await manager.disableUnhealthySources(skipInUse: true)
                            pendingDisableUnhealthyPrompt = nil
                            Toast.show("已停用 \(res.disabledCount) 条不可用源（保留 \(res.skippedInUseCount) 条在用源）")
                        }
                    }
                }
                Button("全部停用（含 \(info.inUse.count) 条在用源）", role: .destructive) {
                    Task {
                        let res = await manager.disableUnhealthySources(skipInUse: false)
                        pendingDisableUnhealthyPrompt = nil
                        Toast.show("已停用 \(res.disabledCount) 条不可用书源")
                    }
                }
            }
            Button("取消", role: .cancel) { pendingDisableUnhealthyPrompt = nil }
        } message: {
            if let info = pendingDisableUnhealthyPrompt {
                Text("共检测到 \(info.all.count) 条不可用书源，其中 \(info.inUse.count) 条正被书架上的书籍使用。")
            }
        }
        .confirmationDialog(
            "同名书源择优停用",
            isPresented: Binding(
                get: { pendingDuplicateNamePrompt != nil },
                set: { if !$0 { pendingDuplicateNamePrompt = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let prompt = pendingDuplicateNamePrompt {
                if !prompt.top1Safe.urlsToDisable.isEmpty {
                    Button("每组留最优 1 条（停用 \(prompt.top1Safe.urlsToDisable.count) 条，推荐）") {
                        let plan = prompt.top1Safe
                        pendingDuplicateNamePrompt = nil
                        Task {
                            let res = await manager.applyDuplicateDisablePlan(plan)
                            showDuplicateNameResultToast(res)
                        }
                    }
                }
                if !prompt.top2Safe.urlsToDisable.isEmpty {
                    Button("每组留最优 2 条热备（停用 \(prompt.top2Safe.urlsToDisable.count) 条）") {
                        let plan = prompt.top2Safe
                        pendingDuplicateNamePrompt = nil
                        Task {
                            let res = await manager.applyDuplicateDisablePlan(plan)
                            showDuplicateNameResultToast(res)
                        }
                    }
                }
                if !prompt.top1Safe.unassessedURLsToCheck.isEmpty && !manager.isHealthChecking {
                    Button("先快速检测 \(prompt.top1Safe.unassessedURLsToCheck.count) 条未测同名源") {
                        let urlSet = Set(prompt.top1Safe.unassessedURLsToCheck)
                        let targets = manager.sources.filter { urlSet.contains($0.bookSourceUrl) }
                        pendingDuplicateNamePrompt = nil
                        manager.startHealthCheck(targets: targets, mode: .quick)
                    }
                }
                if prompt.top1Safe.skippedUnassessedGroupCount > 0
                    && prompt.top1Force.urlsToDisable.count > prompt.top1Safe.urlsToDisable.count {
                    Button("含未测组强制每组留 1 条（停用 \(prompt.top1Force.urlsToDisable.count) 条）", role: .destructive) {
                        let plan = prompt.top1Force
                        pendingDuplicateNamePrompt = nil
                        Task {
                            let res = await manager.applyDuplicateDisablePlan(plan)
                            showDuplicateNameResultToast(res)
                        }
                    }
                }
                Button("筛选查看同名分组") {
                    statusFilter = .duplicateName
                    pendingDuplicateNamePrompt = nil
                }
            }
            Button("取消", role: .cancel) { pendingDuplicateNamePrompt = nil }
        } message: {
            if let prompt = pendingDuplicateNamePrompt {
                Text(duplicateNameGovernanceMessage(for: prompt))
            }
        }
    }

    // MARK: - 主书源列表区

    @ViewBuilder
    private func sourcesMainBody(
        filtered: [PureReadBookSource],
        duplicateHostGroups: [PureReadSourceDuplicateGroup],
        duplicateNameGroups: [PureReadSourceDuplicateGroup]
    ) -> some View {
        if manager.sources.isEmpty {
            emptySourcesView
        } else {
            VStack(spacing: 0) {
                compactOverviewAndFilters(
                    filtered: filtered,
                    duplicateHostGroupCount: duplicateHostGroups.count,
                    duplicateNameGroupCount: duplicateNameGroups.count
                )

                if filtered.isEmpty {
                    VStack(spacing: PRSpacing.sm) {
                        Text("当前筛选下无匹配书源")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        if hasActiveFilter {
                            Button("重置筛选条件") {
                                searchText = ""
                                statusFilter = .all
                                originFilter = .all
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.accent)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if statusFilter == .duplicateName || statusFilter == .duplicate {
                    let activeGroups = statusFilter == .duplicateName ? duplicateNameGroups : duplicateHostGroups
                    let groupedSections = buildGroupedSections(from: activeGroups, filtered: filtered)
                    List {
                        ForEach(Array(groupedSections.enumerated()), id: \.element.group.id) { index, item in
                            Section {
                                ForEach(item.sources) { source in
                                    sourceRow(source)
                                }
                            } header: {
                                VStack(alignment: .leading, spacing: 4) {
                                    if index == 0 {
                                        HStack {
                                            Text("共 \(groupedSections.count) 组 · \(filtered.count) 条\(statusFilter == .duplicateName ? "同名" : "同站")启用源")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(ReadingTheme.secondaryInk)
                                                .textCase(nil)
                                            Spacer()
                                            if hasActiveFilter {
                                                Button("清除筛选") {
                                                    searchText = ""
                                                    statusFilter = .all
                                                    originFilter = .all
                                                }
                                                .font(.caption.weight(.medium))
                                                .textCase(nil)
                                            }
                                        }
                                        .padding(.bottom, 2)
                                    }
                                    duplicateGroupHeader(group: item.group, sources: item.sources)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .readingDismissKeyboardOnScroll()
                } else {
                    List {
                        Section {
                            ForEach(filtered) { source in
                                sourceRow(source)
                            }
                        } header: {
                            HStack {
                                Text("共 \(filtered.count) 条书源")
                                    .font(.caption.monospacedDigit())
                                    .textCase(nil)
                                Spacer()
                                if hasActiveFilter {
                                    Button("清除筛选") {
                                        searchText = ""
                                        statusFilter = .all
                                        originFilter = .all
                                    }
                                    .font(.caption.weight(.medium))
                                    .textCase(nil)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .readingDismissKeyboardOnScroll()
                }
            }
        }
    }

    private func buildGroupedSections(
        from groups: [PureReadSourceDuplicateGroup],
        filtered: [PureReadBookSource]
    ) -> [(group: PureReadSourceDuplicateGroup, sources: [PureReadBookSource])] {
        var filteredByURL: [String: PureReadBookSource] = [:]
        var filteredRankByURL: [String: Int] = [:]
        filteredByURL.reserveCapacity(filtered.count)
        filteredRankByURL.reserveCapacity(filtered.count)
        for (idx, src) in filtered.enumerated() {
            filteredByURL[src.bookSourceUrl] = src
            filteredRankByURL[src.bookSourceUrl] = idx
        }

        let rankedSections: [(group: PureReadSourceDuplicateGroup, sources: [PureReadBookSource], bestRank: Int)] = groups.compactMap { group in
            let members = group.sourceURLs
                .compactMap { filteredByURL[$0] }
                .sorted { lhs, rhs in
                    (filteredRankByURL[lhs.bookSourceUrl] ?? Int.max)
                        < (filteredRankByURL[rhs.bookSourceUrl] ?? Int.max)
                }
            guard let top = members.first else { return nil }
            let bestRank = filteredRankByURL[top.bookSourceUrl] ?? Int.max
            return (group, members, bestRank)
        }

        return rankedSections
            .sorted { lhs, rhs in
                if lhs.bestRank != rhs.bestRank {
                    return lhs.bestRank < rhs.bestRank
                }
                return lhs.group.displayTitle.localizedStandardCompare(rhs.group.displayTitle) == .orderedAscending
            }
            .map { ($0.group, $0.sources) }
    }

    @ViewBuilder
    private func duplicateGroupHeader(
        group: PureReadSourceDuplicateGroup,
        sources: [PureReadBookSource]
    ) -> some View {
        let usableCount = sources.reduce(0) { acc, src in
            let g = manager.healthSummary(for: src.bookSourceUrl).grade
            return acc + ((g == .healthy || g == .slow) ? 1 : 0)
        }
        let abnormalCount = sources.reduce(0) { acc, src in
            let g = manager.healthSummary(for: src.bookSourceUrl).grade
            return acc + ((g == .unhealthy || g == .flaky) ? 1 : 0)
        }
        HStack(spacing: 6) {
            Text(group.displayTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
                .lineLimit(1)
                .textCase(nil)
            Text("· \(sources.count) 条")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(ReadingTheme.secondaryInk)
                .textCase(nil)
            if usableCount > 0 {
                Text("\(usableCount) 可用")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(ReadingTheme.statusHealthy)
                    .textCase(nil)
            }
            if abnormalCount > 0 {
                Text("\(abnormalCount) 异常")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(ReadingTheme.statusDanger)
                    .textCase(nil)
            }
            Spacer(minLength: 0)
        }
    }

    private func duplicateNameGovernanceMessage(for prompt: PureReadSourcesView.DuplicateNameGovernancePrompt) -> String {
        let plan = prompt.top1Safe
        var lines: [String] = [
            "共发现 \(plan.totalDuplicateGroupCount) 组同名启用源（共 \(plan.totalDuplicateSourceCount) 条），将按「书架在用 > 健康可用 > 速度与评分」择优保留并停用其余项（不删除，订阅同步不会恢复）。"
        ]
        if plan.skippedInUseCount > 0 {
            lines.append("已自动保护 \(plan.skippedInUseCount) 条书架在用源。")
        }
        if plan.skippedUnassessedGroupCount > 0 {
            lines.append("另有 \(plan.skippedUnassessedGroupCount) 组尚未体检且无已确认可用源，默认跳过以防误关唯一可用站点。")
        }
        return lines.joined(separator: "\n")
    }

    private func showDuplicateNameResultToast(
        _ res: (disabledCount: Int, skippedInUseCount: Int, skippedUnassessedGroupCount: Int)
    ) {
        if res.disabledCount == 0 {
            Toast.show("暂无可停用的同名冗余源", kind: .information)
            return
        }
        var extras: [String] = []
        if res.skippedInUseCount > 0 {
            extras.append("保留 \(res.skippedInUseCount) 条在用源")
        }
        if res.skippedUnassessedGroupCount > 0 {
            extras.append("跳过 \(res.skippedUnassessedGroupCount) 组未测源")
        }
        let suffix = extras.isEmpty ? "" : "（\(extras.joined(separator: "，"))）"
        Toast.show("已停用 \(res.disabledCount) 条同名冗余源\(suffix)")
    }

    private var emptySourcesView: some View {
        VStack(spacing: PRSpacing.md) {
            Image(systemName: "globe")
                .font(.largeTitle)
                .foregroundStyle(ReadingTheme.secondaryInk)
            Text("暂无书源")
                .font(.headline)
                .foregroundStyle(ReadingTheme.ink)
            Text("纯阅不内置第三方书源。你可以添加远程书源链接持续订阅，或通过扫码、本地文件、JSON 导入。")
                .font(.footnote)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("添加书源或订阅") {
                showAddSheet = true
            }
            .readingProminentButtonStyle()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 紧凑概览卡 + 搜索与 3 胶囊筛选栏

    private func compactOverviewAndFilters(
        filtered: [PureReadBookSource],
        duplicateHostGroupCount: Int,
        duplicateNameGroupCount: Int
    ) -> some View {
        let total = manager.sources.count
        let enabledCount = manager.sources.reduce(0) { $0 + ($1.enabled ? 1 : 0) }
        let abnormalCount = manager.sources.reduce(0) { acc, src in
            let g = manager.healthSummary(for: src.bookSourceUrl).grade
            return acc + (src.enabled && (g == .unhealthy || g == .flaky) ? 1 : 0)
        }
        let unassessedTargets = manager.sources.filter {
            $0.enabled && manager.healthReports[$0.bookSourceUrl] == nil
        }
        let checkTargets = filtered.isEmpty ? manager.sources : filtered

        return VStack(spacing: PRSpacing.xs) {
            // 1. 紧凑概览卡
            VStack(spacing: PRSpacing.xs) {
                HStack(spacing: PRSpacing.xs) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("已启用 \(enabledCount) / \(total)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(ReadingTheme.ink)
                            if !manager.subscriptions.isEmpty {
                                Text("· \(manager.subscriptions.count) 订阅")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            if abnormalCount > 0 {
                                Button {
                                    statusFilter = statusFilter == .abnormal ? .all : .abnormal
                                } label: {
                                    Text("· \(abnormalCount) 异常")
                                        .font(.caption.monospacedDigit().weight(.medium))
                                        .foregroundStyle(ReadingTheme.statusDanger)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        if manager.isHealthChecking {
                            Text("\(manager.healthCheckMode == .deep ? "完整体检" : "快速检测")中（后台持续运行） \(manager.healthCheckProgress.done)/\(manager.healthCheckProgress.total)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                    }

                    Spacer(minLength: 6)

                    if manager.isHealthChecking {
                        Button("停止") {
                            manager.stopHealthCheck()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.statusDanger)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(ReadingTheme.statusDanger.opacity(0.12), in: Capsule())
                        .buttonStyle(.plain)
                    } else {
                        Menu {
                            if !unassessedTargets.isEmpty {
                                Button {
                                    manager.startHealthCheck(targets: unassessedTargets, mode: .quick)
                                } label: {
                                    Label("快速检测未测启用源（\(unassessedTargets.count) 条）", systemImage: "bolt.badge.clock")
                                }
                            }
                            Button {
                                manager.startHealthCheck(targets: checkTargets, mode: .quick)
                            } label: {
                                Label("快速检测当前列表（\(checkTargets.count) 条）", systemImage: "bolt")
                            }
                            Button {
                                manager.startHealthCheck(targets: checkTargets, mode: .deep)
                            } label: {
                                Label("完整体检当前列表（搜索+目录+正文）", systemImage: "stethoscope")
                            }
                            Divider()
                            Menu("并发数（\(manager.healthCheckConcurrency) 路）") {
                                ForEach([4, 8, 16], id: \.self) { conc in
                                    Button {
                                        manager.healthCheckConcurrency = conc
                                    } label: {
                                        if manager.healthCheckConcurrency == conc {
                                            Label("\(conc) 路并发", systemImage: "checkmark")
                                        } else {
                                            Text("\(conc) 路并发")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "stethoscope")
                                    .font(.caption2)
                                Text("体检")
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(ReadingTheme.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(ReadingTheme.flatCard, in: Capsule())
                        }

                        Menu {
                            Button {
                                Task {
                                    let n = await manager.applyHealthWeights()
                                    Toast.show(n > 0 ? "已按速度优先调整 \(n) 条书源权重" : "所有未锁定书源权重已是最新")
                                }
                            } label: {
                                Label("按速度优先调整权重", systemImage: "slider.horizontal.3")
                            }
                            .disabled(manager.healthReports.isEmpty)

                            Button {
                                Task {
                                    let n = await manager.demoteSlowSources()
                                    Toast.show(n > 0 ? "已将 \(n) 条偏慢书源降权排后" : "暂无需要调整的偏慢书源")
                                }
                            } label: {
                                Label("把慢源排到后面", systemImage: "tortoise")
                            }

                            Button {
                                let info = manager.unhealthyEnabledSourceURLs()
                                if info.all.isEmpty {
                                    Toast.show("暂无需要停用的不可用书源", kind: .information)
                                } else if !info.inUse.isEmpty {
                                    pendingDisableUnhealthyPrompt = info
                                } else {
                                    Task {
                                        let res = await manager.disableUnhealthySources(skipInUse: true)
                                        Toast.show("已停用 \(res.disabledCount) 条不可用书源")
                                    }
                                }
                            } label: {
                                Label("停用不可用书源", systemImage: "nosign")
                            }

                            Button {
                                Task {
                                    let res = await manager.disableDuplicateHostSources(skipInUse: true)
                                    if res.disabledCount == 0 && res.skippedInUseCount == 0 {
                                        Toast.show("暂无同站点重复启用源", kind: .information)
                                    } else {
                                        let extra = res.skippedInUseCount > 0 ? "（保留 \(res.skippedInUseCount) 条在用源）" : ""
                                        Toast.show("已停用 \(res.disabledCount) 条同站点重复源\(extra)")
                                    }
                                }
                            } label: {
                                let label = duplicateHostGroupCount > 0
                                    ? "停用同站点重复源（\(duplicateHostGroupCount) 组）"
                                    : "停用同站点重复源"
                                Label(label, systemImage: "doc.on.doc")
                            }
                            .disabled(duplicateHostGroupCount == 0)

                            Button {
                                let top1Safe = manager.planDuplicateNameDisable(
                                    keepPerGroup: 1,
                                    skipInUse: true,
                                    requireAssessedAnchor: true
                                )
                                if top1Safe.totalDuplicateGroupCount == 0 {
                                    Toast.show("暂无同名重复启用源", kind: .information)
                                } else {
                                    let top2Safe = manager.planDuplicateNameDisable(
                                        keepPerGroup: 2,
                                        skipInUse: true,
                                        requireAssessedAnchor: true
                                    )
                                    let top1Force = manager.planDuplicateNameDisable(
                                        keepPerGroup: 1,
                                        skipInUse: true,
                                        requireAssessedAnchor: false
                                    )
                                    pendingDuplicateNamePrompt = PureReadSourcesView.DuplicateNameGovernancePrompt(
                                        top1Safe: top1Safe,
                                        top2Safe: top2Safe,
                                        top1Force: top1Force
                                    )
                                }
                            } label: {
                                let label = duplicateNameGroupCount > 0
                                    ? "同名书源择优停用（\(duplicateNameGroupCount) 组）…"
                                    : "同名书源择优停用…"
                                Label(label, systemImage: "rectangle.stack.badge.minus")
                            }
                            .disabled(duplicateNameGroupCount == 0)

                            Divider()

                            Button(role: .destructive) {
                                Task {
                                    await manager.clearHealthReports()
                                    Toast.show("已清除历史体检结果")
                                }
                            } label: {
                                Label("清除体检结果", systemImage: "trash")
                            }
                            .disabled(manager.healthReports.isEmpty)
                        } label: {
                            HStack(spacing: 3) {
                                Text("治理")
                                    .font(.caption.weight(.medium))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(ReadingTheme.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(ReadingTheme.accentSoft, in: Capsule())
                        }
                    }
                }

                if manager.isHealthChecking {
                    ProgressView(
                        value: Double(min(manager.healthCheckProgress.done, max(1, manager.healthCheckProgress.total))),
                        total: Double(max(1, manager.healthCheckProgress.total))
                    )
                    .progressViewStyle(.linear)
                    .tint(ReadingTheme.accent)
                }
            }
            .padding(.horizontal, PRSpacing.md)
            .padding(.vertical, 10)
            .background(ReadingTheme.surface)

            // 2. 搜索框 + 3 胶囊紧凑筛选栏
            VStack(spacing: PRSpacing.xs) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    TextField("搜索书源名、域名、订阅或分组", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .padding(.horizontal, PRSpacing.md)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: PRSpacing.xs) {
                        Menu {
                            ForEach(PureReadSourcesView.StatusFilter.allCases) { item in
                                Button {
                                    statusFilter = item
                                } label: {
                                    let menuTitle: String = {
                                        switch item {
                                        case .duplicate where duplicateHostGroupCount > 0:
                                            return "\(item.rawValue)（\(duplicateHostGroupCount) 组）"
                                        case .duplicateName where duplicateNameGroupCount > 0:
                                            return "\(item.rawValue)（\(duplicateNameGroupCount) 组）"
                                        default:
                                            return item.rawValue
                                        }
                                    }()
                                    if statusFilter == item {
                                        Label(menuTitle, systemImage: "checkmark")
                                    } else {
                                        Text(menuTitle)
                                    }
                                }
                            }
                        } label: {
                            filterDropdownPill(
                                title: statusFilter == .all ? "状态: 全部" : "状态: \(statusFilter.rawValue)",
                                highlighted: statusFilter != .all
                            )
                        }

                        Button {
                            showOriginFilterSheet = true
                        } label: {
                            filterDropdownPill(
                                title: originFilterLabel,
                                highlighted: originFilter != .all
                            )
                        }
                        .buttonStyle(.plain)

                        Menu {
                            ForEach(PureReadSourcesView.SortMode.allCases) { mode in
                                Button {
                                    sortMode = mode
                                } label: {
                                    if sortMode == mode {
                                        Label(mode.rawValue, systemImage: "checkmark")
                                    } else {
                                        Text(mode.rawValue)
                                    }
                                }
                            }
                        } label: {
                            filterDropdownPill(
                                title: "排序: \(sortMode.rawValue)",
                                highlighted: sortMode != .smart
                            )
                        }
                    }
                    .padding(.horizontal, PRSpacing.md)
                }
            }
            .padding(.bottom, PRSpacing.xs)
            .background(ReadingTheme.surface)
            .overlay(alignment: .bottom) {
                Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
            }
        }
    }

    private func filterDropdownPill(title: String, highlighted: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.caption.weight(highlighted ? .semibold : .medium))
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(highlighted ? ReadingTheme.onAccent : ReadingTheme.ink)
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(highlighted ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
    }

    // MARK: - 精简两行书源行（点击进入详情页）

    @ViewBuilder
    private func sourceRow(_ source: PureReadBookSource) -> some View {
        let url = source.bookSourceUrl
        let summary = manager.healthSummary(for: url)
        let inUseCount = manager.totalBookCountUsing(sourceURL: url)
        let isMuted = manager.isMutedByDisabledSubscription(sourceURL: url)
        let hasConflict = manager.localState(for: url)?.hasPendingConflict == true
        let needsLogin = !(source.loginUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hostText = manager.displayHost(for: source)
        let originLabel: String = {
            if let customGroup = manager.localState(for: url)?.customGroupOverride, !customGroup.isEmpty {
                return customGroup
            }
            let subs = manager.subscriptions(for: url)
            if let first = subs.first {
                return subs.count > 1 ? "\(first.name) 等 \(subs.count) 订阅" : first.name
            }
            return "本地独立"
        }()
        let originCaption: String = {
            if hostText.isEmpty {
                return originLabel
            }
            if originLabel == "本地独立" {
                return hostText
            }
            return "\(hostText) · \(originLabel)"
        }()

        HStack(spacing: PRSpacing.sm) {
            if isSelecting {
                Button {
                    toggleSelect(url)
                } label: {
                    Image(systemName: selectedURLs.contains(url) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(ReadingTheme.accent)
                }
                .buttonStyle(.plain)

                rowLabelContent(
                    source: source,
                    summary: summary,
                    inUseCount: inUseCount,
                    isMuted: isMuted,
                    hasConflict: hasConflict,
                    needsLogin: needsLogin,
                    originCaption: originCaption
                )
                .contentShape(Rectangle())
                .onTapGesture { toggleSelect(url) }
            } else {
                NavigationLink {
                    PureReadSourceDetailView(manager: manager, sourceURL: url)
                } label: {
                    rowLabelContent(
                        source: source,
                        summary: summary,
                        inUseCount: inUseCount,
                        isMuted: isMuted,
                        hasConflict: hasConflict,
                        needsLogin: needsLogin,
                        originCaption: originCaption
                    )
                }

                Toggle("", isOn: Binding(
                    get: { source.enabled },
                    set: { next in
                        if next && isMuted {
                            pendingMutedToggleSource = source
                        } else {
                            Task {
                                try? await manager.setSourceUserEnabled(
                                    sourceURL: url,
                                    enabled: next,
                                    promoteToStandaloneIfMuted: false
                                )
                            }
                        }
                    }
                ))
                .labelsHidden()
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            if !isSelecting {
                Button {
                    debuggingSource = source
                } label: {
                    Label("4 步端到端测试", systemImage: "ladybug")
                }
                Button {
                    loginSource = source
                } label: {
                    Label("网页登录 / 捕获 Cookie", systemImage: "person.badge.key")
                }
                Button {
                    exportSourcesToClipboard([source])
                } label: {
                    Label("复制脱敏书源 JSON", systemImage: "doc.on.doc")
                }
                Divider()
                Button(role: .destructive) {
                    pendingDeleteSource = source
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
        .swipeActions(edge: .trailing) {
            if !isSelecting {
                Button(role: .destructive) {
                    pendingDeleteSource = source
                } label: {
                    Label("删除", systemImage: "trash")
                }
                Button {
                    debuggingSource = source
                } label: {
                    Label("调试", systemImage: "ladybug")
                }
                .tint(.indigo)
            }
        }
    }

    private func rowLabelContent(
        source: PureReadBookSource,
        summary: PureReadSourceHealthSummary,
        inUseCount: Int,
        isMuted: Bool,
        hasConflict: Bool,
        needsLogin: Bool,
        originCaption: String
    ) -> some View {
        let compat = PureReadSourceCompatibilityAnalyzer.analyze(source)
        return VStack(alignment: .leading, spacing: 4) {
            Text(source.bookSourceName)
                .font(.body)
                .foregroundStyle(source.enabled ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                .lineLimit(1)

            HStack(spacing: 6) {
                if summary.grade != .unassessed {
                    PureReadSourceHealthGradeBadge(summary: summary)
                }
                if compat.usesRhinoJVM {
                    Text("不兼容")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReadingTheme.statusDanger)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(ReadingTheme.statusDanger.opacity(0.14), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                } else if compat.usesWebView {
                    Text("WebView")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(ReadingTheme.statusWarning)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(ReadingTheme.statusWarning.opacity(0.14), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
                if inUseCount > 0 {
                    Text("在用 \(inUseCount)")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(ReadingTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(ReadingTheme.accentSoft, in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
                if hasConflict {
                    Text("有新规则")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReadingTheme.statusWarning)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(ReadingTheme.statusWarning.opacity(0.14), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                } else if isMuted {
                    Text("订阅已停用")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(ReadingTheme.flatCard, in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                } else if needsLogin {
                    Image(systemName: "key.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }

                Text(originCaption)
                    .font(.caption2)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toggleSelect(_ url: String) {
        if selectedURLs.contains(url) {
            selectedURLs.remove(url)
        } else {
            selectedURLs.insert(url)
        }
    }

    // MARK: - 批量管理底栏

    private func batchActionBar(filtered: [PureReadBookSource]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                Button("全选") {
                    selectedURLs = Set(filtered.map(\.bookSourceUrl))
                }
                .font(.subheadline)

                Button("启用") {
                    let urls = Array(selectedURLs)
                    let promotedCount = urls.filter { manager.wouldBeMutedByDisabledSubscriptions(sourceURL: $0) }.count
                    Task {
                        do {
                            try await manager.batchSetSourcesUserEnabled(
                                sourceURLs: urls,
                                enabled: true,
                                promoteToStandaloneIfMuted: true
                            )
                            let urlSet = Set(urls)
                            let enabledCount = manager.sources.filter { urlSet.contains($0.bookSourceUrl) && $0.enabled }.count
                            if promotedCount > 0 {
                                Toast.show("已批量启用 \(enabledCount) 条书源（其中 \(promotedCount) 条已转为本地独立启用）")
                            } else {
                                Toast.show("已批量启用 \(enabledCount) 条书源")
                            }
                        } catch {
                            Toast.show("批量启用失败：\(error.localizedDescription)", kind: .warning)
                        }
                    }
                }
                .font(.subheadline)
                .disabled(selectedURLs.isEmpty)

                Button("停用") {
                    let urls = Array(selectedURLs)
                    Task {
                        try? await manager.batchSetSourcesUserEnabled(sourceURLs: urls, enabled: false)
                        Toast.show("已批量停用 \(urls.count) 条书源")
                    }
                }
                .font(.subheadline)
                .disabled(selectedURLs.isEmpty)

                Button("设分组") {
                    batchGroupName = ""
                    showBatchGroupSheet = true
                }
                .font(.subheadline)
                .disabled(selectedURLs.isEmpty)

                Menu("体检") {
                    let targets = manager.sources.filter { selectedURLs.contains($0.bookSourceUrl) }
                    Button("快速检测") {
                        manager.startHealthCheck(targets: targets, mode: .quick)
                    }
                    Button("完整体检") {
                        manager.startHealthCheck(targets: targets, mode: .deep)
                    }
                }
                .font(.subheadline)
                .disabled(selectedURLs.isEmpty || manager.isHealthChecking)

                Button("导出") {
                    let picked = manager.sources.filter { selectedURLs.contains($0.bookSourceUrl) }
                    exportSourcesToClipboard(picked)
                }
                .font(.subheadline)
                .disabled(selectedURLs.isEmpty)

                Button("删除", role: .destructive) {
                    showBatchDeleteConfirm = true
                }
                .font(.subheadline)
                .disabled(selectedURLs.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
        }
    }

    private var batchGroupSheet: some View {
        ReadingNavigationStack {
            Form {
                Section {
                    TextField("例如：主力精品 / 历史 / 备用", text: $batchGroupName)
                } header: {
                    Text("设置自定义分组（留空则清除覆盖）").textCase(nil)
                } footer: {
                    Text("自定义分组独立于远程书源标签，订阅自动更新时不会被覆盖。")
                }
            }
            .navigationTitle("批量设置自定义分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showBatchGroupSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        let urls = Array(selectedURLs)
                        Task {
                            try? await manager.batchSetCustomGroup(sourceURLs: urls, groupName: batchGroupName)
                            showBatchGroupSheet = false
                            isSelecting = false
                            selectedURLs.removeAll()
                            Toast.show("已更新 \(urls.count) 条书源分组")
                        }
                    }
                }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.36)
    }

    private func exportSourcesToClipboard(_ list: [PureReadBookSource]) {
        let prepared = list.map { src in
            src.preparedForExport(
                customGroupOverride: manager.localState(for: src.bookSourceUrl)?.customGroupOverride,
                stripSensitiveHeaders: true
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(prepared), let str = String(data: data, encoding: .utf8) {
            UIPasteboard.general.string = str
            Toast.show("已复制 \(prepared.count) 条脱敏书源 JSON 到剪贴板")
        }
    }

    private func deleteMessage(for urls: [String]) -> String {
        var publicTitles: [String] = []
        var privateTotal = 0
        for url in urls {
            publicTitles.append(contentsOf: manager.publicBooksUsing(sourceURL: url).map(\.name))
            privateTotal += manager.privateBookCountUsing(sourceURL: url)
        }
        if publicTitles.isEmpty && privateTotal == 0 {
            return "删除后不可恢复。"
        }
        var parts: [String] = []
        if !publicTitles.isEmpty {
            let preview = publicTitles.prefix(3).map { "《\($0)》" }.joined(separator: "、")
            let suffix = publicTitles.count > 3 ? " 等 \(publicTitles.count) 本" : ""
            parts.append("书架上的 \(preview)\(suffix)")
        }
        if privateTotal > 0 {
            parts.append("\(privateTotal) 本私密书架书籍")
        }
        return parts.joined(separator: " 与 ") + " 正在使用所选书源。删除后书籍不会丢失，但将无法通过被删书源更新目录。"
    }
}

// MARK: - 层级「来源与分组」半屏选择器（收敛野生杂乱标签 + 支持自定义分组重命名/清除）

private struct PureReadSourceOriginFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var manager: PureReadSourceManager
    @Binding var selection: PureReadSourcesView.OriginFilter

    @State private var showRawGroups = false
    @State private var renamingGroupOldName: String? = nil
    @State private var renamingGroupDraft = ""

    var body: some View {
        let customGroups = manager.customGroupCounts()
        let rawGroups = manager.rawGroupCounts()

        ReadingNavigationStack {
            List {
                Section("来源") {
                    filterRow(
                        title: "全部来源",
                        count: manager.sources.count,
                        selected: selection == .all
                    ) {
                        selection = .all
                        dismiss()
                    }

                    ForEach(manager.subscriptions) { sub in
                        filterRow(
                            title: sub.name,
                            subtitle: sub.enabled ? nil : "已停用",
                            count: manager.totalMemberCount(for: sub.id),
                            selected: selection == .subscription(sub.id)
                        ) {
                            selection = .subscription(sub.id)
                            dismiss()
                        }
                    }

                    filterRow(
                        title: "本地与单次导入",
                        count: manager.standaloneOnlySourceCount(),
                        selected: selection == .standaloneLocal
                    ) {
                        selection = .standaloneLocal
                        dismiss()
                    }
                }

                if !customGroups.isEmpty {
                    Section {
                        ForEach(customGroups, id: \.name) { item in
                            filterRow(
                                title: item.name,
                                count: item.count,
                                selected: selection == .customGroup(item.name)
                            ) {
                                selection = .customGroup(item.name)
                                dismiss()
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Task {
                                        let n = (try? await manager.renameOrClearCustomGroup(from: item.name, to: nil)) ?? 0
                                        if selection == .customGroup(item.name) { selection = .all }
                                        Toast.show("已清除 \(n) 条书源的自定义分组")
                                    }
                                } label: {
                                    Label("清除", systemImage: "trash")
                                }
                                Button {
                                    renamingGroupOldName = item.name
                                    renamingGroupDraft = item.name
                                } label: {
                                    Label("重命名", systemImage: "pencil")
                                }
                                .tint(.orange)
                            }
                        }
                    } header: {
                        Text("自定义分组（左滑可重命名或清除）").textCase(nil)
                    }
                }

                if !rawGroups.isEmpty {
                    Section {
                        DisclosureGroup("原始书源标签（\(rawGroups.count)）", isExpanded: $showRawGroups) {
                            ForEach(rawGroups, id: \.name) { item in
                                filterRow(
                                    title: "#\(item.name)",
                                    count: item.count,
                                    selected: selection == .rawGroup(item.name)
                                ) {
                                    selection = .rawGroup(item.name)
                                    dismiss()
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("按来源与分组筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert(
                "重命名自定义分组",
                isPresented: Binding(
                    get: { renamingGroupOldName != nil },
                    set: { if !$0 { renamingGroupOldName = nil } }
                )
            ) {
                TextField("新分组名称", text: $renamingGroupDraft)
                Button("取消", role: .cancel) { renamingGroupOldName = nil }
                Button("保存") {
                    guard let oldName = renamingGroupOldName else { return }
                    let next = renamingGroupDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task {
                        let n = (try? await manager.renameOrClearCustomGroup(from: oldName, to: next.isEmpty ? nil : next)) ?? 0
                        if selection == .customGroup(oldName) {
                            selection = next.isEmpty ? .all : .customGroup(next)
                        }
                        renamingGroupOldName = nil
                        Toast.show("已更新 \(n) 条书源分组")
                    }
                }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.62)
    }

    private func filterRow(
        title: String,
        subtitle: String? = nil,
        count: Int,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .foregroundStyle(ReadingTheme.ink)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                }
                Spacer()
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ReadingTheme.secondaryInk)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                }
            }
        }
    }
}
