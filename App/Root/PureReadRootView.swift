import PureReadFoundation
import PureReadModels
import PureReadSync
import SwiftUI
import WebKit
#if canImport(UIKit)
import UIKit
#endif

enum PureReadTab: String, CaseIterable, Identifiable, Hashable {
    case bookshelf
    case search
    case settings

    var id: String { rawValue }
    var title: String {
        switch self {
        case .bookshelf: return "书架"
        case .search: return "找书"
        case .settings: return "我的"
        }
    }
    var icon: String {
        switch self {
        case .bookshelf: return "book.fill"
        case .search: return "magnifyingglass"
        case .settings: return "person.crop.circle"
        }
    }
}

private enum PureReadSidebarDestination: String, CaseIterable, Identifiable, Hashable {
    case bookshelf = "书架"
    case search = "找书"
    case settings = "我的"
    case statistics = "阅读统计"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .bookshelf: return "book.fill"
        case .search: return "magnifyingglass"
        case .settings: return "person.crop.circle"
        case .statistics: return "chart.bar"
        }
    }
}

struct PureReadRootView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("pureread.defaultLaunchTab") private var defaultLaunchTab: Int = 0
    @AppStorage("pureread.restoreLastReadingOnLaunch") private var restoreLastReadingOnLaunch: Bool = false

    @State private var selectedTab: PureReadTab = .bookshelf
    @State private var sidebarSelection: PureReadSidebarDestination? = .bookshelf
    @State private var showMiniPlayerSheet = false
    @State private var didApplyLaunchTab = false
    @State private var didCheckRestoreLastReading = false
    @State private var restoredReadingBook: PureReadBook? = nil
    @State private var lastBookshelfExitSwipeAt: Date = .distantPast

    var body: some View {
        ZStack(alignment: .bottom) {
            if horizontalSizeClass == .regular {
                iPadSidebarShell
            } else {
                iPhoneTabShell
            }

            if !container.isReaderPresented {
                PureReadGlobalMiniAudioBar(
                    audio: container.audioController,
                    bottomInset: horizontalSizeClass == .regular ? 16 : 58
                ) {
                    showMiniPlayerSheet = true
                }
            }
        }
        .tint(ReadingTheme.accent)
        .toggleStyle(SwitchToggleStyle(tint: ReadingTheme.toggleTint))
        .id(container.useOLEDPureBlack)
        .onAppear {
            PRHaptics.prepare()
            guard !didApplyLaunchTab else { return }
            didApplyLaunchTab = true
            switch defaultLaunchTab {
            case 1:
                selectedTab = .search
                sidebarSelection = .search
            case 2:
                selectedTab = .settings
                sidebarSelection = .settings
            default:
                selectedTab = .bookshelf
                sidebarSelection = .bookshelf
            }
            attemptRestoreLastReadingIfNeeded()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                PRHaptics.prepare()
                Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    await container.sourceManager.syncSubscriptions(isOnWiFi: container.isOnWiFi, forceAll: false)
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { container.sourceManager.pendingIncomingSourceURL != nil },
            set: { if !$0 { container.sourceManager.pendingIncomingSourceURL = nil } }
        )) {
            if let incoming = container.sourceManager.pendingIncomingSourceURL {
                PureReadSourceAddSheet(
                    manager: container.sourceManager,
                    initialURL: incoming
                ) { _ in
                    container.sourceManager.pendingIncomingSourceURL = nil
                }
                .environmentObject(container)
            }
        }
        .sheet(item: $container.activeInteractiveWebSession) { session in
            PureReadInteractiveWebVerificationSheet(session: session)
        }
        .onChange(of: container.books.count) { _ in
            attemptRestoreLastReadingIfNeeded()
        }
        .fullScreenCover(item: $restoredReadingBook) { book in
            switch book.kind {
            case .localPDF:
                PureReadPDFReaderView(book: book).environmentObject(container)
            case .localComic:
                PureReadComicReaderView(book: book).environmentObject(container)
            default:
                PureReadReaderView(book: book, usesNavigationPush: false).environmentObject(container)
            }
        }
        .fullScreenCover(isPresented: $showMiniPlayerSheet) {
            let book = container.audioController.activeBook ?? PureReadBook(
                bookUrl: "audio://current",
                name: container.audioController.currentBookTitle
            )
            PureReadImmersiveAudioSheet(
                audio: container.audioController,
                book: book,
                chapterTitle: container.audioController.currentChapterTitle,
                chapterBody: container.audioController.activeChapterBody,
                onRequestPreviousChapter: container.audioController.onRequestPreviousChapter,
                onRequestNextChapter: container.audioController.onRequestNextChapter
            )
            .environmentObject(container)
        }
    }

    private func attemptRestoreLastReadingIfNeeded() {
        guard restoreLastReadingOnLaunch, !didCheckRestoreLastReading, !container.books.isEmpty else { return }
        didCheckRestoreLastReading = true
        if let recent = container.books
            .filter({ $0.lastReadAt != nil })
            .sorted(by: { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) })
            .first {
            restoredReadingBook = recent
        }
    }

    private func returnToBookshelfFromRootEdgeBack() {
        lastBookshelfExitSwipeAt = .distantPast
        #if canImport(UIKit)
        PRHaptics.tap(intensity: 0.6)
        #endif
        withAnimation(PRMotion.standard) {
            selectedTab = .bookshelf
            sidebarSelection = .bookshelf
        }
    }

    private func handleBookshelfRootEdgeBack() {
        let now = Date()
        if now.timeIntervalSince(lastBookshelfExitSwipeAt) <= 2.2 {
            lastBookshelfExitSwipeAt = .distantPast
            #if canImport(UIKit)
            UIControl().sendAction(NSSelectorFromString("suspend"), to: UIApplication.shared, for: nil)
            #endif
        } else {
            lastBookshelfExitSwipeAt = now
            #if canImport(UIKit)
            PRHaptics.tap(intensity: 0.55)
            #endif
            Toast.show("再滑一次退出纯阅", kind: .information)
        }
    }

    private var iPhoneTabShell: some View {
        TabView(selection: $selectedTab) {
            PureReadBookshelfView()
                .environment(\.pureReadRootEdgeBack, { handleBookshelfRootEdgeBack() })
                .tabItem {
                    Label(PureReadTab.bookshelf.title, systemImage: PureReadTab.bookshelf.icon)
                }
                .tag(PureReadTab.bookshelf)

            PureReadSearchView()
                .environment(\.pureReadRootEdgeBack, { returnToBookshelfFromRootEdgeBack() })
                .tabItem {
                    Label(PureReadTab.search.title, systemImage: PureReadTab.search.icon)
                }
                .tag(PureReadTab.search)

            PureReadSettingsView()
                .environment(\.pureReadRootEdgeBack, { returnToBookshelfFromRootEdgeBack() })
                .tabItem {
                    Label(PureReadTab.settings.title, systemImage: PureReadTab.settings.icon)
                }
                .tag(PureReadTab.settings)
        }
    }

    @ViewBuilder
    private var iPadSidebarShell: some View {
        if #available(iOS 16.0, *) {
            NavigationSplitView {
                List(selection: $sidebarSelection) {
                    Section {
                        Label(PureReadSidebarDestination.bookshelf.rawValue, systemImage: PureReadSidebarDestination.bookshelf.icon)
                            .tag(PureReadSidebarDestination.bookshelf)
                        Label(PureReadSidebarDestination.search.rawValue, systemImage: PureReadSidebarDestination.search.icon)
                            .tag(PureReadSidebarDestination.search)
                        Label(PureReadSidebarDestination.settings.rawValue, systemImage: PureReadSidebarDestination.settings.icon)
                            .tag(PureReadSidebarDestination.settings)
                    }
                    Section("统计") {
                        Label(PureReadSidebarDestination.statistics.rawValue, systemImage: PureReadSidebarDestination.statistics.icon)
                            .tag(PureReadSidebarDestination.statistics)
                    }
                }
                .listStyle(.sidebar)
                .prFormBackground()
                .navigationTitle("纯阅")
            } detail: {
                switch sidebarSelection ?? .bookshelf {
                case .bookshelf:
                    PureReadBookshelfView()
                        .environment(\.pureReadRootEdgeBack, { handleBookshelfRootEdgeBack() })
                case .search:
                    PureReadSearchView()
                        .environment(\.pureReadRootEdgeBack, { returnToBookshelfFromRootEdgeBack() })
                case .statistics:
                    ReadingNavigationStack(onRootEdgeBack: { returnToBookshelfFromRootEdgeBack() }) {
                        PureReadStatisticsView()
                    }
                    .environment(\.pureReadRootEdgeBack, { returnToBookshelfFromRootEdgeBack() })
                case .settings:
                    PureReadSettingsView()
                        .environment(\.pureReadRootEdgeBack, { returnToBookshelfFromRootEdgeBack() })
                }
            }
        } else {
            iPhoneTabShell
        }
    }
}

/// 全局悬浮听书迷你栏：后台听书时浮现在 TabBar / 底部上方，随时暂停/续播或点击展开沉浸听书面板。
struct PureReadGlobalMiniAudioBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: PRMotion.standard))
    private var dragY: CGFloat? = nil
    @ObservedObject var audio: PureReadAudioPlaybackController
    let bottomInset: CGFloat
    let onExpand: () -> Void

    var body: some View {
        Group {
            if audio.hasActiveSession { miniPlayer }
        }
        .animation(PRMotion.adaptive(PRMotion.standard, reduceMotion: reduceMotion), value: audio.hasActiveSession)
    }

    private var miniPlayer: some View {
        HStack(spacing: PRSpacing.sm) {
            PureReadBookCoverView(
                title: audio.currentBookTitle,
                author: audio.activeBook?.author ?? "",
                coverURL: audio.activeBook?.customCoverUrl ?? audio.activeBook?.coverUrl,
                cornerRadius: PRRadius.cover,
                showsTitleOverlay: false
            )
            .frame(width: 32, height: 42)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                Text(audio.currentBookTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(1)
                Text(audio.currentSegmentText.isEmpty ? audio.currentChapterTitle : audio.currentSegmentText)
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                audio.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .stroke(ReadingTheme.separator, lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: audio.progressFraction)
                        .stroke(ReadingTheme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    if audio.isSynthesizing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ReadingTheme.ink)
                    }
                }
                .frame(width: 34, height: 34)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PureReadPressStyle())
            .accessibilityLabel(audio.isPlaying ? "暂停朗读" : "继续朗读")

            Button {
                audio.stop()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PureReadPressStyle())
            .accessibilityLabel("停止朗读")
        }
        .padding(.horizontal, PRSpacing.sm)
        .padding(.vertical, PRSpacing.xs)
        .prFloatingSurface()
        .contentShape(RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
        .onTapGesture { onExpand() }
        .accessibilityAction(named: Text("打开沉浸听书"), onExpand)
        .gesture(
            DragGesture(minimumDistance: 12, coordinateSpace: .global)
                .updating($dragY) { value, offset, transaction in
                    let translation = value.translation
                    guard offset != nil || abs(translation.height) > abs(translation.width) * 1.2 else { return }
                    transaction.animation = nil
                    offset = min(56, max(-48, translation.height))
                }
                .onEnded { val in
                    guard abs(val.translation.height) > abs(val.translation.width) * 1.2,
                          val.translation.height * val.predictedEndTranslation.height > 0 else { return }
                    if val.translation.height < -24 {
                        onExpand()
                    } else if val.translation.height > 44 {
                        audio.stop()
                    }
                }
        )
        .offset(y: reduceMotion ? 0 : (dragY ?? 0))
        .padding(.horizontal, PRSpacing.md)
        .padding(.bottom, bottomInset)
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }
}

struct PureReadLabeledRow: View {
    let title: String
    let value: String

    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - 连续崩溃安全模式自救页

/// 连续启动闪退时自动接管的极简自救页面：隔离重度渲染与自动续读，提供清理缓存、重置安全偏好、导出日志与备份导出能力。
struct PureReadSafeModeView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var clearedCache = false
    @State private var resetReaderPrefs = false
    @State private var pausedBackgroundTasks = false
    @State private var isExportingBackup = false
    @State private var shareFileItem: SafeModeShareFile? = nil
    @State private var statusMessage: String? = nil

    private struct SafeModeShareFile: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        ReadingNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PRSpacing.lg) {
                    headerCard

                    if let summary = PureReadCrashReporter.shared.lastCrashSummary, !summary.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("最近一次异常线索", systemImage: "exclamationmark.triangle")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReadingTheme.coral)
                            Text(summary)
                                .font(.caption2.monospaced())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    VStack(spacing: 10) {
                        recoveryActionCard(
                            title: "清理临时缓存与网络缓存",
                            subtitle: "移除临时章节与网页缓存；书架、阅读进度、划线与已离线下载章节保持不变。",
                            icon: "trash.slash",
                            done: clearedCache
                        ) {
                            Task {
                                await container.clearTemporaryCachesForSafeMode()
                                clearedCache = true
                                statusMessage = "已清理临时阅读缓存与网络缓存"
                            }
                        }

                        recoveryActionCard(
                            title: "关闭自动续读并重置安全渲染模式",
                            subtitle: "关闭启动自动恢复上次阅读与自动刷新，切换至稳定覆盖翻页，暂时停用正则净化规则。",
                            icon: "wand.and.stars.inverse",
                            done: resetReaderPrefs
                        ) {
                            container.applySafeModeSettingsReset()
                            resetReaderPrefs = true
                            statusMessage = "已重置为安全启动与基础渲染配置"
                        }

                        recoveryActionCard(
                            title: "暂停后台离线下载任务",
                            subtitle: "立即中止在途离线抓取，避免异常书源脚本或坏章持续触发崩溃。",
                            icon: "pause.circle",
                            done: pausedBackgroundTasks
                        ) {
                            Task {
                                await container.cancelAllBackgroundDownloadsForSafeMode()
                                pausedBackgroundTasks = true
                                statusMessage = "已中止全部后台下载任务"
                            }
                        }
                    }

                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                exportCrashLog()
                            } label: {
                                Label("导出诊断日志", systemImage: "doc.text.magnifyingglass")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task { await exportBackupZIP() }
                            } label: {
                                HStack(spacing: 6) {
                                    if isExportingBackup {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Image(systemName: "archivebox")
                                    }
                                    Text("抢救导出备份")
                                }
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(isExportingBackup)
                        }

                        if let statusMessage {
                            Text(statusMessage)
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.statusHealthy)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                        }
                    }

                    Button {
                        PRHaptics.tap(intensity: 0.85)
                        container.exitSafeMode()
                    } label: {
                        Text("退出安全模式，进入纯阅")
                            .font(.headline)
                            .foregroundStyle(ReadingTheme.canvas)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(ReadingTheme.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(PureReadPressStyle())
                    .padding(.top, 4)
                }
                .padding(PRSpacing.lg)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationTitle("安全模式")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $shareFileItem) { item in
                PureReadActivityShareSheet(items: [item.url])
            }
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.title2)
                    .foregroundStyle(ReadingTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("已自动启用安全模式")
                        .font(.headline)
                        .foregroundStyle(ReadingTheme.ink)
                    let count = max(PureReadCrashReporter.safeModeCrashThreshold, PureReadCrashReporter.shared.consecutiveEarlyCrashCount)
                    Text("检测到近期连续 \(count) 次启动异常退出")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
            Text("为防止反复闪退，纯阅暂时跳过自动恢复阅读与后台同步。你可以先清理缓存、重置安全偏好或导出本地数据备份，再重新进入主界面。")
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func recoveryActionCard(
        title: String,
        subtitle: String,
        icon: String,
        done: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            PRHaptics.selection()
            action()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: done ? "checkmark.circle.fill" : icon)
                    .font(.title3)
                    .foregroundStyle(done ? ReadingTheme.statusHealthy : ReadingTheme.accent)
                    .frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PureReadPressStyle(scale: 0.99))
    }

    private func exportCrashLog() {
        let events = Array(PureReadDiagnostics.shared.recentEvents().prefix(400))
        if let url = PureReadCrashReporter.shared.exportDiagnosticReportFile(events: events) {
            shareFileItem = SafeModeShareFile(url: url)
            statusMessage = "已生成诊断日志文件"
        } else {
            statusMessage = "导出诊断日志失败"
        }
    }

    private func exportBackupZIP() async {
        isExportingBackup = true
        defer { isExportingBackup = false }
        do {
            let payload = await container.buildBackupPayload()
            let data = try PureReadBackupArchiver.exportZIP(payload: payload)
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyyMMdd-HHmmss"
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("PureRead-SafeMode-Backup-\(df.string(from: Date())).zip")
            try data.write(to: url, options: .atomic)
            shareFileItem = SafeModeShareFile(url: url)
            statusMessage = "已打包本地完整备份（.zip）"
        } catch {
            statusMessage = "备份打包失败：\(error.localizedDescription)"
        }
    }
}

/// 书源 `java.startBrowser` / `java.startBrowserAwait` 触发的用户可见交互式网页验证页（由用户亲自完成人机校验或登录后回传 HTML 与隔离 Cookie）。
struct PureReadInteractiveWebVerificationSheet: View {
    let session: PureReadInteractiveWebVerificationSession
    @State private var webViewRef: WKWebView? = nil
    @State private var isCompleting = false

    var body: some View {
        ReadingNavigationStack {
            PureReadLoginWebView(url: session.request.url, webViewRef: $webViewRef)
                .navigationTitle(session.request.interactiveTitle ?? "网页验证")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") {
                            session.finish(.failure(CancellationError()))
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isCompleting ? "提取中…" : "完成验证") {
                            completeVerification()
                        }
                        .font(.body.weight(.semibold))
                        .disabled(isCompleting)
                    }
                }
        }
        .interactiveDismissDisabled()
    }

    private func completeVerification() {
        guard let webView = webViewRef else {
            session.finish(.failure(CancellationError()))
            return
        }
        isCompleting = true
        let finalURL = webView.url ?? session.request.url
        let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
        let activeSession = session
        webView.evaluateJavaScript("document.documentElement ? document.documentElement.outerHTML : ''") { htmlRes, _ in
            let html = (htmlRes as? String) ?? ""
            Task { @MainActor in
                let cookies = await cookieStore.allCookies()
                let host = finalURL.host?.lowercased() ?? ""
                let matched = cookies.filter {
                    let domain = $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                    return host.isEmpty || host == domain || host.hasSuffix(".\(domain)") || domain.hasSuffix(".\(host)")
                }
                let list = matched.isEmpty ? cookies : matched
                let cookieHeader = list.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                activeSession.finish(.success(PureReadWebViewRenderResult(
                    html: html,
                    finalURL: finalURL,
                    cookieHeader: cookieHeader.isEmpty ? nil : cookieHeader
                )))
            }
        }
    }
}
