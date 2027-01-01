@preconcurrency import AVFoundation
import CoreImage
import PhotosUI
import PureReadFoundation
import PureReadLocalBook
import PureReadModels
import PureReadRuleEngine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - 统一「添加书源」向导（剪贴板零打扰嗅探 / 订阅默认引导 / 相机与相册扫码 / 文件 / 粘贴 JSON / 手动新建）

struct PureReadSourceAddSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer
    @ObservedObject var manager: PureReadSourceManager

    let initialURL: String?
    let onCompleted: ((_ switchToSubscriptions: Bool) -> Void)?

    @State private var remoteURLText: String
    @State private var asSubscription: Bool = true
    @State private var subscriptionName: String = ""
    @State private var syncInterval: PureReadSourceSyncInterval = .daily
    @State private var wifiOnly: Bool = true
    @State private var autoEnableNew: Bool = true
    @State private var removedPolicy: PureReadRemovedSourcePolicy = .disable

    @State private var clipboardHasProbableURL: Bool = false
    @State private var isFetching: Bool = false
    @State private var errorMessage: String? = nil

    @State private var showCameraScanner: Bool = false
    @State private var showQRPhotoPicker: Bool = false
    @State private var showFilePicker: Bool = false
    @State private var showPasteJSONSheet: Bool = false
    @State private var showManualEditor: Bool = false
    @State private var rawJSONInput: String = ""

    @State private var previewPayload: PreviewContext? = nil
    @State private var didRunInitialAutoFetch = false

    struct PreviewContext: Identifiable {
        let id = UUID()
        let items: [PureReadSourcePreviewItem]
        let skippedMalformedCount: Int
        let remoteURL: String?
        let preloadedFetchPayload: PureReadSourceFetchPayload?
        let existingSubscription: PureReadSourceSubscription?
        var asSubscription: Bool
        var subscriptionName: String
        var syncInterval: PureReadSourceSyncInterval
        var wifiOnly: Bool
        var autoEnableNew: Bool
        var removedPolicy: PureReadRemovedSourcePolicy
    }

    init(
        manager: PureReadSourceManager,
        initialURL: String? = nil,
        onCompleted: ((_ switchToSubscriptions: Bool) -> Void)? = nil
    ) {
        self.manager = manager
        self.initialURL = initialURL
        self.onCompleted = onCompleted
        _remoteURLText = State(initialValue: initialURL ?? "")
    }

    private var matchingExistingSubscription: PureReadSourceSubscription? {
        guard let normalized = PureReadSourceSubscriptionService.normalizeRemoteURL(remoteURLText) else {
            return nil
        }
        return manager.subscriptions.first {
            $0.url.caseInsensitiveCompare(normalized.absoluteString) == .orderedSame
        }
    }

    var body: some View {
        ReadingNavigationStack {
            Form {
                if clipboardHasProbableURL && remoteURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section {
                        HStack(spacing: PRSpacing.sm) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(ReadingTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("检测到剪贴板中有链接")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ReadingTheme.ink)
                                Text("点击填入并获取书源预览")
                                    .font(.caption)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            Spacer()
                            Button("填入并获取") {
                                if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                                   !pasted.isEmpty {
                                    remoteURLText = pasted
                                    clipboardHasProbableURL = false
                                    Task { await fetchRemoteForPreview() }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 2)
                    }
                }

                Section {
                    HStack(spacing: PRSpacing.xs) {
                        TextField(text: $remoteURLText, prompt: Text(verbatim: "输入书源 JSON 或 ZIP 链接（https://...）")) {
                            Text("链接")
                        }
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        if remoteURLText.isEmpty {
                            Button("粘贴") {
                                if let str = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                                   !str.isEmpty {
                                    remoteURLText = str
                                }
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ReadingTheme.accent)
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                remoteURLText = ""
                                errorMessage = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if let existingSub = matchingExistingSubscription {
                        HStack(spacing: PRSpacing.xs) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(ReadingTheme.accent)
                            Text("该链接已在订阅「\(existingSub.name)」中")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                            Spacer()
                            Button("立即同步") {
                                Task { await syncExistingSubscription(existingSub) }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.accent)
                            .buttonStyle(.plain)
                        }
                    }

                    Toggle(isOn: $asSubscription) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("持续订阅（保持规则更新）")
                                .font(.subheadline)
                            Text("自动同步远端修复，保留本地启停、自定义分组与登录 Cookie")
                                .font(.caption2)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                    }
                    .tint(ReadingTheme.toggleTint)

                    if asSubscription {
                        TextField(
                            "订阅名称（留空自动识别）",
                            text: $subscriptionName
                        )
                        Picker("自动更新频率", selection: $syncInterval) {
                            ForEach(PureReadSourceSyncInterval.allCases) { interval in
                                Text(interval.displayName).tag(interval)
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
                                Text(policy.shortName).tag(policy)
                            }
                        }
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.statusDanger)
                    }

                    Button {
                        Task { await fetchRemoteForPreview() }
                    } label: {
                        HStack {
                            Spacer()
                            if isFetching {
                                ProgressView().controlSize(.small)
                                Text("正在获取并解析…")
                            } else {
                                Text(asSubscription ? "获取并预览订阅" : "获取并预览导入")
                            }
                            Spacer()
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    .disabled(isFetching || remoteURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("远程书源链接").textCase(nil)
                } footer: {
                    Text("纯阅不内置第三方书源；获取后将展示新增、更新与冲突预览，由你确认后再写入。")
                }

                Section("其他添加方式") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: PRSpacing.sm) {
                        quickImportTile(title: "相机扫码", icon: "camera.viewfinder") {
                            showCameraScanner = true
                        }
                        quickImportTile(title: "相册二维码", icon: "qrcode.viewfinder") {
                            showQRPhotoPicker = true
                        }
                        quickImportTile(title: "本地文件", icon: "folder") {
                            showFilePicker = true
                        }
                        quickImportTile(title: "粘贴 JSON", icon: "doc.on.clipboard") {
                            rawJSONInput = ""
                            showPasteJSONSheet = true
                        }
                    }
                    .padding(.vertical, 4)
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                }

                Section("开发者") {
                    Button {
                        showManualEditor = true
                    } label: {
                        Label("手动新建书源", systemImage: "square.and.pencil")
                    }
                }
            }
            .navigationTitle("添加书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task {
                await detectClipboardURLSilently()
                if !didRunInitialAutoFetch,
                   let initialURL, !initialURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    didRunInitialAutoFetch = true
                    await fetchRemoteForPreview()
                }
            }
            .sheet(isPresented: $showCameraScanner) {
                PureReadQRScannerSheet(
                    onScannedPayload: { payload in
                        showCameraScanner = false
                        handleQRPayload(payload)
                    },
                    onFallbackToPhotoLibrary: {
                        showCameraScanner = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            showQRPhotoPicker = true
                        }
                    }
                )
            }
            .sheet(isPresented: $showQRPhotoPicker) {
                PureReadQRPhotoPickerRepresentable(
                    onImagePicked: { image in
                        showQRPhotoPicker = false
                        decodeQRImage(image)
                    },
                    onLoadFailed: {
                        showQRPhotoPicker = false
                        Toast.show("未能读取所选图片，请重试", kind: .warning)
                    },
                    onCancel: {
                        showQRPhotoPicker = false
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showFilePicker) {
                PureReadDocumentPicker(
                    contentTypes: PureReadDocumentPicker.allImportableTypes,
                    allowsMultipleSelection: false
                ) { urls in
                    guard let url = urls.first else { return }
                    Task { await decodeLocalFile(url: url) }
                }
            }
            .sheet(isPresented: $showPasteJSONSheet) {
                pasteJSONSheet
            }
            .sheet(isPresented: $showManualEditor) {
                PureReadSourceEditorView(
                    source: PureReadBookSource(bookSourceUrl: "https://", bookSourceName: ""),
                    isNew: true
                ) { _ in
                    onCompleted?(false)
                    dismiss()
                }
                .environmentObject(container)
            }
            .sheet(item: $previewPayload) { ctx in
                PureReadSourceImportPreviewSheet(
                    manager: manager,
                    context: ctx
                ) { switchedToSub in
                    previewPayload = nil
                    onCompleted?(switchedToSub)
                    dismiss()
                }
                .environmentObject(container)
            }
        }
    }

    private func quickImportTile(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: PRSpacing.xs) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ReadingTheme.ink)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ReadingTheme.ink)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: PRRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var pasteJSONSheet: some View {
        ReadingNavigationStack {
            Form {
                Section("粘贴书源 JSON（支持单条对象或数组）") {
                    TextEditor(text: $rawJSONInput)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 220)
                }
            }
            .navigationTitle("粘贴 JSON 导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showPasteJSONSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("解析预览") {
                        let data = Data(rawJSONInput.utf8)
                        do {
                            let decoded = try PureReadSourceSubscriptionService.decodeSourcesLenient(from: data)
                            guard !decoded.sources.isEmpty else {
                                Toast.show("未发现有效书源条目", kind: .warning)
                                return
                            }
                            showPasteJSONSheet = false
                            let items = manager.previewRawCandidates(decoded.sources)
                            presentPreview(
                                items: items,
                                skippedMalformed: decoded.skippedMalformedCount,
                                remoteURL: nil,
                                preloaded: nil,
                                existingSub: nil,
                                asSubscription: false
                            )
                        } catch {
                            Toast.show(error.localizedDescription, kind: .warning)
                        }
                    }
                    .disabled(rawJSONInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - 零打扰剪贴板嗅探

    private func detectClipboardURLSilently() async {
        clipboardHasProbableURL = await Self.probeClipboardForProbableURL()
    }

    /// 显式声明 `nonisolated`：UIKit 的 `detectPatterns` 回调在后台 GCD 队列触发，
    /// 若在 `@MainActor` 视图方法内直接创建非 `@Sendable` 闭包，Swift 6 会注入主线程断言导致 SIGTRAP。
    private nonisolated static func probeClipboardForProbableURL() async -> Bool {
        await withCheckedContinuation { continuation in
            UIPasteboard.general.detectPatterns(for: [\.probableWebURL]) { result in
                switch result {
                case .success(let keyPaths):
                    continuation.resume(returning: keyPaths.contains(\.probableWebURL))
                case .failure:
                    continuation.resume(returning: false)
                }
            }
        }
    }

    // MARK: - 远程拉取与各途径解析

    private func fetchRemoteForPreview() async {
        isFetching = true
        errorMessage = nil
        defer { isFetching = false }
        do {
            let res = try await manager.previewRemoteURL(remoteURLText)
            let normalizedURL = PureReadSourceSubscriptionService.normalizeRemoteURL(remoteURLText)?.absoluteString ?? remoteURLText
            presentPreview(
                items: res.items,
                skippedMalformed: res.payload.skippedMalformedCount,
                remoteURL: normalizedURL,
                preloaded: res.payload,
                existingSub: res.existingSubscription,
                asSubscription: asSubscription
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func syncExistingSubscription(_ sub: PureReadSourceSubscription) async {
        isFetching = true
        errorMessage = nil
        defer { isFetching = false }
        do {
            let summary = try await manager.syncSubscription(id: sub.id, forceIgnoreCache: true)
            Toast.show("「\(sub.name)」同步完成：\(summary.compactSummaryText)")
            onCompleted?(true)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handleQRPayload(_ payload: String) {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            Toast.show("二维码内容为空", kind: .warning)
            return
        }
        if let normalized = PureReadSourceSubscriptionService.normalizeRemoteURL(trimmed) {
            remoteURLText = normalized.absoluteString
            Task { await fetchRemoteForPreview() }
            return
        }
        do {
            let decoded = try PureReadSourceSubscriptionService.decodeSourcesLenient(from: Data(trimmed.utf8))
            guard !decoded.sources.isEmpty else {
                Toast.show("未在二维码中识别到有效书源", kind: .warning)
                return
            }
            let items = manager.previewRawCandidates(decoded.sources)
            presentPreview(
                items: items,
                skippedMalformed: decoded.skippedMalformedCount,
                remoteURL: nil,
                preloaded: nil,
                existingSub: nil,
                asSubscription: false
            )
        } catch {
            Toast.show("未识别到书源链接或 JSON", kind: .warning)
        }
    }

    private func decodeQRImage(_ image: UIImage) {
        let ciImage: CIImage? = CIImage(image: image) ?? image.cgImage.map { CIImage(cgImage: $0) }
        guard let ciImage,
              let detector = CIDetector(
                ofType: CIDetectorTypeQRCode,
                context: nil,
                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
              ),
              let features = detector.features(in: ciImage) as? [CIQRCodeFeature],
              let payload = features.compactMap(\.messageString).first(where: { !$0.isEmpty }) else {
            Toast.show("未在图片中识别到有效二维码", kind: .warning)
            return
        }
        handleQRPayload(payload)
    }

    private func decodeLocalFile(url: URL) async {
        do {
            let data = try PureReadLocalBookStore.readCoordinatedData(from: url)
            let decoded = try PureReadSourceSubscriptionService.decodeSourcesLenient(from: data)
            guard !decoded.sources.isEmpty else {
                Toast.show("文件中未发现有效书源", kind: .warning)
                return
            }
            let items = manager.previewRawCandidates(decoded.sources)
            presentPreview(
                items: items,
                skippedMalformed: decoded.skippedMalformedCount,
                remoteURL: nil,
                preloaded: nil,
                existingSub: nil,
                asSubscription: false
            )
        } catch {
            Toast.show("解析书源文件失败：\(error.localizedDescription)", kind: .warning)
        }
    }

    private func presentPreview(
        items: [PureReadSourcePreviewItem],
        skippedMalformed: Int,
        remoteURL: String?,
        preloaded: PureReadSourceFetchPayload?,
        existingSub: PureReadSourceSubscription?,
        asSubscription: Bool
    ) {
        let resolvedName: String = {
            if !subscriptionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return subscriptionName.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let existingSub { return existingSub.name }
            if let remoteURL { return PureReadSourceSubscription.suggestedName(for: remoteURL) }
            return "书源订阅"
        }()

        previewPayload = PreviewContext(
            items: items,
            skippedMalformedCount: skippedMalformed,
            remoteURL: remoteURL,
            preloadedFetchPayload: preloaded,
            existingSubscription: existingSub,
            asSubscription: asSubscription && remoteURL != nil,
            subscriptionName: resolvedName,
            syncInterval: existingSub?.syncInterval ?? syncInterval,
            wifiOnly: existingSub?.wifiOnly ?? wifiOnly,
            autoEnableNew: existingSub?.autoEnableNewSources ?? autoEnableNew,
            removedPolicy: existingSub?.removedSourcePolicy ?? removedPolicy
        )
    }
}

// MARK: - 统一导入 / 订阅确认预览页

struct PureReadSourceImportPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var manager: PureReadSourceManager

    let context: PureReadSourceAddSheet.PreviewContext
    let onConfirmed: (_ switchedToSubscriptions: Bool) -> Void

    @State private var asSubscription: Bool
    @State private var subscriptionName: String
    @State private var autoEnableNew: Bool
    @State private var runQuickCheckAfter: Bool = false
    @State private var selectedURLs: Set<String>
    @State private var isCommitting = false

    init(
        manager: PureReadSourceManager,
        context: PureReadSourceAddSheet.PreviewContext,
        onConfirmed: @escaping (_ switchedToSubscriptions: Bool) -> Void
    ) {
        self.manager = manager
        self.context = context
        self.onConfirmed = onConfirmed
        _asSubscription = State(initialValue: context.asSubscription)
        _subscriptionName = State(initialValue: context.subscriptionName)
        _autoEnableNew = State(initialValue: context.autoEnableNew)

        let autoSelected = Set(
            context.items
                .filter { $0.changeKind == .added || $0.changeKind == .updated }
                .map(\.id)
        )
        let fallbackSelectable = Set(
            context.items
                .filter { $0.changeKind != .conflict }
                .map(\.id)
        )
        _selectedURLs = State(initialValue: autoSelected.isEmpty ? fallbackSelectable : autoSelected)
    }

    private var addedCount: Int { context.items.filter { $0.changeKind == .added }.count }
    private var updatedCount: Int { context.items.filter { $0.changeKind == .updated }.count }
    private var conflictCount: Int { context.items.filter { $0.changeKind == .conflict }.count }
    private var unchangedCount: Int { context.items.filter { $0.changeKind == .unchanged }.count }
    private var selectableCount: Int { context.items.filter { $0.changeKind != .conflict }.count }

    private var compatibilityReports: [String: PureReadSourceCompatibilityReport] {
        var map: [String: PureReadSourceCompatibilityReport] = [:]
        map.reserveCapacity(context.items.count)
        for item in context.items {
            map[item.id] = PureReadSourceCompatibilityAnalyzer.analyze(item.source)
        }
        return map
    }

    var body: some View {
        let compatByID = compatibilityReports
        let incompatibleIDs = Set(compatByID.compactMap { $0.value.tier == .unsupportedRhinoJVM ? $0.key : nil })
        let webViewCount = compatByID.values.filter(\.usesWebView).count
        let authCount = compatByID.values.filter(\.requiresAuth).count

        return ReadingNavigationStack {
            List {
                Section {
                    HStack(spacing: PRSpacing.sm) {
                        statBadge("新增 \(addedCount)", color: ReadingTheme.statusHealthy)
                        statBadge("更新 \(updatedCount)", color: ReadingTheme.statusWarning)
                        if conflictCount > 0 {
                            statBadge("冲突 \(conflictCount)", color: ReadingTheme.statusDanger)
                        }
                        statBadge("无变化 \(unchangedCount)", color: ReadingTheme.secondaryInk)
                    }
                    if webViewCount > 0 || authCount > 0 || !incompatibleIDs.isEmpty {
                        HStack(spacing: PRSpacing.xs) {
                            if authCount > 0 {
                                statBadge("需登录 \(authCount)", color: ReadingTheme.accent)
                            }
                            if webViewCount > 0 {
                                statBadge("WebView \(webViewCount)", color: ReadingTheme.statusWarning)
                            }
                            if !incompatibleIDs.isEmpty {
                                statBadge("Rhino 不兼容 \(incompatibleIDs.count)", color: ReadingTheme.statusDanger)
                            }
                        }
                    }
                    if context.skippedMalformedCount > 0 {
                        Text("已自动跳过 \(context.skippedMalformedCount) 条格式异常条目。")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }

                    if context.remoteURL != nil {
                        Toggle("作为持续订阅保存", isOn: $asSubscription)
                            .tint(ReadingTheme.toggleTint)
                        if asSubscription {
                            TextField("订阅名称", text: $subscriptionName)
                            Toggle("新发现的书源默认启用", isOn: $autoEnableNew)
                                .tint(ReadingTheme.toggleTint)
                        }
                    }

                    Toggle("完成后自动快速检测可用性", isOn: $runQuickCheckAfter)
                        .tint(ReadingTheme.toggleTint)
                } header: {
                    Text("变更摘要（共 \(context.items.count) 条）").textCase(nil)
                }

                if !asSubscription {
                    Section {
                        HStack(spacing: PRSpacing.xs) {
                            Button("全选") {
                                selectedURLs = Set(context.items.filter { $0.changeKind != .conflict }.map(\.id))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("仅新增与更新") {
                                selectedURLs = Set(
                                    context.items
                                        .filter { $0.changeKind == .added || $0.changeKind == .updated }
                                        .map(\.id)
                                )
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("全不选") {
                                selectedURLs.removeAll()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            if !incompatibleIDs.isEmpty {
                                Button("排除不兼容") {
                                    selectedURLs.subtract(incompatibleIDs)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    } header: {
                        Text(
                            conflictCount > 0
                                ? "选择要导入的书源（已选 \(selectedURLs.count) / \(selectableCount)，另有 \(conflictCount) 条冲突将保留本地）"
                                : "选择要导入的书源（已选 \(selectedURLs.count) / \(context.items.count)）"
                        )
                        .textCase(nil)
                    } footer: {
                        if conflictCount > 0 {
                            Text("标记为「冲突保留本地」的书源因本地已修改规则，单次导入会自动跳过，不会覆盖本地修改。")
                        }
                    }
                }

                Section {
                    ForEach(context.items) { item in
                        let isConflictLocked = !asSubscription && item.changeKind == .conflict
                        let checked = asSubscription || (!isConflictLocked && selectedURLs.contains(item.id))
                        Button {
                            guard !asSubscription, !isConflictLocked else { return }
                            if selectedURLs.contains(item.id) {
                                selectedURLs.remove(item.id)
                            } else {
                                selectedURLs.insert(item.id)
                            }
                        } label: {
                            HStack(spacing: PRSpacing.sm) {
                                if !asSubscription {
                                    if isConflictLocked {
                                        Image(systemName: "lock.circle.fill")
                                            .foregroundStyle(ReadingTheme.statusDanger.opacity(0.75))
                                    } else {
                                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(checked ? ReadingTheme.accent : ReadingTheme.secondaryInk)
                                    }
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.source.bookSourceName)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(isConflictLocked ? ReadingTheme.secondaryInk : ReadingTheme.ink)
                                        .lineLimit(1)
                                    Text(item.source.host.isEmpty ? item.source.bookSourceUrl : item.source.host)
                                        .font(.caption2)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if let report = compatByID[item.id] {
                                    compatibilityTierBadge(report)
                                }
                                changeKindBadge(item.changeKind)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(asSubscription ? "订阅包含的书源" : "书源清单").textCase(nil)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(asSubscription ? "确认添加订阅" : "确认导入书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isCommitting ? "处理中…" : (asSubscription ? "保存订阅" : "导入所选")) {
                        Task { await commitImport() }
                    }
                    .font(.body.weight(.semibold))
                    .disabled(isCommitting || (!asSubscription && selectedURLs.isEmpty))
                }
            }
        }
    }

    private func statBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.monospacedDigit().weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
    }

    @ViewBuilder
    private func compatibilityTierBadge(_ report: PureReadSourceCompatibilityReport) -> some View {
        switch report.tier {
        case .unsupportedRhinoJVM:
            statBadge("不兼容", color: ReadingTheme.statusDanger)
        case .requiresLogin:
            statBadge("需登录", color: ReadingTheme.accent)
        case .requiresWebView:
            statBadge("WebView", color: ReadingTheme.statusWarning)
        case .fullySupported:
            EmptyView()
        }
    }

    private func changeKindBadge(_ kind: PureReadSourceImportChangeKind) -> some View {
        let info: (String, Color) = {
            switch kind {
            case .added: return ("新增", ReadingTheme.statusHealthy)
            case .updated: return ("更新", ReadingTheme.statusWarning)
            case .conflict: return ("冲突保留本地", ReadingTheme.statusDanger)
            case .unchanged: return ("无变化", ReadingTheme.secondaryInk)
            }
        }()
        return Text(info.0)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(info.1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(info.1.opacity(0.12), in: Capsule())
    }

    private func commitImport() async {
        isCommitting = true
        defer { isCommitting = false }
        do {
            if asSubscription, let remoteURL = context.remoteURL {
                let res = try await manager.addOrSyncSubscription(
                    name: subscriptionName,
                    rawURL: remoteURL,
                    syncInterval: context.syncInterval,
                    wifiOnly: context.wifiOnly,
                    autoEnableNewSources: autoEnableNew,
                    removedSourcePolicy: context.removedPolicy,
                    preloadedPayload: context.preloadedFetchPayload
                )
                Toast.show("订阅「\(res.subscription.name)」已同步：\(res.summary.compactSummaryText)")
                if runQuickCheckAfter {
                    let targets = context.items.map(\.source)
                    manager.startHealthCheck(targets: targets, mode: .quick)
                }
                onConfirmed(true)
            } else {
                let skippedConflictCount = context.items.filter { $0.changeKind == .conflict }.count
                let chosen = context.items
                    .filter { $0.changeKind != .conflict && selectedURLs.contains($0.id) }
                    .map(\.source)
                guard !chosen.isEmpty else {
                    if skippedConflictCount > 0 {
                        Toast.show("跳过 \(skippedConflictCount) 条本地已修改书源，无其他可导入项", kind: .information)
                    }
                    return
                }
                try await manager.importStandaloneSources(chosen)
                if skippedConflictCount > 0 {
                    Toast.show("已成功导入 \(chosen.count) 条书源（跳过 \(skippedConflictCount) 条本地已修改书源）")
                } else {
                    Toast.show("已成功导入 \(chosen.count) 条书源")
                }
                if runQuickCheckAfter {
                    manager.startHealthCheck(targets: chosen, mode: .quick)
                }
                onConfirmed(false)
            }
        } catch {
            Toast.show("操作失败：\(error.localizedDescription)", kind: .warning)
        }
    }
}

// MARK: - iOS 15+ 相机实时二维码扫描（无权限或无摄像头自动提供相册降级入口）

struct PureReadQRScannerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onScannedPayload: (String) -> Void
    let onFallbackToPhotoLibrary: () -> Void

    @State private var authStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var cameraUnavailable: Bool = false

    var body: some View {
        ReadingNavigationStack {
            Group {
                if cameraUnavailable {
                    fallbackView(
                        icon: "camera.metering.unknown",
                        title: "当前设备不支持相机扫码",
                        subtitle: "可从系统相册选取书源二维码图片进行识别。"
                    )
                } else if authStatus == .denied || authStatus == .restricted {
                    fallbackView(
                        icon: "camera.fill",
                        title: "未获得相机权限",
                        subtitle: "请在系统设置中开启纯阅的相机权限，或直接从相册识别二维码图片。"
                    )
                } else if authStatus == .authorized {
                    ZStack {
                        PureReadAVQRScannerRepresentable(
                            onCodeDetected: { payload in
                                PRHaptics.press()
                                onScannedPayload(payload)
                            },
                            onUnavailable: {
                                cameraUnavailable = true
                            }
                        )
                        .ignoresSafeArea()

                        VStack {
                            Spacer()
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .stroke(Color.white.opacity(0.85), lineWidth: 2)
                                .frame(width: 240, height: 240)
                            Spacer()
                            HStack(spacing: PRSpacing.md) {
                                Text("对准书源二维码自动识别")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(.white)
                                Button("从相册选图") {
                                    onFallbackToPhotoLibrary()
                                }
                                .font(.footnote.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.ultraThinMaterial, in: Capsule())
                            }
                            .padding(.bottom, 36)
                        }
                    }
                } else {
                    VStack(spacing: PRSpacing.sm) {
                        ProgressView()
                        Text("正在请求相机权限…")
                            .font(.footnote)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                }
            }
            .navigationTitle("扫描书源二维码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task {
                if authStatus == .notDetermined {
                    let granted = await AVCaptureDevice.requestAccess(for: .video)
                    authStatus = granted ? .authorized : .denied
                }
            }
        }
    }

    private func fallbackView(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: PRSpacing.md) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(ReadingTheme.secondaryInk)
            Text(title)
                .font(.headline)
                .foregroundStyle(ReadingTheme.ink)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button("从相册选择二维码图片") {
                onFallbackToPhotoLibrary()
            }
            .readingProminentButtonStyle()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ReadingTheme.canvas.ignoresSafeArea())
    }
}

private struct PureReadAVQRScannerRepresentable: UIViewControllerRepresentable {
    let onCodeDetected: (String) -> Void
    let onUnavailable: () -> Void

    func makeUIViewController(context: Context) -> ScannerVC {
        let vc = ScannerVC()
        vc.onCodeDetected = onCodeDetected
        vc.onUnavailable = onUnavailable
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerVC, context: Context) {}

    final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCodeDetected: ((String) -> Void)?
        var onUnavailable: (() -> Void)?

        private let session = AVCaptureSession()
        private let sessionQueue = DispatchQueue(label: "top.wmgx.pureread.qr-scanner")
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var didEmit = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black

            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else {
                DispatchQueue.main.async { [weak self] in
                    self?.onUnavailable?()
                }
                return
            }

            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else {
                DispatchQueue.main.async { [weak self] in
                    self?.onUnavailable?()
                }
                return
            }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]

            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.addSublayer(preview)
            self.previewLayer = preview

            let captureSession = session
            sessionQueue.async {
                captureSession.startRunning()
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            let captureSession = session
            sessionQueue.async {
                if captureSession.isRunning {
                    captureSession.stopRunning()
                }
            }
        }

        nonisolated func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = obj.stringValue,
                  !value.isEmpty else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self, !self.didEmit else { return }
                self.didEmit = true
                let captureSession = self.session
                self.sessionQueue.async {
                    if captureSession.isRunning {
                        captureSession.stopRunning()
                    }
                }
                self.onCodeDetected?(value)
            }
        }
    }
}

// MARK: - iOS 15+ 原生系统相册二维码图片选择器（PHPickerViewController）

private struct PureReadQRPhotoPickerRepresentable: UIViewControllerRepresentable {
    let onImagePicked: (UIImage) -> Void
    let onLoadFailed: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onImagePicked: onImagePicked,
            onLoadFailed: onLoadFailed,
            onCancel: onCancel
        )
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let onImagePicked: (UIImage) -> Void
        private let onLoadFailed: () -> Void
        private let onCancel: () -> Void
        private var didFinish = false

        init(
            onImagePicked: @escaping (UIImage) -> Void,
            onLoadFailed: @escaping () -> Void,
            onCancel: @escaping () -> Void
        ) {
            self.onImagePicked = onImagePicked
            self.onLoadFailed = onLoadFailed
            self.onCancel = onCancel
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !didFinish else { return }
            didFinish = true
            guard let provider = results.first?.itemProvider else {
                onCancel()
                return
            }
            Self.loadUIImage(from: provider) { image in
                Task { @MainActor in
                    if let image {
                        self.onImagePicked(image)
                    } else {
                        self.onLoadFailed()
                    }
                }
            }
        }

        /// 显式声明 `nonisolated`：避免 Swift 6 对 `NSItemProvider` 后台队列回调注入主线程断言。
        private nonisolated static func loadUIImage(
            from provider: NSItemProvider,
            completion: @escaping @Sendable (UIImage?) -> Void
        ) {
            if provider.canLoadObject(ofClass: UIImage.self) {
                _ = provider.loadObject(ofClass: UIImage.self) { object, _ in
                    completion(object as? UIImage)
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    completion(data.flatMap(UIImage.init(data:)))
                }
            } else {
                completion(nil)
            }
        }
    }
}
