import PureReadAI
import PureReadFoundation
import PureReadLocalBook
import PureReadModels
import PureReadStorage
import SwiftUI

/// 书籍详情页（书架与找书共用）：真封面、可点作者查同作者作品、换源、听书、下载选项面板、编辑书籍元信息、私密书架、划线书签足迹、AI 档案入口与完整可搜索目录。
struct PureReadBookDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    var originCount: Int = 1
    var onOpenReader: ((PureReadBook) -> Void)? = nil

    @State private var chapters: [PureReadChapter] = []
    @State private var highlights: [ReadingHighlight] = []
    @State private var bookmarks: [PureReadBookmark] = []
    @State private var isLoadingTOC = false
    @State private var tocError: String? = nil
    @State private var introExpanded = false
    @State private var activeReaderBook: PureReadBook? = nil
    @State private var showRemoveConfirm = false
    @State private var showChangeSourceSheet = false
    @State private var showDownloadOptionsSheet = false
    @State private var showFullTOCSheet = false
    @State private var showEditInfoSheet = false
    @State private var showAuthorWorksSheet = false
    @State private var bookGenre: PureReadBookGenre?
    @State private var showAudioSheet = false
    @State private var showFootprintSheet = false
    @State private var audioChapterBody = ""
    @State private var activeBookUrl: String? = nil
    @State private var currentBookOverride: PureReadBook? = nil
    @State private var pendingReaderChapterIndex: Int? = nil
    @State private var pendingReaderChapterPosition: Int = 0
    @State private var pendingReaderCorpusAnchor: CorpusAnchor? = nil
    @State private var activeReaderInitialAnchor: CorpusAnchor? = nil
    @State private var pendingReaderBookTarget: PureReadBook? = nil
    @State private var pendingOpenFullTOC = false
    @State private var isExportingBook = false
    @State private var exportedShareURL: URL? = nil
    @State private var pendingExportFormat: PureReadBookExportFormat? = nil
    @State private var downloadedChapterIndices: Set<Int> = []
    private var canonicalHighlightCount: Int {
        highlights.count
    }

    private var targetBookUrl: String {
        activeBookUrl ?? currentBookOverride?.bookUrl ?? book.bookUrl
    }

    private var savedBook: PureReadBook? {
        container.books.first { $0.bookUrl == targetBookUrl }
            ?? container.privateBooks.first { $0.bookUrl == targetBookUrl }
    }

    private var displayBook: PureReadBook {
        savedBook ?? currentBookOverride ?? book
    }

    private var isOnShelf: Bool {
        savedBook != nil
    }

    private var supportsTextExport: Bool {
        !displayBook.isLocal
            || displayBook.kind == .localTXT
            || displayBook.kind == .localEPUB
            || displayBook.kind == .localDOCX
            || displayBook.kind == .localMOBI
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroHeader
                actionBar
                if let latest = chapters.last(where: { !$0.isVolume }) ?? chapters.last {
                    latestChapterBanner(latest)
                }
                introSection
                footprintAndAICards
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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 10) {
                    if isExportingBook {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Menu {
                        Button {
                            Task { await refreshRemoteTOC() }
                        } label: {
                            Label("刷新目录", systemImage: "arrow.clockwise")
                        }
                        if !displayBook.isLocal {
                            Button {
                                showChangeSourceSheet = true
                            } label: {
                                Label("切换书源", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                        if supportsTextExport {
                            Menu {
                                Button {
                                    Task { await exportBook(format: .epub) }
                                } label: {
                                    Label("导出为 EPUB", systemImage: "book.closed")
                                }
                                Button {
                                    Task { await exportBook(format: .txt) }
                                } label: {
                                    Label("导出为 TXT", systemImage: "doc.plaintext")
                                }
                            } label: {
                                Label("导出书籍", systemImage: "square.and.arrow.up.on.square")
                            }
                            .disabled(isExportingBook)
                        }
                        Button {
                            showEditInfoSheet = true
                        } label: {
                            Label("编辑书籍信息", systemImage: "pencil")
                        }
                        if isOnShelf {
                            Button {
                                let wasPrivate = displayBook.isPrivate
                                let target = displayBook
                                Task {
                                    await container.togglePrivate(target)
                                    Toast.show(wasPrivate ? "已移回普通书架" : "已移入私密书架")
                                }
                            } label: {
                                Label(displayBook.isPrivate ? "移出私密书架" : "移入私密书架", systemImage: "lock.shield")
                            }
                        }
                        Button {
                            let text = "《\(displayBook.name)》- \(displayBook.author.isEmpty ? "未知作者" : displayBook.author)\n\(displayBook.bookUrl)"
                            UIPasteboard.general.string = text
                            Toast.show("已复制书籍分享信息")
                        } label: {
                            Label("复制分享信息", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .task {
            await loadTOCPreview()
            await loadFootprints()
            await loadGenre()
            await refreshDownloadedIndices()
        }
        .readingPushDestination(item: $activeReaderBook) { target in
            switch target.kind {
            case .localPDF:
                PureReadPDFReaderView(book: target, usesNavigationPush: true).environmentObject(container)
            case .localComic:
                PureReadComicReaderView(book: target, usesNavigationPush: true).environmentObject(container)
            default:
                PureReadReaderView(
                    book: target,
                    usesNavigationPush: true,
                    initialCorpusAnchor: activeReaderInitialAnchor
                )
                .environmentObject(container)
            }
        }
        .onChange(of: activeReaderBook) { nextBook in
            if nextBook == nil {
                activeReaderInitialAnchor = nil
                Task { await loadFootprints() }
            }
        }
        .onChange(of: savedBook) { liveBook in
            if liveBook != nil && currentBookOverride != nil {
                currentBookOverride = nil
            }
        }
        .sheet(isPresented: $showChangeSourceSheet) {
            PureReadChangeSourceSheet(
                currentBook: displayBook,
                currentChapterIndex: displayBook.currentChapterIndex,
                currentChapterTitle: displayBook.currentChapterTitle,
                totalChapters: chapters.count,
                onSwitchCompleted: { newBook, newChapters, targetIndex in
                    var updated = newBook
                    updated.currentChapterIndex = targetIndex
                    updated.currentChapterPosition = 0
                    activeBookUrl = newBook.bookUrl
                    let alreadyOnShelf = container.books.contains { $0.bookUrl == newBook.bookUrl }
                        || container.privateBooks.contains { $0.bookUrl == newBook.bookUrl }
                    currentBookOverride = alreadyOnShelf ? nil : updated
                    chapters = newChapters
                    Task {
                        await refreshDownloadedIndices()
                        await loadFootprints()
                    }
                    Toast.show("已切换至「\(newBook.originName)」")
                }
            )
            .environmentObject(container)
        }
        .sheet(isPresented: $showDownloadOptionsSheet, onDismiss: flushPendingModalNavigation) {
            downloadOptionsSheet
        }
        .sheet(isPresented: Binding(
            get: { exportedShareURL != nil },
            set: { if !$0 { exportedShareURL = nil } }
        )) {
            if let url = exportedShareURL {
                PureReadActivityShareSheet(items: [url])
            }
        }
        .sheet(isPresented: $showFullTOCSheet, onDismiss: flushPendingModalNavigation) {
            PureReadFullTOCSheet(
                bookName: displayBook.name,
                chapters: chapters,
                currentChapterIndex: displayBook.currentChapterIndex
            ) { idx in
                pendingReaderCorpusAnchor = nil
                pendingReaderChapterPosition = 0
                pendingReaderChapterIndex = idx
                showFullTOCSheet = false
            }
        }
        .sheet(isPresented: $showEditInfoSheet) {
            PureReadBookInfoEditorSheet(book: displayBook) { edited in
                activeBookUrl = edited.bookUrl
                currentBookOverride = isOnShelf ? nil : edited
                Task {
                    await container.upsertBook(edited)
                    if savedBook != nil {
                        currentBookOverride = nil
                    }
                    Toast.show("书籍信息已更新")
                }
            }
        }
        .sheet(isPresented: $showAuthorWorksSheet, onDismiss: flushPendingModalNavigation) {
            PureReadAuthorWorksSheet(author: displayBook.author) { picked in
                pendingReaderBookTarget = picked
                showAuthorWorksSheet = false
            }
            .environmentObject(container)
        }
        .sheet(isPresented: $showFootprintSheet, onDismiss: flushPendingModalNavigation) {
            footprintListSheet
        }
        .fullScreenCover(isPresented: $showAudioSheet, onDismiss: flushPendingModalNavigation) {
            PureReadImmersiveAudioSheet(
                audio: container.audioController,
                book: displayBook,
                chapterTitle: chapters.indices.contains(displayBook.currentChapterIndex) ? chapters[displayBook.currentChapterIndex].title : displayBook.name,
                chapterBody: audioChapterBody,
                onRequestNextChapter: container.listeningChapterLoader(book: displayBook, chapters: chapters),
                onOpenTOC: {
                    pendingOpenFullTOC = true
                    showAudioSheet = false
                }
            )
            .environmentObject(container)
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
            .shadow(color: .black.opacity(0.18), radius: 10, x: 1, y: 4)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                Text(displayBook.name)
                    .font(.system(.title, design: .serif).weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(2)

                if !displayBook.author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        showAuthorWorksSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(displayBook.author)
                                .font(.subheadline)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                        }
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("未知作者")
                        .font(.subheadline)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        metaBadge(displayBook.kind.isLocal ? "本地书籍" : (displayBook.originName.isEmpty ? "在线书源" : displayBook.originName))
                        if originCount > 1 {
                            metaBadge("\(originCount) 源聚合")
                        }
                        if let cat = displayBook.category?.trimmingCharacters(in: .whitespacesAndNewlines), !cat.isEmpty {
                            metaBadge(cat)
                        }
                        if let wc = displayBook.wordCount, !wc.isEmpty {
                            metaBadge(wc)
                        }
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
        VStack(spacing: 10) {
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
                    Task { await openForListening() }
                } label: {
                    Label("听书", systemImage: "headphones")
                        .font(.subheadline.weight(.medium))
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                }
                .readingSecondaryButtonStyle()
            }

            HStack(spacing: 8) {
                Button {
                    let wasOnShelf = isOnShelf
                    let wasPinned = displayBook.isPinned
                    let target = displayBook
                    Task {
                        if wasOnShelf {
                            await container.togglePin(target)
                            Toast.show(wasPinned ? "已取消置顶" : "已置顶到书架")
                        } else {
                            await container.upsertBook(target)
                            currentBookOverride = nil
                            Toast.show("已加入书架")
                        }
                    }
                } label: {
                    Label(
                        isOnShelf ? (displayBook.isPinned ? "已置顶" : "置顶") : "加书架",
                        systemImage: isOnShelf ? (displayBook.isPinned ? "pin.slash" : "pin") : "plus"
                    )
                    .font(.caption.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .readingSecondaryButtonStyle()

                if !displayBook.isLocal {
                    Button {
                        showChangeSourceSheet = true
                    } label: {
                        Label("换源", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .readingSecondaryButtonStyle()
                }

                if displayBook.isLocal && supportsTextExport {
                    Menu {
                        Button {
                            Task { await exportBook(format: .epub) }
                        } label: {
                            Label("导出为 EPUB", systemImage: "book.closed")
                        }
                        Button {
                            Task { await exportBook(format: .txt) }
                        } label: {
                            Label("导出为 TXT", systemImage: "doc.plaintext")
                        }
                    } label: {
                        Label(isExportingBook ? "导出中…" : "导出书籍", systemImage: "square.and.arrow.up.on.square")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .readingSecondaryButtonStyle()
                    .disabled(isExportingBook)
                }

                if !chapters.isEmpty && !displayBook.isLocal {
                    Button {
                        showDownloadOptionsSheet = true
                    } label: {
                        Label("离线下载", systemImage: "arrow.down.circle")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .readingSecondaryButtonStyle()
                }
            }
        }
    }

    private func latestChapterBanner(_ latest: PureReadChapter) -> some View {
        Button {
            openAtChapter(latest.index)
        } label: {
            HStack(spacing: 10) {
                Text("最新")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ReadingTheme.onAccent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(ReadingTheme.coral, in: Capsule())
                Text(latest.title)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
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
                        withAnimation(PRMotion.snappy) { introExpanded.toggle() }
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

    private var footprintAndAICards: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 紧凑划线与书签足迹条
            Button {
                showFootprintSheet = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "bookmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                    Text("划线与书签")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer()
                    Text("\(canonicalHighlightCount) 条划线 · \(bookmarks.count) 书签")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            genreRow
        }
    }

    /// 书籍类型：影响 AI 回顾/问答的防剧透与现实知识策略，可手动修正。
    private var genreRow: some View {
        Menu {
            ForEach(PureReadBookGenre.allCases) { genre in
                Button {
                    bookGenre = genre
                    let key = PureReadAppContainer.companionBookKey(for: displayBook)
                    Task { await container.companionEngine.setGenreManually(genre, bookKey: key) }
                } label: {
                    if genre == bookGenre {
                        Label(genre.displayName, systemImage: "checkmark")
                    } else {
                        Text(genre.displayName)
                    }
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "tag")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.accent)
                Text("书籍类型")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text(bookGenre?.displayName ?? "未识别")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                    Button {
                        showFullTOCSheet = true
                    } label: {
                        HStack(spacing: 3) {
                            Text("查看全部 \(chapters.count) 章")
                                .font(.caption.weight(.medium))
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                        }
                        .foregroundStyle(ReadingTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 0) {
                if let tocError {
                    HStack {
                        Text(tocError)
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Spacer()
                        Button("重试") { Task { await refreshRemoteTOC() } }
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

    private var downloadOptionsSheet: some View {
        let readableChapters = chapters.filter { !$0.isVolume }
        let readableCount = readableChapters.count
        let downloadedCount = readableChapters.filter { downloadedChapterIndices.contains($0.index) }.count
        let activeSnapshot = container.downloadSnapshots[displayBook.bookUrl]

        return ReadingNavigationStack {
            Form {
                if let snap = activeSnapshot {
                    Section("当前任务") {
                        PureReadLabeledRow("成功 / 目标", value: "\(snap.completedCount) / \(snap.totalTargetCount) 章")
                        if snap.failedCount > 0 {
                            PureReadLabeledRow("失败章节", value: "\(snap.failedCount) 章")
                        }
                        ProgressView(value: snap.progress)
                        HStack(spacing: 12) {
                            if snap.state == .running {
                                Button("暂停") {
                                    Task { await container.downloadManager.pause(bookUrl: displayBook.bookUrl) }
                                }
                                .buttonStyle(.bordered)
                            } else if snap.state == .paused {
                                Button("继续") {
                                    Task { await container.downloadManager.resume(bookUrl: displayBook.bookUrl) }
                                }
                                .buttonStyle(.bordered)
                            }
                            if snap.failedCount > 0 {
                                Button("重试失败") {
                                    Task { await container.downloadManager.retryFailed(bookUrl: displayBook.bookUrl) }
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }
                Section("选择下载范围（自动跳过卷标题）") {
                    Button("下载整本书（从首章开始 · 共 \(readableCount) 章）") {
                        Task {
                            await container.startBookDownload(book: displayBook, chapters: chapters, scope: .wholeBook)
                            Toast.show("已开始整本离线下载")
                        }
                    }
                    Button("从当前章起下载 50 章") {
                        Task {
                            await container.startBookDownload(
                                book: displayBook,
                                chapters: chapters,
                                scope: .fromChapter(startIndex: displayBook.currentChapterIndex, count: 50)
                            )
                            Toast.show("已加入后续 50 章离线下载")
                        }
                    }
                    Button("从当前章起下载 100 章") {
                        Task {
                            await container.startBookDownload(
                                book: displayBook,
                                chapters: chapters,
                                scope: .fromChapter(startIndex: displayBook.currentChapterIndex, count: 100)
                            )
                            Toast.show("已加入后续 100 章离线下载")
                        }
                    }
                }
                if supportsTextExport {
                    Section("导出已离线章节（当前 \(downloadedCount) / \(readableCount) 章）") {
                        Button {
                            pendingExportFormat = .epub
                            showDownloadOptionsSheet = false
                        } label: {
                            Label("导出为 EPUB", systemImage: "book.closed")
                        }
                        .disabled(isExportingBook)

                        Button {
                            pendingExportFormat = .txt
                            showDownloadOptionsSheet = false
                        } label: {
                            Label("导出为 TXT", systemImage: "doc.plaintext")
                        }
                        .disabled(isExportingBook)
                    }
                }
            }
            .navigationTitle("离线下载选项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showDownloadOptionsSheet = false }
                }
            }
            .task {
                await refreshDownloadedIndices()
            }
            .onChange(of: activeSnapshot?.completedCount ?? 0) { _ in
                Task { await refreshDownloadedIndices() }
            }
        }
        .readingScrollableHalfSheet(fraction: 0.56)
    }

    private var footprintListSheet: some View {
        ReadingNavigationStack {
            List {
                Section("书签（\(bookmarks.count)）") {
                    if bookmarks.isEmpty {
                        Text("暂无书签").font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                    } else {
                        ForEach(bookmarks) { bm in
                            Button {
                                pendingReaderCorpusAnchor = nil
                                pendingReaderChapterPosition = bm.chapterPosition
                                pendingReaderChapterIndex = bm.chapterIndex
                                showFootprintSheet = false
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(bm.chapterTitle).font(.caption.weight(.semibold))
                                    if !bm.excerpt.isEmpty {
                                        Text(bm.excerpt).font(.caption).foregroundStyle(ReadingTheme.secondaryInk).lineLimit(2)
                                    }
                                }
                            }
                        }
                    }
                }
                Section("划线与想法（\(canonicalHighlightCount)）") {
                    if highlights.isEmpty {
                        Text("暂无划线").font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                    } else {
                        ForEach(highlights) { hl in
                            Button {
                                pendingReaderCorpusAnchor = nil
                                pendingReaderChapterPosition = max(0, hl.startOffset)
                                pendingReaderChapterIndex = hl.chapterIndex
                                showFootprintSheet = false
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(hl.chapterTitle).font(.caption2).foregroundStyle(ReadingTheme.secondaryInk)
                                    Text(hl.quote).font(.subheadline).lineLimit(3).foregroundStyle(ReadingTheme.ink)
                                    if !hl.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("想法")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(ReadingTheme.coral)
                                            PureReadMarkdownText(
                                                hl.note,
                                                font: .caption,
                                                lineSpacing: 3.5,
                                                foregroundColor: ReadingTheme.coral
                                            )
                                        }
                                    }
                                    let cleanTags = hl.tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                                    if !cleanTags.isEmpty {
                                        PureReadTagChipsStrip(items: cleanTags, id: \.self, spacing: 5) { tag in
                                            Text("#\(tag)")
                                                .font(.system(size: 10.5, weight: .medium))
                                                .foregroundStyle(ReadingTheme.accent)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2.5)
                                                .background(ReadingTheme.accentSoft, in: Capsule())
                                        }
                                        .padding(.top, 2)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("本书足迹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showFootprintSheet = false }
                }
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
        activeReaderInitialAnchor = nil
        Task {
            if !isOnShelf {
                await container.upsertBook(displayBook)
                currentBookOverride = nil
            }
            let target = savedBook ?? displayBook
            if let onOpenReader {
                onOpenReader(target)
            } else {
                activeReaderBook = target
            }
        }
    }

    private func openForListening() async {
        if !isOnShelf {
            await container.upsertBook(displayBook)
            currentBookOverride = nil
        }
        let idx = min(max(0, displayBook.currentChapterIndex), max(0, chapters.count - 1))
        if let body = await container.loadCachedOrLocalChapterBody(book: displayBook, chapterIndex: idx), !body.isEmpty {
            audioChapterBody = body
        } else if chapters.indices.contains(idx),
                  let source = container.sources.first(where: { $0.bookSourceUrl == displayBook.origin }),
                  let fetched = try? await container.sourceService.fetchChapterContent(chapter: chapters[idx], book: displayBook, source: source) {
            audioChapterBody = fetched
        } else {
            audioChapterBody = displayBook.intro ?? "正在准备朗读正文。"
        }
        showAudioSheet = true
    }

    private func openAtChapter(_ index: Int, position: Int = 0, preservingAnchor: Bool = false) {
        if !preservingAnchor {
            activeReaderInitialAnchor = nil
        }
        Task {
            var target = displayBook
            target.currentChapterIndex = index
            target.currentChapterPosition = max(0, position)
            target.epubLocatorJSON = nil
            if chapters.indices.contains(index) {
                target.currentChapterTitle = chapters[index].title
            }
            await container.upsertBook(target)
            if savedBook != nil {
                currentBookOverride = nil
            }
            if !preservingAnchor, let onOpenReader {
                onOpenReader(target)
            } else {
                activeReaderBook = target
            }
        }
    }

    private func flushPendingModalNavigation() {
        if let idx = pendingReaderChapterIndex {
            let pos = pendingReaderChapterPosition
            let anchor = pendingReaderCorpusAnchor
            pendingReaderChapterIndex = nil
            pendingReaderChapterPosition = 0
            pendingReaderCorpusAnchor = nil
            activeReaderInitialAnchor = anchor
            openAtChapter(idx, position: pos, preservingAnchor: anchor != nil)
        } else if let target = pendingReaderBookTarget {
            pendingReaderBookTarget = nil
            pendingReaderChapterPosition = 0
            pendingReaderCorpusAnchor = nil
            activeReaderInitialAnchor = nil
            openAtBook(target)
        } else if pendingOpenFullTOC {
            pendingOpenFullTOC = false
            pendingReaderChapterPosition = 0
            pendingReaderCorpusAnchor = nil
            showFullTOCSheet = true
        } else if let format = pendingExportFormat {
            pendingExportFormat = nil
            pendingReaderChapterPosition = 0
            pendingReaderCorpusAnchor = nil
            Task { await exportBook(format: format) }
        } else {
            pendingReaderChapterPosition = 0
            pendingReaderCorpusAnchor = nil
        }
    }

    private func exportBook(format: PureReadBookExportFormat) async {
        guard supportsTextExport, !isExportingBook else { return }
        isExportingBook = true
        defer { isExportingBook = false }
        do {
            let result = try await container.exportBookFile(book: displayBook, format: format)
            if result.isPartial {
                Toast.show("已导出离线可用的 \(result.exportedChapters) / \(result.totalChapters) 章", kind: .information)
            }
            exportedShareURL = result.url
        } catch PureReadLocalBookError.emptyContent {
            if displayBook.isLocal {
                Toast.show("本书暂无可导出的文本内容", kind: .warning)
            } else {
                Toast.show("请先离线下载章节后再导出", kind: .warning)
            }
        } catch {
            Toast.show("导出失败：\(error.localizedDescription)", kind: .warning)
        }
    }

    private func refreshDownloadedIndices() async {
        guard !displayBook.isLocal else {
            downloadedChapterIndices = []
            return
        }
        downloadedChapterIndices = await container.chapterCacheStore.downloadedIndices(bookUrl: displayBook.bookUrl)
    }

    private func openAtBook(_ target: PureReadBook) {
        activeReaderInitialAnchor = nil
        Task {
            if !container.books.contains(where: { $0.bookUrl == target.bookUrl }) {
                await container.upsertBook(target)
            }
            if let onOpenReader {
                onOpenReader(target)
            } else {
                activeReaderBook = target
            }
        }
    }

    private func loadGenre() async {
        let key = PureReadAppContainer.companionBookKey(for: displayBook)
        bookGenre = await container.companionEngine.store.genre(bookKey: key)
    }

    private func loadFootprints() async {
        let allH = (try? await container.highlightStore.allHighlights()) ?? []
        let canonicalKey = PureReadAIService.canonicalBookKey(
            bookName: displayBook.name,
            author: displayBook.author,
            fallbackBookUrl: displayBook.bookUrl
        )
        highlights = allH.filter { hl in
            if hl.matches(book: displayBook) {
                return true
            }
            return PureReadAIService.canonicalBookKey(
                bookName: hl.bookName,
                author: hl.bookAuthor,
                fallbackBookUrl: hl.bookUrl
            ) == canonicalKey
        }
        bookmarks = (try? await container.libraryStore.loadBookmarks(bookUrl: displayBook.bookUrl)) ?? []
    }

    private func loadTOCPreview() async {
        isLoadingTOC = true
        tocError = nil
        defer { isLoadingTOC = false }
        if let stored = try? await container.libraryStore.loadChapters(bookUrl: displayBook.bookUrl), !stored.isEmpty {
            chapters = stored
            return
        }
        await refreshRemoteTOC()
    }

    private func refreshRemoteTOC() async {
        guard !displayBook.isLocal else { return }
        guard let source = container.sources.first(where: { $0.bookSourceUrl == displayBook.origin }) else {
            tocError = "未找到对应书源，无法刷新在线目录，可在阅读器中换源。"
            return
        }
        isLoadingTOC = true
        tocError = nil
        defer { isLoadingTOC = false }
        do {
            let fetched = try await container.sourceService.fetchChapters(book: displayBook, source: source)
            chapters = fetched
            if isOnShelf {
                try? await container.libraryStore.replaceChapters(fetched, forBookUrl: displayBook.bookUrl)
                var updated = displayBook
                updated.totalChapters = fetched.count
                updated.latestChapterTitle = fetched.last(where: { !$0.isVolume })?.title ?? fetched.last?.title
                updated.latestCheckedAt = Date()
                await container.upsertBook(updated)
            }
            Toast.show("目录已刷新（共 \(fetched.count) 章）")
        } catch {
            tocError = "目录拉取失败：\(error.localizedDescription)"
        }
    }

}

// MARK: - 完整可搜索目录弹窗

struct PureReadFullTOCSheet: View {
    @Environment(\.dismiss) private var dismiss
    let bookName: String
    let chapters: [PureReadChapter]
    let currentChapterIndex: Int
    let onSelectChapter: (Int) -> Void

    @State private var search = ""
    @State private var reversed = false

    private var filtered: [PureReadChapter] {
        let base = reversed ? Array(chapters.reversed()) : chapters
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        ReadingNavigationStack {
            List(filtered) { ch in
                Button {
                    if !ch.isVolume {
                        onSelectChapter(ch.index)
                    }
                } label: {
                    HStack {
                        Text(ch.title)
                            .font(ch.isVolume ? .caption.weight(.bold) : .subheadline)
                            .foregroundStyle(ch.index == currentChapterIndex ? ReadingTheme.accent : ReadingTheme.ink)
                        Spacer()
                        if ch.index == currentChapterIndex {
                            Text("当前")
                                .font(.caption2)
                                .foregroundStyle(ReadingTheme.accent)
                        }
                    }
                }
                .disabled(ch.isVolume)
            }
            .searchable(text: $search, prompt: "搜索章节标题")
            .navigationTitle("\(bookName) · 共 \(chapters.count) 章")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(reversed ? "正序" : "倒序") { reversed.toggle() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 书籍元信息编辑器

struct PureReadBookInfoEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let book: PureReadBook
    let onSave: (PureReadBook) -> Void

    @State private var name: String
    @State private var author: String
    @State private var category: String
    @State private var customCoverUrl: String
    @State private var intro: String
    @State private var status: PureReadReadingStatus

    init(book: PureReadBook, onSave: @escaping (PureReadBook) -> Void) {
        self.book = book
        self.onSave = onSave
        _name = State(initialValue: book.name)
        _author = State(initialValue: book.author)
        _category = State(initialValue: book.category ?? "")
        _customCoverUrl = State(initialValue: book.customCoverUrl ?? "")
        _intro = State(initialValue: book.intro ?? "")
        _status = State(initialValue: book.status)
    }

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("基本信息") {
                    TextField("书名", text: $name)
                    TextField("作者", text: $author)
                    TextField("分类 / 标签", text: $category)
                    Picker("阅读状态", selection: $status) {
                        Text("想读").tag(PureReadReadingStatus.unread)
                        Text("在读").tag(PureReadReadingStatus.reading)
                        Text("已读完").tag(PureReadReadingStatus.finished)
                        Text("搁置").tag(PureReadReadingStatus.onHold)
                    }
                }
                Section("自定义封面 URL（留空使用原封面）") {
                    TextField("https://...", text: $customCoverUrl)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section("简介") {
                    TextEditor(text: $intro)
                        .frame(minHeight: 110)
                }
            }
            .navigationTitle("编辑书籍信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var edited = book
                        edited.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? book.name : name.trimmingCharacters(in: .whitespacesAndNewlines)
                        edited.author = author.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanCat = category.trimmingCharacters(in: .whitespacesAndNewlines)
                        edited.category = cleanCat.isEmpty ? nil : cleanCat
                        let cleanCover = customCoverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                        edited.customCoverUrl = cleanCover.isEmpty ? nil : cleanCover
                        edited.intro = intro.trimmingCharacters(in: .whitespacesAndNewlines)
                        edited.status = status
                        onSave(edited)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - 同作者作品搜索弹窗

struct PureReadAuthorWorksSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer
    let author: String
    let onSelect: (PureReadBook) -> Void

    @State private var results: [PureReadBook] = []
    @State private var isSearching = false

    var body: some View {
        ReadingNavigationStack {
            List {
                let localMatches = container.books.filter { $0.author.localizedCaseInsensitiveContains(author) }
                if !localMatches.isEmpty {
                    Section("书架中已有（\(localMatches.count)）") {
                        ForEach(localMatches) { b in
                            Button { onSelect(b) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(b.name).font(.subheadline.weight(.semibold))
                                    Text(b.originName.isEmpty ? "本地书籍" : b.originName).font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                                }
                            }
                        }
                    }
                }

                Section(isSearching ? "正在搜索在线书源…" : "在线搜索结果（\(results.count)）") {
                    if isSearching && results.isEmpty {
                        ProgressView()
                    } else if results.isEmpty {
                        Text("未在已启用书源中找到其他作品").font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                    } else {
                        ForEach(results) { b in
                            Button { onSelect(b) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(b.name).font(.subheadline.weight(.semibold))
                                    Text("\(b.author) · \(b.originName)").font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("同作者 · \(author)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                isSearching = true
                defer { isSearching = false }
                let enabled = Array(container.sources.filter(\.enabled).prefix(6))
                var seen = Set<String>()
                for src in enabled {
                    if let hits = try? await container.sourceService.search(keyword: author, source: src) {
                        for hit in hits where hit.author.localizedCaseInsensitiveContains(author) {
                            let key = "\(hit.title)|\(hit.author)"
                            if seen.insert(key).inserted {
                                results.append(hit.toBook())
                            }
                        }
                    }
                }
            }
        }
    }
}
