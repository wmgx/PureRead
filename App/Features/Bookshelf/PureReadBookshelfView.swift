import SwiftUI
import UniformTypeIdentifiers
import PureReadModels

/// 书架主视图：与原版对齐的极简顶部 2 键、含「搜书架」的扁平筛选胶囊条、「全部书籍 N 本 + 网格/列表切换」子标题、出版级梯度真封面与「书名→作者→进度条→章节」清晰信息流。
struct PureReadBookshelfView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "全部"
        case reading = "在读"
        case local = "本地"
        case finished = "完结"
        var id: String { rawValue }
    }

    enum SortMode: String, CaseIterable, Identifiable {
        case recentRead = "最近阅读"
        case recentAdded = "最近添加"
        case title = "按书名"
        case author = "按作者"
        var id: String { rawValue }
    }

    @EnvironmentObject private var container: PureReadAppContainer
    @AppStorage("pureread.bookshelfGrid") private var isGrid = true
    @AppStorage("pureread.bookshelfSort") private var sortModeRaw = SortMode.recentRead.rawValue

    @State private var filter: Filter = .all
    @State private var query = ""
    @State private var showSearchBar = false
    @State private var isSelecting = false
    @State private var selectedURLs: Set<String> = []
    @State private var showImporter = false
    @State private var showWiFiTransfer = false
    @State private var showSourcesManager = false
    @State private var activeBook: PureReadBook?
    @State private var detailBook: PureReadBook?

    private var sortMode: SortMode {
        SortMode(rawValue: sortModeRaw) ?? .recentRead
    }

    private func count(for filter: Filter) -> Int {
        container.books.filter { matches($0, filter: filter) }.count
    }

    private func matches(_ book: PureReadBook, filter: Filter) -> Bool {
        switch filter {
        case .all: return true
        case .reading: return book.status == .reading
        case .local: return book.kind.isLocal
        case .finished: return book.status == .finished
        }
    }

    private var filteredBooks: [PureReadBook] {
        let base = container.books.filter { book in
            guard matches(book, filter: filter) else { return false }
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            return book.name.localizedCaseInsensitiveContains(q)
                || book.author.localizedCaseInsensitiveContains(q)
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
            }
        }
    }

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                PureReadPageHeader(title: isSelecting ? "已选 \(selectedURLs.count) 本" : "书架") {
                    if isSelecting {
                        Button("完成") {
                            isSelecting = false
                            selectedURLs.removeAll()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                    } else {
                        Button {
                            showImporter = true
                        } label: {
                            PureReadToolbarIcon(systemName: "plus")
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("bookshelf.importButton")

                        Menu {
                            Picker("排序方式", selection: $sortModeRaw) {
                                ForEach(SortMode.allCases) { mode in
                                    Text(mode.rawValue).tag(mode.rawValue)
                                }
                            }
                            Divider()
                            Button {
                                showImporter = true
                            } label: {
                                Label("导入本地书籍 / ZIP", systemImage: "doc.badge.plus")
                            }
                            if !container.books.isEmpty {
                                Button {
                                    isSelecting = true
                                    selectedURLs.removeAll()
                                } label: {
                                    Label("批量管理", systemImage: "checkmark.circle")
                                }
                            }
                            Divider()
                            Button {
                                showWiFiTransfer = true
                            } label: {
                                Label("Wi-Fi 局域网传书", systemImage: "wifi")
                            }
                            Button {
                                showSourcesManager = true
                            } label: {
                                Label("书源管理", systemImage: "globe")
                            }
                        } label: {
                            PureReadToolbarIcon(systemName: "ellipsis")
                        }
                        .buttonStyle(.plain)
                    }
                }

                if showSearchBar && !isSelecting {
                    searchBar
                }

                if !container.books.isEmpty {
                    filterChipsBar
                    sectionSummaryRow
                }

                Group {
                    if container.books.isEmpty {
                        emptyState
                    } else if filteredBooks.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "books.vertical")
                                .font(.title2)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                            Text("当前筛选下暂无书籍")
                                .font(.subheadline)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if isGrid {
                        gridContent
                    } else {
                        listContent
                    }
                }

                if isSelecting {
                    batchActionBar
                }
            }
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationBarHidden(true)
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
            .sheet(item: $detailBook) { target in
                ReadingNavigationStack {
                    PureReadBookDetailView(book: target) { openBook in
                        detailBook = nil
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            activeBook = openBook
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { detailBook = nil }
                        }
                    }
                }
            }
            .fullScreenCover(item: $activeBook) { book in
                switch book.kind {
                case .localPDF:
                    PureReadPDFReaderView(book: book).environmentObject(container)
                case .localComic:
                    PureReadComicReaderView(book: book).environmentObject(container)
                default:
                    PureReadReaderView(book: book).environmentObject(container)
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
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(ReadingTheme.secondaryInk)
            TextField("筛选书名或作者", text: $query)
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

    private var filterChipsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showSearchBar.toggle()
                        if !showSearchBar { query = "" }
                    }
                } label: {
                    Label("搜书架", systemImage: "magnifyingglass")
                        .font(.footnote.weight(showSearchBar ? .semibold : .regular))
                        .foregroundStyle(showSearchBar ? ReadingTheme.canvas : ReadingTheme.ink)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(showSearchBar ? ReadingTheme.accent : ReadingTheme.flatCard, in: Capsule())
                        .overlay {
                            if !showSearchBar {
                                Capsule().strokeBorder(ReadingTheme.separator.opacity(0.65), lineWidth: 0.5)
                            }
                        }
                }
                .buttonStyle(.plain)

                ForEach(Filter.allCases) { item in
                    let selected = filter == item
                    let num = count(for: item)
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { filter = item }
                    } label: {
                        HStack(spacing: 4) {
                            Text(item.rawValue)
                            if num > 0 {
                                Text("\(num)")
                                    .font(.caption.monospacedDigit())
                                    .opacity(selected ? 0.82 : 0.65)
                            }
                        }
                        .font(.footnote.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? ReadingTheme.canvas : ReadingTheme.ink)
                        .padding(.horizontal, 13)
                        .frame(height: 34)
                        .background(selected ? ReadingTheme.accent : ReadingTheme.flatCard, in: Capsule())
                        .overlay {
                            if !selected {
                                Capsule().strokeBorder(ReadingTheme.separator.opacity(0.65), lineWidth: 0.5)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 14)
        }
    }

    private var sectionSummaryRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(filter == .all ? "全部书籍" : "\(filter.rawValue)书籍")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(ReadingTheme.ink)
            Text("\(filteredBooks.count) 本")
                .font(.footnote)
                .foregroundStyle(ReadingTheme.secondaryInk)
            Spacer()
            HStack(spacing: 14) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { isGrid = true }
                } label: {
                    Image(systemName: isGrid ? "square.grid.2x2.fill" : "square.grid.2x2")
                        .font(.system(size: 16))
                        .foregroundStyle(isGrid ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { isGrid = false }
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 16, weight: isGrid ? .regular : .semibold))
                        .foregroundStyle(isGrid ? ReadingTheme.secondaryInk : ReadingTheme.ink)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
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
            Text("纯阅书架空空如也")
                .font(.title3.weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
            Text("支持导入 TXT / EPUB / PDF / DOCX / MOBI / 漫画或 ZIP 书籍与备份包，也可导入书源后在线找书阅读。")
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var listContent: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(filteredBooks.enumerated()), id: \.element.id) { idx, book in
                    Button {
                        handleTap(book)
                    } label: {
                        HStack(spacing: 14) {
                            if isSelecting {
                                Image(systemName: selectedURLs.contains(book.bookUrl) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(ReadingTheme.accent)
                            }
                            PureReadBookCoverView(
                                title: book.name,
                                author: book.author,
                                coverURL: book.customCoverUrl ?? book.coverUrl,
                                cornerRadius: 5
                            )
                            .frame(width: 50, height: 70)

                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    if book.isPinned {
                                        Image(systemName: "pin.fill")
                                            .font(.caption2)
                                            .foregroundStyle(ReadingTheme.coral)
                                    }
                                    Text(book.name)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(ReadingTheme.ink)
                                        .lineLimit(1)
                                }
                                Text(book.author.isEmpty ? (book.originName.isEmpty ? "本地书籍" : book.originName) : book.author)
                                    .font(.caption)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                    .lineLimit(1)
                                progressBar(for: book)
                                Text(chapterProgressLabel(for: book))
                                    .font(.caption2)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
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
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { bookContextMenu(for: book) }

                    if idx < filteredBooks.count - 1 {
                        Rectangle()
                            .fill(ReadingTheme.separator)
                            .frame(height: 0.5)
                            .padding(.leading, 84)
                            .padding(.trailing, 20)
                    }
                }
            }
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
            .padding(.bottom, container.audioController.hasActiveSession ? 96 : 24)
        }
        .refreshable {
            await container.reloadAll()
        }
    }

    private var gridContent: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 102, maximum: 132), spacing: 14)], spacing: 20) {
                ForEach(filteredBooks) { book in
                    Button {
                        handleTap(book)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            ZStack(alignment: .topTrailing) {
                                PureReadBookCoverView(
                                    title: book.name,
                                    author: book.author,
                                    coverURL: book.customCoverUrl ?? book.coverUrl,
                                    cornerRadius: 5
                                )
                                .aspectRatio(0.71, contentMode: .fit)

                                if isSelecting {
                                    Image(systemName: selectedURLs.contains(book.bookUrl) ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(ReadingTheme.accent)
                                        .background(Circle().fill(ReadingTheme.surface))
                                        .padding(6)
                                } else if book.isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.white)
                                        .padding(4)
                                        .background(Color.black.opacity(0.6), in: Circle())
                                        .padding(5)
                                }
                            }
                            Text(book.name)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(ReadingTheme.ink)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .padding(.top, 2)
                            Text(book.author.isEmpty ? (book.originName.isEmpty ? "本地书籍" : book.originName) : book.author)
                                .font(.system(size: 12))
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                            progressBar(for: book)
                                .padding(.top, 2)
                            Text(chapterProgressLabel(for: book))
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { bookContextMenu(for: book) }
                }
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
            .padding(.bottom, container.audioController.hasActiveSession ? 96 : 24)
        }
        .refreshable {
            await container.reloadAll()
        }
    }

    private var batchActionBar: some View {
        HStack(spacing: 16) {
            Button("全选") {
                selectedURLs = Set(filteredBooks.map(\.bookUrl))
            }
            .font(.subheadline)
            Spacer()
            Button {
                let targets = container.books.filter { selectedURLs.contains($0.bookUrl) }
                Task {
                    for b in targets { await container.togglePin(b) }
                    isSelecting = false
                    selectedURLs.removeAll()
                }
            } label: {
                Label("置顶/取消", systemImage: "pin")
                    .font(.subheadline)
            }
            .disabled(selectedURLs.isEmpty)

            Button(role: .destructive) {
                let targets = container.books.filter { selectedURLs.contains($0.bookUrl) }
                Task {
                    for b in targets { await container.deleteBook(b) }
                    isSelecting = false
                    selectedURLs.removeAll()
                }
            } label: {
                Label("删除", systemImage: "trash")
                    .font(.subheadline)
            }
            .disabled(selectedURLs.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
        }
    }

    private func handleTap(_ book: PureReadBook) {
        if isSelecting {
            if selectedURLs.contains(book.bookUrl) {
                selectedURLs.remove(book.bookUrl)
            } else {
                selectedURLs.insert(book.bookUrl)
            }
        } else {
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
        Button {
            Task { await container.togglePin(book) }
        } label: {
            Label(book.isPinned ? "取消置顶" : "置顶", systemImage: book.isPinned ? "pin.slash" : "pin")
        }
        Button(role: .destructive) {
            Task { await container.deleteBook(book) }
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    private func progressBar(for book: PureReadBook) -> some View {
        let ratio: Double = book.totalChapters > 0
            ? min(1, max(0, Double(book.currentChapterIndex + 1) / Double(book.totalChapters)))
            : 0
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(ReadingTheme.separator.opacity(0.65))
                Capsule().fill(ReadingTheme.accent)
                    .frame(width: geo.size.width * ratio)
            }
        }
        .frame(height: 2.5)
    }

    private func chapterProgressLabel(for book: PureReadBook) -> String {
        if book.totalChapters > 0 {
            return "\(book.currentChapterIndex + 1)/\(book.totalChapters) 章"
        }
        if let title = book.currentChapterTitle, !title.isEmpty {
            return title
        }
        return "尚未阅读"
    }
}
