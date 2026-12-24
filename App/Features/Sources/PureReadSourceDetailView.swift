import PureReadFoundation
import PureReadModels
import PureReadRuleEngine
import SwiftUI

/// 书源详情页：日常排障、真实表现、书架关联、快捷操作一页直达，规则编辑与原始 JSON 收纳为二级入口。
struct PureReadSourceDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer
    @ObservedObject var manager: PureReadSourceManager

    let sourceURL: String

    @State private var showEditor = false
    @State private var showDebugger = false
    @State private var showLoginSheet = false
    @State private var showGroupEditSheet = false
    @State private var groupDraftText = ""
    @State private var showMutedEnablePrompt = false
    @State private var showDeleteConfirm = false
    @State private var showConflictCompareSheet = false

    private var source: PureReadBookSource? {
        manager.sources.first { $0.bookSourceUrl == sourceURL }
    }

    private var localState: PureReadSourceLocalState? {
        manager.localState(for: sourceURL)
    }

    private var ownerSubscriptions: [PureReadSourceSubscription] {
        manager.subscriptions(for: sourceURL)
    }

    private var summary: PureReadSourceHealthSummary {
        manager.healthSummary(for: sourceURL)
    }

    private var publicBooks: [PureReadBook] {
        manager.publicBooksUsing(sourceURL: sourceURL)
    }

    private var privateBookCount: Int {
        manager.privateBookCountUsing(sourceURL: sourceURL)
    }

    private var hasSavedCookie: Bool {
        guard let header = source?.header else { return false }
        let parsed = PureReadSourceHeaderSanitizer.parseHeaders(header)
        return parsed.contains { PureReadSourceHeaderSanitizer.isSensitiveKey($0.key) && !$0.value.isEmpty }
    }

    var body: some View {
        Group {
            if let source {
                List {
                    if let pending = localState?.pendingRemoteSource {
                        conflictSection(local: source, remote: pending)
                    }

                    overviewSection(source)
                    healthAndTelemetrySection(source)
                    quickActionsSection(source)
                    bookshelfUsageSection
                    developerSection(source)
                }
                .listStyle(.insetGrouped)
                .navigationTitle(source.bookSourceName)
                .navigationBarTitleDisplayMode(.inline)
                .sheet(isPresented: $showEditor) {
                    PureReadSourceEditorView(
                        source: source,
                        isNew: false,
                        initialCustomGroupOverride: localState?.customGroupOverride
                    )
                    .environmentObject(container)
                }
                .sheet(isPresented: $showDebugger) {
                    PureReadSourceDebugSheet(source: source)
                        .environmentObject(container)
                }
                .sheet(isPresented: $showLoginSheet) {
                    PureReadSourceLoginSheet(source: source) { cookieHeader in
                        var updated = source
                        updated.header = PureReadSourceHeaderSanitizer.mergingHeaders(
                            remoteRaw: source.header,
                            localRaw: PureReadSourceHeaderSanitizer.encodeHeaders(["Cookie": cookieHeader])
                        )
                        Task {
                            try? await manager.saveEditedSource(updated)
                            Toast.show("已保存书源登录 Cookie")
                        }
                    }
                }
                .sheet(isPresented: $showGroupEditSheet) {
                    customGroupSheet(for: source)
                }
                .sheet(isPresented: $showConflictCompareSheet) {
                    if let pending = localState?.pendingRemoteSource {
                        conflictCompareSheet(local: source, remote: pending)
                    }
                }
                .confirmationDialog("所属订阅已停用", isPresented: $showMutedEnablePrompt, titleVisibility: .visible) {
                    Button("仅单独启用此书源（转为本地独立）") {
                        Task {
                            try? await manager.setSourceUserEnabled(
                                sourceURL: source.bookSourceUrl,
                                enabled: true,
                                promoteToStandaloneIfMuted: true
                            )
                            Toast.show("已单独启用「\(source.bookSourceName)」")
                        }
                    }
                    if let firstSub = ownerSubscriptions.first {
                        Button("同时重新启用订阅「\(firstSub.name)」") {
                            Task {
                                try? await manager.setSubscriptionEnabled(id: firstSub.id, enabled: true)
                                try? await manager.setSourceUserEnabled(sourceURL: source.bookSourceUrl, enabled: true)
                                Toast.show("已重新启用订阅「\(firstSub.name)」")
                            }
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("该书源所属订阅当前处于停用状态，请选择启用方式。")
                }
                .confirmationDialog("删除书源", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                    Button("删除「\(source.bookSourceName)」", role: .destructive) {
                        Task {
                            await manager.deleteSources(urls: [source.bookSourceUrl])
                            Toast.show("已删除书源「\(source.bookSourceName)」")
                            dismiss()
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text(deleteWarningMessage)
                }
            } else {
                VStack(spacing: PRSpacing.sm) {
                    Text("书源不存在或已被删除")
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ReadingTheme.canvas.ignoresSafeArea())
            }
        }
    }

    // MARK: - 冲突提示区

    private func conflictSection(local: PureReadBookSource, remote: PureReadBookSource) -> some View {
        Section {
            VStack(alignment: .leading, spacing: PRSpacing.sm) {
                HStack(spacing: PRSpacing.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(ReadingTheme.statusWarning)
                    Text("远程订阅发布了新版规则")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                }
                Text("因你曾手动修改过此书源规则，系统已自动保留你的本地规则。可查看差异后决定采用远端新版（将保留登录 Cookie 与本地偏好）或继续保留本地。")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)

                HStack(spacing: PRSpacing.xs) {
                    Button("采用远端新版") {
                        Task {
                            try? await manager.resolveConflict(sourceURL: local.bookSourceUrl, adoptRemote: true)
                            Toast.show("已采用远端新版规则（已保留本地偏好与 Cookie）")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("保留本地") {
                        Task {
                            try? await manager.resolveConflict(sourceURL: local.bookSourceUrl, adoptRemote: false)
                            Toast.show("已继续保留本地规则")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("看差异") {
                        showConflictCompareSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - 基本信息与状态区

    private func overviewSection(_ source: PureReadBookSource) -> some View {
        let isMuted = manager.isMutedByDisabledSubscription(sourceURL: source.bookSourceUrl)
        let customGroup = localState?.customGroupOverride
        let rawGroup = source.bookSourceGroup

        return Section {
            Toggle(isOn: Binding(
                get: { source.enabled },
                set: { next in
                    if next && isMuted {
                        showMutedEnablePrompt = true
                    } else {
                        Task {
                            try? await manager.setSourceUserEnabled(
                                sourceURL: source.bookSourceUrl,
                                enabled: next,
                                promoteToStandaloneIfMuted: false
                            )
                        }
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启用此书源")
                    if isMuted {
                        Text("所属订阅当前已停用，此源处于静音状态")
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.statusWarning)
                    }
                }
            }
            .tint(ReadingTheme.toggleTint)

            HStack {
                Text("域名")
                Spacer()
                Text(source.host.isEmpty ? source.bookSourceUrl : source.host)
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            HStack(alignment: .top) {
                Text("来源")
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if ownerSubscriptions.isEmpty {
                        Text("本地独立源")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    } else {
                        Text(ownerSubscriptions.map(\.name).joined(separator: "、"))
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                    if localState?.isRuleLocallyModified == true {
                        Text("本地已修改规则")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(ReadingTheme.statusWarning)
                    }
                }
            }

            Button {
                groupDraftText = customGroup ?? ""
                showGroupEditSheet = true
            } label: {
                HStack {
                    Text("分组")
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        if let customGroup, !customGroup.isEmpty {
                            Text(customGroup)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(ReadingTheme.accent)
                            if let rawGroup, !rawGroup.isEmpty, rawGroup != customGroup {
                                Text("原始：\(rawGroup)")
                                    .font(.caption2)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                    .lineLimit(1)
                            }
                        } else {
                            Text((rawGroup?.isEmpty == false) ? rawGroup! : "未分组（点击设置）")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                        }
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.6))
                }
            }

            HStack(spacing: PRSpacing.xs) {
                capabilityPill(
                    title: !(source.searchUrl ?? "").isEmpty ? "支持搜索" : "不支持搜索",
                    active: !(source.searchUrl ?? "").isEmpty
                )
                capabilityPill(
                    title: !(source.exploreUrl ?? "").isEmpty ? "支持发现" : "无发现",
                    active: !(source.exploreUrl ?? "").isEmpty
                )
                if !(source.loginUrl ?? "").isEmpty || hasSavedCookie {
                    capabilityPill(
                        title: hasSavedCookie ? "已存 Cookie" : "需登录",
                        active: hasSavedCookie
                    )
                }
            }
            .padding(.vertical, 2)

            if let comment = source.bookSourceComment?.trimmingCharacters(in: .whitespacesAndNewlines),
               !comment.isEmpty {
                Text(comment)
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
        }
    }

    // MARK: - 综合可用度与真实遥测

    private func healthAndTelemetrySection(_ source: PureReadBookSource) -> some View {
        Section {
            HStack {
                Text("综合状态")
                Spacer()
                PureReadSourceHealthGradeBadge(summary: summary)
            }

            if summary.totalSamples > 0, let rate = summary.successRate {
                HStack {
                    Text("真实搜索表现")
                    Spacer()
                    Text("成功率 \(Int((rate * 100).rounded()))%（\(summary.totalSamples) 次）")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }

            if summary.consecutiveFailures > 0 {
                HStack {
                    Text("近期连续失败")
                    Spacer()
                    Text("\(summary.consecutiveFailures) 次")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(summary.consecutiveFailures >= 5 ? ReadingTheme.statusDanger : ReadingTheme.statusWarning)
                }
            }

            if let report = manager.healthReports[source.bookSourceUrl] {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(report.mode == .deep ? "上次完整体检" : "上次快速检测")
                            .font(.subheadline)
                        Spacer()
                        Text(RelativeDateTimeFormatter.pureReadShort.localizedString(for: report.checkedAt, relativeTo: Date()))
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    Text(report.detail)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }

            HStack(spacing: PRSpacing.sm) {
                Button {
                    manager.startHealthCheck(targets: [source], mode: .quick)
                } label: {
                    Label("快速检测", systemImage: "bolt")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .readingSecondaryButtonStyle()
                .disabled(manager.isHealthChecking)

                Button {
                    manager.startHealthCheck(targets: [source], mode: .deep)
                } label: {
                    Label("完整体检", systemImage: "stethoscope")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .readingSecondaryButtonStyle()
                .disabled(manager.isHealthChecking)
            }
            .padding(.vertical, 2)
        } header: {
            Text("运行状态与体检").textCase(nil)
        }
    }

    // MARK: - 快捷操作

    private func quickActionsSection(_ source: PureReadBookSource) -> some View {
        let hasExplore = !(source.exploreUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Section("快捷操作") {
            Button {
                showDebugger = true
            } label: {
                Label("4 步端到端测试（搜索 → 详情 → 目录 → 正文）", systemImage: "ladybug")
            }

            Button {
                showLoginSheet = true
            } label: {
                HStack {
                    Label("网页登录 / 捕获 Cookie", systemImage: "person.badge.key")
                    Spacer()
                    if hasSavedCookie {
                        Text("已登录")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(ReadingTheme.statusHealthy)
                    }
                }
            }

            if hasExplore {
                NavigationLink {
                    PureReadExploreCategoryFeedView(source: source, initialCategory: nil)
                } label: {
                    Label("逛此书源发现页", systemImage: "books.vertical")
                }
            }
        }
    }

    // MARK: - 书架在用保护区（严格保护私密书架书名隐私）

    private var bookshelfUsageSection: some View {
        let total = publicBooks.count + privateBookCount
        return Section {
            if total == 0 {
                Text("当前书架暂无书籍依赖此书源")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            } else {
                ForEach(publicBooks) { book in
                    NavigationLink {
                        PureReadBookDetailView(book: book)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.name)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                                .lineLimit(1)
                            Text(book.currentChapterTitle ?? "第 \(book.currentChapterIndex + 1) 章")
                                .font(.caption2)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                        }
                    }
                }
                if privateBookCount > 0 {
                    HStack(spacing: PRSpacing.xs) {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Text("另有 \(privateBookCount) 本私密书架书籍正在使用此书源")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                }
            }
        } header: {
            Text(total > 0 ? "书架正在使用（\(total) 本）" : "书架关联").textCase(nil)
        } footer: {
            if total > 0 {
                Text("自动清理订阅下线源时将自动豁免书架在用书源；手动删除前建议先为相关书籍换源。")
            }
        }
    }

    // MARK: - 开发者与危险操作

    private func developerSection(_ source: PureReadBookSource) -> some View {
        Section("开发者与规则") {
            Button {
                showEditor = true
            } label: {
                HStack {
                    Label("编辑解析规则 / 原始 JSON", systemImage: "curlybraces")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.6))
                }
            }

            Stepper(value: Binding(
                get: { source.weight },
                set: { nextWeight in
                    var updated = source
                    updated.weight = nextWeight
                    Task {
                        try? await manager.saveEditedSource(updated, lockWeight: true)
                    }
                }
            ), in: -100...9999) {
                HStack {
                    Text("排序权重")
                    Spacer()
                    Text("\(source.weight)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }

            Button {
                let prepared = source.preparedForExport(
                    customGroupOverride: localState?.customGroupOverride,
                    stripSensitiveHeaders: true
                )
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let data = try? enc.encode([prepared]),
                   let str = String(data: data, encoding: .utf8) {
                    UIPasteboard.general.string = str
                    Toast.show("已复制脱敏书源 JSON 到剪贴板")
                }
            } label: {
                Label("复制分享 JSON（已脱敏 Cookie）", systemImage: "doc.on.doc")
            }

            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Label("删除此书源", systemImage: "trash")
            }
        }
    }

    // MARK: - 子弹窗

    private func customGroupSheet(for source: PureReadBookSource) -> some View {
        ReadingNavigationStack {
            Form {
                Section {
                    TextField("例如：主力精品 / 历史 / 备用", text: $groupDraftText)
                } header: {
                    Text("自定义分组（同步远程订阅时不会覆盖）").textCase(nil)
                } footer: {
                    Text("留空将清除自定义覆盖，恢复显示书源原始分组。")
                }

                let existingCustom = manager.customGroupCounts()
                if !existingCustom.isEmpty {
                    Section("已有自定义分组") {
                        ForEach(existingCustom, id: \.name) { item in
                            Button {
                                groupDraftText = item.name
                            } label: {
                                HStack {
                                    Text(item.name).foregroundStyle(ReadingTheme.ink)
                                    Spacer()
                                    Text("\(item.count) 条")
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("设置自定义分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showGroupEditSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task {
                            try? await manager.batchSetCustomGroup(
                                sourceURLs: [source.bookSourceUrl],
                                groupName: groupDraftText
                            )
                            showGroupEditSheet = false
                            Toast.show(groupDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "已恢复原始分组" : "已更新自定义分组")
                        }
                    }
                }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.45)
    }

    private func conflictCompareSheet(local: PureReadBookSource, remote: PureReadBookSource) -> some View {
        ReadingNavigationStack {
            List {
                diffRow(label: "书源名称", local: local.bookSourceName, remote: remote.bookSourceName)
                diffRow(label: "搜索地址", local: local.searchUrl ?? "（空）", remote: remote.searchUrl ?? "（空）")
                diffRow(label: "搜索列表规则", local: local.ruleSearch?.bookList ?? "（空）", remote: remote.ruleSearch?.bookList ?? "（空）")
                diffRow(label: "目录列表规则", local: local.ruleToc?.chapterList ?? "（空）", remote: remote.ruleToc?.chapterList ?? "（空）")
                diffRow(label: "正文提取规则", local: local.ruleContent?.content ?? "（空）", remote: remote.ruleContent?.content ?? "（空）")
                diffRow(label: "正文替换正则", local: local.ruleContent?.replaceRegex ?? "（空）", remote: remote.ruleContent?.replaceRegex ?? "（空）")
            }
            .listStyle(.insetGrouped)
            .navigationTitle("规则变更差异")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showConflictCompareSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("采用远端") {
                        Task {
                            try? await manager.resolveConflict(sourceURL: local.bookSourceUrl, adoptRemote: true)
                            showConflictCompareSheet = false
                            Toast.show("已采用远端新版规则")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func diffRow(label: String, local: String, remote: String) -> some View {
        if local != remote {
            Section(label) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("本地：\(local)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Text("远端：\(remote)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(ReadingTheme.accent)
                }
            }
        }
    }

    private func capabilityPill(title: String, active: Bool) -> some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .foregroundStyle(active ? ReadingTheme.ink : ReadingTheme.secondaryInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(active ? ReadingTheme.accentSoft : ReadingTheme.flatCard, in: Capsule())
    }

    private var deleteWarningMessage: String {
        let total = publicBooks.count + privateBookCount
        if total == 0 {
            return "删除后不可恢复。"
        }
        var lines: [String] = []
        if !publicBooks.isEmpty {
            let names = publicBooks.prefix(3).map { "《\($0.name)》" }.joined(separator: "、")
            let suffix = publicBooks.count > 3 ? " 等 \(publicBooks.count) 本" : ""
            lines.append("书架中的 \(names)\(suffix) 正在使用此书源")
        }
        if privateBookCount > 0 {
            lines.append("另有 \(privateBookCount) 本私密书架书籍正在使用")
        }
        return lines.joined(separator: "，") + "。删除后书籍不会丢失，但无法通过该源刷新目录，建议先换源。"
    }
}

// MARK: - 复用的综合可用度徽章

struct PureReadSourceHealthGradeBadge: View {
    let summary: PureReadSourceHealthSummary

    var body: some View {
        let style: (dot: Color, bg: Color) = {
            switch summary.grade {
            case .healthy:
                return (ReadingTheme.statusHealthy, ReadingTheme.statusHealthy.opacity(0.12))
            case .slow:
                return (ReadingTheme.statusWarning, ReadingTheme.statusWarning.opacity(0.14))
            case .flaky:
                return (ReadingTheme.statusWarning, ReadingTheme.statusWarning.opacity(0.14))
            case .unhealthy:
                return (ReadingTheme.statusDanger, ReadingTheme.statusDanger.opacity(0.12))
            case .unassessed:
                return (ReadingTheme.secondaryInk, ReadingTheme.flatCard)
            }
        }()

        HStack(spacing: 4) {
            Circle()
                .fill(style.dot)
                .frame(width: 6, height: 6)
            Text(summary.shortLabel)
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(style.dot)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(style.bg, in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }
}

extension RelativeDateTimeFormatter {
    @MainActor
    static let pureReadShort: RelativeDateTimeFormatter = {
        let fmt = RelativeDateTimeFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.unitsStyle = .short
        return fmt
    }()
}
