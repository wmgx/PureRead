import PureReadModels
import SwiftUI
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
