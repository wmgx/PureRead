import SwiftUI
import UniformTypeIdentifiers
import PureReadModels

/// 书架主视图：极简墨黑纸白编辑风 + 原生 `PureReadDocumentPicker(asCopy: true)` 全格式/ZIP 导入。
struct PureReadBookshelfView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "全部"
        case reading = "在读"
        case local = "本地"
        case finished = "完结"
        var id: String { rawValue }
    }

    @EnvironmentObject private var container: PureReadAppContainer
    @State private var filter: Filter = .all
    @State private var query = ""
    @State private var showSearchBar = false
    @State private var isGrid = true
    @State private var showImporter = false
    @State private var activeBook: PureReadBook?

    private var filteredBooks: [PureReadBook] {
        container.books.filter { book in
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .reading: matchesFilter = book.status == .reading
            case .local: matchesFilter = book.kind.isLocal
            case .finished: matchesFilter = book.status == .finished
            }
            guard matchesFilter else { return false }
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            return book.name.localizedCaseInsensitiveContains(q)
                || book.author.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                PureReadPageHeader(title: "书架") {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showSearchBar.toggle()
                            if !showSearchBar { query = "" }
                        }
                    } label: {
                        PureReadToolbarIcon(systemName: "magnifyingglass")
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { isGrid.toggle() }
                    } label: {
                        PureReadToolbarIcon(systemName: isGrid ? "list.bullet" : "square.grid.2x2")
                    }
                    .buttonStyle(.plain)

                    Button {
                        showImporter = true
                    } label: {
                        PureReadToolbarIcon(systemName: "plus")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("bookshelf.importButton")
                }

                if showSearchBar {
                    searchBar
                }

                if !container.books.isEmpty {
                    filterChipsBar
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
            .fullScreenCover(item: $activeBook) { book in
                switch book.kind {
                case .localPDF:
                    PureReadPDFReaderView(book: book)
                        .environmentObject(container)
                case .localComic:
                    PureReadComicReaderView(book: book)
                        .environmentObject(container)
                default:
                    PureReadReaderView(book: book)
                        .environmentObject(container)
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
        .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private var filterChipsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases) { item in
                    let selected = filter == item
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { filter = item }
                    } label: {
                        Text(item.rawValue)
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? ReadingTheme.canvas : ReadingTheme.ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                selected ? ReadingTheme.accent : ReadingTheme.accentSoft,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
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
            Text("点击下方按钮导入 TXT / EPUB / PDF / DOCX / MOBI / 漫画或 ZIP 书籍与备份包，也可以在「找书」添加在线书籍。")
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Button {
                showImporter = true
            } label: {
                Label("导入本地书籍 / ZIP", systemImage: "doc.badge.plus")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            .readingProminentButtonStyle()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var listContent: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                ForEach(filteredBooks) { book in
                    Button {
                        activeBook = book
                    } label: {
                        HStack(spacing: 14) {
                            coverPlaceholder(for: book)
                                .frame(width: 52, height: 72)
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
                                Text(book.author.isEmpty ? book.originName : book.author)
                                    .font(.caption)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                    .lineLimit(1)
                                Text(progressSubtitle(for: book))
                                    .font(.caption2)
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                    .lineLimit(1)
                                progressBar(for: book)
                            }
                            Spacer(minLength: 0)
                            if book.kind.isLocal {
                                Text("本地")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(ReadingTheme.accentSoft, in: Capsule())
                            }
                        }
                        .padding(12)
                        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        bookContextMenu(for: book)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .refreshable {
            await container.reloadAll()
        }
    }

    private var gridContent: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 132), spacing: 16)], spacing: 20) {
                ForEach(filteredBooks) { book in
                    Button {
                        activeBook = book
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            coverPlaceholder(for: book)
                                .aspectRatio(0.72, contentMode: .fit)
                            Text(book.name)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(progressSubtitle(for: book))
                                .font(.caption2)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        bookContextMenu(for: book)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .refreshable {
            await container.reloadAll()
        }
    }

    @ViewBuilder
    private func bookContextMenu(for book: PureReadBook) -> some View {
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

    private func coverPlaceholder(for book: PureReadBook) -> some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(ReadingTheme.paper)
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(ReadingTheme.separator, lineWidth: 0.6)
                }
            VStack(alignment: .leading, spacing: 4) {
                Text(book.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if !book.author.isEmpty {
                    Text(book.author)
                        .font(.system(size: 9))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .lineLimit(1)
                }
            }
            .padding(8)
        }
        .shadow(color: .black.opacity(0.06), radius: 6, x: 0, y: 3)
    }

    private func progressBar(for book: PureReadBook) -> some View {
        let ratio: Double = book.totalChapters > 0
            ? min(1, max(0, Double(book.currentChapterIndex + 1) / Double(book.totalChapters)))
            : 0
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(ReadingTheme.accentSoft)
                Capsule().fill(ReadingTheme.accentFill)
                    .frame(width: geo.size.width * ratio)
            }
        }
        .frame(height: 3)
    }

    private func progressSubtitle(for book: PureReadBook) -> String {
        if let title = book.currentChapterTitle, !title.isEmpty {
            return title
        }
        if book.totalChapters > 0 {
            return "第 \(book.currentChapterIndex + 1) / \(book.totalChapters) 章"
        }
        return "尚未阅读"
    }
}
