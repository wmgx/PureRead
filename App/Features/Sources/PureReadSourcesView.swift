import CoreImage
import PureReadFoundation
import PureReadLocalBook
import PureReadModels
import PureReadRuleEngine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// 书源管理页（支持搜索、状态与分组筛选、多维排序、统一导入（扫码图片/URL/JSON/文件 + 新增/更新/已有预览）、完整规则编辑、4 步端到端联调、WebView 登录取 Cookie 与批量操作/测速/导出）。
struct PureReadSourcesView: View {
    enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case enabled = "已启用"
        case disabled = "已停用"
        var id: String { rawValue }
    }

    enum SortMode: String, CaseIterable, Identifiable {
        case order = "默认顺序"
        case weight = "权重优先"
        case name = "按名称"
        case url = "按网址"
        case enabledFirst = "启用优先"
        var id: String { rawValue }
    }

    enum SourceHealthFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case usable = "可用"
        case fakeAlive = "不可读"
        case failed = "不可用"
        case slow = "偏慢"
        case duplicate = "重复启用"
        var id: String { rawValue }
    }

    private struct HealthSummaryCounts {
        var checked = 0
        var usable = 0
        var fakeAlive = 0
        var failed = 0
        var slow = 0
        var duplicate = 0
        var enabledAbnormal = 0
    }

    @EnvironmentObject private var container: PureReadAppContainer

    @State private var searchText = ""
    @State private var statusFilter: StatusFilter = .all
    @State private var selectedGroup: String = "全部"
    @State private var sortMode: SortMode = .order
    @State private var healthFilter: SourceHealthFilter = .all
    @State private var checkMode: PureReadSourceHealthCheckMode = .quick
    @State private var checkConcurrency: Int = 8
    @State private var showHealthBanner: Bool = true

    @State private var isSelecting = false
    @State private var selectedURLs: Set<String> = []
    @State private var isBatchChecking = false
    @State private var batchCheckProgress: (done: Int, total: Int) = (0, 0)
    @State private var batchCheckTask: Task<Void, Never>? = nil
    @State private var batchCheckGeneration = UUID()
    @State private var showBatchGroupSheet = false
    @State private var showBatchDeleteConfirm = false
    @State private var batchGroupName = ""

    @State private var showURLImportSheet = false
    @State private var showJSONImportSheet = false
    @State private var showFileImportPicker = false
    @State private var showQRImagePicker = false
    @State private var editingSource: PureReadBookSource? = nil
    @State private var isCreatingNewSource = false
    @State private var pendingDebugSource: PureReadBookSource? = nil
    @State private var pendingLoginSource: PureReadBookSource? = nil
    @State private var debuggingSource: PureReadBookSource? = nil
    @State private var loginSource: PureReadBookSource? = nil
    @State private var showExpressionDebuggerSheet = false

    @State private var importURLText = ""
    @State private var isFetchingURL = false
    @State private var importJSONText = ""
    @State private var importError: String? = nil

    @State private var reviewCandidates: [PureReadBookSource] = []
    @State private var selectedCandidateURLs: Set<String> = []
    @State private var showImportReview = false
    @State private var pendingShowReviewAfterDismiss = false
    @State private var pendingDeleteSource: PureReadBookSource? = nil

    @State private var debugSampleInput = "<div class=\"book\"><a>纯阅示例</a></div>"
    @State private var debugRuleExpr = "class.book@tag.a@text"
    @State private var debugOutput = ""

    static func parseGroupTokens(from raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw
            .components(separatedBy: CharacterSet(charactersIn: ",，;；/、"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func computeAvailableGroups(from sources: [PureReadBookSource]) -> [String] {
        var set = Set<String>()
        for src in sources {
            for token in Self.parseGroupTokens(from: src.bookSourceGroup) {
                set.insert(token)
            }
        }
        return ["全部"] + set.sorted()
    }

    private func computeDuplicateHostURLs(from sources: [PureReadBookSource]) -> Set<String> {
        var hostBuckets: [String: [String]] = [:]
        for src in sources where src.enabled {
            let host = src.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !host.isEmpty else { continue }
            hostBuckets[host, default: []].append(src.bookSourceUrl)
        }
        var duplicates = Set<String>()
        for urls in hostBuckets.values where urls.count > 1 {
            duplicates.formUnion(urls)
        }
        return duplicates
    }

    private func computeHealthSummaryCounts(
        sources: [PureReadBookSource],
        reports: [String: PureReadSourceHealthReport],
        duplicateURLs: Set<String>
    ) -> HealthSummaryCounts {
        var counts = HealthSummaryCounts()
        counts.duplicate = duplicateURLs.count
        for src in sources {
            guard let rep = reports[src.bookSourceUrl] else { continue }
            counts.checked += 1
            if rep.isUsable { counts.usable += 1 }
            switch rep.status {
            case .slow:
                counts.slow += 1
            case .fakeAliveNoTOC, .fakeAliveEmptyBody:
                counts.fakeAlive += 1
                if src.enabled { counts.enabledAbnormal += 1 }
            case .failed:
                counts.failed += 1
                if src.enabled { counts.enabledAbnormal += 1 }
            case .circuitOpen:
                counts.failed += 1
            case .healthy:
                break
            }
        }
        return counts
    }

    private func computeFilteredSources(
        sources: [PureReadBookSource],
        reports: [String: PureReadSourceHealthReport],
        duplicateURLs: Set<String>
    ) -> [PureReadBookSource] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = sources.filter { src in
            switch statusFilter {
            case .all: break
            case .enabled: guard src.enabled else { return false }
            case .disabled: guard !src.enabled else { return false }
            }
            if selectedGroup != "全部" {
                guard Self.parseGroupTokens(from: src.bookSourceGroup).contains(selectedGroup) else { return false }
            }
            switch healthFilter {
            case .all:
                break
            case .usable:
                guard reports[src.bookSourceUrl]?.isUsable == true else { return false }
            case .fakeAlive:
                guard let status = reports[src.bookSourceUrl]?.status,
                      status == .fakeAliveNoTOC || status == .fakeAliveEmptyBody else { return false }
            case .failed:
                guard let status = reports[src.bookSourceUrl]?.status,
                      status == .failed || status == .circuitOpen else { return false }
            case .slow:
                guard reports[src.bookSourceUrl]?.status == .slow else { return false }
            case .duplicate:
                guard duplicateURLs.contains(src.bookSourceUrl) else { return false }
            }
            guard !q.isEmpty else { return true }
            return src.bookSourceName.localizedCaseInsensitiveContains(q)
                || src.bookSourceUrl.localizedCaseInsensitiveContains(q)
                || (src.bookSourceGroup?.localizedCaseInsensitiveContains(q) ?? false)
        }
        return base.sorted { lhs, rhs in
            switch sortMode {
            case .order:
                if lhs.customOrder != rhs.customOrder { return lhs.customOrder < rhs.customOrder }
                return lhs.bookSourceName.localizedStandardCompare(rhs.bookSourceName) == .orderedAscending
            case .weight:
                if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
                return lhs.bookSourceName.localizedStandardCompare(rhs.bookSourceName) == .orderedAscending
            case .name:
                return lhs.bookSourceName.localizedStandardCompare(rhs.bookSourceName) == .orderedAscending
            case .url:
                return lhs.bookSourceUrl.localizedStandardCompare(rhs.bookSourceUrl) == .orderedAscending
            case .enabledFirst:
                if lhs.enabled != rhs.enabled { return lhs.enabled }
                return lhs.bookSourceName.localizedStandardCompare(rhs.bookSourceName) == .orderedAscending
            }
        }
    }

    @ViewBuilder
    private func healthCheckMenuItems(targets: [PureReadBookSource]) -> some View {
        Button {
            runHealthCheck(targets: targets, mode: .quick)
        } label: {
            Label("快速检测（仅测搜索）", systemImage: "bolt")
        }
        .disabled(targets.isEmpty || isBatchChecking)

        Button {
            runHealthCheck(targets: targets, mode: .deep)
        } label: {
            Label("完整体检（测搜索、目录与正文）", systemImage: "stethoscope")
        }
        .disabled(targets.isEmpty || isBatchChecking)

        Divider()

        Menu("同时检测（\(checkConcurrency) 路）") {
            ForEach([4, 8, 16], id: \.self) { conc in
                Button {
                    checkConcurrency = conc
                } label: {
                    if checkConcurrency == conc {
                        Label("\(conc) 路并发", systemImage: "checkmark")
                    } else {
                        Text("\(conc) 路并发")
                    }
                }
            }
        }
    }

    var body: some View {
        let allSources = container.sources
        let enabledCount = allSources.reduce(0) { $0 + ($1.enabled ? 1 : 0) }
        let disabledCount = allSources.count - enabledCount
        let groups = computeAvailableGroups(from: allSources)
        let dupURLs = computeDuplicateHostURLs(from: allSources)
        let counts = computeHealthSummaryCounts(
            sources: allSources,
            reports: container.sourceHealthReports,
            duplicateURLs: dupURLs
        )
        let currentFiltered = computeFilteredSources(
            sources: allSources,
            reports: container.sourceHealthReports,
            duplicateURLs: dupURLs
        )
        let checkTargets = currentFiltered.isEmpty ? allSources : currentFiltered

        return VStack(spacing: 0) {
            if !allSources.isEmpty {
                searchAndFilterHeader(
                    totalCount: allSources.count,
                    enabledCount: enabledCount,
                    disabledCount: disabledCount,
                    groups: groups
                )
                if isBatchChecking || !container.sourceHealthReports.isEmpty {
                    healthSummaryStrip(counts: counts, duplicateURLs: dupURLs)
                }
            }

            if allSources.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "globe")
                        .font(.largeTitle)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Text("暂无书源")
                        .font(.headline)
                        .foregroundStyle(ReadingTheme.ink)
                    Text("纯阅不内置第三方书源，支持通过二维码图片、网络链接、JSON 文本或本地文件导入你维护的书源配置。")
                        .font(.footnote)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    HStack(spacing: 10) {
                        Button("链接导入") { showURLImportSheet = true }
                            .readingProminentButtonStyle()
                        Button("文件导入") { showFileImportPicker = true }
                            .readingSecondaryButtonStyle()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if currentFiltered.isEmpty {
                VStack(spacing: 10) {
                    Text("当前筛选下无匹配书源")
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    if healthFilter != .all {
                        Button("显示全部体检状态") {
                            healthFilter = .all
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.accent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section {
                        ForEach(currentFiltered) { source in
                            sourceRow(source)
                        }
                    } header: {
                        Text("共 \(currentFiltered.count) 条书源（已启用 \(enabledCount)）")
                            .font(.caption.monospacedDigit())
                            .textCase(nil)
                    }
                }
                .listStyle(.insetGrouped)
                .readingDismissKeyboardOnScroll()
            }

            if isSelecting {
                batchActionBar(filteredSources: currentFiltered)
            }
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle(isSelecting ? "已选 \(selectedURLs.count) 条" : "书源管理")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            stopHealthCheck()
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
                    if !allSources.isEmpty {
                        Menu {
                            healthCheckMenuItems(targets: checkTargets)
                        } label: {
                            Image(systemName: "stethoscope")
                        }
                        .accessibilityLabel("书源体检")
                    }

                    Menu {
                        Picker("排序方式", selection: $sortMode) {
                            ForEach(SortMode.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        Divider()
                        Menu {
                            healthCheckMenuItems(targets: checkTargets)
                        } label: {
                            Label("书源体检", systemImage: "stethoscope")
                        }
                        .disabled(allSources.isEmpty)
                        Divider()
                        Button {
                            isSelecting = true
                            selectedURLs.removeAll()
                        } label: {
                            Label("批量管理 / 检测 / 导出", systemImage: "checkmark.circle")
                        }
                        Button {
                            showExpressionDebuggerSheet = true
                        } label: {
                            Label("表达式规则调试台", systemImage: "wrench.and.screwdriver")
                        }
                        Button {
                            exportSourcesToClipboard(allSources)
                        } label: {
                            Label("导出全部书源 JSON", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }

                    Menu {
                        Button {
                            showQRImagePicker = true
                        } label: {
                            Label("识别二维码图片导入", systemImage: "qrcode.viewfinder")
                        }
                        Button {
                            importURLText = ""
                            importError = nil
                            showURLImportSheet = true
                        } label: {
                            Label("网络链接导入（URL）", systemImage: "link")
                        }
                        Button {
                            importJSONText = ""
                            importError = nil
                            showJSONImportSheet = true
                        } label: {
                            Label("粘贴 JSON 导入", systemImage: "doc.on.clipboard")
                        }
                        Button {
                            showFileImportPicker = true
                        } label: {
                            Label("本地文件导入（.json / .zip）", systemImage: "folder")
                        }
                        Divider()
                        Button {
                            isCreatingNewSource = true
                            editingSource = PureReadBookSource(
                                bookSourceUrl: "https://",
                                bookSourceName: ""
                            )
                        } label: {
                            Label("高级手动新建书源", systemImage: "square.and.pencil")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .confirmationDialog("删除书源", isPresented: Binding(
            get: { pendingDeleteSource != nil },
            set: { if !$0 { pendingDeleteSource = nil } }
        ), titleVisibility: .visible) {
            if let target = pendingDeleteSource {
                Button("删除「\(target.bookSourceName)」", role: .destructive) {
                    Task {
                        await container.deleteSource(target)
                        pendingDeleteSource = nil
                    }
                }
            }
            Button("取消", role: .cancel) { pendingDeleteSource = nil }
        }
        .sheet(isPresented: $showFileImportPicker) {
            PureReadDocumentPicker(
                contentTypes: PureReadDocumentPicker.allImportableTypes,
                allowsMultipleSelection: false
            ) { urls in
                guard let url = urls.first else { return }
                Task { await parseAndReviewFile(url: url) }
            }
        }
        .sheet(isPresented: $showQRImagePicker) {
            PureReadDocumentPicker(
                contentTypes: [.image, .png, .jpeg],
                allowsMultipleSelection: false
            ) { urls in
                guard let url = urls.first else { return }
                Task { await decodeQRImageAndImport(url: url) }
            }
        }
        .confirmationDialog("批量删除书源", isPresented: $showBatchDeleteConfirm, titleVisibility: .visible) {
            Button("删除所选 \(selectedURLs.count) 条书源", role: .destructive) {
                let urlsToDelete = container.sources
                    .filter { selectedURLs.contains($0.bookSourceUrl) }
                    .map(\.bookSourceUrl)
                Task {
                    await container.deleteSources(urls: urlsToDelete)
                    isSelecting = false
                    selectedURLs.removeAll()
                    Toast.show("已删除 \(urlsToDelete.count) 条书源")
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后不可恢复，已加入书架的书籍不会丢失但将无法通过被删书源更新。")
        }
        .sheet(isPresented: $showURLImportSheet, onDismiss: {
            if pendingShowReviewAfterDismiss {
                pendingShowReviewAfterDismiss = false
                showImportReview = true
            }
        }) { urlImportSheet }
        .sheet(isPresented: $showJSONImportSheet, onDismiss: {
            if pendingShowReviewAfterDismiss {
                pendingShowReviewAfterDismiss = false
                showImportReview = true
            }
        }) { jsonImportSheet }
        .sheet(isPresented: $showImportReview) { importReviewSheet }
        .sheet(isPresented: $showExpressionDebuggerSheet) { debuggerSheet }
        .sheet(isPresented: $showBatchGroupSheet) { batchGroupSheet }
        .sheet(item: $editingSource, onDismiss: {
            if let d = pendingDebugSource {
                pendingDebugSource = nil
                debuggingSource = d
            } else if let l = pendingLoginSource {
                pendingLoginSource = nil
                loginSource = l
            }
        }) { src in
            PureReadSourceEditorSheet(
                source: src,
                isNew: isCreatingNewSource,
                onSave: { updated in
                    Task {
                        try? await container.libraryStore.upsertSources([updated])
                        await container.reloadAll()
                        Toast.show("书源「\(updated.bookSourceName)」已保存")
                    }
                },
                onDebug: { target in
                    pendingDebugSource = target
                    editingSource = nil
                },
                onLogin: { target in
                    pendingLoginSource = target
                    editingSource = nil
                }
            )
        }
        .sheet(item: $debuggingSource) { src in
            PureReadSourceDebugSheet(source: src)
                .environmentObject(container)
        }
        .sheet(item: $loginSource) { src in
            PureReadSourceLoginSheet(source: src) { cookieHeader in
                var updated = src
                var headerObj: [String: String] = [:]
                if let raw = src.header,
                   let data = raw.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
                    headerObj = parsed
                }
                headerObj["Cookie"] = cookieHeader
                if let encoded = try? JSONSerialization.data(withJSONObject: headerObj),
                   let str = String(data: encoded, encoding: .utf8) {
                    updated.header = str
                }
                Task {
                    try? await container.libraryStore.upsertSources([updated])
                    await container.reloadAll()
                    Toast.show("已保存书源登录 Cookie")
                }
            }
        }
    }

    private func sourceRow(_ source: PureReadBookSource) -> some View {
        HStack(spacing: 12) {
            if isSelecting {
                Button {
                    if selectedURLs.contains(source.bookSourceUrl) {
                        selectedURLs.remove(source.bookSourceUrl)
                    } else {
                        selectedURLs.insert(source.bookSourceUrl)
                    }
                } label: {
                    Image(systemName: selectedURLs.contains(source.bookSourceUrl) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(ReadingTheme.accent)
                }
                .buttonStyle(.plain)
            }

            Button {
                if isSelecting {
                    if selectedURLs.contains(source.bookSourceUrl) {
                        selectedURLs.remove(source.bookSourceUrl)
                    } else {
                        selectedURLs.insert(source.bookSourceUrl)
                    }
                } else {
                    isCreatingNewSource = false
                    editingSource = source
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.bookSourceName)
                        .font(.body)
                        .foregroundStyle(source.enabled ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                        .lineLimit(1)
                        .layoutPriority(1)

                    HStack(spacing: 6) {
                        if let report = container.sourceHealthReports[source.bookSourceUrl] {
                            healthBadge(for: report)
                        }
                        if let grp = source.bookSourceGroup, !grp.isEmpty {
                            Text(grp)
                                .font(.caption2)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(ReadingTheme.accentSoft, in: Capsule())
                                .lineLimit(1)
                        }
                        Text(source.host.isEmpty ? source.bookSourceUrl : source.host)
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isSelecting {
                Toggle("", isOn: Binding(
                    get: { source.enabled },
                    set: { _ in Task { await container.toggleSourceEnabled(source) } }
                ))
                .labelsHidden()
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            if !isSelecting {
                Button {
                    isCreatingNewSource = false
                    editingSource = source
                } label: {
                    Label("编辑完整规则", systemImage: "pencil")
                }
                Button {
                    debuggingSource = source
                } label: {
                    Label("4 步端到端调试", systemImage: "ladybug")
                }
                Button {
                    loginSource = source
                } label: {
                    Label("网页登录 / 捕获 Cookie", systemImage: "person.badge.key")
                }
                Button {
                    exportSourcesToClipboard([source])
                } label: {
                    Label("复制书源 JSON", systemImage: "doc.on.doc")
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

    @ViewBuilder
    private func healthBadge(for report: PureReadSourceHealthReport) -> some View {
        let style: (fg: Color, bg: Color) = {
            switch report.status {
            case .healthy:
                return (ReadingTheme.statusHealthy, ReadingTheme.statusHealthy.opacity(0.12))
            case .slow:
                return (ReadingTheme.statusWarning, ReadingTheme.statusWarning.opacity(0.14))
            case .fakeAliveNoTOC, .fakeAliveEmptyBody, .failed:
                return (ReadingTheme.statusDanger, ReadingTheme.statusDanger.opacity(0.12))
            case .circuitOpen:
                return (ReadingTheme.statusMutedInfo, ReadingTheme.statusMutedInfo.opacity(0.12))
            }
        }()

        Text(report.shortBadgeText)
            .font(.caption2.monospacedDigit().weight(.medium))
            .foregroundStyle(style.fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(style.bg, in: Capsule())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func healthSummaryStrip(counts: HealthSummaryCounts, duplicateURLs: Set<String>) -> some View {
        let abnormalCount = counts.enabledAbnormal
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                if isBatchChecking {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showHealthBanner.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("\(checkMode == .deep ? "完整体检" : "快速检测") \(batchCheckProgress.done)/\(batchCheckProgress.total)")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                                .lineLimit(1)
                            Image(systemName: showHealthBanner ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button("停止") {
                        stopHealthCheck()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.statusDanger)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                } else {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showHealthBanner.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                            Text("体检概览 · 已测 \(counts.checked) 条")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                                .lineLimit(1)
                            Image(systemName: showHealthBanner ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Menu {
                    Button {
                        Task {
                            let reports = Array(container.sourceHealthReports.values)
                            let n = await container.applyHealthWeights(for: reports)
                            Toast.show(n > 0 ? "已按速度优先调整 \(n) 条书源排序" : "所有书源排序已是最新")
                        }
                    } label: {
                        Label("按速度优先排序", systemImage: "slider.horizontal.3")
                    }
                    .disabled(container.sourceHealthReports.isEmpty || isBatchChecking)

                    Button {
                        Task {
                            let reports = Array(container.sourceHealthReports.values)
                            let n = await container.demoteSlowSources(from: reports)
                            Toast.show(n > 0 ? "已将 \(n) 条偏慢书源排到后面" : "暂无需要调整的偏慢书源")
                        }
                    } label: {
                        Label("把慢源排到后面", systemImage: "tortoise")
                    }
                    .disabled(counts.slow == 0 || isBatchChecking)

                    Button {
                        Task {
                            let reports = Array(container.sourceHealthReports.values)
                            let n = await container.disableUnhealthySources(from: reports)
                            Toast.show(n > 0 ? "已停用 \(n) 条不可用书源" : "暂无需要停用的不可用书源")
                        }
                    } label: {
                        Label("停用不可用书源", systemImage: "nosign")
                    }
                    .disabled((counts.failed + counts.fakeAlive) == 0 || counts.enabledAbnormal == 0 || isBatchChecking)

                    Button {
                        Task {
                            let n = await container.disableDuplicateHostSources()
                            Toast.show(n > 0 ? "已停用 \(n) 条同站点重复源" : "暂无同站点重复启用源")
                        }
                    } label: {
                        Label("停用同站点重复源", systemImage: "doc.on.doc")
                    }
                    .disabled(duplicateURLs.isEmpty || isBatchChecking)

                    Divider()

                    Button(role: .destructive) {
                        Task {
                            healthFilter = .all
                            await container.saveSourceHealthReports([:])
                            Toast.show("已清除体检结果")
                        }
                    } label: {
                        Label("清除体检结果", systemImage: "trash")
                    }
                    .disabled(container.sourceHealthReports.isEmpty || isBatchChecking)
                } label: {
                    HStack(spacing: 3) {
                        Text("一键整理")
                            .font(.caption.weight(.medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(ReadingTheme.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(ReadingTheme.accentSoft, in: Capsule())
                }
            }
            .padding(.horizontal, 16)

            if isBatchChecking {
                ProgressView(
                    value: Double(min(batchCheckProgress.done, max(1, batchCheckProgress.total))),
                    total: Double(max(1, batchCheckProgress.total))
                )
                .progressViewStyle(.linear)
                .tint(ReadingTheme.accent)
                .padding(.horizontal, 16)
            }

            if !isBatchChecking && abnormalCount > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.statusDanger)
                    Text("发现 \(abnormalCount) 条不可用书源")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        Task {
                            let reports = Array(container.sourceHealthReports.values)
                            let n = await container.disableUnhealthySources(from: reports)
                            Toast.show(n > 0 ? "已停用 \(n) 条不可用书源" : "暂无需要停用的不可用书源")
                        }
                    } label: {
                        Text("一键停用")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ReadingTheme.statusDanger)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(ReadingTheme.statusDanger.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
            }

            if showHealthBanner {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(SourceHealthFilter.allCases) { f in
                            let selected = healthFilter == f
                            let pillText: String = {
                                switch f {
                                case .all: return "全部"
                                case .usable: return "可用 \(counts.usable)"
                                case .fakeAlive: return "不可读 \(counts.fakeAlive)"
                                case .failed: return "不可用 \(counts.failed)"
                                case .slow: return "偏慢 \(counts.slow)"
                                case .duplicate: return "重复启用 \(counts.duplicate)"
                                }
                            }()
                            Button {
                                healthFilter = (selected && f != .all) ? .all : f
                            } label: {
                                Text(pillText)
                                    .font(.caption2.monospacedDigit().weight(selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(selected ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
        .padding(.bottom, 8)
        .background(ReadingTheme.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
        }
    }

    private func searchAndFilterHeader(
        totalCount: Int,
        enabledCount: Int,
        disabledCount: Int,
        groups: [String]
    ) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(ReadingTheme.secondaryInk)
                TextField("搜索书源名称、域名或分组", text: $searchText)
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
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(StatusFilter.allCases) { f in
                        let selected = statusFilter == f
                        let num: Int = {
                            switch f {
                            case .all: return totalCount
                            case .enabled: return enabledCount
                            case .disabled: return disabledCount
                            }
                        }()
                        Button {
                            statusFilter = f
                        } label: {
                            Text("\(f.rawValue) \(num)")
                                .font(.caption.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(selected ? ReadingTheme.accentFill : ReadingTheme.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    if groups.count > 1 {
                        Divider().frame(height: 18)
                        ForEach(groups.dropFirst(), id: \.self) { grp in
                            let active = selectedGroup == grp
                            Button {
                                selectedGroup = active ? "全部" : grp
                            } label: {
                                Text("#\(grp)")
                                    .font(.caption.weight(active ? .semibold : .regular))
                                    .foregroundStyle(active ? ReadingTheme.onAccent : ReadingTheme.secondaryInk)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(active ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 10)
    }

    private func batchActionBar(filteredSources: [PureReadBookSource]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                Button("全选") {
                    selectedURLs = Set(filteredSources.map(\.bookSourceUrl))
                }
                .font(.subheadline)

                Button("启用") {
                    Task { await batchSetEnabled(true) }
                }
                .font(.subheadline)
                .disabled(selectedURLs.isEmpty)

                Button("停用") {
                    Task { await batchSetEnabled(false) }
                }
                .font(.subheadline)
                .disabled(selectedURLs.isEmpty)

                Button("改分组") {
                    batchGroupName = ""
                    showBatchGroupSheet = true
                }
                .font(.subheadline)
                .disabled(selectedURLs.isEmpty)

                Menu {
                    let targets = container.sources.filter { selectedURLs.contains($0.bookSourceUrl) }
                    healthCheckMenuItems(targets: targets)
                } label: {
                    Text("检测")
                        .font(.subheadline)
                }
                .disabled(selectedURLs.isEmpty || isBatchChecking)

                Button("导出") {
                    let picked = container.sources.filter { selectedURLs.contains($0.bookSourceUrl) }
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
                Section("目标分组名称（留空则清空分组）") {
                    TextField("例如：精品 / 历史 / 备用", text: $batchGroupName)
                }
            }
            .navigationTitle("批量修改分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showBatchGroupSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        let grp = batchGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let targets = container.sources.filter { selectedURLs.contains($0.bookSourceUrl) }.map { src -> PureReadBookSource in
                            var copy = src
                            copy.bookSourceGroup = grp.isEmpty ? nil : grp
                            return copy
                        }
                        Task {
                            try? await container.libraryStore.upsertSources(targets)
                            await container.reloadAll()
                            showBatchGroupSheet = false
                            isSelecting = false
                            selectedURLs.removeAll()
                            Toast.show("已更新 \(targets.count) 条书源分组")
                        }
                    }
                }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.36)
    }

    private func batchSetEnabled(_ enabled: Bool) async {
        let targets = container.sources.filter { selectedURLs.contains($0.bookSourceUrl) }.map { src -> PureReadBookSource in
            var copy = src
            copy.enabled = enabled
            return copy
        }
        try? await container.libraryStore.upsertSources(targets)
        await container.reloadAll()
        Toast.show(enabled ? "已批量启用 \(targets.count) 条书源" : "已批量停用 \(targets.count) 条书源")
    }

    private func stopHealthCheck() {
        guard isBatchChecking else { return }
        batchCheckTask?.cancel()
        isBatchChecking = false
    }

    private func runHealthCheck(targets: [PureReadBookSource], mode: PureReadSourceHealthCheckMode) {
        let searchableTargets = targets.filter { src in
            !(src.searchUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !searchableTargets.isEmpty else {
            Toast.show("当前范围内没有支持搜索的书源", kind: .information)
            return
        }

        batchCheckTask?.cancel()
        let gen = UUID()
        batchCheckGeneration = gen
        checkMode = mode
        showHealthBanner = true
        isBatchChecking = true
        batchCheckProgress = (0, searchableTargets.count)

        let service = container.sourceService
        let concurrency = checkConcurrency
        let initialReports = container.sourceHealthReports
        let containerRef = container

        batchCheckTask = Task { @MainActor in
            defer {
                if batchCheckGeneration == gen {
                    isBatchChecking = false
                }
            }

            var merged = initialReports
            var doneCount = 0
            var usableCount = 0
            var hasPendingFlush = false
            var lastFlushTime = Date.distantPast
            let flushInterval: TimeInterval = 0.25

            let stream = service.checkSourcesHealthStream(
                sources: searchableTargets,
                mode: mode,
                maxConcurrency: concurrency,
                perSourceTimeoutSeconds: 12
            )

            for await report in stream {
                if Task.isCancelled || batchCheckGeneration != gen { break }
                merged[report.sourceID] = report
                doneCount += 1
                if report.isUsable { usableCount += 1 }
                hasPendingFlush = true

                let now = Date()
                if now.timeIntervalSince(lastFlushTime) >= flushInterval {
                    guard batchCheckGeneration == gen else { break }
                    containerRef.sourceHealthReports = merged
                    batchCheckProgress = (doneCount, searchableTargets.count)
                    hasPendingFlush = false
                    lastFlushTime = now
                }
            }

            guard batchCheckGeneration == gen else { return }
            if hasPendingFlush {
                containerRef.sourceHealthReports = merged
                batchCheckProgress = (doneCount, searchableTargets.count)
            }
            if doneCount > 0 {
                let finalSnapshot = merged
                if Task.isCancelled {
                    Task.detached {
                        await containerRef.saveSourceHealthReports(finalSnapshot)
                    }
                } else {
                    await containerRef.saveSourceHealthReports(finalSnapshot)
                }
            }
            if !Task.isCancelled {
                let modeLabel = mode == .deep ? "完整体检" : "快速检测"
                Toast.show("\(modeLabel)完成：\(usableCount) / \(searchableTargets.count) 条书源可用")
            }
        }
    }

    private func exportSourcesToClipboard(_ list: [PureReadBookSource]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(list), let str = String(data: data, encoding: .utf8) {
            UIPasteboard.general.string = str
            Toast.show("已复制 \(list.count) 条书源 JSON 到剪贴板")
        }
    }

    private func decodeQRImageAndImport(url: URL) async {
        guard let data = try? PureReadLocalBookStore.readCoordinatedData(from: url),
              let ciImage = CIImage(data: data),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]),
              let features = detector.features(in: ciImage) as? [CIQRCodeFeature],
              let payload = features.compactMap(\.messageString).first(where: { !$0.isEmpty }) else {
            Toast.show("未在图片中识别到有效二维码", kind: .warning)
            return
        }
        var extracted = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        if let comps = URLComponents(string: extracted),
           let srcParam = comps.queryItems?.first(where: { $0.name == "src" })?.value, !srcParam.isEmpty {
            extracted = srcParam
        }
        if extracted.lowercased().hasPrefix("http://") || extracted.lowercased().hasPrefix("https://") {
            importURLText = extracted
            await fetchURLForReview()
        } else {
            prepareImportReview(rawText: extracted)
        }
    }

    private var urlImportSheet: some View {
        ReadingNavigationStack {
            Form {
                Section {
                    TextField(text: $importURLText, prompt: Text(verbatim: "输入书源 JSON 链接（https://...）")) {
                        Text("链接")
                    }
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    if let importError {
                        Text(importError).font(.caption).foregroundStyle(.red)
                    }
                } header: {
                    Text("远程书源链接").textCase(nil)
                } footer: {
                    Text("获取后将先展示新增 / 更新 / 已有预览，由你确认后再写入书源库。")
                }
            }
            .navigationTitle("链接导入书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showURLImportSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isFetchingURL ? "获取中…" : "获取预览") {
                        Task { await fetchURLForReview() }
                    }
                    .disabled(isFetchingURL || importURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var jsonImportSheet: some View {
        ReadingNavigationStack {
            Form {
                Section("粘贴书源 JSON（支持单条对象或数组）") {
                    TextEditor(text: $importJSONText)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 220)
                    if let importError {
                        Text(importError).font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("粘贴 JSON 导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showJSONImportSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("解析预览") {
                        prepareImportReview(rawText: importJSONText)
                    }
                    .disabled(importJSONText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private var importReviewSheet: some View {
        let existingMap = Dictionary(uniqueKeysWithValues: container.sources.map { ($0.bookSourceUrl, $0) })
        let newCount = reviewCandidates.filter { existingMap[$0.bookSourceUrl] == nil }.count
        let updateCount = reviewCandidates.filter { cand in
            guard let old = existingMap[cand.bookSourceUrl] else { return false }
            return old != cand
        }.count
        let sameCount = max(0, reviewCandidates.count - newCount - updateCount)

        return ReadingNavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Label("新增 \(newCount)", systemImage: "plus.circle.fill").foregroundStyle(.green)
                        Label("更新 \(updateCount)", systemImage: "arrow.triangle.2.circlepath.circle.fill").foregroundStyle(.orange)
                        Label("已有 \(sameCount)", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    }
                    .font(.caption.weight(.medium))

                    HStack(spacing: 8) {
                        Button("全选") {
                            selectedCandidateURLs = Set(reviewCandidates.map(\.bookSourceUrl))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button("仅新增与更新") {
                            selectedCandidateURLs = Set(reviewCandidates.compactMap { cand in
                                guard let old = existingMap[cand.bookSourceUrl] else { return cand.bookSourceUrl }
                                return old == cand ? nil : cand.bookSourceUrl
                            })
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button("全不选") {
                            selectedCandidateURLs.removeAll()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } header: {
                    Text("导入预览（已选 \(selectedCandidateURLs.count) / \(reviewCandidates.count)）").textCase(nil)
                }

                Section {
                    ForEach(reviewCandidates) { cand in
                        let status: (String, Color) = {
                            guard let old = existingMap[cand.bookSourceUrl] else { return ("新增", .green) }
                            return old == cand ? ("已有", .secondary) : ("更新", .orange)
                        }()
                        let checked = selectedCandidateURLs.contains(cand.bookSourceUrl)
                        Button {
                            if checked {
                                selectedCandidateURLs.remove(cand.bookSourceUrl)
                            } else {
                                selectedCandidateURLs.insert(cand.bookSourceUrl)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(checked ? ReadingTheme.accent : ReadingTheme.secondaryInk)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(cand.bookSourceName).font(.subheadline.weight(.medium)).foregroundStyle(ReadingTheme.ink)
                                    Text(cand.bookSourceUrl).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Text(status.0)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(status.1)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(status.1.opacity(0.14), in: Capsule())
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("确认导入书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showImportReview = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入所选") {
                        let chosen = reviewCandidates.filter { selectedCandidateURLs.contains($0.bookSourceUrl) }
                        Task {
                            try? await container.libraryStore.upsertSources(chosen)
                            await container.reloadAll()
                            showImportReview = false
                            showURLImportSheet = false
                            showJSONImportSheet = false
                            Toast.show("已成功导入 \(chosen.count) 条书源")
                        }
                    }
                    .disabled(selectedCandidateURLs.isEmpty)
                }
            }
        }
    }

    private var debuggerSheet: some View {
        ReadingNavigationStack {
            Form {
                Section("输入片段（HTML / JSON / 文本）") {
                    TextEditor(text: $debugSampleInput)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 110)
                }
                Section("规则表达式") {
                    TextField("例如：class.book@tag.a@text", text: $debugRuleExpr)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("运行规则") {
                        Task {
                            do {
                                let res = try await container.ruleEngine.evaluateString(
                                    rule: debugRuleExpr,
                                    input: debugSampleInput,
                                    context: PureReadJSContext(baseUrl: "https://example.com")
                                )
                                debugOutput = res.isEmpty ? "（空结果）" : res
                            } catch {
                                debugOutput = "解析失败：\(error.localizedDescription)"
                            }
                        }
                    }
                }
                Section("输出结果") {
                    Text(debugOutput.isEmpty ? "点击「运行规则」查看解析结果" : debugOutput)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(debugOutput.isEmpty ? .secondary : .primary)
                }
            }
            .navigationTitle("表达式规则调试台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showExpressionDebuggerSheet = false }
                }
            }
        }
    }

    private func fetchURLForReview() async {
        var rawURL = importURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawURL.lowercased().hasPrefix("http://") && !rawURL.lowercased().hasPrefix("https://") {
            rawURL = "https://" + rawURL
        }
        guard let url = URL(string: rawURL) else {
            importError = "请输入有效的 URL 地址"
            return
        }
        isFetchingURL = true
        importError = nil
        defer { isFetchingURL = false }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                importError = "远程服务器返回 HTTP \(http.statusCode)"
                return
            }
            let text = PureReadTextDecoder.decode(data: data)
            prepareImportReview(rawText: text)
        } catch {
            importError = "获取链接失败：\(error.localizedDescription)"
        }
    }

    private func parseAndReviewFile(url: URL) async {
        do {
            let data = try PureReadLocalBookStore.readCoordinatedData(from: url)
            let ext = url.pathExtension.lowercased()
            if ext == "zip", let archive = try? PureReadZipArchive(data: data) {
                var merged: [PureReadBookSource] = []
                for entry in archive.entries where !entry.isDirectory && !entry.path.contains("__MACOSX") && (entry.path as NSString).pathExtension.lowercased() == "json" {
                    if let d = try? archive.extract(entry),
                       let parsed = try? decodeSourcesLenient(from: d) {
                        merged.append(contentsOf: parsed)
                    }
                }
                if !merged.isEmpty {
                    presentReview(candidates: merged)
                    return
                }
            }
            let parsed = try decodeSourcesLenient(from: data)
            presentReview(candidates: parsed)
        } catch {
            Toast.show("解析书源文件失败：\(error.localizedDescription)", kind: .warning)
        }
    }

    private func prepareImportReview(rawText: String) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), !data.isEmpty else {
            importError = "内容为空"
            return
        }
        do {
            let decoded = try decodeSourcesLenient(from: data)
            presentReview(candidates: decoded)
        } catch {
            importError = "书源 JSON 解析失败：\(error.localizedDescription)"
        }
    }

    private func decodeSourcesLenient(from data: Data) throws -> [PureReadBookSource] {
        let decoder = JSONDecoder()
        if let arr = try? decoder.decode([PureReadBookSource].self, from: data), !arr.isEmpty {
            return arr
        }
        if let one = try? decoder.decode(PureReadBookSource.self, from: data) {
            return [one]
        }
        if let rawArr = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            var out: [PureReadBookSource] = []
            for el in rawArr {
                if JSONSerialization.isValidJSONObject(el),
                   let d = try? JSONSerialization.data(withJSONObject: el),
                   let s = try? decoder.decode(PureReadBookSource.self, from: d) {
                    out.append(s)
                }
            }
            if !out.isEmpty { return out }
        }
        throw PureReadRuleError.invalidJSON("无法识别为有效书源 JSON")
    }

    private func presentReview(candidates: [PureReadBookSource]) {
        // 按 bookSourceUrl 去重（保留后者），避免 ForEach 重复 ID
        var seenOrder: [String] = []
        var dedupMap: [String: PureReadBookSource] = [:]
        for item in candidates {
            if dedupMap[item.bookSourceUrl] == nil {
                seenOrder.append(item.bookSourceUrl)
            }
            dedupMap[item.bookSourceUrl] = item
        }
        let deduped = seenOrder.compactMap { dedupMap[$0] }
        guard !deduped.isEmpty else {
            importError = "未发现有效书源条目"
            return
        }
        let existingMap = Dictionary(uniqueKeysWithValues: container.sources.map { ($0.bookSourceUrl, $0) })
        reviewCandidates = deduped
        selectedCandidateURLs = Set(deduped.compactMap { cand in
            guard let old = existingMap[cand.bookSourceUrl] else { return cand.bookSourceUrl }
            return old == cand ? nil : cand.bookSourceUrl
        })
        if selectedCandidateURLs.isEmpty {
            selectedCandidateURLs = Set(deduped.map(\.bookSourceUrl))
        }
        if showURLImportSheet || showJSONImportSheet {
            pendingShowReviewAfterDismiss = true
            showURLImportSheet = false
            showJSONImportSheet = false
        } else {
            showImportReview = true
        }
    }
}

// MARK: - 完整书源规则编辑器（基本信息 / 搜索 / 详情 / 目录 / 正文 / 原始 JSON）

struct PureReadSourceEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let source: PureReadBookSource
    let isNew: Bool
    let onSave: (PureReadBookSource) -> Void
    let onDebug: (PureReadBookSource) -> Void
    let onLogin: (PureReadBookSource) -> Void

    @State private var name: String
    @State private var url: String
    @State private var group: String
    @State private var weight: Int
    @State private var enabled: Bool
    @State private var header: String
    @State private var loginUrl: String
    @State private var searchUrl: String
    @State private var exploreUrl: String

    @State private var sBookList: String
    @State private var sName: String
    @State private var sAuthor: String
    @State private var sBookUrl: String
    @State private var sCoverUrl: String
    @State private var sIntro: String
    @State private var sLastChapter: String

    @State private var iInit: String
    @State private var iName: String
    @State private var iAuthor: String
    @State private var iIntro: String
    @State private var iCoverUrl: String
    @State private var iTocUrl: String

    @State private var tChapterList: String
    @State private var tChapterName: String
    @State private var tChapterUrl: String
    @State private var tIsVolume: String
    @State private var tNextTocUrl: String

    @State private var cContent: String
    @State private var cTitle: String
    @State private var cNextContentUrl: String
    @State private var cReplaceRegex: String

    @State private var showRawJSON = false
    @State private var rawJSONText = ""

    init(
        source: PureReadBookSource,
        isNew: Bool,
        onSave: @escaping (PureReadBookSource) -> Void,
        onDebug: @escaping (PureReadBookSource) -> Void,
        onLogin: @escaping (PureReadBookSource) -> Void
    ) {
        self.source = source
        self.isNew = isNew
        self.onSave = onSave
        self.onDebug = onDebug
        self.onLogin = onLogin
        _name = State(initialValue: source.bookSourceName)
        _url = State(initialValue: source.bookSourceUrl)
        _group = State(initialValue: source.bookSourceGroup ?? "")
        _weight = State(initialValue: source.weight)
        _enabled = State(initialValue: source.enabled)
        _header = State(initialValue: source.header ?? "")
        _loginUrl = State(initialValue: source.loginUrl ?? "")
        _searchUrl = State(initialValue: source.searchUrl ?? "")
        _exploreUrl = State(initialValue: source.exploreUrl ?? "")

        _sBookList = State(initialValue: source.ruleSearch?.bookList ?? "")
        _sName = State(initialValue: source.ruleSearch?.name ?? "")
        _sAuthor = State(initialValue: source.ruleSearch?.author ?? "")
        _sBookUrl = State(initialValue: source.ruleSearch?.bookUrl ?? "")
        _sCoverUrl = State(initialValue: source.ruleSearch?.coverUrl ?? "")
        _sIntro = State(initialValue: source.ruleSearch?.intro ?? "")
        _sLastChapter = State(initialValue: source.ruleSearch?.lastChapter ?? "")

        _iInit = State(initialValue: source.ruleBookInfo?.initializeRule ?? "")
        _iName = State(initialValue: source.ruleBookInfo?.name ?? "")
        _iAuthor = State(initialValue: source.ruleBookInfo?.author ?? "")
        _iIntro = State(initialValue: source.ruleBookInfo?.intro ?? "")
        _iCoverUrl = State(initialValue: source.ruleBookInfo?.coverUrl ?? "")
        _iTocUrl = State(initialValue: source.ruleBookInfo?.tocUrl ?? "")

        _tChapterList = State(initialValue: source.ruleToc?.chapterList ?? "")
        _tChapterName = State(initialValue: source.ruleToc?.chapterName ?? "")
        _tChapterUrl = State(initialValue: source.ruleToc?.chapterUrl ?? "")
        _tIsVolume = State(initialValue: source.ruleToc?.isVolume ?? "")
        _tNextTocUrl = State(initialValue: source.ruleToc?.nextTocUrl ?? "")

        _cContent = State(initialValue: source.ruleContent?.content ?? "")
        _cTitle = State(initialValue: source.ruleContent?.title ?? "")
        _cNextContentUrl = State(initialValue: source.ruleContent?.nextContentUrl ?? "")
        _cReplaceRegex = State(initialValue: source.ruleContent?.replaceRegex ?? "")
    }

    var body: some View {
        ReadingNavigationStack {
            Form {
                if !isNew {
                    Section {
                        HStack(spacing: 12) {
                            Button {
                                onDebug(buildSource())
                            } label: {
                                Label("4 步端到端调试", systemImage: "ladybug")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                            }
                            .readingSecondaryButtonStyle()

                            Button {
                                onLogin(buildSource())
                            } label: {
                                Label("登录取 Cookie", systemImage: "person.badge.key")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                            }
                            .readingSecondaryButtonStyle()
                        }
                    }
                }

                Section("基本信息") {
                    TextField("书源名称", text: $name)
                    TextField("书源域名 / 唯一 URL", text: $url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("分组（可选）", text: $group)
                    Stepper("排序权重：\(weight)", value: $weight, in: -100...9999)
                    Toggle("启用该书源", isOn: $enabled).tint(ReadingTheme.toggleTint)
                    TextField("搜索地址模板（searchUrl）", text: $searchUrl)
                        .font(.system(.caption, design: .monospaced))
                        .textInputAutocapitalization(.never)
                    TextField("发现地址（exploreUrl）", text: $exploreUrl)
                        .font(.system(.caption, design: .monospaced))
                        .textInputAutocapitalization(.never)
                    TextField("登录/验证地址（loginUrl）", text: $loginUrl)
                        .font(.system(.caption, design: .monospaced))
                        .textInputAutocapitalization(.never)
                    TextField("请求头 JSON（header）", text: $header)
                        .font(.system(.caption, design: .monospaced))
                        .textInputAutocapitalization(.never)
                }

                Section("搜索规则（ruleSearch）") {
                    ruleField("书籍列表 (bookList)", text: $sBookList)
                    ruleField("书名 (name)", text: $sName)
                    ruleField("作者 (author)", text: $sAuthor)
                    ruleField("详情链接 (bookUrl)", text: $sBookUrl)
                    ruleField("封面 (coverUrl)", text: $sCoverUrl)
                    ruleField("简介 (intro)", text: $sIntro)
                    ruleField("最新章节 (lastChapter)", text: $sLastChapter)
                }

                Section("详情规则（ruleBookInfo）") {
                    ruleField("预处理 (init)", text: $iInit)
                    ruleField("书名 (name)", text: $iName)
                    ruleField("作者 (author)", text: $iAuthor)
                    ruleField("简介 (intro)", text: $iIntro)
                    ruleField("封面 (coverUrl)", text: $iCoverUrl)
                    ruleField("目录链接 (tocUrl)", text: $iTocUrl)
                }

                Section("目录规则（ruleToc）") {
                    ruleField("章节列表 (chapterList)", text: $tChapterList)
                    ruleField("章节名 (chapterName)", text: $tChapterName)
                    ruleField("章节链接 (chapterUrl)", text: $tChapterUrl)
                    ruleField("卷标题判断 (isVolume)", text: $tIsVolume)
                    ruleField("下一页目录 (nextTocUrl)", text: $tNextTocUrl)
                }

                Section("正文规则（ruleContent）") {
                    ruleField("正文内容 (content)", text: $cContent)
                    ruleField("章节标题 (title)", text: $cTitle)
                    ruleField("正文下一页 (nextContentUrl)", text: $cNextContentUrl)
                    ruleField("正文替换正则 (replaceRegex)", text: $cReplaceRegex)
                }

                Section("高级 JSON") {
                    Button("查看 / 复制完整书源 JSON") {
                        let enc = JSONEncoder()
                        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                        if let d = try? enc.encode(buildSource()), let s = String(data: d, encoding: .utf8) {
                            rawJSONText = s
                            showRawJSON = true
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "新建书源" : "编辑书源规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(buildSource())
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .sheet(isPresented: $showRawJSON) {
                ReadingNavigationStack {
                    ScrollView {
                        Text(rawJSONText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(14)
                    }
                    .navigationTitle("原始书源 JSON（只读）")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("复制") {
                                UIPasteboard.general.string = rawJSONText
                                Toast.show("已复制 JSON")
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("关闭") { showRawJSON = false }
                        }
                    }
                }
            }
        }
    }

    private func ruleField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(ReadingTheme.secondaryInk)
            TextField(label, text: text)
                .font(.system(.caption, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    private func nonEmpty(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private func buildSource() -> PureReadBookSource {
        var copy = source
        copy.bookSourceName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.bookSourceUrl = url.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.bookSourceGroup = nonEmpty(group)
        copy.weight = weight
        copy.enabled = enabled
        copy.header = nonEmpty(header)
        copy.loginUrl = nonEmpty(loginUrl)
        copy.searchUrl = nonEmpty(searchUrl)
        copy.exploreUrl = nonEmpty(exploreUrl)

        var rs = copy.ruleSearch ?? PureReadSearchRule()
        rs.bookList = nonEmpty(sBookList)
        rs.name = nonEmpty(sName)
        rs.author = nonEmpty(sAuthor)
        rs.bookUrl = nonEmpty(sBookUrl)
        rs.coverUrl = nonEmpty(sCoverUrl)
        rs.intro = nonEmpty(sIntro)
        rs.lastChapter = nonEmpty(sLastChapter)
        copy.ruleSearch = rs

        var ri = copy.ruleBookInfo ?? PureReadBookInfoRule()
        ri.initializeRule = nonEmpty(iInit)
        ri.name = nonEmpty(iName)
        ri.author = nonEmpty(iAuthor)
        ri.intro = nonEmpty(iIntro)
        ri.coverUrl = nonEmpty(iCoverUrl)
        ri.tocUrl = nonEmpty(iTocUrl)
        copy.ruleBookInfo = ri

        var rt = copy.ruleToc ?? PureReadTocRule()
        rt.chapterList = nonEmpty(tChapterList)
        rt.chapterName = nonEmpty(tChapterName)
        rt.chapterUrl = nonEmpty(tChapterUrl)
        rt.isVolume = nonEmpty(tIsVolume)
        rt.nextTocUrl = nonEmpty(tNextTocUrl)
        copy.ruleToc = rt

        var rc = copy.ruleContent ?? PureReadContentRule()
        rc.content = nonEmpty(cContent)
        rc.title = nonEmpty(cTitle)
        rc.nextContentUrl = nonEmpty(cNextContentUrl)
        rc.replaceRegex = nonEmpty(cReplaceRegex)
        copy.ruleContent = rc

        return copy
    }
}

// MARK: - 4 步端到端书源联调器（搜索 -> 详情 -> 目录 -> 首章正文）

struct PureReadSourceDebugSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer
    let source: PureReadBookSource

    @State private var keyword = "青山行记"
    @State private var isRunning = false
    @State private var logs: [String] = []

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("端到端联调参数") {
                    TextField("搜索测试关键词", text: $keyword)
                    Button {
                        Task { await runPipeline() }
                    } label: {
                        HStack {
                            Text(isRunning ? "正在联调…" : "开始 4 步端到端测试")
                            Spacer()
                            if isRunning { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isRunning || keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section("执行日志（\(logs.count)）") {
                    if logs.isEmpty {
                        Text("将依次测试：1. 搜索列表 → 2. 书籍详情 → 3. 章节目录 → 4. 首章正文提取。")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    } else {
                        ForEach(Array(logs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("书源调试 · \(source.bookSourceName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func runPipeline() async {
        isRunning = true
        logs = []
        defer { isRunning = false }
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let t0 = Date()
            logs.append("[1/4] 搜索「\(q)」…")
            let hits = try await container.sourceService.search(keyword: q, source: source)
            logs.append("✓ 搜索命中 \(hits.count) 条（\(Int(Date().timeIntervalSince(t0) * 1000))ms）")
            guard let first = hits.first else {
                logs.append("× 未命中任何书籍，流程终止。")
                return
            }
            logs.append("  首条：《\(first.title)》- \(first.author)\n  URL: \(first.bookUrl)")

            let t1 = Date()
            logs.append("[2/4] 拉取书籍详情…")
            let detail = try await container.sourceService.fetchBookDetail(book: first.toBook(), source: source)
            logs.append("✓ 详情解析完成（\(Int(Date().timeIntervalSince(t1) * 1000))ms），tocUrl: \(detail.tocUrl)")

            let t2 = Date()
            logs.append("[3/4] 拉取章节目录…")
            let chapters = try await container.sourceService.fetchChapters(book: detail, source: source)
            logs.append("✓ 目录解析完成（\(Int(Date().timeIntervalSince(t2) * 1000))ms），共 \(chapters.count) 章")
            guard let ch = chapters.first(where: { !$0.isVolume }) ?? chapters.first else {
                logs.append("× 目录为空，流程终止。")
                return
            }
            logs.append("  首章：\(ch.title)")

            let t3 = Date()
            logs.append("[4/4] 提取首章正文…")
            let body = try await container.sourceService.fetchChapterContent(chapter: ch, book: detail, source: source)
            logs.append("✓ 正文提取完成（\(Int(Date().timeIntervalSince(t3) * 1000))ms），共 \(body.count) 字")
            logs.append("  节选：\(String(body.prefix(160)))…")
        } catch {
            logs.append("× 失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - WebView 登录 / 过盾 Cookie 捕获页

struct PureReadSourceLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    let source: PureReadBookSource
    let onCaptureCookies: (String) -> Void

    @State private var webViewRef: WKWebView? = nil

    private var targetURL: URL {
        let raw = (source.loginUrl?.isEmpty == false ? source.loginUrl! : source.bookSourceUrl)
        return URL(string: raw) ?? URL(string: "https://example.com")!
    }

    var body: some View {
        ReadingNavigationStack {
            PureReadLoginWebView(url: targetURL, webViewRef: $webViewRef)
                .navigationTitle("登录 / 验证 · \(source.bookSourceName)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存 Cookie") {
                            webViewRef?.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                                let host = targetURL.host?.lowercased() ?? ""
                                let matched = cookies.filter { host.isEmpty || host.hasSuffix($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()) }
                                let list = matched.isEmpty ? cookies : matched
                                for c in list {
                                    HTTPCookieStorage.shared.setCookie(c)
                                }
                                let header = list.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                                DispatchQueue.main.async {
                                    onCaptureCookies(header)
                                    dismiss()
                                }
                            }
                        }
                    }
                }
        }
    }
}

private struct PureReadLoginWebView: UIViewRepresentable {
    let url: URL
    @Binding var webViewRef: WKWebView?

    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView(frame: .zero)
        wv.load(URLRequest(url: url))
        DispatchQueue.main.async { webViewRef = wv }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
