import SwiftUI
import UniformTypeIdentifiers
import PureReadModels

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
    @State private var isGrid = false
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
        NavigationView {
            Group {
                if container.books.isEmpty {
                    emptyState
                } else if isGrid {
                    gridContent
                } else {
                    listContent
                }
            }
            .navigationTitle("书架")
            .searchable(text: $query, prompt: "筛选书名或作者")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Picker("筛选", selection: $filter) {
                        ForEach(Filter.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { isGrid.toggle() }
                    } label: {
                        Image(systemName: isGrid ? "list.bullet" : "square.grid.2x2")
                    }
                    Button {
                        showImporter = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.plainText, .text, .pdf, .epub, .zip, .data],
                allowsMultipleSelection: true
            ) { result in
                guard case .success(let urls) = result else { return }
                Task {
                    for url in urls {
                        await container.importLocalFile(at: url)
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
        .navigationViewStyle(.stack)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image("BrandIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 84, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8)
                }
            Text("纯阅书架空空如也")
                .font(.title3.weight(.semibold))
            Text("导入本地 TXT / EPUB / PDF / 漫画 / MOBI / DOCX，或在「书源」导入规则后开始找书阅读。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button {
                showImporter = true
            } label: {
                Label("导入本地书籍", systemImage: "doc.badge.plus")
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var listContent: some View {
        List {
            ForEach(filteredBooks) { book in
                Button {
                    activeBook = book
                } label: {
                    HStack(spacing: 12) {
                        coverPlaceholder(for: book)
                            .frame(width: 48, height: 66)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                if book.isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                                Text(book.name)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            Text(book.author.isEmpty ? book.originName : book.author)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text(progressSubtitle(for: book))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if book.kind.isLocal {
                            Text("本地")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.14))
                                .clipShape(Capsule())
                        }
                    }
                    .padding(.vertical, 4)
                }
                .swipeActions(edge: .leading) {
                    Button {
                        Task { await container.togglePin(book) }
                    } label: {
                        Label(book.isPinned ? "取消置顶" : "置顶", systemImage: book.isPinned ? "pin.slash" : "pin")
                    }
                    .tint(.orange)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        Task { await container.deleteBook(book) }
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await container.reloadAll()
        }
    }

    private var gridContent: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 16)], spacing: 20) {
                ForEach(filteredBooks) { book in
                    Button {
                        activeBook = book
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            coverPlaceholder(for: book)
                                .frame(height: 136)
                            Text(book.name)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(progressSubtitle(for: book))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .contextMenu {
                        Button {
                            Task { await container.togglePin(book) }
                        } label: {
                            Label(book.isPinned ? "取消置顶" : "置顶", systemImage: "pin")
                        }
                        Button(role: .destructive) {
                            Task { await container.deleteBook(book) }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
            .padding()
        }
    }

    private func coverPlaceholder(for book: PureReadBook) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color(red: 0.21, green: 0.41, blue: 0.37), Color(red: 0.13, green: 0.25, blue: 0.24)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
            Text(String(book.name.prefix(4)))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.92))
                .multilineTextAlignment(.center)
                .padding(6)
        }
    }

    private func progressSubtitle(for book: PureReadBook) -> String {
        if let title = book.currentChapterTitle, !title.isEmpty {
            return "读至：\(title)"
        }
        if book.totalChapters > 0 {
            return "第 \(book.currentChapterIndex + 1) / \(book.totalChapters) 章"
        }
        return "尚未阅读"
    }
}
