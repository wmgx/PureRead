import PureReadModels
import SwiftUI

/// 「订阅」视图：管理所有远程书源仓库订阅、一键更新、整包启停、同步变更摘要、冲突跳转与安全删除。
struct PureReadSourceSubscriptionsView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @ObservedObject var manager: PureReadSourceManager

    let onAddSubscription: () -> Void
    let onInspectSubscriptionSources: (_ subscriptionID: String, _ conflictsOnly: Bool) -> Void
    let onInspectStandaloneSources: () -> Void

    @State private var editingSubscription: PureReadSourceSubscription? = nil

    var body: some View {
        ScrollView {
            VStack(spacing: PRSpacing.md) {
                if manager.subscriptions.isEmpty {
                    emptySubscriptionsCard
                } else {
                    subscriptionsHeaderCard
                    ForEach(manager.subscriptions) { sub in
                        subscriptionCard(sub)
                    }
                }

                standaloneBucketCard
            }
            .padding(.horizontal, PRSpacing.md)
            .padding(.vertical, PRSpacing.sm)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .refreshable {
            let res = await manager.syncSubscriptions(isOnWiFi: container.isOnWiFi, forceAll: true)
            if res.attempted > 0 {
                Toast.show(res.failed > 0
                           ? "已检查 \(res.attempted) 个订阅（\(res.changed) 个有更新，\(res.failed) 个失败）"
                           : "已检查 \(res.attempted) 个订阅（\(res.changed) 个有更新）")
            }
        }
        .sheet(item: $editingSubscription) { sub in
            PureReadSubscriptionSettingsSheet(manager: manager, subscription: sub)
        }
    }

    private var emptySubscriptionsCard: some View {
        VStack(spacing: PRSpacing.sm) {
            Image(systemName: "arrow.triangle.2.circlepath.circle")
                .font(.largeTitle)
                .foregroundStyle(ReadingTheme.secondaryInk)
            Text("暂无书源订阅")
                .font(.headline)
                .foregroundStyle(ReadingTheme.ink)
            Text("添加一个远程书源合集链接作为订阅后，应用可定期增量同步最新规则，同时自动保留你的启停偏好、自定义分组与登录 Cookie。")
                .font(.footnote)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal, PRSpacing.md)
            Button("添加书源订阅") {
                onAddSubscription()
            }
            .readingProminentButtonStyle()
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, PRSpacing.md)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
    }

    private var subscriptionsHeaderCard: some View {
        let enabledSubs = manager.subscriptions.filter(\.enabled).count
        let totalConflicts = manager.conflictCount()

        return HStack(spacing: PRSpacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(manager.subscriptions.count) 个订阅 · 已启用 \(enabledSubs)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                if totalConflicts > 0 {
                    Text("有 \(totalConflicts) 条本地修改规则存在远端新版待处理")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.statusWarning)
                } else {
                    Text("自动同步时默认保留本地启停、自定义分组与登录态")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
            Spacer(minLength: 8)
            Button {
                Task {
                    let res = await manager.syncSubscriptions(isOnWiFi: container.isOnWiFi, forceAll: true)
                    if res.attempted == 0 {
                        Toast.show("暂无已启用的订阅可更新", kind: .information)
                    } else if res.failed > 0 {
                        Toast.show("已更新 \(res.attempted) 个订阅：\(res.changed) 个有变更，\(res.failed) 个失败", kind: .warning)
                    } else {
                        Toast.show("已检查 \(res.attempted) 个订阅：\(res.changed) 个有变更")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    if manager.isSyncingAll {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                    Text(manager.isSyncingAll ? "更新中" : "全部更新")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(ReadingTheme.onAccent)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(ReadingTheme.accentFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(manager.isSyncingAll)
        }
        .padding(PRSpacing.md)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
    }

    private func subscriptionCard(_ sub: PureReadSourceSubscription) -> some View {
        let total = manager.totalMemberCount(for: sub.id)
        let enabled = manager.enabledCount(for: sub.id)
        let conflicts = manager.conflictCount(for: sub.id)
        let isSyncing = manager.syncingSubscriptionIDs.contains(sub.id)

        return VStack(alignment: .leading, spacing: PRSpacing.sm) {
            HStack(alignment: .center, spacing: PRSpacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(sub.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(sub.enabled ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                        .lineLimit(1)
                    Text(sub.url)
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(
                    get: { sub.enabled },
                    set: { next in
                        Task {
                            try? await manager.setSubscriptionEnabled(id: sub.id, enabled: next)
                            Toast.show(next ? "已启用订阅「\(sub.name)」" : "已停用订阅「\(sub.name)」（保留各单源偏好）")
                        }
                    }
                ))
                .labelsHidden()
            }

            HStack(spacing: PRSpacing.xs) {
                Text("共 \(total) 条")
                Text("·")
                Text(sub.enabled ? "启用 \(enabled)" : "已随订阅停用")
                Text("·")
                Text(sub.syncInterval.displayName)
                if let lastAt = sub.lastSyncedAt {
                    Text("·")
                    Text(RelativeDateTimeFormatter.pureReadShort.localizedString(for: lastAt, relativeTo: Date()))
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(ReadingTheme.secondaryInk)

            if let err = sub.lastError, !err.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.statusDanger)
                    Text("上次同步失败：\(err)")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.statusDanger)
                        .lineLimit(2)
                }
            } else if let summary = sub.lastSummary {
                Text("上次同步：\(summary.compactSummaryText)")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }

            if conflicts > 0 {
                Button {
                    onInspectSubscriptionSources(sub.id, true)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                        Text("\(conflicts) 条本地修改规则有远端新版待处理")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                    }
                    .foregroundStyle(ReadingTheme.statusWarning)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(ReadingTheme.statusWarning.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Divider()

            HStack(spacing: PRSpacing.sm) {
                Button {
                    Task {
                        do {
                            let summary = try await manager.syncSubscription(id: sub.id, forceIgnoreCache: false)
                            Toast.show("「\(sub.name)」：\(summary.compactSummaryText)")
                        } catch {
                            Toast.show("同步失败：\(error.localizedDescription)", kind: .warning)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        if isSyncing {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption)
                        }
                        Text(isSyncing ? "同步中" : "立即同步")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(ReadingTheme.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(ReadingTheme.flatCard, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isSyncing)

                Button {
                    onInspectSubscriptionSources(sub.id, false)
                } label: {
                    Text("查看书源")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(ReadingTheme.flatCard, in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    editingSubscription = sub
                } label: {
                    Label("设置", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(PRSpacing.md)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
    }

    private var standaloneBucketCard: some View {
        let count = manager.standaloneOnlySourceCount()
        return Button {
            onInspectStandaloneSources()
        } label: {
            HStack(spacing: PRSpacing.sm) {
                Image(systemName: "tray.full")
                    .font(.title3)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                VStack(alignment: .leading, spacing: 2) {
                    Text("本地与单次导入")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                    Text("手动新建、文件/JSON 导入或独立保留的书源")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                Spacer()
                Text("\(count) 条")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.6))
            }
            .padding(PRSpacing.md)
            .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 订阅详情与策略设置页

struct PureReadSubscriptionSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var manager: PureReadSourceManager

    let subscription: PureReadSourceSubscription

    @State private var name: String
    @State private var enabled: Bool
    @State private var syncInterval: PureReadSourceSyncInterval
    @State private var wifiOnly: Bool
    @State private var autoEnableNew: Bool
    @State private var removedPolicy: PureReadRemovedSourcePolicy
    @State private var showDeleteDialog = false

    init(manager: PureReadSourceManager, subscription: PureReadSourceSubscription) {
        self.manager = manager
        self.subscription = subscription
        _name = State(initialValue: subscription.name)
        _enabled = State(initialValue: subscription.enabled)
        _syncInterval = State(initialValue: subscription.syncInterval)
        _wifiOnly = State(initialValue: subscription.wifiOnly)
        _autoEnableNew = State(initialValue: subscription.autoEnableNewSources)
        _removedPolicy = State(initialValue: subscription.removedSourcePolicy)
    }

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("基本信息") {
                    TextField("订阅名称", text: $name)
                    HStack {
                        Text(subscription.url)
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(2)
                        Spacer()
                        Button("复制") {
                            UIPasteboard.general.string = subscription.url
                            Toast.show("已复制订阅链接")
                        }
                        .font(.caption.weight(.medium))
                    }
                    Toggle("启用此订阅", isOn: $enabled)
                        .tint(ReadingTheme.toggleTint)
                }

                Section {
                    Picker("自动检查周期", selection: $syncInterval) {
                        ForEach(PureReadSourceSyncInterval.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    if syncInterval != .manual {
                        Toggle("仅在 Wi-Fi 下自动检查", isOn: $wifiOnly)
                            .tint(ReadingTheme.toggleTint)
                    }
                    Toggle("新发现的书源默认启用", isOn: $autoEnableNew)
                        .tint(ReadingTheme.toggleTint)
                    Picker("远程下线源处置", selection: $removedPolicy) {
                        ForEach(PureReadRemovedSourcePolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                } header: {
                    Text("同步与合并策略").textCase(nil)
                } footer: {
                    Text(removedPolicy.detailDescription)
                }

                if let summary = subscription.lastSummary {
                    Section("最近一次同步记录") {
                        PureReadLabeledRow("同步时间", value: RelativeDateTimeFormatter.pureReadShort.localizedString(for: summary.syncedAt, relativeTo: Date()))
                        PureReadLabeledRow("远端总数", value: "\(summary.remoteTotalCount) 条")
                        PureReadLabeledRow("结果摘要", value: summary.compactSummaryText)
                        if summary.skippedMalformedCount > 0 {
                            PureReadLabeledRow("跳过异常条目", value: "\(summary.skippedMalformedCount) 条")
                        }
                    }
                }

                Section {
                    Button {
                        Task {
                            do {
                                let res = try await manager.syncSubscription(id: subscription.id, forceIgnoreCache: true)
                                Toast.show("强制刷新完成：\(res.compactSummaryText)")
                            } catch {
                                Toast.show("刷新失败：\(error.localizedDescription)", kind: .warning)
                            }
                        }
                    } label: {
                        Label("强制全量重新拉取（忽略缓存）", systemImage: "arrow.clockwise")
                    }

                    Button(role: .destructive) {
                        showDeleteDialog = true
                    } label: {
                        Label("删除此订阅", systemImage: "trash")
                    }
                }
            }
            .navigationTitle("订阅设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task {
                            var updated = subscription
                            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            updated.name = trimmed.isEmpty ? subscription.name : trimmed
                            updated.syncInterval = syncInterval
                            updated.wifiOnly = wifiOnly
                            updated.autoEnableNewSources = autoEnableNew
                            updated.removedSourcePolicy = removedPolicy
                            try? await manager.updateSubscriptionSettings(updated)
                            if enabled != subscription.enabled {
                                try? await manager.setSubscriptionEnabled(id: subscription.id, enabled: enabled)
                            }
                            Toast.show("订阅设置已保存")
                            dismiss()
                        }
                    }
                }
            }
            .confirmationDialog("删除订阅「\(subscription.name)」", isPresented: $showDeleteDialog, titleVisibility: .visible) {
                Button("仅删除订阅，书源转为本地保留") {
                    Task {
                        let out = (try? await manager.deleteSubscription(id: subscription.id, cleanupExclusiveSources: false))
                            ?? (deletedCount: 0, protectedCount: 0, keptLocalCount: 0)
                        Toast.show("已删除订阅，\(out.keptLocalCount) 条独占书源已保留为本地")
                        dismiss()
                    }
                }
                Button("删除订阅并清理未在用的独占书源", role: .destructive) {
                    Task {
                        let out = (try? await manager.deleteSubscription(id: subscription.id, cleanupExclusiveSources: true))
                            ?? (deletedCount: 0, protectedCount: 0, keptLocalCount: 0)
                        let msg = out.protectedCount > 0
                            ? "已删除订阅与 \(out.deletedCount) 条源（\(out.protectedCount) 条书架在用源已自动保留）"
                            : "已删除订阅并清理 \(out.deletedCount) 条独占书源"
                        Toast.show(msg)
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("被其他订阅共享的书源以及书架正在使用的书源都会自动受到保护，不会被误删。")
            }
        }
    }
}
