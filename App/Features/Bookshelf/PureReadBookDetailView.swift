import PureReadModels
import SwiftUI

/// 书籍详情页（书架与找书共用）：真封面、元信息、简介、目录预览、加入/移出书架、开始阅读与缓存下载。
struct PureReadBookDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    var originCount: Int = 1
    var onOpenReader: ((PureReadBook) -> Void)? = nil

    @State private var chapters: [PureReadChapter] = []
    @State private var isLoadingTOC = false
    @State private var tocError: String? = nil
    @State private var introExpanded = false
    @State private var activeReaderBook: PureReadBook? = nil
    @State private var showRemoveConfirm = false

    private var savedBook: PureReadBook? {
        container.books.first { $0.bookUrl == book.bookUrl }
    }

    private var displayBook: PureReadBook {
        savedBook ?? book
    }

    private var isOnShelf: Bool {
        savedBook != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                heroHeader
                actionBar
                introSection
                tocPreviewSection
                if isOnShelf {
                    dangerSection
                }
            }
            .padding(20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 32)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle("书籍详情")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadTOCPreview()
        }
        .fullScreenCover(item: $activeReaderBook) { target in
            switch target.kind {
            case .localPDF:
                PureReadPDFReaderView(book: target).environmentObject(container)
            case .localComic:
                PureReadComicReaderView(book: target).environmentObject(container)
            default:
                PureReadReaderView(book: target).environmentObject(container)
            }
        }
        .confirmationDialog("移出书架", isPresented: $showRemoveConfirm, titleVisibility: .visible) {
            Button("确认移出", role: .destructive) {
                Task {
                    await container.deleteBook(displayBook)
                    Toast.show("已移出书架")
                    dismiss()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将从书架移除《\(displayBook.name)》及其本地缓存记录。")
        }
    }

    private var heroHeader: some View {
        HStack(alignment: .top, spacing: 16) {
            PureReadBookCoverView(
                title: displayBook.name,
                author: displayBook.author,
                coverURL: displayBook.customCoverUrl ?? displayBook.coverUrl,
                cornerRadius: 10
            )
            .frame(width: 96, height: 132)

            VStack(alignment: .leading, spacing: 8) {
                Text(displayBook.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(2)

                Text(displayBook.author.isEmpty ? "未知作者" : displayBook.author)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)

                HStack(spacing: 6) {
                    metaBadge(displayBook.kind.isLocal ? "本地书籍" : (displayBook.originName.isEmpty ? "在线书源" : displayBook.originName))
                    if originCount > 1 {
                        metaBadge("\(originCount) 源聚合")
                    }
                    if let wc = displayBook.wordCount, !wc.isEmpty {
                        metaBadge(wc)
                    }
                }

                if displayBook.totalChapters > 0 {
                    let ratio = min(1, max(0, Double(displayBook.currentChapterIndex + 1) / Double(displayBook.totalChapters)))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayBook.currentChapterTitle ?? "第 \(displayBook.currentChapterIndex + 1) / \(displayBook.totalChapters) 章")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(ReadingTheme.accentSoft)
                                Capsule().fill(ReadingTheme.accentFill)
                                    .frame(width: geo.size.width * ratio)
                            }
                        }
                        .frame(height: 3.5)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            Button {
                openForReading()
            } label: {
                Label(isOnShelf && displayBook.currentChapterIndex > 0 ? "继续阅读" : "立即阅读", systemImage: "book.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .readingProminentButtonStyle()

            Button {
                Task {
                    if isOnShelf {
                        await container.togglePin(displayBook)
                        Toast.show(displayBook.isPinned ? "已取消置顶" : "已置顶到书架")
                    } else {
                        await container.upsertBook(book)
                        Toast.show("已加入书架")
                    }
                }
            } label: {
                Label(
                    isOnShelf ? (displayBook.isPinned ? "已置顶" : "置顶") : "加入书架",
                    systemImage: isOnShelf ? (displayBook.isPinned ? "pin.slash" : "pin") : "plus"
                )
                .font(.subheadline.weight(.medium))
                .padding(.vertical, 6)
            }
            .readingSecondaryButtonStyle()

            if !chapters.isEmpty && !displayBook.isLocal {
                Button {
                    Task {
                        await container.startBookDownload(book: displayBook, chapters: chapters, scope: .wholeBook)
                        Toast.show("已加入离线下载队列")
                    }
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .font(.subheadline.weight(.medium))
                        .padding(.vertical, 6)
                }
                .readingSecondaryButtonStyle()
                .accessibilityLabel("全本缓存")
            }
        }
    }

    @ViewBuilder
    private var introSection: some View {
        let introText = (displayBook.intro ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 8) {
            Text("简介")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReadingTheme.secondaryInk)
            VStack(alignment: .leading, spacing: 6) {
                Text(introText.isEmpty ? "暂无简介" : introText)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.ink)
                    .lineSpacing(4)
                    .lineLimit(introExpanded ? nil : 4)
                if introText.count > 90 {
                    Button(introExpanded ? "收起" : "展开全部") {
                        withAnimation(.easeInOut(duration: 0.18)) { introExpanded.toggle() }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
            }
        }
    }

    private var tocPreviewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("目录预览")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Spacer()
                if isLoadingTOC {
                    ProgressView().controlSize(.mini)
                } else if !chapters.isEmpty {
                    Text("共 \(chapters.count) 章")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }

            VStack(spacing: 0) {
                if let tocError {
                    HStack {
                        Text(tocError)
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Spacer()
                        Button("重试") { Task { await loadTOCPreview() } }
                            .font(.caption.weight(.medium))
                    }
                    .padding(14)
                } else if chapters.isEmpty {
                    Text(isLoadingTOC ? "正在获取章节目录…" : "开始阅读后自动加载完整目录")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                } else {
                    let preview = Array(chapters.prefix(8))
                    ForEach(Array(preview.enumerated()), id: \.element.id) { idx, ch in
                        Button {
                            openAtChapter(ch.index)
                        } label: {
                            HStack {
                                Text(ch.title)
                                    .font(.subheadline)
                                    .foregroundStyle(ReadingTheme.ink)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.6))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if idx < preview.count - 1 {
                            Rectangle()
                                .fill(ReadingTheme.separator)
                                .frame(height: 0.5)
                                .padding(.leading, 14)
                        }
                    }
                }
            }
            .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
            }
        }
    }

    private var dangerSection: some View {
        Button(role: .destructive) {
            showRemoveConfirm = true
        } label: {
            Text("移出书架")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
                }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.red)
    }

    private func metaBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(ReadingTheme.secondaryInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(ReadingTheme.accentSoft, in: Capsule())
            .lineLimit(1)
    }

    private func openForReading() {
        Task {
            if !isOnShelf {
                await container.upsertBook(book)
            }
            let target = container.books.first(where: { $0.bookUrl == book.bookUrl }) ?? book
            if let onOpenReader {
                onOpenReader(target)
            } else {
                activeReaderBook = target
            }
        }
    }

    private func openAtChapter(_ index: Int) {
        Task {
            var target = displayBook
            target.currentChapterIndex = index
            await container.upsertBook(target)
            if let onOpenReader {
                onOpenReader(target)
            } else {
                activeReaderBook = target
            }
        }
    }

    private func loadTOCPreview() async {
        isLoadingTOC = true
        tocError = nil
        defer { isLoadingTOC = false }
        if let stored = try? await container.libraryStore.loadChapters(bookUrl: book.bookUrl), !stored.isEmpty {
            chapters = stored
            return
        }
        guard !book.isLocal,
              let source = container.sources.first(where: { $0.bookSourceUrl == book.origin }) else {
            return
        }
        do {
            let fetched = try await container.sourceService.fetchChapters(book: book, source: source)
            chapters = fetched
            if isOnShelf {
                try? await container.libraryStore.replaceChapters(fetched, forBookUrl: book.bookUrl)
            }
        } catch {
            tocError = "目录拉取失败：\(error.localizedDescription)"
        }
    }
}
