import PureReadAI
import SwiftUI

// 通用 AI 展示组件：流式折行布局、标签胶囊、Markdown 渲染、可折叠思考过程。


@available(iOS 16.0, *)
private struct PureReadNativeFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> (rows: [[(index: Int, size: CGSize)]], totalHeight: CGFloat, maxRowWidth: CGFloat) {
        let limit = maxWidth > 1 ? maxWidth : .greatestFiniteMagnitude
        let itemProposal = ProposedViewSize(width: limit.isFinite ? limit : nil, height: nil)
        var rows: [[(index: Int, size: CGSize)]] = []
        var currentRow: [(index: Int, size: CGSize)] = []
        var currentX: CGFloat = 0
        var currentRowH: CGFloat = 0
        var totalH: CGFloat = 0
        var widest: CGFloat = 0

        for (idx, subview) in subviews.enumerated() {
            var size = subview.sizeThatFits(itemProposal)
            if limit.isFinite && size.width > limit {
                size.width = limit
            }
            if !currentRow.isEmpty && currentX + horizontalSpacing + size.width > limit {
                rows.append(currentRow)
                totalH += currentRowH + verticalSpacing
                widest = max(widest, currentX)
                currentRow = [(idx, size)]
                currentX = size.width
                currentRowH = size.height
            } else {
                if !currentRow.isEmpty { currentX += horizontalSpacing }
                currentRow.append((idx, size))
                currentX += size.width
                currentRowH = max(currentRowH, size.height)
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
            totalH += currentRowH
            widest = max(widest, currentX)
        }
        return (rows, totalH, widest)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedW = proposal.width ?? .greatestFiniteMagnitude
        let computed = computeRows(maxWidth: proposedW, subviews: subviews)
        let resolvedW = proposedW.isFinite ? proposedW : computed.maxRowWidth
        return CGSize(width: max(0, resolvedW), height: max(0, computed.totalHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let computed = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in computed.rows {
            let rowH = row.map(\.size.height).max() ?? 0
            var x = bounds.minX
            for item in row {
                let offsetY = y + (rowH - item.size.height) * 0.5
                subviews[item.index].place(
                    at: CGPoint(x: x, y: offsetY),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + horizontalSpacing
            }
            y += rowH + verticalSpacing
        }
    }
}

struct PureReadFlowWrap<Content: View>: View {
    var spacing: CGFloat = 6
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 16.0, *) {
            PureReadNativeFlowLayout(horizontalSpacing: spacing, verticalSpacing: spacing) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: spacing) {
                    content()
                }
            }
        }
    }
}

struct PureReadTagChipsStrip<Data: RandomAccessCollection, ID: Hashable, ChipContent: View>: View {
    let items: Data
    let id: KeyPath<Data.Element, ID>
    var spacing: CGFloat = 6
    @ViewBuilder let chip: (Data.Element) -> ChipContent

    init(
        items: Data,
        id: KeyPath<Data.Element, ID>,
        spacing: CGFloat = 6,
        @ViewBuilder chip: @escaping (Data.Element) -> ChipContent
    ) {
        self.items = items
        self.id = id
        self.spacing = spacing
        self.chip = chip
    }

    var body: some View {
        PureReadFlowWrap(spacing: spacing) {
            ForEach(items, id: id) { item in
                chip(item)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension PureReadTagChipsStrip where Data.Element: Identifiable, ID == Data.Element.ID {
    init(
        items: Data,
        spacing: CGFloat = 6,
        @ViewBuilder chip: @escaping (Data.Element) -> ChipContent
    ) {
        self.items = items
        self.id = \.id
        self.spacing = spacing
        self.chip = chip
    }
}

struct PureReadMarkdownText: View {
    let raw: String
    var font: Font
    var headingFont: Font = .subheadline
    var lineSpacing: CGFloat
    var foregroundColor: Color
    var blockSpacing: CGFloat = 7
    var citationColor: Color?
    var cursorOpacity: Double?

    init(
        _ raw: String,
        font: Font = .subheadline,
        headingFont: Font = .subheadline,
        lineSpacing: CGFloat = 5,
        foregroundColor: Color = ReadingTheme.ink,
        blockSpacing: CGFloat = 7,
        citationColor: Color? = nil,
        cursorOpacity: Double? = nil
    ) {
        self.raw = raw
        self.blockSpacing = blockSpacing
        self.citationColor = citationColor
        self.cursorOpacity = cursorOpacity
        self.font = font
        self.headingFont = headingFont
        self.lineSpacing = lineSpacing
        self.foregroundColor = foregroundColor
    }

    init(
        _ raw: String,
        baseFont: Font,
        lineSpacing: CGFloat = 5,
        foregroundColor: Color = ReadingTheme.ink
    ) {
        self.raw = raw
        self.font = baseFont
        self.lineSpacing = lineSpacing
        self.foregroundColor = foregroundColor
    }

    var body: some View {
        let blocks = PureReadAIMarkdownParser.parse(raw)
        VStack(alignment: .leading, spacing: blockSpacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                blockView(block, cursor: index == blocks.count - 1 ? cursorOpacity : nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: PureReadAIMarkdownBlock, cursor: Double?) -> some View {
        switch block {
        case .heading(let level, let runs):
            inlineText(from: runs, baseFont: headingFont.weight(level <= 2 ? .bold : .semibold), cursor: cursor)
                .foregroundStyle(foregroundColor)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 3)

        case .paragraph(let runs):
            inlineText(from: runs, baseFont: font, cursor: cursor)
                .lineSpacing(lineSpacing)
                .foregroundStyle(foregroundColor)
                .fixedSize(horizontal: false, vertical: true)

        case .listItem(let indent, let marker, let checked, let runs):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let checked {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(checked ? ReadingTheme.accent : ReadingTheme.secondaryInk)
                } else {
                    Text(marker)
                        .font(font.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                }
                inlineText(from: runs, baseFont: font, cursor: cursor)
                    .lineSpacing(lineSpacing)
                    .foregroundStyle(foregroundColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 14 + 2)

        case .blockquote(let paragraphs):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(ReadingTheme.accent.opacity(0.55))
                    .frame(width: 2.5)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { index, runs in
                        inlineText(from: runs, baseFont: font, cursor: index == paragraphs.count - 1 ? cursor : nil)
                            .lineSpacing(lineSpacing)
                            .foregroundStyle(foregroundColor.opacity(0.84))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, 2)

        case .codeBlock(let language, let code):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text((language?.isEmpty == false) ? language! : "代码")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                    Spacer()
                    PureReadCodeCopyButton(code: code)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    (Text(code) + cursorText(cursor))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(foregroundColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.surface.opacity(0.88), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(ReadingTheme.separator.opacity(0.65), lineWidth: 0.5)
            }

        case .table(let headers, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    tableRow(cells: headers, isHeader: true)
                    ForEach(Array(rows.enumerated()), id: \.offset) { idx, row in
                        Divider()
                        tableRow(cells: row, isHeader: false)
                            .background(idx.isMultiple(of: 2) ? Color.clear : ReadingTheme.surface.opacity(0.45))
                    }
                }
                .background(ReadingTheme.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(ReadingTheme.separator.opacity(0.75), lineWidth: 0.5)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

        case .divider:
            Divider()
                .padding(.vertical, 2)
        }
    }

    private func tableRow(cells: [[PureReadAIMarkdownInlineRun]], isHeader: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { idx, runs in
                if idx > 0 {
                    Rectangle()
                        .fill(ReadingTheme.separator.opacity(0.5))
                        .frame(width: 0.5)
                }
                inlineText(from: runs, baseFont: isHeader ? .caption.weight(.semibold) : .caption)
                    .foregroundStyle(foregroundColor)
                    .frame(minWidth: 72, maxWidth: 180, alignment: .leading)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
            }
        }
    }

    private func inlineText(from runs: [PureReadAIMarkdownInlineRun], baseFont: Font, cursor: Double? = nil) -> Text {
        Text(makeAttributedString(from: runs, baseFont: baseFont)) + cursorText(cursor)
    }

    private func cursorText(_ opacity: Double?) -> Text {
        guard let opacity else { return Text("") }
        return Text("▍").foregroundColor(ReadingTheme.companionBlue.opacity(opacity))
    }

    private func makeAttributedString(from runs: [PureReadAIMarkdownInlineRun], baseFont: Font) -> AttributedString {
        var result = AttributedString()
        for run in runs {
            var segment = AttributedString(run.text)
            if run.style.contains(.code) {
                segment.font = .system(.footnote, design: .monospaced)
                segment.foregroundColor = ReadingTheme.accent
                segment.backgroundColor = ReadingTheme.accent.opacity(0.11)
            } else {
                var resolvedFont = baseFont
                if run.style.contains(.bold) {
                    resolvedFont = resolvedFont.bold()
                }
                if run.style.contains(.italic) {
                    resolvedFont = resolvedFont.italic()
                }
                segment.font = resolvedFont
                segment.foregroundColor = run.linkURL != nil ? ReadingTheme.accent : foregroundColor
            }
            if run.style.contains(.strikethrough) {
                segment.strikethroughStyle = .single
            }
            if let urlStr = run.linkURL,
               let url = Self.resolveLinkURL(from: urlStr),
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" || scheme == "pureread" {
                segment.link = url
                if scheme == "pureread", url.host != "answer-citation" {
                    segment.foregroundColor = ReadingTheme.accent
                    segment.backgroundColor = ReadingTheme.accent.opacity(0.10)
                    segment.underlineStyle = .single
                }
            }
            if let citationColor, !run.style.contains(.code),
               run.text.contains(where: { "⁰¹²³⁴⁵⁶⁷⁸⁹".contains($0) }),
               let attributes = segment.runs.first?.attributes {
                for character in run.text {
                    var glyph = AttributedString(String(character), attributes: attributes)
                    if "⁰¹²³⁴⁵⁶⁷⁸⁹".contains(character) {
                        glyph.font = .caption
                        glyph.foregroundColor = citationColor
                    }
                    result.append(glyph)
                }
            } else {
                result.append(segment)
            }
        }
        return result
    }

    /// 容错解析 Markdown 链接：除标准 `http/https` 外完整支持 `pureread://cite?...`（含未转义中文 `q=` 参数自动百分号编码）。
    private static func resolveLinkURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let direct = URL(string: trimmed) {
            return direct
        }
        guard trimmed.lowercased().hasPrefix("pureread://") else { return nil }
        let parts = trimmed.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard var comps = URLComponents(string: String(parts[0])) else { return nil }
        if parts.count == 2 {
            let queryPairs = parts[1].split(separator: "&", omittingEmptySubsequences: true)
            comps.queryItems = queryPairs.map { pair -> URLQueryItem in
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let name = String(kv[0])
                let rawVal = kv.count > 1 ? String(kv[1]) : ""
                let decodedVal = rawVal.removingPercentEncoding ?? rawVal
                return URLQueryItem(name: name, value: decodedVal)
            }
        }
        return comps.url
    }
}

private struct PureReadCodeCopyButton: View {
    let code: String
    @State private var copied = false

    var body: some View {
        Button {
            #if canImport(UIKit)
            UIPasteboard.general.string = code
            PRHaptics.selection()
            #endif
            withAnimation(PRMotion.quickFade) { copied = true }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                withAnimation(PRMotion.quickFade) { copied = false }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10, weight: .semibold))
                Text(copied ? "已复制" : "复制")
                    .font(.caption2.weight(.medium))
            }
            .foregroundStyle(copied ? ReadingTheme.statusHealthy : ReadingTheme.secondaryInk)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("复制代码")
    }
}

/// 对齐主流 AI 应用的可折叠思考过程卡片：思考中默认展开并计时，正文开始输出后自动收起。
struct PureReadThinkingDisclosure: View {
    let text: String
    let isThinking: Bool
    var startedAt: Date? = nil
    var duration: TimeInterval? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: Bool
    @State private var userToggled = false

    init(text: String, isThinking: Bool, startedAt: Date? = nil, duration: TimeInterval? = nil) {
        self.text = text
        self.isThinking = isThinking
        self.startedAt = startedAt
        self.duration = duration
        _expanded = State(initialValue: isThinking)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                userToggled = true
                #if canImport(UIKit)
                PRHaptics.selection()
                #endif
                withAnimation(reduceMotion ? nil : PRMotion.snappy) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    if isThinking {
                        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion)) { timeline in
                            let phase = timeline.date.timeIntervalSinceReferenceDate * 4.5
                            let breath = reduceMotion ? 1 : (sin(phase) + 1) / 2
                            Circle()
                                .fill(ReadingTheme.companionBlue.opacity(0.35 + 0.65 * breath))
                                .frame(width: 6, height: 6)
                        }
                        .accessibilityHidden(true)
                        if let startedAt {
                            TimelineView(.periodic(from: startedAt, by: 1)) { timeline in
                                let sec = max(1, Int(timeline.date.timeIntervalSince(startedAt)))
                                Text("正在思考 · \(sec) 秒")
                                    .monospacedDigit()
                            }
                        } else {
                            Text("正在思考…")
                        }
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(ReadingTheme.companionMuted)
                        if let duration, duration >= 0.5 {
                            Text("已深度思考（用时 \(max(1, Int(round(duration)))) 秒）")
                                .monospacedDigit()
                        } else {
                            Text("已深度思考")
                        }
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ReadingTheme.companionMuted)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(isThinking ? ReadingTheme.ink : ReadingTheme.companionMuted)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    ReadingTheme.companionChip.opacity(isThinking ? 0.9 : 0.6),
                    in: Capsule()
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "收起思考过程" : "展开思考过程")

            if expanded {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(ReadingTheme.companionBorder)
                        .frame(width: 2)
                    Text(text)
                        .font(.caption)
                        .lineSpacing(4)
                        .foregroundStyle(ReadingTheme.companionMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 4)
                .padding(.vertical, 2)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .onChange(of: isThinking) { thinking in
            guard !userToggled else { return }
            withAnimation(reduceMotion ? nil : PRMotion.snappy) {
                expanded = thinking
            }
        }
    }
}

struct PureReadCollapsibleThinkingBox: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(PRMotion.snappy) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain.head.profile")
                        .font(.caption2)
                    Text(expanded ? "收起思考过程" : "查看思考过程")
                        .font(.caption2.weight(.medium))
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                }
                .foregroundStyle(ReadingTheme.secondaryInk)
            }
            .buttonStyle(.plain)

            if expanded {
                PureReadMarkdownText(
                    text,
                    font: .caption,
                    lineSpacing: 4,
                    foregroundColor: ReadingTheme.secondaryInk
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(ReadingTheme.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(0.7), lineWidth: 0.5)
        }
    }
}

// MARK: - 人物小传详情页（编辑 / 重命名 / 合并人物 / 删除 + 流式关系胶囊无限跳转 + FTS 检索）
