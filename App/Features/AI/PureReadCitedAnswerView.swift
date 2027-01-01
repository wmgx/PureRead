import SwiftUI
import PureReadAI

struct PureReadCitedAnswerView: View {
    let raw: String
    var ink: Color = ReadingTheme.ink
    var secondaryInk: Color = ReadingTheme.secondaryInk

    var onExpandCitations: (() -> Void)? = nil
    var actions: PureReadAnswerRating?
    var citationColor: Color?
    var cursorOpacity: Double?
    let context: PureReadCompanionContext
    var anchor: PureReadReadingAnchor?

    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .subheadline)
    private var fontSize = PureReadCompanionContext.conversationFontSize
    @State private var citationSheet: CitationSheetSelection?

    var body: some View {
        let answer = PureReadCitedAnswer.parse(raw, linkMarkers: true)
        let scale = fontSize / max(1, context.typography.fontSize)
        let font = context.bodyFont(size: fontSize)
        VStack(alignment: .leading, spacing: actions == nil ? 10 : 8) {
            PureReadMarkdownText(
                answer.body,
                font: font,
                headingFont: font,
                lineSpacing: context.typography.lineSpacing * scale,
                foregroundColor: ink,
                blockSpacing: context.typography.paragraphSpacing * scale,
                citationColor: citationColor ?? ReadingTheme.companionBlue,
                cursorOpacity: cursorOpacity
            )
                .environment(\.openURL, OpenURLAction { url in
                    guard url.scheme == "pureread", url.host == "answer-citation" else {
                        openURL(url)
                        return .handled
                    }
                    if let id = Int(url.lastPathComponent), answer.citations.contains(where: { $0.id == id }) {
                        openCitations(id)
                    }
                    return .handled
                })
            if actions != nil || !answer.citations.isEmpty {
                HStack(spacing: 8) {
                    if let actions { actions }
                    Spacer(minLength: 4)
                    if !answer.citations.isEmpty {
                        Button {
                            PRHaptics.selection()
                            openCitations(nil)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "text.quote")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("出处 \(answer.citations.count)")
                                    .font(.caption.weight(.medium))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(ReadingTheme.companionMuted)
                            }
                            .foregroundStyle(ReadingTheme.companionBlue)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看 \(answer.citations.count) 处原文出处")
                    }
                }
            }
        }
        .sheet(item: $citationSheet) { selection in
            PureReadCitationSheet(citations: answer.citations, selection: selection, context: context, anchor: anchor)
        }
    }

    private func openCitations(_ id: Int?) {
        onExpandCitations?()
        citationSheet = CitationSheetSelection(citationID: id)
    }
}

private struct CitationSheetSelection: Identifiable {
    let id = UUID()
    let citationID: Int?
}

private struct PureReadCitationSheet: View {
    let citations: [PureReadCitedAnswer.Citation]
    let selection: CitationSheetSelection
    let context: PureReadCompanionContext?
    let anchor: PureReadReadingAnchor?

    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var bodyScale: CGFloat = 1
    @State private var passages: [Int: Passage] = [:]

    private struct Passage {
        let chapter: Int
        let before: String
        let quote: String
        let after: String
        let jumpText: String
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("原文出处")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 16)
                .padding(.bottom, 10)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(citations) { citation in
                            citationRow(citation).id(citation.id)
                        }
                    }
                    .padding(16)
                }
                .task {
                    // 保持已点击的条目在顶部，即使原文段落加载后改变了行高。
                    if let id = selection.citationID { proxy.scrollTo(id, anchor: .top) }
                    for citation in citations {
                        guard !Task.isCancelled else { return }
                        if let passage = await loadPassage(citation) {
                            passages[citation.id] = passage
                            if let id = selection.citationID { proxy.scrollTo(id, anchor: .top) }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ReadingTheme.companionPaper.ignoresSafeArea())
        .accessibilityAction(.escape) { dismiss() }
        .modifier(CompanionCitationDetents())
    }

    private func citationRow(_ citation: PureReadCitedAnswer.Citation) -> some View {
        let passage = passages[citation.id]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(citation.id).").foregroundStyle(ReadingTheme.companionBlue)
                Text(chapterLabel(citation, index: passage?.chapter))
                Spacer(minLength: 8)
                if let passage, let jump = context?.onJumpToText {
                    Button("跳到原文") {
                        dismiss()
                        jump(passage.chapter, passage.jumpText)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.companionBlue)
                }
            }
            .font(.subheadline.weight(.semibold))
            Text(highlighted(citation.quote, passage: passage))
                .font(context?.bodyFont(scale: bodyScale) ?? .body)
                .lineSpacing((context?.typography.lineSpacing ?? 6) * bodyScale)
                .foregroundStyle(ReadingTheme.ink)
                .textSelection(.enabled)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private func chapterLabel(_ citation: PureReadCitedAnswer.Citation, index: Int?) -> String {
        guard let index else { return citation.chapter }
        let number = "第 \(index + 1) 章"
        if citation.chapter.replacingOccurrences(of: " ", with: "") == "第\(index + 1)章" { return number }
        return "\(number) · \(citation.chapter)"
    }

    private func highlighted(_ quote: String, passage: Passage?) -> AttributedString {
        var emphasis = AttributedString(passage?.quote ?? quote)
        emphasis.backgroundColor = ReadingTheme.companionBlue.opacity(0.18)
        return AttributedString(passage?.before ?? "") + emphasis + AttributedString(passage?.after ?? "")
    }

    private func loadPassage(_ citation: PureReadCitedAnswer.Citation) async -> Passage? {
        guard let context else { return nil }
        let limit = anchor ?? context.anchor
        let title = citation.chapter.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = context.source
        let candidates = citation.chapterIndex.map { [$0] } ?? source.chapterTitles.indices.reversed().filter {
            source.title($0).trimmingCharacters(in: .whitespacesAndNewlines) == title
        }
        for chapter in candidates where chapter <= limit.chapterIndex && source.isRead(chapter, at: context.anchor) {
            guard !Task.isCancelled else { return nil }
            let full: String
            if chapter == context.anchor.chapterIndex, let text = context.currentChapterText {
                full = text
            } else {
                full = await context.source.loadText(chapter) ?? ""
            }
            let turnEnd = chapter == limit.chapterIndex ? limit.charOffset : full.count
            let currentEnd = chapter == context.anchor.chapterIndex ? context.anchor.charOffset : full.count
            let text = String(full.prefix(max(0, min(turnEnd, currentEnd))))
            guard let range = PureReadCitedAnswer.quoteRange(citation.quote, in: text) else { continue }
            let paragraph = text.paragraphRange(for: range)
            return Passage(chapter: chapter, before: String(text[paragraph.lowerBound..<range.lowerBound]),
                           quote: String(text[range]), after: String(text[range.upperBound..<paragraph.upperBound]),
                           jumpText: String(text[paragraph]).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }
}

private struct CompanionCitationDetents: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16, *) {
            content.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}

struct PureReadAnswerRating: View {
    let context: PureReadCompanionContext
    let id: UUID
    let chapter: Int
    let feature: PureReadUsageFeature

    var onSave: (() -> Void)? = nil
    var onCopy: (() -> Void)? = nil
    var onCopyFull: (() -> Void)? = nil
    var onRegenerate: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var isSaved = false
    var canMutate = true
    var externalRating: Binding<Bool?>? = nil
    var compact = false

    @State private var localRating: Bool?
    @State private var copied = false

    private var currentRating: Bool? {
        externalRating?.wrappedValue ?? localRating
    }

    private func toggleRating(_ positive: Bool) {
        PRHaptics.selection()
        let next: Bool? = currentRating == positive ? nil : positive
        if let externalRating {
            externalRating.wrappedValue = next
        } else {
            localRating = next
        }
        if let next {
            context.track(.rating, chapter: chapter, result: next, answerID: id, feature: feature)
        }
    }

    private var actionInk: Color { compact ? ReadingTheme.ink.opacity(0.48) : ReadingTheme.tertiaryInk }
    private var iconFont: Font { compact ? .system(size: 14, weight: .regular) : .caption2 }
    private var hitWidth: CGFloat { compact ? 34 : 38 }
    private var hitHeight: CGFloat { compact ? 38 : 30 }

    var body: some View {
        HStack(spacing: compact ? 2 : 2) {
            if let onCopy {
                Button {
                    PRHaptics.selection()
                    onCopy()
                    withAnimation(PRMotion.quickFade) { copied = true }
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_800_000_000)
                        withAnimation(PRMotion.quickFade) { copied = false }
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(iconFont)
                        .foregroundStyle(copied ? ReadingTheme.statusHealthy : actionInk)
                        .frame(minWidth: hitWidth, minHeight: hitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(copied ? "已复制回答" : "复制回答")
            }

            if let onRegenerate, !compact {
                Button {
                    PRHaptics.tap(intensity: 0.8)
                    onRegenerate()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(iconFont)
                        .foregroundStyle(actionInk)
                        .frame(minWidth: hitWidth, minHeight: hitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canMutate)
                .opacity(canMutate ? 1 : 0.4)
                .accessibilityLabel("重新生成")
            }

            if let onSave {
                Button {
                    PRHaptics.selection()
                    onSave()
                } label: {
                    Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                        .font(iconFont)
                        .foregroundStyle(isSaved ? ReadingTheme.companionBlue : actionInk)
                        .frame(minWidth: hitWidth, minHeight: hitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSaved ? "已存为笔记" : "存为笔记")
            }

            ForEach(compact ? [] : [true, false], id: \.self) { positive in
                let selected = currentRating == positive
                Button {
                    toggleRating(positive)
                } label: {
                    Image(systemName: positive
                          ? (selected ? "hand.thumbsup.fill" : "hand.thumbsup")
                          : (selected ? "hand.thumbsdown.fill" : "hand.thumbsdown"))
                        .font(iconFont)
                        .foregroundStyle(selected ? ReadingTheme.companionBlue : actionInk)
                        .frame(minWidth: hitWidth, minHeight: hitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(positive ? "回答有帮助" : "回答没有帮助")
            }

            if onCopyFull != nil || onDelete != nil {
                Menu {
                    if compact {
                        if let onRegenerate {
                            Button {
                                PRHaptics.tap(intensity: 0.8)
                                onRegenerate()
                            } label: {
                                Label("重新生成", systemImage: "arrow.clockwise")
                            }
                            .disabled(!canMutate)
                        }
                        ForEach([true, false], id: \.self) { positive in
                            Button { toggleRating(positive) } label: {
                                Label(positive ? "回答有帮助" : "回答没有帮助",
                                      systemImage: (positive ? "hand.thumbsup" : "hand.thumbsdown")
                                          + (currentRating == positive ? ".fill" : ""))
                            }
                        }
                        Divider()
                    }
                    if let onCopyFull {
                        Button {
                            PRHaptics.selection()
                            onCopyFull()
                        } label: {
                            Label("复制原文及出处", systemImage: "doc.plaintext")
                        }
                    }
                    if let onDelete {
                        Button(role: .destructive) {
                            PRHaptics.tap(intensity: 0.7)
                            onDelete()
                        } label: {
                            Label("删除此轮对话", systemImage: "trash")
                        }
                        .disabled(!canMutate)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(iconFont)
                        .foregroundStyle(actionInk)
                        .frame(minWidth: hitWidth, minHeight: hitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更多回答操作")
            }
        }
    }
}
