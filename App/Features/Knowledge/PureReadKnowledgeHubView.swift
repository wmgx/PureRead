import PureReadFoundation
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

    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var container: PureReadAppContainer

    @State private var highlights: [ReadingHighlight] = []
    @State private var activeTab: HubTab = .all
    @State private var searchText = ""
    @State private var selectedColor: HighlightColor? = nil
    @State private var selectedBookName: String? = nil
    @State private var quickOnlyNotes = false
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var selectedForCard: ReadingHighlight? = nil
    @State private var reviewIndex: Int = 0

    private var distinctBooks: [String] {
        Array(Set(highlights.map(\.bookName))).sorted()
    }

    private var filtered: [ReadingHighlight] {
        highlights.filter { item in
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
    }

    var body: some View {
        VStack(spacing: 0) {
            topSearchBar
            fullBleedMetricsStrip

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
                bookmarksPlaceholder
            } else {
                bookAndColorFilterRows
                highlightListBody
            }

            if isSelecting {
                batchSelectBar
            }
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle("笔记与摘录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(isSelecting ? "完成" : "多选") {
                    isSelecting.toggle()
                    if !isSelecting { selectedIDs.removeAll() }
                }
                .font(.subheadline)

                Button {
                    Task {
                        let md = await container.highlightStore.exportMarkdown(for: filtered)
                        if md.isEmpty {
                            Toast.show("暂无可导出的笔记", kind: .information)
                        } else {
                            UIPasteboard.general.string = md
                            Toast.show("已复制 Markdown 笔记（\(filtered.count) 条）")
                        }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(filtered.isEmpty)
            }
        }
        .task { await load() }
        .sheet(item: $selectedForCard) { item in
            PureReadQuoteCardSheet(highlight: item)
        }
    }

    private var topSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(ReadingTheme.secondaryInk)
            TextField("搜索摘录、想法、标签或书名", text: $searchText)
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
        .frame(height: 38)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var fullBleedMetricsStrip: some View {
        let noteCount = highlights.filter(\.hasNote).count
        return HStack(spacing: 0) {
            metricCell(value: "\(highlights.count)", label: "摘录")
            metricDivider
            metricCell(value: "\(noteCount)", label: "想法")
            metricDivider
            metricCell(value: "0", label: "书签")
            metricDivider
            metricCell(value: "\(distinctBooks.count)", label: "书籍")
        }
        .padding(.vertical, 10)
        .background(ReadingTheme.flatCard.opacity(0.85))
        .overlay(alignment: .top) { Rectangle().fill(ReadingTheme.separator.opacity(0.6)).frame(height: 0.5) }
        .overlay(alignment: .bottom) { Rectangle().fill(ReadingTheme.separator.opacity(0.6)).frame(height: 0.5) }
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

    private var bookAndColorFilterRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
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
                Spacer()
            }
            .padding(.horizontal, 20)

            HStack(spacing: 8) {
                compactPill("全部", active: !quickOnlyNotes && selectedColor == nil) {
                    quickOnlyNotes = false
                    selectedColor = nil
                }
                compactPill("有想法", active: quickOnlyNotes) {
                    quickOnlyNotes.toggle()
                }
                Rectangle()
                    .fill(ReadingTheme.separator)
                    .frame(width: 0.5, height: 18)
                    .padding(.horizontal, 2)

                // 5 枚紧凑纯色圆点（一屏完整展示，零裁切）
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

    private var bookmarksPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "bookmark")
                .font(.largeTitle)
                .foregroundStyle(ReadingTheme.secondaryInk)
            Text("暂无书签")
                .font(.headline)
                .foregroundStyle(ReadingTheme.ink)
            Text("在阅读器菜单中收藏关键页码后将汇总于此。")
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                Button {
                    selectedForCard = item
                } label: {
                    Image(systemName: "photo.on.rectangle")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .buttonStyle(.plain)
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
            guard isSelecting else { return }
            if picked { selectedIDs.remove(item.id) } else { selectedIDs.insert(item.id) }
        }
        .contextMenu {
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
            Button(role: .destructive) {
                let targets = highlights.filter { selectedIDs.contains($0.id) }
                Task {
                    for item in targets {
                        try? await container.highlightStore.delete(id: item.id, bookUrl: item.bookUrl)
                    }
                    isSelecting = false
                    selectedIDs.removeAll()
                    await load()
                }
            } label: {
                Label("删除所选", systemImage: "trash")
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

                HStack(spacing: 14) {
                    Button("上一条") {
                        reviewIndex = (reviewIndex - 1 + highlights.count) % highlights.count
                    }
                    .readingSecondaryButtonStyle()

                    Button("生成卡片") {
                        selectedForCard = item
                    }
                    .readingProminentButtonStyle()

                    Button("下一条") {
                        reviewIndex = (reviewIndex + 1) % highlights.count
                    }
                    .readingSecondaryButtonStyle()
                }
                Spacer()
            }
        }
    }

    private func swiftColor(_ color: HighlightColor) -> Color {
        let rgb = color.rgb(isDark: colorScheme == .dark)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    private func load() async {
        highlights = (try? await container.highlightStore.allHighlights()) ?? []
    }
}

/// 金句卡片预览与真图片渲染分享页（支持保存/分享高清图片或复制文本）。
struct PureReadQuoteCardSheet: View {
    @Environment(\.dismiss) private var dismiss
    let highlight: ReadingHighlight
    @State private var templateIndex: Int = 0
    @State private var shareImage: UIImage? = nil
    @State private var showShareSheet = false

    private let templates: [(name: String, bg: Color, uiBg: UIColor, fg: Color, uiFg: UIColor)] = [
        ("宣纸", Color(red: 0.97, green: 0.95, blue: 0.90), UIColor(red: 0.97, green: 0.95, blue: 0.90, alpha: 1), Color(red: 0.16, green: 0.15, blue: 0.14), UIColor(red: 0.16, green: 0.15, blue: 0.14, alpha: 1)),
        ("素白", Color.white, .white, Color(red: 0.10, green: 0.10, blue: 0.12), UIColor(red: 0.10, green: 0.10, blue: 0.12, alpha: 1)),
        ("墨夜", Color(red: 0.11, green: 0.12, blue: 0.14), UIColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1), Color(red: 0.90, green: 0.90, blue: 0.92), UIColor(red: 0.90, green: 0.90, blue: 0.92, alpha: 1))
    ]

    var body: some View {
        let tpl = templates[templateIndex]
        ReadingNavigationStack {
            VStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("“")
                        .font(.system(size: 40, weight: .bold, design: .serif))
                        .foregroundStyle(tpl.fg.opacity(0.32))
                    Text(highlight.quote)
                        .font(.system(size: 18, weight: .regular, design: .serif))
                        .lineSpacing(7)
                        .foregroundStyle(tpl.fg)
                    if highlight.hasNote {
                        Text(highlight.note)
                            .font(.footnote)
                            .foregroundStyle(tpl.fg.opacity(0.72))
                    }
                    Divider().overlay(tpl.fg.opacity(0.18))
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("《\(highlight.bookName)》")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(tpl.fg)
                            Text(highlight.chapterTitle)
                                .font(.caption2)
                                .foregroundStyle(tpl.fg.opacity(0.65))
                        }
                        Spacer()
                        Text("纯阅 PureRead")
                            .font(.caption2)
                            .foregroundStyle(tpl.fg.opacity(0.48))
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tpl.bg, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(ReadingTheme.separator.opacity(0.4), lineWidth: 0.6)
                }
                .shadow(color: .black.opacity(0.10), radius: 16, y: 8)
                .padding(.horizontal)

                HStack(spacing: 10) {
                    ForEach(templates.indices, id: \.self) { idx in
                        Button(templates[idx].name) {
                            templateIndex = idx
                        }
                        .readingChoiceButtonStyle(isSelected: templateIndex == idx)
                    }
                }

                HStack(spacing: 12) {
                    Button {
                        shareImage = renderQuoteImage(template: tpl)
                        showShareSheet = shareImage != nil
                    } label: {
                        Label("分享图片", systemImage: "square.and.arrow.up")
                    }
                    .readingProminentButtonStyle()

                    Button {
                        let text = "「\(highlight.quote)」\n—— 《\(highlight.bookName)》· \(highlight.chapterTitle)"
                        UIPasteboard.general.string = text
                        Toast.show("已复制金句文本")
                    } label: {
                        Label("复制文本", systemImage: "doc.on.doc")
                    }
                    .readingSecondaryButtonStyle()
                }
            }
            .padding(.vertical)
            .navigationTitle("金句卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                if let shareImage {
                    PureReadActivityShareSheet(items: [shareImage])
                }
            }
        }
    }

    private func renderQuoteImage(template: (name: String, bg: Color, uiBg: UIColor, fg: Color, uiFg: UIColor)) -> UIImage {
        let width: CGFloat = 1080
        let padding: CGFloat = 84
        let contentWidth = width - padding * 2

        let quoteStyle = NSMutableParagraphStyle()
        quoteStyle.lineSpacing = 18
        let quoteAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont(descriptor: UIFontDescriptor.preferredFontDescriptor(withTextStyle: .title2).withDesign(.serif) ?? UIFontDescriptor(), size: 42),
            .foregroundColor: template.uiFg,
            .paragraphStyle: quoteStyle
        ]
        let quoteRect = (highlight.quote as NSString).boundingRect(
            with: CGSize(width: contentWidth, height: 2400),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: quoteAttrs,
            context: nil
        )
        let totalHeight = max(720, ceil(quoteRect.height) + 380)

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: totalHeight))
        return renderer.image { ctx in
            template.uiBg.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: totalHeight))

            let markAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 96),
                .foregroundColor: template.uiFg.withAlphaComponent(0.22)
            ]
            ("“" as NSString).draw(at: CGPoint(x: padding, y: 64), withAttributes: markAttrs)

            (highlight.quote as NSString).draw(
                in: CGRect(x: padding, y: 170, width: contentWidth, height: quoteRect.height + 20),
                withAttributes: quoteAttrs
            )

            let footerY = totalHeight - 130
            template.uiFg.withAlphaComponent(0.18).setFill()
            ctx.fill(CGRect(x: padding, y: footerY - 24, width: contentWidth, height: 1.5))

            let metaAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 28, weight: .semibold),
                .foregroundColor: template.uiFg.withAlphaComponent(0.82)
            ]
            ("《\(highlight.bookName)》· \(highlight.chapterTitle)" as NSString).draw(
                at: CGPoint(x: padding, y: footerY),
                withAttributes: metaAttrs
            )
            let brandAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 24),
                .foregroundColor: template.uiFg.withAlphaComponent(0.45)
            ]
            ("纯阅 PureRead" as NSString).draw(at: CGPoint(x: width - padding - 180, y: footerY + 4), withAttributes: brandAttrs)
        }
    }
}

struct PureReadActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
