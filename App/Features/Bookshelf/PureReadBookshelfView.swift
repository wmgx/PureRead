import LocalAuthentication
import PureReadLibrary
import PureReadModels
import SwiftUI
import UniformTypeIdentifiers

/// 书架主视图：支持全部/在读/想读/搁置/已读完/本地 + 自定义书架分组、私密书架、远程目录更新徽章、4 种布局、多维排序与完整批量管理。
struct PureReadBookshelfView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "全部"
        case reading = "在读"
        case wantToRead = "想读"
        case onHold = "搁置"
        case finished = "已读完"
        case local = "本地"
        var id: String { rawValue }
    }

    enum SortMode: String, CaseIterable, Identifiable {
        case recentRead = "最近阅读"
        case recentAdded = "最近添加"
        case title = "按书名"
        case author = "按作者"
        case progress = "按进度"
        var id: String { rawValue }
    }

    enum LayoutStyle: String, CaseIterable, Identifiable {
        case grid3 = "3 列网格"
        case grid4 = "4 列网格"
        case list = "标准列表"
        case compactList = "紧凑列表"
        var id: String { rawValue }
        var isGrid: Bool { self == .grid3 || self == .grid4 }
    }

    @EnvironmentObject private var container: PureReadAppContainer
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var groupSelection
    @Namespace private var filterSelection
    @Environment(\.pureReadRootEdgeBack) private var parentRootEdgeBack
    @AppStorage("pureread.bookshelfGrid") private var isGrid = true
    @AppStorage("pureread.bookshelfLayout") private var layoutRaw = LayoutStyle.grid3.rawValue
    @AppStorage("pureread.bookshelfSort") private var sortModeRaw = SortMode.recentRead.rawValue
    @AppStorage("pureread.autoRefreshShelfOnLaunch") private var autoRefreshShelfOnLaunch = false
    @AppStorage("pureread.bookshelfShowTodayReadingBar") private var showTodayReadingBar = true
    @AppStorage("pureread.dailyGoalMinutes") private var dailyGoalMinutes: Int = 30

    @State private var filter: Filter = {
        let raw = UserDefaults.standard.string(forKey: "pureread.bookshelfFilterRaw") ?? ""
        return Filter(rawValue: raw) ?? .all
    }()
    @State private var activeGroupID: Int64? = {
        let raw = UserDefaults.standard.object(forKey: "pureread.bookshelfActiveGroupID") as? Int64
            ?? (UserDefaults.standard.object(forKey: "pureread.bookshelfActiveGroupID") as? Int).map(Int64.init)
        return (raw ?? 0) > 0 ? raw : nil
    }()
    @State private var todayStatsSummary: (minutes: Int, streakDays: Int)? = nil
    @State private var showChaseUpdatesSheet = false
    @State private var showTodayStatsSheet = false
    @State private var query = ""
    @State private var showSearchBar = false
    @FocusState private var shelfSearchFocused: Bool
    @State private var isSelecting = false
    @State private var selectedURLs: Set<String> = []
    @State private var showImporter = false
    @State private var showWiFiTransfer = false
    @State private var showSourcesManager = false
    @State private var showGroupManager = false
    @State private var showPrivateShelf = false
    @State private var showRecentlyDeletedSheet = false
    @State private var showBatchGroupSheet = false
    @State private var showBatchDeleteConfirm = false
    @State private var pendingDeleteBook: PureReadBook? = nil
    @State private var didAutoRefreshOnLaunch = false
    @State private var activeBook: PureReadBook?
    @State private var detailBook: PureReadBook?
    @State private var pendingReaderBook: PureReadBook?

    private var sortMode: SortMode {
        SortMode(rawValue: sortModeRaw) ?? .recentRead
    }

    private var layoutStyle: LayoutStyle {
        if let parsed = LayoutStyle(rawValue: layoutRaw) {
            return parsed
        }
        return isGrid ? .grid3 : .list
    }

    private func count(for filter: Filter) -> Int {
        container.books.filter { matches($0, filter: filter) }.count
    }

    private func matches(_ book: PureReadBook, filter: Filter) -> Bool {
        switch filter {
        case .all: return true
        case .reading: return book.status == .reading
        case .wantToRead: return book.status == .unread
        case .onHold: return book.status == .onHold
        case .finished: return book.status == .finished
        case .local: return book.kind.isLocal
        }
    }

    private var filteredBooks: [PureReadBook] {
        let base = container.books.filter { book in
            if let groupID = activeGroupID {
                guard (book.groupMask & groupID) != 0 else { return false }
            } else {
                guard matches(book, filter: filter) else { return false }
            }
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            return book.name.localizedCaseInsensitiveContains(q)
                || book.author.localizedCaseInsensitiveContains(q)
                || (book.category?.localizedCaseInsensitiveContains(q) ?? false)
        }
        return base.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            switch sortMode {
            case .recentRead:
                return (lhs.lastReadAt ?? lhs.addedAt) > (rhs.lastReadAt ?? rhs.addedAt)
            case .recentAdded:
                return lhs.addedAt > rhs.addedAt
            case .title:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .author:
                return lhs.author.localizedStandardCompare(rhs.author) == .orderedAscending
            case .progress:
                let lr = lhs.totalChapters > 0 ? Double(lhs.currentChapterIndex + 1) / Double(lhs.totalChapters) : 0
                let rr = rhs.totalChapters > 0 ? Double(rhs.currentChapterIndex + 1) / Double(rhs.totalChapters) : 0
                return lr > rr
            }
        }
    }

    private var activeSectionTitle: String {
        if let groupID = activeGroupID,
           let group = container.bookGroups.first(where: { $0.id == groupID }) {
            return group.name
        }
        return filter == .all ? "全部书籍" : "\(filter.rawValue)书籍"
    }

    private func handleBookshelfEdgeBack() {
        if isSelecting {
            isSelecting = false
            selectedURLs.removeAll()
        } else if showSearchBar {
            withAnimation(PRMotion.snappy) {
                showSearchBar = false
                query = ""
                shelfSearchFocused = false
            }
        } else {
            parentRootEdgeBack?()
        }
    }

    var body: some View {
        ReadingNavigationStack(onRootEdgeBack: { handleBookshelfEdgeBack() }) {
            attachBookshelfSecondarySheetsAndNavigation(
                to: attachBookshelfPrimarySheets(
                    to: attachBookshelfDialogs(
                        to: bookshelfMainContent
                    )
                )
            )
        }
    }

    @ViewBuilder
    private var bookshelfHeaderMenu: some View {
        Menu {
                Section {
                    Button {
                        showImporter = true
                    } label: {
                        Label("导入本地书籍 / ZIP", systemImage: "doc.badge.plus")
                    }
                    Button {
                        showWiFiTransfer = true
                    } label: {
                        Label("Wi-Fi 局域网传书", systemImage: "wifi")
                    }
                    Button {
                        Task {
                            let count = await container.checkBookUpdates()
                            Toast.show(count > 0 ? "发现 \(count) 本书籍有新章节" : "书架目录已是最新")
                        }
                    } label: {
                        Label("更新书架目录", systemImage: "arrow.clockwise")
                    }
                }

                Section {
                    Menu {
                        Picker("排序方式", selection: $sortModeRaw) {
                            ForEach(SortMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode.rawValue)
                            }
                        }
                    } label: {
                        Label("排序：\(sortMode.rawValue)", systemImage: "arrow.up.arrow.down")
                    }

                    Menu {
                        Picker("布局样式", selection: $layoutRaw) {
                            ForEach(LayoutStyle.allCases) { style in
                                Text(style.rawValue).tag(style.rawValue)
                            }
                        }
                    } label: {
                        Label("布局：\(layoutStyle.rawValue)", systemImage: "square.grid.2x2")
                    }
                }

                Section {
                    Button {
                        showChaseUpdatesSheet = true
                    } label: {
                        let updateCount = container.books.filter { !$0.isLocal && $0.unreadUpdateCount > 0 }.count
                        Label(
                            updateCount > 0 ? "追更与更新（\(updateCount)）" : "追更与更新",
                            systemImage: updateCount > 0 ? "bell.badge.fill" : "bell"
                        )
                    }

                    Button {
                        showTodayReadingBar.toggle()
                    } label: {
                        Label(
                            showTodayReadingBar ? "隐藏顶部阅读时长条" : "显示顶部阅读时长条",
                            systemImage: showTodayReadingBar ? "eye.slash" : "chart.bar"
                        )
                    }

                    Button {
                        showGroupManager = true
                    } label: {
                        Label("书架分组管理", systemImage: "folder")
                    }

                    Button {
                        Task { await authenticateAndOpenPrivateShelf() }
                    } label: {
                        Label(
                            container.privateBooks.isEmpty ? "私密书架" : "私密书架（\(container.privateBooks.count)）",
                            systemImage: "lock.shield"
                        )
                    }

                    Button {
                        showRecentlyDeletedSheet = true
                    } label: {
                        let publicDeletedCount = container.recentlyDeletedBooks.filter { !$0.book.isPrivate }.count
                        Label(
                            publicDeletedCount == 0 ? "最近删除" : "最近删除（\(publicDeletedCount)）",
                            systemImage: "trash"
                        )
                    }

                    if !container.books.isEmpty {
                        Button {
                            isSelecting = true
                            selectedURLs.removeAll()
                        } label: {
                            Label("批量管理", systemImage: "checkmark.circle")
                        }
                    }
                }
            } label: {
                PureReadToolbarIcon(systemName: "ellipsis")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("bookshelf.moreMenuButton")
    }

    @ViewBuilder
    private var bookshelfMainContent: some View {
        VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        bookshelfHeaderAndFiltersSection
                        bookshelfBodySection
                    }
                    .frame(maxWidth: 1000)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, container.audioController.hasActiveSession ? 104 : 32)
                }
                .readingDismissKeyboardOnScroll()
                .refreshable {
                    let count = await container.checkBookUpdates()
                    Toast.show(count > 0 ? "发现 \(count) 本书籍有新章节" : "书架已刷新")
                }

                if isSelecting {
                    batchActionBar
                }
            }
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .readingHideNavBar(when: horizontalSizeClass != .regular)
            .task {
                await refreshTodayStatsSummary()
                guard autoRefreshShelfOnLaunch, !didAutoRefreshOnLaunch, !container.books.isEmpty else { return }
                didAutoRefreshOnLaunch = true
                _ = await container.checkBookUpdates()
            }
            .onAppear {
                Task { await refreshTodayStatsSummary() }
            }
            .onChange(of: filter) { newFilter in
                UserDefaults.standard.set(newFilter.rawValue, forKey: "pureread.bookshelfFilterRaw")
            }
            .onChange(of: activeGroupID) { newGroupID in
                UserDefaults.standard.set(Int(newGroupID ?? 0), forKey: "pureread.bookshelfActiveGroupID")
            }
            .onChange(of: container.bookGroups) { groups in
                if let current = activeGroupID, !groups.contains(where: { $0.id == current }) {
                    activeGroupID = nil
                }
            }
            .onChange(of: layoutRaw) { newVal in
                if let style = LayoutStyle(rawValue: newVal) {
                    isGrid = style.isGrid
                }
            }
    }

    @ViewBuilder
    private var bookshelfHeaderAndFiltersSection: some View {
        VStack(alignment: .leading, spacing: 0) {
                PureReadPageHeader(title: isSelecting ? "已选 \(selectedURLs.count) 本" : "书架") {
                    if isSelecting {
                        Button("完成") {
                            isSelecting = false
                            selectedURLs.removeAll()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                    } else {
                        if container.isCheckingUpdates {
                            HStack(spacing: 5) {
                                ProgressView()
                                    .controlSize(.small)
                                if container.updateCheckProgress.total > 0 {
                                    Text("\(container.updateCheckProgress.done)/\(container.updateCheckProgress.total)")
                                        .font(.caption2.monospacedDigit().weight(.medium))
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(ReadingTheme.flatCard, in: Capsule())
                            .padding(.trailing, 2)
                        }

                        Button {
                            withAnimation(PRMotion.snappy) {
                                showSearchBar.toggle()
                                if showSearchBar {
                                    shelfSearchFocused = true
                                } else {
                                    query = ""
                                    shelfSearchFocused = false
                                }
                            }
                        } label: {
                            PureReadToolbarIcon(systemName: showSearchBar ? "xmark" : "magnifyingglass")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showSearchBar ? "关闭搜索" : "搜书架")

                        bookshelfHeaderMenu
                    }
                }

                if showSearchBar && !isSelecting {
                    searchBar
                }

                if showTodayReadingBar && !isSelecting && query.isEmpty,
                   let today = todayStatsSummary {
                    todayReadingStripBar(minutes: today.minutes, streakDays: today.streakDays)
                }

                if !container.books.isEmpty {
                    if activeGroupID == nil && filter == .all && query.isEmpty && !isSelecting,
                       let recent = filteredBooks.lazy.filter({ $0.lastReadAt != nil }).max(by: {
                           ($0.lastReadAt ?? .distantPast) < ($1.lastReadAt ?? .distantPast)
                       }) {
                        continueReadingHeroCard(recent)
                    }
                    if !container.bookGroups.isEmpty {
                        customGroupTabsBar
                    }
                    filterChipsBar
                    sectionSummaryRow
                }
            }
    }

    @ViewBuilder
    private var bookshelfBodySection: some View {
        if container.books.isEmpty {
            emptyState.padding(.top, 56)
        } else if filteredBooks.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "books.vertical")
                    .font(.title2)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Text("当前筛选下暂无书籍")
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 80)
        } else if layoutStyle.isGrid {
            gridContent
        } else {
            listContent
        }
    }

    @ViewBuilder
    private func attachBookshelfDialogs<Content: View>(to base: Content) -> some View {
        base
                .confirmationDialog("移出书架", isPresented: Binding(
                    get: { pendingDeleteBook != nil },
                    set: { if !$0 { pendingDeleteBook = nil } }
                ), titleVisibility: .visible) {
                    if let target = pendingDeleteBook {
                        Button("移入最近删除", role: .destructive) {
                            pendingDeleteBook = nil
                            Task {
                                await container.deleteBook(target)
                                Toast.show("已移入「最近删除」，30 天内可恢复")
                            }
                        }
                    }
                    Button("取消", role: .cancel) { pendingDeleteBook = nil }
                } message: {
                    if let target = pendingDeleteBook {
                        Text("《\(target.name)》将移入「最近删除」，30 天内可在书架右上角菜单中无损恢复。")
                    }
                }
                .confirmationDialog("批量移出书架", isPresented: $showBatchDeleteConfirm, titleVisibility: .visible) {
                    Button("移出所选 \(selectedURLs.count) 本书籍", role: .destructive) {
                        let targets = container.books.filter { selectedURLs.contains($0.bookUrl) }
                        Task {
                            await container.batchDeleteBooks(targets)
                            isSelecting = false
                            selectedURLs.removeAll()
                            Toast.show("已将 \(targets.count) 本书移入「最近删除」")
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("所选书籍将移入「最近删除」，30 天内可随时恢复，阅读进度与本地文件将保留。")
                }
    }

    @ViewBuilder
    private func attachBookshelfPrimarySheets<Content: View>(to base: Content) -> some View {
        base
                .sheet(isPresented: $showImporter) {
                    PureReadDocumentPicker(
                        contentTypes: PureReadDocumentPicker.allImportableTypes,
                        allowsMultipleSelection: true
                    ) { urls in
                        Task {
                            for url in urls {
                                await container.importLocalFile(at: url)
                            }
                        }
                    }
                }
                .sheet(isPresented: $showWiFiTransfer) {
                    ReadingNavigationStack {
                        PureReadWiFiTransferView()
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("完成") { showWiFiTransfer = false }
                                }
                            }
                    }
                }
                .sheet(isPresented: $showSourcesManager) {
                    ReadingNavigationStack {
                        PureReadSourcesView()
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("完成") { showSourcesManager = false }
                                }
                            }
                    }
                }
                .sheet(isPresented: $showGroupManager) {
                    PureReadBookGroupManagerSheet()
                        .environmentObject(container)
                }
    }

    @ViewBuilder
    private func attachBookshelfSecondarySheetsAndNavigation<Content: View>(to base: Content) -> some View {
        base
                .sheet(isPresented: $showPrivateShelf, onDismiss: {
                    if let next = pendingReaderBook {
                        pendingReaderBook = nil
                        activeBook = next
                    }
                }) {
                    PureReadPrivateBookshelfSheet { target in
                        pendingReaderBook = target
                        showPrivateShelf = false
                    }
                    .environmentObject(container)
                }
                .sheet(isPresented: $showRecentlyDeletedSheet) {
                    PureReadRecentlyDeletedBooksSheet()
                        .environmentObject(container)
                }
                .sheet(isPresented: $showChaseUpdatesSheet, onDismiss: {
                    if let next = pendingReaderBook {
                        pendingReaderBook = nil
                        activeBook = next
                    }
                }) {
                    PureReadChaseUpdatesSheet { target in
                        pendingReaderBook = target
                        showChaseUpdatesSheet = false
                    }
                    .environmentObject(container)
                }
                .sheet(isPresented: $showTodayStatsSheet) {
                    ReadingNavigationStack {
                        PureReadStatisticsView()
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("完成") { showTodayStatsSheet = false }
                                }
                            }
                    }
                }
                .sheet(isPresented: $showBatchGroupSheet) {
                    batchGroupPickerSheet
                }
                .sheet(item: $detailBook, onDismiss: {
                    if let next = pendingReaderBook {
                        pendingReaderBook = nil
                        activeBook = next
                    }
                }) { target in
                    ReadingNavigationStack {
                        PureReadBookDetailView(book: target) { openBook in
                            pendingReaderBook = openBook
                            detailBook = nil
                        }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { detailBook = nil }
                            }
                        }
                    }
                }
                .readingPushDestination(item: $activeBook) { book in
                    switch book.kind {
                    case .localPDF:
                        PureReadPDFReaderView(book: book, usesNavigationPush: true).environmentObject(container)
                    case .localComic:
                        PureReadComicReaderView(book: book, usesNavigationPush: true).environmentObject(container)
                    default:
                        PureReadReaderView(book: book, usesNavigationPush: true).environmentObject(container)
                    }
                }
                .alert("提示", isPresented: Binding(
                    get: { container.statusBanner != nil },
                    set: { if !$0 { container.statusBanner = nil } }
                )) {
                    Button("确定", role: .cancel) { container.statusBanner = nil }
                } message: {
                    Text(container.statusBanner ?? "")
                }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(ReadingTheme.secondaryInk)
            TextField("筛选书名、作者或标签", text: $query)
                .focused($shelfSearchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private var customGroupTabsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 24) {
                groupTabButton(title: "全部", isSelected: activeGroupID == nil) {
                    guard activeGroupID != nil else { return }
                    PRHaptics.selection()
                    activeGroupID = nil
                }
                ForEach(container.bookGroups) { group in
                    groupTabButton(title: group.name, isSelected: activeGroupID == group.id) {
                        guard activeGroupID != group.id else { return }
                        PRHaptics.selection()
                        activeGroupID = group.id
                    }
                }
            }
            .padding(.horizontal, 20)
            .animation(PRMotion.adaptive(PRMotion.snappy, reduceMotion: reduceMotion), value: activeGroupID)
        }
        .padding(.bottom, 12)
    }

    private func groupTabButton(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                Color.clear.frame(height: 2)
                    .overlay {
                        if isSelected {
                            if reduceMotion {
                                Capsule().fill(ReadingTheme.accent)
                            } else {
                                Capsule().fill(ReadingTheme.accent)
                                    .matchedGeometryEffect(id: "underline", in: groupSelection)
                                    .transition(.identity)
                            }
                        }
                    }
            }
            .frame(minHeight: 36)
        }
        .buttonStyle(PureReadPressStyle(preparesHaptics: true))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var filterChipsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases) { item in
                    let selected = activeGroupID == nil && filter == item
                    let num = count(for: item)
                    if item == .all || item == .reading || item == .local || item == .finished || num > 0 {
                        Button {
                            guard !selected else { return }
                            PRHaptics.selection()
                            activeGroupID = nil
                            filter = item
                        } label: {
                            HStack(spacing: 4) {
                                Text(item.rawValue)
                                if num > 0 {
                                    Text("\(num)")
                                        .font(.caption2.monospacedDigit())
                                        .opacity(selected ? 0.85 : 0.65)
                                }
                            }
                            .font(.caption.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.ink)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 32)
                            .background {
                                Capsule().fill(ReadingTheme.flatCard)
                                if selected {
                                    if reduceMotion {
                                        Capsule().fill(ReadingTheme.accentFill)
                                    } else {
                                        Capsule().fill(ReadingTheme.accentFill)
                                            .matchedGeometryEffect(id: "capsule", in: filterSelection)
                                            .transition(.identity)
                                    }
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PureReadPressStyle(preparesHaptics: true))
                        .accessibilityLabel(item.rawValue)
                        .accessibilityValue("\(num) 本")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 6)
            .animation(PRMotion.adaptive(PRMotion.snappy, reduceMotion: reduceMotion), value: filter)
            .animation(PRMotion.adaptive(PRMotion.snappy, reduceMotion: reduceMotion), value: activeGroupID == nil)
        }
    }

    private func continueReadingHeroCard(_ book: PureReadBook) -> some View {
        Button {
            handleTap(book)
        } label: {
            HStack(spacing: 18) {
                PureReadBookCoverView(
                    title: book.name,
                    author: book.author,
                    coverURL: book.customCoverUrl ?? book.coverUrl,
                    cornerRadius: 5
                )
                .frame(width: 78, height: 111)
                .shadow(color: .black.opacity(0.22), radius: 10, x: 1, y: 5)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 7) {
                    Label("继续阅读", systemImage: "bookmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                    Text(book.name)
                        .font(.system(.title2, design: .serif).weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                        .lineLimit(2)
                    if let subtitle = book.currentChapterTitle ?? (book.author.isEmpty ? nil : book.author) {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)
                    }
                    HStack(spacing: 10) {
                        progressBar(for: book)
                            .accessibilityHidden(true)
                        Text(progressPositionLabel(for: book))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    .padding(.top, 3)
                }
                Image(systemName: "arrow.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ReadingTheme.accent)
                    .accessibilityHidden(true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.accentSoft, in: RoundedRectangle(cornerRadius: 20))
            .multilineTextAlignment(.leading)
        }
        .buttonStyle(PureReadPressStyle(scale: 0.988))
        .contextMenu { bookContextMenu(for: book) }
        .padding(.horizontal, 20)
        .padding(.bottom, 22)
    }

    private func refreshTodayStatsSummary() async {
        let snap = await container.statsStore.snapshot()
        todayStatsSummary = (snap.todaySeconds / 60, snap.currentStreakDays)
    }

    private func todayReadingStripBar(minutes: Int, streakDays: Int) -> some View {
        let goal = max(1, dailyGoalMinutes)
        let ratio = min(1.0, Double(minutes) / Double(goal))
        return Button {
            PRHaptics.selection()
            showTodayStatsSheet = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: ratio >= 1 ? "checkmark.seal.fill" : "clock")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ratio >= 1 ? ReadingTheme.statusHealthy : ReadingTheme.accent)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("今日已读 \(minutes) / \(goal) 分钟")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(ReadingTheme.ink)
                        if streakDays > 0 {
                            Text("· 连续 \(streakDays) 天")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                        Spacer(minLength: 4)
                        Text("\(Int((ratio * 100).rounded()))%")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(ratio >= 1 ? ReadingTheme.statusHealthy : ReadingTheme.secondaryInk)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(ReadingTheme.separator.opacity(0.45))
                            Capsule()
                                .fill(ratio >= 1 ? ReadingTheme.statusHealthy : ReadingTheme.accent)
                                .frame(width: max(4, g.size.width * ratio))
                        }
                    }
                    .frame(height: 4)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, PRSpacing.page)
            .padding(.bottom, PRSpacing.sm)
        }
        .buttonStyle(PureReadPressStyle(scale: 0.99))
    }

    private var sectionSummaryRow: some View {
        let updatedCount = container.books.filter { !$0.isLocal && $0.unreadUpdateCount > 0 }.count
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(activeSectionTitle)
                        .font(.system(.title3, design: .serif).weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                        .accessibilityAddTraits(.isHeader)
                    if updatedCount > 0 {
                        Button {
                            PRHaptics.selection()
                            showChaseUpdatesSheet = true
                        } label: {
                            HStack(spacing: 3) {
                                Circle()
                                    .fill(ReadingTheme.coral)
                                    .frame(width: 6, height: 6)
                                Text("\(updatedCount) 本更新")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.coral)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(ReadingTheme.coral.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text("\(filteredBooks.count) 本 · \(sortMode.rawValue)")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
            Spacer()
            HStack(spacing: 4) {
                Button {
                    withAnimation(PRMotion.snappy) {
                        layoutRaw = layoutStyle == .grid3 ? LayoutStyle.grid4.rawValue : LayoutStyle.grid3.rawValue
                        isGrid = true
                    }
                } label: {
                    Image(systemName: layoutStyle.isGrid ? "square.grid.2x2.fill" : "square.grid.2x2")
                        .font(.system(size: 18))
                        .foregroundStyle(layoutStyle.isGrid ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("网格布局")

                Button {
                    withAnimation(PRMotion.snappy) {
                        layoutRaw = layoutStyle == .list ? LayoutStyle.compactList.rawValue : LayoutStyle.list.rawValue
                        isGrid = false
                    }
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 18, weight: layoutStyle.isGrid ? .regular : .semibold))
                        .foregroundStyle(layoutStyle.isGrid ? ReadingTheme.secondaryInk : ReadingTheme.ink)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("列表布局")
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image("BrandIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 80, height: 80)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(ReadingTheme.separator, lineWidth: 0.8)
                }
            Text("书架还没有书")
                .font(.system(.title2, design: .serif).weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
            Text("导入一本书开始阅读，或添加书源在线找书。")
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)

            HStack(spacing: 10) {
                Button {
                    showImporter = true
                } label: {
                    Label("导入本地 / ZIP", systemImage: "doc.badge.plus")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
                .readingProminentButtonStyle()

                Button {
                    showSourcesManager = true
                } label: {
                    Label("管理书源", systemImage: "globe")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
                .readingSecondaryButtonStyle()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var listContent: some View {
        let compact = layoutStyle == .compactList
        return LazyVStack(spacing: 0) {
            ForEach(Array(filteredBooks.enumerated()), id: \.element.id) { idx, book in
                Button {
                    handleTap(book)
                } label: {
                    HStack(spacing: compact ? 12 : 14) {
                        if isSelecting {
                            selectionMark(for: book)
                        }
                        PureReadBookCoverView(
                            title: book.name,
                            author: book.author,
                            coverURL: book.customCoverUrl ?? book.coverUrl,
                            cornerRadius: 4,
                            showsTitleOverlay: !compact
                        )
                        .frame(width: compact ? 40 : 52, height: compact ? 56 : 74)
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: compact ? 3 : 5) {
                            HStack(spacing: 6) {
                                if book.isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption2)
                                        .foregroundStyle(ReadingTheme.coral)
                                }
                                Text(book.name)
                                    .font(compact ? .subheadline.weight(.semibold) : .body.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.ink)
                                    .lineLimit(1)
                                if book.unreadUpdateCount > 0 {
                                    Text("更新 \(book.unreadUpdateCount)")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(ReadingTheme.coral, in: Capsule())
                                }
                            }
                            Text(book.author.isEmpty ? (book.originName.isEmpty ? "本地书籍" : book.originName) : book.author)
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                            Text(chapterProgressLabel(for: book))
                                .font(.caption2)
                                .foregroundStyle(ReadingTheme.tertiaryInk)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if book.kind.isLocal {
                            Text("本地")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(ReadingTheme.flatCard, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, compact ? 10 : 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PureReadPressStyle(scale: 0.986, preparesHaptics: isSelecting))
                .accessibilityAddTraits(isSelecting && selectedURLs.contains(book.bookUrl) ? .isSelected : [])
                .contextMenu {
                    if !isSelecting { bookContextMenu(for: book) }
                }

                if idx < filteredBooks.count - 1 {
                    Rectangle()
                        .fill(ReadingTheme.separator)
                        .frame(height: 0.5)
                        .padding(.leading, compact ? 72 : 86)
                        .padding(.trailing, 20)
                }
            }
        }
    }

    private var gridContent: some View {
        let isCompact4 = layoutStyle == .grid4
        let cols: [GridItem] = {
            if isCompact4 {
                return Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 4)
            }
            if horizontalSizeClass == .regular {
                return [GridItem(.adaptive(minimum: 128, maximum: 156), spacing: 20, alignment: .top)]
            }
            return Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: 3)
        }()
        return LazyVGrid(columns: cols, spacing: isCompact4 ? 18 : 24) {
            ForEach(filteredBooks) { book in
                Button {
                    handleTap(book)
                } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        ZStack(alignment: .topTrailing) {
                            PureReadBookCoverView(
                                title: book.name,
                                author: book.author,
                                coverURL: book.customCoverUrl ?? book.coverUrl,
                                cornerRadius: 4
                            )
                            .aspectRatio(0.74, contentMode: .fit)
                            .frame(maxWidth: .infinity)
                            .prCoverDepth()
                            .accessibilityHidden(true)

                            if isSelecting {
                                selectionMark(for: book)
                                    .background(Circle().fill(ReadingTheme.surface))
                                    .padding(6)
                            } else if book.unreadUpdateCount > 0 {
                                Text("+\(book.unreadUpdateCount)")
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(ReadingTheme.coral, in: Capsule())
                                    .padding(5)
                            } else if book.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.white)
                                    .padding(4)
                                    .background(Color.black.opacity(0.6), in: Circle())
                                    .padding(5)
                            }
                        }

                        Spacer().frame(height: isCompact4 ? 7 : 9)

                        gridBookTitle(book.name, isCompact4: isCompact4)

                        Spacer().frame(height: 2)

                        Text(book.author.isEmpty ? (book.originName.isEmpty ? "本地书籍" : book.originName) : book.author)
                            .font(.system(size: isCompact4 ? 10 : 11))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)

                        Spacer().frame(height: isCompact4 ? 7 : 9)

                        progressBar(for: book)

                        Spacer().frame(height: 6)

                        Text(progressPositionLabel(for: book))
                            .font(.system(size: isCompact4 ? 10 : 10.5).monospacedDigit())
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .buttonStyle(PureReadPressStyle(scale: 0.986, preparesHaptics: isSelecting))
                .accessibilityAddTraits(isSelecting && selectedURLs.contains(book.bookUrl) ? .isSelected : [])
                .contextMenu {
                    if !isSelecting { bookContextMenu(for: book) }
                }
            }
        }
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private func gridBookTitle(_ title: String, isCompact4: Bool) -> some View {
        let styled = Text(title)
            .font(.system(size: isCompact4 ? 11.5 : 13, weight: .semibold))
            .foregroundStyle(ReadingTheme.ink)
            .multilineTextAlignment(.leading)
        if #available(iOS 16.0, *) {
            styled
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        } else {
            styled
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: isCompact4 ? 28 : 32, alignment: .topLeading)
        }
    }

    private func selectionMark(for book: PureReadBook) -> some View {
        let selected = selectedURLs.contains(book.bookUrl)
        return ZStack {
            Image(systemName: "circle").opacity(selected ? 0 : 1)
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.72).combined(with: .opacity))
            }
        }
        .font(.title3)
        .foregroundStyle(ReadingTheme.accent)
        .animation(PRMotion.adaptive(PRMotion.expressive, reduceMotion: reduceMotion), value: selected)
        .accessibilityHidden(true)
    }

    private var batchActionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                Button("全选") {
                    let visibleURLs = Set(filteredBooks.map(\.bookUrl))
                    guard selectedURLs != visibleURLs else { return }
                    PRHaptics.selection()
                    selectedURLs = visibleURLs
                }
                .buttonStyle(PureReadPressStyle(preparesHaptics: true))
                .font(.subheadline)

                Button {
                    let targets = container.books.filter { selectedURLs.contains($0.bookUrl) }
                    Task {
                        await container.batchTogglePin(targets)
                        isSelecting = false
                        selectedURLs.removeAll()
                    }
                } label: {
                    Label("置顶", systemImage: "pin").font(.subheadline)
                }
                .disabled(selectedURLs.isEmpty)

                Button {
                    showBatchGroupSheet = true
                } label: {
                    Label("移至分组", systemImage: "folder").font(.subheadline)
                }
                .disabled(selectedURLs.isEmpty)

                Button {
                    let targets = container.books.filter { selectedURLs.contains($0.bookUrl) }
                    Task {
                        await container.batchSetBookStatus(targets, status: .finished)
                        Toast.show("已标记 \(targets.count) 本为已读完")
                        isSelecting = false
                        selectedURLs.removeAll()
                    }
                } label: {
                    Label("标记读完", systemImage: "checkmark.seal").font(.subheadline)
                }
                .disabled(selectedURLs.isEmpty)

                Button {
                    let targets = container.books.filter { selectedURLs.contains($0.bookUrl) && !$0.isLocal }
                    Task {
                        for b in targets {
                            if let chs = try? await container.libraryStore.loadChapters(bookUrl: b.bookUrl), !chs.isEmpty {
                                await container.startBookDownload(book: b, chapters: chs, scope: .wholeBook)
                            }
                        }
                        Toast.show("已加入批量下载队列")
                        isSelecting = false
                        selectedURLs.removeAll()
                    }
                } label: {
                    Label("下载", systemImage: "arrow.down.circle").font(.subheadline)
                }
                .disabled(selectedURLs.isEmpty)

                Button(role: .destructive) {
                    showBatchDeleteConfirm = true
                } label: {
                    Label("删除", systemImage: "trash").font(.subheadline)
                }
                .disabled(selectedURLs.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
        }
    }

    private var batchGroupPickerSheet: some View {
        ReadingNavigationStack {
            List {
                Button("移出所有自定义分组") {
                    let targets = container.books.filter { selectedURLs.contains($0.bookUrl) }
                    Task {
                        await container.batchAssignBookGroup(targets, addGroupBit: nil)
                        showBatchGroupSheet = false
                        isSelecting = false
                        selectedURLs.removeAll()
                        Toast.show("已更新书籍分组")
                    }
                }
                ForEach(container.bookGroups) { group in
                    Button {
                        let targets = container.books.filter { selectedURLs.contains($0.bookUrl) }
                        Task {
                            await container.batchAssignBookGroup(targets, addGroupBit: group.id)
                            showBatchGroupSheet = false
                            isSelecting = false
                            selectedURLs.removeAll()
                            Toast.show("已加入分组「\(group.name)」")
                        }
                    } label: {
                        Label(group.name, systemImage: "folder")
                    }
                }
                if container.bookGroups.isEmpty {
                    Text("尚未创建自定义分组，请先前往「书架分组管理」新建分组。")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
            .navigationTitle("选择目标分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showBatchGroupSheet = false }
                }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.45)
    }

    private func handleTap(_ book: PureReadBook) {
        if isSelecting {
            PRHaptics.selection()
            if selectedURLs.contains(book.bookUrl) {
                selectedURLs.remove(book.bookUrl)
            } else {
                selectedURLs.insert(book.bookUrl)
            }
        } else {
            if book.unreadUpdateCount > 0 {
                var cleared = book
                cleared.unreadUpdateCount = 0
                Task { await container.upsertBook(cleared) }
            }
            activeBook = book
        }
    }

    @ViewBuilder
    private func bookContextMenu(for book: PureReadBook) -> some View {
        Button {
            detailBook = book
        } label: {
            Label("书籍详情", systemImage: "info.circle")
        }
        if !book.isLocal {
            Button {
                Task {
                    let count = await container.checkBookUpdates(for: [book])
                    Toast.show(count > 0 ? "《\(book.name)》已更新最新章节" : "《\(book.name)》暂无新章节")
                }
            } label: {
                Label("刷新目录", systemImage: "arrow.clockwise")
            }
        }
        Button {
            Task { await container.togglePin(book) }
        } label: {
            Label(book.isPinned ? "取消置顶" : "置顶", systemImage: book.isPinned ? "pin.slash" : "pin")
        }
        Menu("阅读状态") {
            Button("在读") { Task { await container.setBookStatus(book, status: .reading) } }
            Button("想读") { Task { await container.setBookStatus(book, status: .unread) } }
            Button("已读完") { Task { await container.setBookStatus(book, status: .finished) } }
            Button("搁置") { Task { await container.setBookStatus(book, status: .onHold) } }
        }
        if !container.bookGroups.isEmpty {
            Menu("分配分组") {
                ForEach(container.bookGroups) { group in
                    let inGroup = (book.groupMask & group.id) != 0
                    Button {
                        let nextMask = inGroup ? (book.groupMask & ~group.id) : (book.groupMask | group.id)
                        Task { await container.assignBookGroup(book, groupMask: nextMask) }
                    } label: {
                        Label(group.name, systemImage: inGroup ? "checkmark" : "folder")
                    }
                }
            }
        }
        Button {
            Task {
                await container.togglePrivate(book)
                Toast.show("已移入私密书架")
            }
        } label: {
            Label("移入私密书架", systemImage: "lock.shield")
        }
        Divider()
        Button(role: .destructive) {
            pendingDeleteBook = book
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    private func authenticateAndOpenPrivateShelf() async {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            let passed = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "验证身份以访问私密书架")) ?? false
            if passed {
                showPrivateShelf = true
            }
        } else {
            showPrivateShelf = true
        }
    }

    private func progressBar(for book: PureReadBook) -> some View {
        let isUnreadFresh = book.lastReadAt == nil && book.currentChapterIndex == 0 && book.status != .finished
        let ratio: Double = (isUnreadFresh || book.totalChapters <= 0)
            ? 0
            : min(1, max(0, Double(book.currentChapterIndex + 1) / Double(book.totalChapters)))
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(ReadingTheme.separator.opacity(0.65))
                Capsule().fill(ReadingTheme.accent)
                    .frame(width: geo.size.width * ratio)
            }
        }
        .frame(height: 3)
    }

    private func progressPositionLabel(for book: PureReadBook) -> String {
        if book.status == .finished { return "已读完" }
        if book.lastReadAt == nil && book.currentChapterIndex == 0 { return "尚未阅读" }
        if book.totalChapters <= 0 { return "在读" }
        let index = min(book.totalChapters, max(1, book.currentChapterIndex + 1))
        let unit = book.kind == .localPDF || book.kind == .localComic ? "页" : "章"
        return "第 \(index) / \(book.totalChapters) \(unit)"
    }

    private func chapterProgressLabel(for book: PureReadBook) -> String {
        if book.lastReadAt == nil && book.currentChapterIndex == 0 && book.status != .finished {
            return "尚未阅读"
        }
        if let title = book.currentChapterTitle, !title.isEmpty {
            return title
        }
        if book.totalChapters > 0 {
            return "第 \(book.currentChapterIndex + 1) / \(book.totalChapters) 章"
        }
        return "尚未阅读"
    }
}

// MARK: - 自定义书架分组管理

struct PureReadBookGroupManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var newGroupName = ""
    @State private var renamingGroup: PureReadBookGroup? = nil
    @State private var renameText = ""

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("新建自定义分组") {
                    HStack {
                        TextField("例如：历史架空 / 科幻经典", text: $newGroupName)
                        Button("添加") {
                            let clean = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty else { return }
                            let usedBits = Set(container.bookGroups.map(\.id))
                            var bit: Int64 = 1
                            while usedBits.contains(bit) && bit < (Int64(1) << 50) { bit <<= 1 }
                            let group = PureReadBookGroup(
                                id: bit,
                                name: clean,
                                sortOrder: container.bookGroups.count
                            )
                            container.saveBookGroup(group)
                            newGroupName = ""
                            Toast.show("已新建分组「\(clean)」")
                        }
                        .disabled(newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section {
                    if container.bookGroups.isEmpty {
                        Text("暂无自定义分组")
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    } else {
                        ForEach(container.bookGroups) { group in
                            let count = container.books.filter { ($0.groupMask & group.id) != 0 }.count
                            HStack {
                                Label(group.name, systemImage: "folder")
                                Spacer()
                                Text("\(count) 本")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                renamingGroup = group
                                renameText = group.name
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    container.deleteBookGroup(id: group.id)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                Button {
                                    renamingGroup = group
                                    renameText = group.name
                                } label: {
                                    Label("重命名", systemImage: "pencil")
                                }
                                .tint(ReadingTheme.accent)
                            }
                        }
                        .onMove { offsets, toOffset in
                            container.moveBookGroups(fromOffsets: offsets, toOffset: toOffset)
                        }
                    }
                } header: {
                    Text("已有分组（\(container.bookGroups.count)，点击可重命名，编辑模式可排序）")
                }
            }
            .navigationTitle("书架分组管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !container.bookGroups.isEmpty {
                        EditButton()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("重命名分组", isPresented: Binding(
                get: { renamingGroup != nil },
                set: { if !$0 { renamingGroup = nil } }
            )) {
                TextField("分组名称", text: $renameText)
                Button("取消", role: .cancel) { renamingGroup = nil }
                Button("保存") {
                    if let target = renamingGroup,
                       container.renameBookGroup(id: target.id, newName: renameText) {
                        Toast.show("已重命名分组")
                    }
                    renamingGroup = nil
                }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.62)
    }
}

// MARK: - 私密书架

struct PureReadPrivateBookshelfSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer
    let onOpenBook: (PureReadBook) -> Void
    @State private var pendingDeleteBook: PureReadBook? = nil

    var body: some View {
        ReadingNavigationStack {
            Group {
                if container.privateBooks.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "lock.shield")
                            .font(.largeTitle)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Text("私密书架暂无书籍")
                            .font(.subheadline.weight(.medium))
                        Text("长按书架中的任意书籍并选择「移入私密书架」即可隐藏收纳。")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(container.privateBooks) { book in
                            Button {
                                onOpenBook(book)
                            } label: {
                                HStack(spacing: 12) {
                                    PureReadBookCoverView(
                                        title: book.name,
                                        author: book.author,
                                        coverURL: book.resolvedCoverUrl,
                                        cornerRadius: 4
                                    )
                                    .frame(width: 40, height: 56)
                                    .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(book.name).font(.subheadline.weight(.semibold))
                                        Text(book.author.isEmpty ? "未知作者" : book.author)
                                            .font(.caption)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                    }
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .leading) {
                                Button {
                                    Task {
                                        await container.togglePrivate(book)
                                        Toast.show("已移回普通书架")
                                    }
                                } label: {
                                    Label("移回书架", systemImage: "arrow.uturn.left")
                                }
                                .tint(.blue)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    pendingDeleteBook = book
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("私密书架")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog("移出私密书架", isPresented: Binding(
                get: { pendingDeleteBook != nil },
                set: { if !$0 { pendingDeleteBook = nil } }
            ), titleVisibility: .visible) {
                if let target = pendingDeleteBook {
                    Button("移入最近删除", role: .destructive) {
                        pendingDeleteBook = nil
                        Task {
                            await container.deleteBook(target)
                            Toast.show("已移入「最近删除」，30 天内可恢复")
                        }
                    }
                }
                Button("取消", role: .cancel) { pendingDeleteBook = nil }
            }
        }
    }
}

// MARK: - 最近删除回收站

struct PureReadRecentlyDeletedBooksSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var pendingPermanentDelete: PureReadDeletedBookRecord? = nil
    @State private var showEmptyConfirm = false
    @State private var isPrivateUnlocked = false

    private var publicRecords: [PureReadDeletedBookRecord] {
        container.recentlyDeletedBooks.filter { !$0.book.isPrivate }
    }

    private var privateRecords: [PureReadDeletedBookRecord] {
        container.recentlyDeletedBooks.filter { $0.book.isPrivate }
    }

    private var visibleRecords: [PureReadDeletedBookRecord] {
        isPrivateUnlocked ? container.recentlyDeletedBooks : publicRecords
    }

    var body: some View {
        ReadingNavigationStack {
            Group {
                if visibleRecords.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "trash")
                            .font(.largeTitle)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Text("最近删除为空")
                            .font(.subheadline.weight(.medium))
                        Text("从书架移除的书籍会在此保留 \(PureReadDeletedBookRecord.retentionDays) 天，期间可无损恢复阅读进度、书签与本地文件。")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        if !isPrivateUnlocked && !privateRecords.isEmpty {
                            Button {
                                Task { await authenticatePrivateTrash() }
                            } label: {
                                Label("验证身份查看私密已删书籍", systemImage: "lock.shield")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .tint(ReadingTheme.accent)
                            .padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            ForEach(visibleRecords) { record in
                                deletedBookRow(record)
                            }
                        } footer: {
                            Text("书籍将在移入「最近删除」满 \(PureReadDeletedBookRecord.retentionDays) 天后自动彻底清理。")
                        }
                        if !isPrivateUnlocked && !privateRecords.isEmpty {
                            Section {
                                Button {
                                    Task { await authenticatePrivateTrash() }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "lock.shield")
                                            .foregroundStyle(ReadingTheme.accent)
                                        Text("验证身份查看私密已删书籍")
                                            .font(.subheadline)
                                            .foregroundStyle(ReadingTheme.ink)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(ReadingTheme.secondaryInk)
                                    }
                                }
                            } footer: {
                                Text("私密书架已删除书籍默认隐藏，需通过面容 ID / 密码验证后方可查看与恢复。")
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .prFormBackground()
                }
            }
            .navigationTitle("最近删除")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if !visibleRecords.isEmpty {
                        Menu {
                            Button {
                                Task {
                                    let restored = await container.restoreAllDeletedBooks(includePrivate: isPrivateUnlocked)
                                    Toast.show("已恢复 \(restored) 本书籍")
                                }
                            } label: {
                                Label("全部恢复到书架", systemImage: "arrow.uturn.left")
                            }
                            Button(role: .destructive) {
                                showEmptyConfirm = true
                            } label: {
                                Label("清空最近删除", systemImage: "trash.slash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .confirmationDialog("彻底删除书籍", isPresented: Binding(
                get: { pendingPermanentDelete != nil },
                set: { if !$0 { pendingPermanentDelete = nil } }
            ), titleVisibility: .visible) {
                if let target = pendingPermanentDelete {
                    Button("彻底删除《\(target.book.name)》", role: .destructive) {
                        pendingPermanentDelete = nil
                        Task {
                            await container.permanentlyDeleteFromTrash(target)
                            Toast.show("已彻底删除《\(target.book.name)》")
                        }
                    }
                }
                Button("取消", role: .cancel) { pendingPermanentDelete = nil }
            } message: {
                Text("彻底删除后将同时移除该书的离线下载、本地文件与伴读数据，且不可恢复。")
            }
            .confirmationDialog("清空最近删除", isPresented: $showEmptyConfirm, titleVisibility: .visible) {
                Button("彻底删除全部 \(visibleRecords.count) 本书", role: .destructive) {
                    Task {
                        await container.emptyRecentlyDeletedBooks(includePrivate: isPrivateUnlocked)
                        Toast.show("已清空最近删除")
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将彻底清除当前列表中的全部书籍及其离线缓存与本地文件，此操作不可恢复。")
            }
        }
    }

    private func authenticatePrivateTrash() async {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            let passed = (try? await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "验证身份以查看和恢复私密书架已删除书籍"
            )) ?? false
            if passed {
                isPrivateUnlocked = true
            }
        } else {
            isPrivateUnlocked = true
        }
    }

    private func deletedBookRow(_ record: PureReadDeletedBookRecord) -> some View {
        let remaining = record.remainingDays()
        let progressText: String = {
            if record.book.totalChapters > 0 {
                return "第 \(record.book.currentChapterIndex + 1)/\(record.book.totalChapters) 章"
            }
            return record.book.kind.isLocal ? "本地书籍" : "在线书源"
        }()

        return HStack(spacing: 12) {
            PureReadBookCoverView(
                title: record.book.name,
                author: record.book.author,
                coverURL: record.book.resolvedCoverUrl,
                cornerRadius: 4
            )
            .frame(width: 40, height: 56)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(record.book.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                        .lineLimit(1)
                    if record.book.isPrivate {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                }
                Text("\(record.book.author.isEmpty ? "未知作者" : record.book.author) · \(progressText)")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
                Text(remaining > 0 ? "还剩 \(remaining) 天自动清理" : "即将自动清理")
                    .font(.caption2)
                    .foregroundStyle(ReadingTheme.tertiaryInk)
            }

            Spacer(minLength: 8)

            Button("恢复") {
                PRHaptics.selection()
                Task {
                    if await container.restoreDeletedBook(record) {
                        Toast.show("已恢复《\(record.book.name)》")
                    }
                }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .tint(ReadingTheme.accent)
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .leading) {
            Button {
                Task {
                    if await container.restoreDeletedBook(record) {
                        Toast.show("已恢复《\(record.book.name)》")
                    }
                }
            } label: {
                Label("恢复", systemImage: "arrow.uturn.left")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                pendingPermanentDelete = record
            } label: {
                Label("彻底删除", systemImage: "trash")
            }
        }
    }
}

// MARK: - 追更与更新聚合视图

struct PureReadChaseUpdatesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer
    let onOpenBook: (PureReadBook) -> Void
    @State private var isBatchDownloading = false

    private var onlineBooks: [PureReadBook] {
        container.books
            .filter { !$0.isLocal }
            .sorted { lhs, rhs in
                if (lhs.unreadUpdateCount > 0) != (rhs.unreadUpdateCount > 0) {
                    return lhs.unreadUpdateCount > 0
                }
                let lt = lhs.latestCheckedAt ?? lhs.lastReadAt ?? lhs.addedAt
                let rt = rhs.latestCheckedAt ?? rhs.lastReadAt ?? rhs.addedAt
                return lt > rt
            }
    }

    private var updatedBooks: [PureReadBook] {
        onlineBooks.filter { $0.unreadUpdateCount > 0 }
    }

    private var upToDateBooks: [PureReadBook] {
        onlineBooks.filter { $0.unreadUpdateCount == 0 }
    }

    var body: some View {
        ReadingNavigationStack {
            Group {
                if onlineBooks.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "bell.slash")
                            .font(.largeTitle)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Text("暂无在线追更书籍")
                            .font(.subheadline.weight(.medium))
                        Text("从书源添加连载小说到书架后，可在此集中查看章节更新并一键缓存新章节。")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            Toggle("后台静默追更提醒通知", isOn: Binding(
                                get: { UserDefaults.standard.bool(forKey: "pureread.notifyBookUpdates") },
                                set: { enabled in
                                    UserDefaults.standard.set(enabled, forKey: "pureread.notifyBookUpdates")
                                    if enabled {
                                        Task {
                                            let granted = await container.requestUpdateNotificationAuthorization()
                                            if !granted {
                                                UserDefaults.standard.set(false, forKey: "pureread.notifyBookUpdates")
                                                Toast.show("请在系统设置中开启通知权限", kind: .warning)
                                            } else {
                                                PureReadAppContainer.scheduleShelfRefreshBackgroundTask()
                                                Toast.show("已开启后台追更通知")
                                            }
                                        }
                                    }
                                }
                            ))
                            .tint(ReadingTheme.toggleTint)
                        }

                        if !updatedBooks.isEmpty {
                            Section {
                                ForEach(updatedBooks) { book in
                                    chaseRow(book, hasUpdate: true)
                                }
                            } header: {
                                HStack {
                                    Text("有新章节（\(updatedBooks.count) 本）")
                                    Spacer()
                                    Button {
                                        Task { await downloadAllUpdatedBooks() }
                                    } label: {
                                        Text(isBatchDownloading ? "下载中…" : "一键缓存全部新章")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .disabled(isBatchDownloading)
                                }
                            }
                        }

                        if !upToDateBooks.isEmpty {
                            Section("追更清单（\(upToDateBooks.count) 本已同步）") {
                                ForEach(upToDateBooks) { book in
                                    chaseRow(book, hasUpdate: false)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .prFormBackground()
                }
            }
            .navigationTitle("追更与更新")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task {
                            let count = await container.checkBookUpdates()
                            Toast.show(count > 0 ? "发现 \(count) 本书籍有新章节" : "追更目录已是最新")
                        }
                    } label: {
                        if container.isCheckingUpdates {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(container.isCheckingUpdates || onlineBooks.isEmpty)
                    .accessibilityLabel("检查追更更新")
                }
            }
        }
    }

    private func chaseRow(_ book: PureReadBook, hasUpdate: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                onOpenBook(book)
            } label: {
                HStack(spacing: 12) {
                    PureReadBookCoverView(
                        title: book.name,
                        author: book.author,
                        coverURL: book.resolvedCoverUrl,
                        cornerRadius: 4
                    )
                    .frame(width: 40, height: 56)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(book.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReadingTheme.ink)
                                .lineLimit(1)
                            if hasUpdate {
                                Text("+\(book.unreadUpdateCount) 章")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(ReadingTheme.coral, in: Capsule())
                            }
                        }
                        if let latest = book.latestChapterTitle, !latest.isEmpty {
                            Text("最新：\(latest)")
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                        }
                        Text(chaseTimeSubtitle(for: book))
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.tertiaryInk)
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if hasUpdate {
                Button {
                    Task { await downloadRecentChapters(for: book) }
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .font(.title3)
                        .foregroundStyle(ReadingTheme.accent)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("下载最新章节")
            }
        }
        .padding(.vertical, 2)
    }

    private func chaseTimeSubtitle(for book: PureReadBook) -> String {
        let progress = book.totalChapters > 0 ? "读至 \(book.currentChapterIndex + 1)/\(book.totalChapters) 章" : "连载中"
        guard let checked = book.latestCheckedAt else { return progress }
        let df = RelativeDateTimeFormatter()
        df.locale = Locale(identifier: "zh_Hans")
        df.unitsStyle = .short
        return "\(progress) · \(df.localizedString(for: checked, relativeTo: Date()))检查"
    }

    private func downloadRecentChapters(for book: PureReadBook) async {
        guard let chapters = try? await container.libraryStore.loadChapters(bookUrl: book.bookUrl),
              !chapters.isEmpty else {
            Toast.show("暂无可下载目录")
            return
        }
        let start = max(0, min(book.currentChapterIndex, chapters.count - 1))
        let count = max(book.unreadUpdateCount, chapters.count - start)
        await container.startBookDownload(
            book: book,
            chapters: chapters,
            scope: .fromChapter(startIndex: start, count: count)
        )
        Toast.show("已开始下载《\(book.name)》最新章节")
    }

    private func downloadAllUpdatedBooks() async {
        isBatchDownloading = true
        defer { isBatchDownloading = false }
        let targets = updatedBooks
        for book in targets {
            guard let chapters = try? await container.libraryStore.loadChapters(bookUrl: book.bookUrl),
                  !chapters.isEmpty else { continue }
            let start = max(0, min(book.currentChapterIndex, chapters.count - 1))
            let count = max(book.unreadUpdateCount, chapters.count - start)
            await container.startBookDownload(
                book: book,
                chapters: chapters,
                scope: .fromChapter(startIndex: start, count: count)
            )
        }
        Toast.show("已批量加入 \(targets.count) 本书最新章节下载队列")
    }
}
