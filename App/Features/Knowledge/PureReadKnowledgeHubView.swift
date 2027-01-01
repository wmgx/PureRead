import PureReadFoundation
import PureReadModels
import SwiftUI
import UIKit

/// 笔记与摘录中心：严格对齐原版视觉信息流（顶部搜索框 → 通栏 4 指标概览条 → 4 分栏控制 → 按书筛选胶囊 → 快捷筛选 + 5 枚纯圆点色标）。
struct PureReadKnowledgeHubView: View {
    enum HubTab: String, CaseIterable, Identifiable {
        case all = "全部摘录"
        case notes = "有想法"
        case bookmarks = "书签"
        case review = "每日回顾"
        var id: String { rawValue }
    }

    enum SortOrder: String, CaseIterable, Identifiable {
        case newest = "最新优先"
        case oldest = "最早优先"
        case bookName = "按书名"
        var id: String { rawValue }
    }

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var container: PureReadAppContainer

    @State private var highlights: [ReadingHighlight] = []
    @State private var bookmarks: [PureReadBookmark] = []
    @State private var activeTab: HubTab = .all
    @State private var sortOrder: SortOrder = .newest
    @State private var searchText = ""
    @State private var selectedColor: HighlightColor? = nil
    @State private var selectedBookName: String? = nil
    @State private var quickOnlyNotes = false
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    private struct JumpTarget: Identifiable {
        let id = UUID()
        let book: PureReadBook
        let initialCorpusAnchor: CorpusAnchor?
    }

    @State private var selectedForCard: ReadingHighlight? = nil
    @State private var editingHighlight: ReadingHighlight? = nil
    @State private var jumpTarget: JumpTarget? = nil
    @State private var showBatchDeleteConfirm: Bool = false
    @State private var exportedShareURL: URL? = nil
    @State private var reviewIndex: Int = 0
    @State private var reviewDragOffset: CGFloat = 0

    private var distinctBooks: [String] {
        Array(Set(highlights.map(\.bookName) + bookmarks.map(\.bookName))).sorted()
    }

    private var filtered: [ReadingHighlight] {
        let base = highlights.filter { item in
            if (activeTab == .notes || quickOnlyNotes) && !item.hasNote { return false }
            if let selectedColor, item.color != selectedColor { return false }
            if let selectedBookName, item.bookName != selectedBookName { return false }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return item.quote.lowercased().contains(q)
                || item.note.lowercased().contains(q)
                || item.bookName.lowercased().contains(q)
                || item.chapterTitle.lowercased().contains(q)
        }
        switch sortOrder {
        case .newest: return base.sorted { $0.updatedAt > $1.updatedAt }
        case .oldest: return base.sorted { $0.updatedAt < $1.updatedAt }
        case .bookName: return base.sorted { $0.bookName.localizedStandardCompare($1.bookName) == .orderedAscending }
        }
    }

    private var filteredBookmarks: [PureReadBookmark] {
        let base = bookmarks.filter { bm in
            if let selectedBookName, bm.bookName != selectedBookName { return false }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return bm.bookName.lowercased().contains(q)
                || bm.chapterTitle.lowercased().contains(q)
                || bm.excerpt.lowercased().contains(q)
                || bm.note.lowercased().contains(q)
        }
        switch sortOrder {
        case .newest: return base.sorted { $0.createdAt > $1.createdAt }
        case .oldest: return base.sorted { $0.createdAt < $1.createdAt }
        case .bookName: return base.sorted { $0.bookName.localizedStandardCompare($1.bookName) == .orderedAscending }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topSearchBar
            metricsStrip

            Picker("视图", selection: $activeTab) {
                ForEach(HubTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 10)

            if activeTab == .review {
                dailyReviewDeck
            } else if activeTab == .bookmarks {
                if !bookmarks.isEmpty {
                    bookFilterOnlyRow
                }
                bookmarksListBody
            } else {
                if !highlights.isEmpty {
                    bookAndColorFilterRows
                }
                highlightListBody
            }

            if isSelecting {
                batchSelectBar
            }
        }
        .onChange(of: activeTab) { _ in
            isSelecting = false
            selectedIDs.removeAll()
        }
        .confirmationDialog("批量删除摘录", isPresented: $showBatchDeleteConfirm, titleVisibility: .visible) {
            Button("删除所选 \(selectedIDs.count) 条摘录", role: .destructive) {
                let targets = highlights.filter { selectedIDs.contains($0.id) }
                Task {
                    for item in targets {
                        try? await container.highlightStore.delete(id: item.id, bookUrl: item.bookUrl)
                    }
                    isSelecting = false
                    selectedIDs.removeAll()
                    await load()
                    Toast.show("已删除 \(targets.count) 条摘录")
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后不可恢复。")
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle("笔记与摘录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if activeTab != .review && activeTab != .bookmarks {
                    Button(isSelecting ? "完成" : "多选") {
                        isSelecting.toggle()
                        if !isSelecting { selectedIDs.removeAll() }
                    }
                    .font(.subheadline)
                }

                Menu {
                    Picker("排序方式", selection: $sortOrder) {
                        ForEach(SortOrder.allCases) { s in
                            Text(s.rawValue).tag(s)
                        }
                    }
                    Divider()
                    Button {
                        Task {
                            let md = await container.highlightStore.exportMarkdown(for: filtered)
                            guard !md.isEmpty else {
                                Toast.show("暂无可导出的划线笔记", kind: .information)
                                return
                            }
                            let fileURL = FileManager.default.temporaryDirectory
                                .appendingPathComponent("PureRead-Highlights.md")
                            try? Data(md.utf8).write(to: fileURL, options: .atomic)
                            exportedShareURL = fileURL
                        }
                    } label: {
                        Label("导出划线 Markdown 文件 (.md)", systemImage: "arrow.up.doc")
                    }
                    Button {
                        Task {
                            let md = await container.highlightStore.exportMarkdown(for: filtered)
                            if md.isEmpty {
                                Toast.show("暂无可导出的划线笔记", kind: .information)
                            } else {
                                UIPasteboard.general.string = md
                                Toast.show("已复制 Markdown 笔记（\(filtered.count) 条）")
                            }
                        }
                    } label: {
                        Label("复制划线 Markdown", systemImage: "doc.text")
                    }
                    Button {
                        let enc = JSONEncoder()
                        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                        if let d = try? enc.encode(filteredBookmarks) {
                            let fileURL = FileManager.default.temporaryDirectory
                                .appendingPathComponent("PureRead-Bookmarks.json")
                            try? d.write(to: fileURL, options: .atomic)
                            exportedShareURL = fileURL
                        }
                    } label: {
                        Label("导出书签 JSON 文件 (.json)", systemImage: "square.and.arrow.up.on.square")
                    }
                    Button {
                        let enc = JSONEncoder()
                        enc.outputFormatting = [.prettyPrinted]
                        if let d = try? enc.encode(filteredBookmarks), let s = String(data: d, encoding: .utf8) {
                            UIPasteboard.general.string = s
                            Toast.show("已复制书签 JSON（\(filteredBookmarks.count) 条）")
                        }
                    } label: {
                        Label("复制书签 JSON", systemImage: "bookmark")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { exportedShareURL != nil },
            set: { if !$0 { exportedShareURL = nil } }
        )) {
            if let shareURL = exportedShareURL {
                PureReadActivityShareSheet(items: [shareURL])
            }
        }
        .task { await load() }
        .onChange(of: container.privateBooks.map(\.bookUrl)) { _ in
            Task { await load() }
        }
        .sheet(item: $selectedForCard) { item in
            PureReadQuoteCardSheet(highlight: item)
        }
        .sheet(item: $editingHighlight) { item in
            PureReadHighlightEditorSheet(highlight: item) { updated in
                Task {
                    try? await container.highlightStore.upsert(updated)
                    await load()
                    Toast.show("摘录笔记已更新")
                }
            }
        }
        .fullScreenCover(item: $jumpTarget) { target in
            switch target.book.kind {
            case .localPDF:
                PureReadPDFReaderView(book: target.book).environmentObject(container)
            case .localComic:
                PureReadComicReaderView(book: target.book).environmentObject(container)
            default:
                PureReadReaderView(
                    book: target.book,
                    initialCorpusAnchor: target.initialCorpusAnchor
                ).environmentObject(container)
            }
        }
    }

    private var topSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(ReadingTheme.secondaryInk)
            TextField("搜索摘录、想法、书签或书名", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(ReadingTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var metricsStrip: some View {
        let noteCount = highlights.filter(\.hasNote).count
        return HStack(spacing: 0) {
            metricCell(value: "\(highlights.count)", label: "摘录")
            metricDivider
            metricCell(value: "\(noteCount)", label: "想法")
            metricDivider
            metricCell(value: "\(bookmarks.count)", label: "书签")
            metricDivider
            metricCell(value: "\(distinctBooks.count)", label: "书籍")
        }
        .padding(.vertical, 10)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 20)
    }

    private func metricCell(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(ReadingTheme.ink)
            Text(label)
                .font(.caption2)
                .foregroundStyle(ReadingTheme.secondaryInk)
        }
        .frame(maxWidth: .infinity)
    }

    private var metricDivider: some View {
        Rectangle()
            .fill(ReadingTheme.separator)
            .frame(width: 0.5, height: 22)
    }

    private var bookFilterOnlyRow: some View {
        HStack {
            bookFilterMenu
            Spacer()
            Text("\(filteredBookmarks.count) 个书签")
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    private var bookFilterMenu: some View {
        Menu {
            Button("全部书籍") { selectedBookName = nil }
            Divider()
            ForEach(distinctBooks, id: \.self) { name in
                Button {
                    selectedBookName = name
                } label: {
                    HStack {
                        Text(name)
                        if selectedBookName == name { Image(systemName: "checkmark") }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "books.vertical")
                    .font(.caption)
                Text("按书筛选：\(selectedBookName ?? "全部书籍")")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(ReadingTheme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(ReadingTheme.flatCard, in: Capsule())
        }
    }

    private var bookAndColorFilterRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                bookFilterMenu
                Spacer()
            }
            .padding(.horizontal, 20)

            HStack(spacing: 8) {
                compactPill("全部颜色", active: selectedColor == nil) {
                    quickOnlyNotes = false
                    selectedColor = nil
                }
                Rectangle()
                    .fill(ReadingTheme.separator)
                    .frame(width: 0.5, height: 18)
                    .padding(.horizontal, 2)

                HStack(spacing: 10) {
                    ForEach(HighlightColor.allCases, id: \.self) { color in
                        let active = selectedColor == color
                        Button {
                            selectedColor = (selectedColor == color) ? nil : color
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(swiftColor(color))
                                    .frame(width: 22, height: 22)
                                    .overlay {
                                        Circle()
                                            .strokeBorder(active ? ReadingTheme.accent : Color.black.opacity(0.08), lineWidth: active ? 2 : 0.5)
                                    }
                                if active {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 20)
        }
        .padding(.bottom, 10)
    }

    private func compactPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.weight(active ? .semibold : .regular))
            .foregroundStyle(active ? ReadingTheme.canvas : ReadingTheme.ink)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(active ? ReadingTheme.accent : ReadingTheme.flatCard, in: Capsule())
    }

    private var bookmarksListBody: some View {
        Group {
            if filteredBookmarks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "bookmark")
                        .font(.largeTitle)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Text("暂无书签")
                        .font(.headline)
                        .foregroundStyle(ReadingTheme.ink)
                    Text("在阅读页顶栏点击书签按钮收藏当前章节后，将实时汇总于此。")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(filteredBookmarks) { bm in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Image(systemName: "bookmark.fill")
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.coral)
                                    Text(bm.bookName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(ReadingTheme.ink)
                                    Text("· \(bm.chapterTitle)")
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                        .lineLimit(1)
                                    Spacer()
                                    Button("跳转") {
                                        jumpToBook(
                                            bookUrl: bm.bookUrl,
                                            bookName: bm.bookName,
                                            chapterIndex: bm.chapterIndex,
                                            chapterPosition: bm.chapterPosition
                                        )
                                    }
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(ReadingTheme.accent)
                                }
                                if !bm.excerpt.isEmpty {
                                    Text(bm.excerpt)
                                        .font(.subheadline)
                                        .foregroundStyle(ReadingTheme.ink)
                                        .lineLimit(3)
                                }
                                if !bm.note.isEmpty {
                                    Text(bm.note)
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.secondaryInk)
                                }
                            }
                                .padding(14)
                                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    jumpToBook(
                                        bookUrl: bm.bookUrl,
                                        bookName: bm.bookName,
                                        chapterIndex: bm.chapterIndex,
                                        chapterPosition: bm.chapterPosition
                                    )
                                }
                                .contextMenu {
                                Button {
                                    jumpToBook(
                                        bookUrl: bm.bookUrl,
                                        bookName: bm.bookName,
                                        chapterIndex: bm.chapterIndex,
                                        chapterPosition: bm.chapterPosition
                                    )
                                } label: {
                                    Label("跳转阅读该章", systemImage: "book")
                                }
                                Button {
                                    UIPasteboard.general.string = bm.excerpt.isEmpty ? bm.chapterTitle : bm.excerpt
                                    Toast.show("已复制书签内容")
                                } label: {
                                    Label("复制内容", systemImage: "doc.on.doc")
                                }
                                Button(role: .destructive) {
                                    Task {
                                        try? await container.libraryStore.deleteBookmark(id: bm.id)
                                        await load()
                                    }
                                } label: {
                                    Label("删除书签", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, container.audioController.hasActiveSession ? 96 : 24)
                }
            }
        }
    }

    private var highlightListBody: some View {
        Group {
            if filtered.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "highlighter")
                        .font(.largeTitle)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Text("暂无划线或阅读笔记")
                        .font(.headline)
                        .foregroundStyle(ReadingTheme.ink)
                    Text("在阅读正文中选中文字即可添加划线、写下批注或制作金句卡片。")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(filtered) { item in
                            highlightCard(item)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, container.audioController.hasActiveSession ? 96 : 24)
                }
                .readingDismissKeyboardOnScroll()
            }
        }
    }

    private func highlightCard(_ item: ReadingHighlight) -> some View {
        let picked = selectedIDs.contains(item.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if isSelecting {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(ReadingTheme.accent)
                }
                Circle()
                    .fill(swiftColor(item.color))
                    .frame(width: 9, height: 9)
                Text(item.bookName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Text("· \(item.chapterTitle)")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
                Spacer()
                if !isSelecting {
                    Button {
                        jumpToBook(
                            bookUrl: item.bookUrl,
                            bookName: item.bookName,
                            chapterIndex: item.chapterIndex,
                            chapterPosition: 0,
                            highlight: item
                        )
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    Button {
                        selectedForCard = item
                    } label: {
                        Image(systemName: "photo.on.rectangle")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(swiftColor(item.color))
                    .frame(width: 3)
                Text(item.quote)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.ink)
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if item.hasNote {
                Text(item.note)
                    .font(.footnote)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ReadingTheme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture {
            if isSelecting {
                if picked { selectedIDs.remove(item.id) } else { selectedIDs.insert(item.id) }
            } else {
                editingHighlight = item
            }
        }
        .contextMenu {
            Button {
                jumpToBook(
                    bookUrl: item.bookUrl,
                    bookName: item.bookName,
                    chapterIndex: item.chapterIndex,
                    chapterPosition: 0,
                    highlight: item
                )
            } label: {
                Label("跳转阅读该章", systemImage: "book")
            }
            Button {
                editingHighlight = item
            } label: {
                Label("编辑想法与配色", systemImage: "pencil")
            }
            Button {
                UIPasteboard.general.string = item.quote
                Toast.show("已复制摘录")
            } label: {
                Label("复制摘录", systemImage: "doc.on.doc")
            }
            Button {
                selectedForCard = item
            } label: {
                Label("生成金句卡片", systemImage: "photo.on.rectangle")
            }
            Button(role: .destructive) {
                Task {
                    try? await container.highlightStore.delete(id: item.id, bookUrl: item.bookUrl)
                    await load()
                }
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private var batchSelectBar: some View {
        HStack {
            Text("已选 \(selectedIDs.count) 条")
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.secondaryInk)
            Spacer()
            Button("复制 Markdown") {
                let targets = highlights.filter { selectedIDs.contains($0.id) }
                Task {
                    let md = await container.highlightStore.exportMarkdown(for: targets)
                    UIPasteboard.general.string = md
                    Toast.show("已复制所选 \(targets.count) 条 Markdown")
                }
            }
            .font(.subheadline)
            .disabled(selectedIDs.isEmpty)

            Button(role: .destructive) {
                showBatchDeleteConfirm = true
            } label: {
                Label("删除", systemImage: "trash")
            }
            .disabled(selectedIDs.isEmpty)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Rectangle().fill(ReadingTheme.separator).frame(height: 0.5) }
    }

    private var dailyReviewDeck: some View {
        VStack(spacing: 18) {
            if highlights.isEmpty {
                Spacer()
                Text("积累阅读摘录后，这里将每日为你随机重温金句。")
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                Spacer()
            } else {
                let item = highlights[reviewIndex % highlights.count]
                Spacer(minLength: 8)
                VStack(alignment: .leading, spacing: 16) {
                    Text("每日重温 · \(reviewIndex % highlights.count + 1) / \(highlights.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Text("“\(item.quote)”")
                        .font(.system(.title3, design: .serif))
                        .foregroundStyle(ReadingTheme.ink)
                        .lineSpacing(6)
                    if item.hasNote {
                        Text(item.note)
                            .font(.subheadline)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    Divider()
                    Text("—— 《\(item.bookName)》· \(item.chapterTitle)")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .padding(24)
                .frame(maxWidth: 640, alignment: .leading)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.horizontal, 20)
                .offset(x: reviewDragOffset)
                .rotationEffect(.degrees(Double(reviewDragOffset) * 0.02))
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { val in
                            guard abs(val.translation.width) > abs(val.translation.height) else { return }
                            reviewDragOffset = val.translation.width
                        }
                        .onEnded { val in
                            let dx = val.translation.width
                            let predicted = val.predictedEndTranslation.width
                            if dx < -55 || predicted < -120 {
                                withAnimation(PRMotion.snappy) {
                                    reviewIndex = (reviewIndex + 1) % highlights.count
                                    reviewDragOffset = 0
                                }
                            } else if dx > 55 || predicted > 120 {
                                withAnimation(PRMotion.snappy) {
                                    reviewIndex = (reviewIndex - 1 + highlights.count) % highlights.count
                                    reviewDragOffset = 0
                                }
                            } else {
                                withAnimation(PRMotion.snappy) {
                                    reviewDragOffset = 0
                                }
                            }
                        }
                )

                HStack(spacing: 14) {
                    Button("上一条") {
                        withAnimation(PRMotion.snappy) {
                            reviewIndex = (reviewIndex - 1 + highlights.count) % highlights.count
                        }
                    }
                    .readingSecondaryButtonStyle()

                    Button("生成卡片") {
                        selectedForCard = item
                    }
                    .readingProminentButtonStyle()

                    Button("下一条") {
                        withAnimation(PRMotion.snappy) {
                            reviewIndex = (reviewIndex + 1) % highlights.count
                        }
                    }
                    .readingSecondaryButtonStyle()
                }
                Spacer()
            }
        }
    }

    private func jumpToBook(
        bookUrl: String,
        bookName: String,
        chapterIndex: Int,
        chapterPosition: Int = 0,
        highlight: ReadingHighlight? = nil
    ) {
        let privateBookURLs = Set(container.privateBooks.map(\.bookUrl))
        guard !privateBookURLs.contains(bookUrl) else {
            Toast.show("书架中未找到《\(bookName)》", kind: .warning)
            return
        }
        if var found = container.books.first(where: { $0.bookUrl == bookUrl })
            ?? container.books.first(where: { $0.name == bookName }) {
            let safeChapterIndex = max(0, chapterIndex)
            found.currentChapterIndex = safeChapterIndex
            found.currentChapterPosition = max(0, chapterPosition)
            let anchor: CorpusAnchor?
            if let highlight, found.kind != .localPDF, found.kind != .localComic {
                let trimmedQuote = highlight.quote.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedQuote.isEmpty {
                    anchor = CorpusAnchor(
                        ord: Int32(clamping: safeChapterIndex * 1024),
                        quote: trimmedQuote,
                        prefix8: String(highlight.prefix.suffix(8)),
                        suffix8: String(highlight.suffix.prefix(8)),
                        u16Hint: Int32(clamping: max(0, highlight.startOffset))
                    )
                } else {
                    anchor = nil
                }
            } else {
                anchor = nil
            }
            jumpTarget = JumpTarget(book: found, initialCorpusAnchor: anchor)
        } else {
            Toast.show("书架中未找到《\(bookName)》", kind: .warning)
        }
    }

    private func swiftColor(_ color: HighlightColor) -> Color {
        let rgb = color.rgb(isDark: colorScheme == .dark)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    private func load() async {
        let privateBookURLs = Set(container.privateBooks.map(\.bookUrl))
        let allHighlights = (try? await container.highlightStore.allHighlights()) ?? []
        let allBookmarks = (try? await container.libraryStore.loadBookmarks()) ?? []
        highlights = allHighlights.filter { !privateBookURLs.contains($0.bookUrl) }
        bookmarks = allBookmarks.filter { !privateBookURLs.contains($0.bookUrl) }
    }
}

private struct PureReadHighlightEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let highlight: ReadingHighlight
    let onSave: (ReadingHighlight) -> Void

    @State private var note: String
    @State private var color: HighlightColor
    @State private var style: HighlightStyle

    init(highlight: ReadingHighlight, onSave: @escaping (ReadingHighlight) -> Void) {
        self.highlight = highlight
        self.onSave = onSave
        _note = State(initialValue: highlight.note)
        _color = State(initialValue: highlight.color)
        _style = State(initialValue: highlight.style)
    }

    var body: some View {
        ReadingNavigationStack {
            Form {
                Section("原文摘录") {
                    Text(highlight.quote).font(.subheadline)
                }
                Section("配色与样式") {
                    Picker("颜色", selection: $color) {
                        ForEach(HighlightColor.allCases, id: \.self) { c in
                            Text(c.displayName).tag(c)
                        }
                    }
                    Picker("样式", selection: $style) {
                        ForEach(HighlightStyle.allCases, id: \.self) { s in
                            Text(s.displayName).tag(s)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section("想法批注") {
                    TextEditor(text: $note).frame(minHeight: 100)
                }
            }
            .navigationTitle("编辑摘录与想法")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var copy = highlight
                        copy.note = note
                        copy.color = color
                        copy.style = style
                        copy.updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
                        onSave(copy)
                        dismiss()
                    }
                }
            }
        }
    }
}

/// 知识库金句分享入口：统一复用出版级四模板金句卡片页。
struct PureReadQuoteCardSheet: View {
    let highlight: ReadingHighlight

    var body: some View {
        PureReadReaderQuoteCardSheet(highlight: highlight)
    }
}

struct PureReadActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
