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
        if let source, PureReadSourceAuthStore.shared.hasSavedAuth(for: source.bookSourceUrl) {
            return true
        }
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
                let hostText = manager.displayHost(for: source)
                Text(hostText.isEmpty ? source.bookSourceUrl : hostText)
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            let sameNameCount = manager.sameNameCount(for: source.bookSourceUrl)
            if sameNameCount > 1 {
                HStack {
                    Text("同名书源")
                    Spacer()
                    Text("共 \(sameNameCount) 条（含当前）")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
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

            let compat = PureReadSourceCompatibilityAnalyzer.analyze(source)
            HStack(spacing: PRSpacing.xs) {
                capabilityPill(
                    title: !(source.searchUrl ?? "").isEmpty ? "支持搜索" : "不支持搜索",
                    active: !(source.searchUrl ?? "").isEmpty
                )
                capabilityPill(
                    title: !(source.exploreUrl ?? "").isEmpty ? "支持发现" : "无发现",
                    active: !(source.exploreUrl ?? "").isEmpty
                )
                if compat.usesWebView {
                    capabilityPill(title: "WebView 渲染", active: true)
                }
                if compat.requiresAuth || hasSavedCookie {
                    capabilityPill(
                        title: hasSavedCookie ? "已保存登录态" : (compat.hasLoginUI ? "表单登录" : "需登录"),
                        active: hasSavedCookie
                    )
                }
            }
            .padding(.vertical, 2)

            if compat.usesRhinoJVM {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(ReadingTheme.statusWarning)
                        .font(.caption)
                    Text(compat.summaryText)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.statusWarning)
                }
                .padding(.vertical, 2)
            }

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
                let compat = PureReadSourceCompatibilityAnalyzer.analyze(source)
                HStack {
                    Label(compat.hasLoginUI ? "表单登录 / 网页 Cookie" : "网页登录 / 捕获 Cookie", systemImage: "person.badge.key")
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

    private struct ConflictDiffEntry: Identifiable {
        let id: String
        let label: String
        let local: String
        let remote: String
    }

    private func conflictCompareSheet(local: PureReadBookSource, remote: PureReadBookSource) -> some View {
        let diffs = Self.conflictDiffEntries(local: local, remote: remote)
        return ReadingNavigationStack {
            List {
                if diffs.isEmpty {
                    Section {
                        Text("未发现可展示的字段差异（本地与远端规则内容已一致）。")
                            .font(.footnote)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                } else {
                    Section {
                        Text("共检测到 \(diffs.count) 处规则或元数据变更")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    ForEach(diffs) { item in
                        diffRow(label: item.label, local: item.local, remote: item.remote)
                    }
                }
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

    private static func conflictDiffEntries(
        local: PureReadBookSource,
        remote: PureReadBookSource
    ) -> [ConflictDiffEntry] {
        var entries: [ConflictDiffEntry] = []

        func display(_ value: String?) -> String {
            guard let value, !value.isEmpty else { return "（空）" }
            return value
        }

        func appendIfChanged(_ label: String, localValue: String?, remoteValue: String?) {
            let l = localValue ?? ""
            let r = remoteValue ?? ""
            guard l != r else { return }
            entries.append(ConflictDiffEntry(
                id: label,
                label: label,
                local: display(localValue),
                remote: display(remoteValue)
            ))
        }

        func mediaTypeLabel(_ type: PureReadSourceMediaType) -> String {
            switch type {
            case .text: return "文字 (0)"
            case .audio: return "有声 (1)"
            case .image: return "图片/漫画 (2)"
            }
        }

        func encodeJSONValue(_ value: PureJSONValue?) -> String {
            guard let value else { return "（空）" }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            if let data = try? encoder.encode(value),
               let text = String(data: data, encoding: .utf8),
               !text.isEmpty {
                return text
            }
            return String(describing: value)
        }

        // 基础托管元数据
        appendIfChanged("书源地址", localValue: local.bookSourceUrl, remoteValue: remote.bookSourceUrl)
        appendIfChanged("书源名称", localValue: local.bookSourceName, remoteValue: remote.bookSourceName)
        appendIfChanged("原始分组", localValue: local.bookSourceGroup, remoteValue: remote.bookSourceGroup)
        appendIfChanged("书源备注", localValue: local.bookSourceComment, remoteValue: remote.bookSourceComment)
        if local.bookSourceType != remote.bookSourceType {
            appendIfChanged(
                "书源类型",
                localValue: mediaTypeLabel(local.bookSourceType),
                remoteValue: mediaTypeLabel(remote.bookSourceType)
            )
        }

        // 网络与脚本配置（请求头按 remoteSyncFingerprint 同样做敏感头脱敏对比）
        appendIfChanged(
            "请求头（已脱敏）",
            localValue: PureReadSourceHeaderSanitizer.removingSensitiveHeaders(from: local.header),
            remoteValue: PureReadSourceHeaderSanitizer.removingSensitiveHeaders(from: remote.header)
        )
        appendIfChanged("并发频率 (concurrentRate)", localValue: local.concurrentRate, remoteValue: remote.concurrentRate)
        appendIfChanged("JS 公共库 (jsLib)", localValue: local.jsLib, remoteValue: remote.jsLib)
        appendIfChanged("登录地址 (loginUrl)", localValue: local.loginUrl, remoteValue: remote.loginUrl)
        appendIfChanged("登录校验脚本 (loginCheckJs)", localValue: local.loginCheckJs, remoteValue: remote.loginCheckJs)
        appendIfChanged("搜索地址 (searchUrl)", localValue: local.searchUrl, remoteValue: remote.searchUrl)
        appendIfChanged("发现地址 (exploreUrl)", localValue: local.exploreUrl, remoteValue: remote.exploreUrl)
        appendIfChanged("详情链接正则 (bookUrlPattern)", localValue: local.bookUrlPattern, remoteValue: remote.bookUrlPattern)

        // 搜索规则（ruleSearch）
        appendIfChanged("搜索 · 列表 (bookList)", localValue: local.ruleSearch?.bookList, remoteValue: remote.ruleSearch?.bookList)
        appendIfChanged("搜索 · 书名 (name)", localValue: local.ruleSearch?.name, remoteValue: remote.ruleSearch?.name)
        appendIfChanged("搜索 · 作者 (author)", localValue: local.ruleSearch?.author, remoteValue: remote.ruleSearch?.author)
        appendIfChanged("搜索 · 分类 (kind)", localValue: local.ruleSearch?.kind, remoteValue: remote.ruleSearch?.kind)
        appendIfChanged("搜索 · 字数 (wordCount)", localValue: local.ruleSearch?.wordCount, remoteValue: remote.ruleSearch?.wordCount)
        appendIfChanged("搜索 · 最新章 (lastChapter)", localValue: local.ruleSearch?.lastChapter, remoteValue: remote.ruleSearch?.lastChapter)
        appendIfChanged("搜索 · 简介 (intro)", localValue: local.ruleSearch?.intro, remoteValue: remote.ruleSearch?.intro)
        appendIfChanged("搜索 · 封面 (coverUrl)", localValue: local.ruleSearch?.coverUrl, remoteValue: remote.ruleSearch?.coverUrl)
        appendIfChanged("搜索 · 书籍链接 (bookUrl)", localValue: local.ruleSearch?.bookUrl, remoteValue: remote.ruleSearch?.bookUrl)
        appendIfChanged("搜索 · 校验词 (checkKeyWord)", localValue: local.ruleSearch?.checkKeyWord, remoteValue: remote.ruleSearch?.checkKeyWord)

        // 发现规则（ruleExplore）
        appendIfChanged("发现 · 列表 (bookList)", localValue: local.ruleExplore?.bookList, remoteValue: remote.ruleExplore?.bookList)
        appendIfChanged("发现 · 书名 (name)", localValue: local.ruleExplore?.name, remoteValue: remote.ruleExplore?.name)
        appendIfChanged("发现 · 作者 (author)", localValue: local.ruleExplore?.author, remoteValue: remote.ruleExplore?.author)
        appendIfChanged("发现 · 分类 (kind)", localValue: local.ruleExplore?.kind, remoteValue: remote.ruleExplore?.kind)
        appendIfChanged("发现 · 字数 (wordCount)", localValue: local.ruleExplore?.wordCount, remoteValue: remote.ruleExplore?.wordCount)
        appendIfChanged("发现 · 最新章 (lastChapter)", localValue: local.ruleExplore?.lastChapter, remoteValue: remote.ruleExplore?.lastChapter)
        appendIfChanged("发现 · 简介 (intro)", localValue: local.ruleExplore?.intro, remoteValue: remote.ruleExplore?.intro)
        appendIfChanged("发现 · 封面 (coverUrl)", localValue: local.ruleExplore?.coverUrl, remoteValue: remote.ruleExplore?.coverUrl)
        appendIfChanged("发现 · 书籍链接 (bookUrl)", localValue: local.ruleExplore?.bookUrl, remoteValue: remote.ruleExplore?.bookUrl)
        appendIfChanged("发现 · 校验词 (checkKeyWord)", localValue: local.ruleExplore?.checkKeyWord, remoteValue: remote.ruleExplore?.checkKeyWord)

        // 详情规则（ruleBookInfo）
        appendIfChanged("详情 · 初始化 (init)", localValue: local.ruleBookInfo?.initializeRule, remoteValue: remote.ruleBookInfo?.initializeRule)
        appendIfChanged("详情 · 书名 (name)", localValue: local.ruleBookInfo?.name, remoteValue: remote.ruleBookInfo?.name)
        appendIfChanged("详情 · 作者 (author)", localValue: local.ruleBookInfo?.author, remoteValue: remote.ruleBookInfo?.author)
        appendIfChanged("详情 · 分类 (kind)", localValue: local.ruleBookInfo?.kind, remoteValue: remote.ruleBookInfo?.kind)
        appendIfChanged("详情 · 字数 (wordCount)", localValue: local.ruleBookInfo?.wordCount, remoteValue: remote.ruleBookInfo?.wordCount)
        appendIfChanged("详情 · 最新章 (lastChapter)", localValue: local.ruleBookInfo?.lastChapter, remoteValue: remote.ruleBookInfo?.lastChapter)
        appendIfChanged("详情 · 简介 (intro)", localValue: local.ruleBookInfo?.intro, remoteValue: remote.ruleBookInfo?.intro)
        appendIfChanged("详情 · 封面 (coverUrl)", localValue: local.ruleBookInfo?.coverUrl, remoteValue: remote.ruleBookInfo?.coverUrl)
        appendIfChanged("详情 · 目录链接 (tocUrl)", localValue: local.ruleBookInfo?.tocUrl, remoteValue: remote.ruleBookInfo?.tocUrl)

        // 目录规则（ruleToc）
        appendIfChanged("目录 · 列表 (chapterList)", localValue: local.ruleToc?.chapterList, remoteValue: remote.ruleToc?.chapterList)
        appendIfChanged("目录 · 章节名 (chapterName)", localValue: local.ruleToc?.chapterName, remoteValue: remote.ruleToc?.chapterName)
        appendIfChanged("目录 · 章节链接 (chapterUrl)", localValue: local.ruleToc?.chapterUrl, remoteValue: remote.ruleToc?.chapterUrl)
        appendIfChanged("目录 · 卷名标识 (isVolume)", localValue: local.ruleToc?.isVolume, remoteValue: remote.ruleToc?.isVolume)
        appendIfChanged("目录 · 下一页 (nextTocUrl)", localValue: local.ruleToc?.nextTocUrl, remoteValue: remote.ruleToc?.nextTocUrl)
        appendIfChanged("目录 · 格式化脚本 (formatJs)", localValue: local.ruleToc?.formatJs, remoteValue: remote.ruleToc?.formatJs)

        // 正文规则（ruleContent）
        appendIfChanged("正文 · 提取规则 (content)", localValue: local.ruleContent?.content, remoteValue: remote.ruleContent?.content)
        appendIfChanged("正文 · 标题 (title)", localValue: local.ruleContent?.title, remoteValue: remote.ruleContent?.title)
        appendIfChanged("正文 · 下一页 (nextContentUrl)", localValue: local.ruleContent?.nextContentUrl, remoteValue: remote.ruleContent?.nextContentUrl)
        appendIfChanged("正文 · 替换正则 (replaceRegex)", localValue: local.ruleContent?.replaceRegex, remoteValue: remote.ruleContent?.replaceRegex)
        appendIfChanged("正文 · 图片样式 (imageStyle)", localValue: local.ruleContent?.imageStyle, remoteValue: remote.ruleContent?.imageStyle)
        appendIfChanged("正文 · 资源正则 (sourceRegex)", localValue: local.ruleContent?.sourceRegex, remoteValue: remote.ruleContent?.sourceRegex)

        // 段评规则（ruleParaComments）
        appendIfChanged("段评 · 汇总地址 (summaryUrl)", localValue: local.ruleParaComments?.summaryUrl, remoteValue: remote.ruleParaComments?.summaryUrl)
        appendIfChanged("段评 · 列表地址 (listUrl)", localValue: local.ruleParaComments?.listUrl, remoteValue: remote.ruleParaComments?.listUrl)
        let localSorts = local.ruleParaComments?.supportedSorts.map(\.rawValue).joined(separator: ", ")
        let remoteSorts = remote.ruleParaComments?.supportedSorts.map(\.rawValue).joined(separator: ", ")
        appendIfChanged("段评 · 支持排序 (supportedSorts)", localValue: localSorts, remoteValue: remoteSorts)
        appendIfChanged("段评 · 汇总解析 (summaryParser)", localValue: local.ruleParaComments?.summaryParser, remoteValue: remote.ruleParaComments?.summaryParser)
        appendIfChanged("段评 · 列表解析 (listParser)", localValue: local.ruleParaComments?.listParser, remoteValue: remote.ruleParaComments?.listParser)

        // 扩展字段（extraFields）
        let extraKeys = Set(local.extraFields.keys).union(remote.extraFields.keys).sorted()
        for key in extraKeys where local.extraFields[key] != remote.extraFields[key] {
            entries.append(ConflictDiffEntry(
                id: "extra:\(key)",
                label: "扩展字段 · \(key)",
                local: encodeJSONValue(local.extraFields[key]),
                remote: encodeJSONValue(remote.extraFields[key])
            ))
        }

        return entries
    }

    @ViewBuilder
    private func diffRow(label: String, local: String, remote: String) -> some View {
        if local != remote {
            Section(label) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("本地：\(local)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .textSelection(.enabled)
                    Text("远端：\(remote)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(ReadingTheme.accent)
                        .textSelection(.enabled)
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
