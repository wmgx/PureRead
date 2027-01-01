import PureReadAI
import SwiftUI

@MainActor
struct PureReadCharacterCardRequest: Identifiable {
    let id = UUID()
    let title: String
    let reminder: PureReadCharacterReminder?
    let context: PureReadCompanionContext
    var inference: PureReadCompanionEngine.IdentityGuess?
    var selection: String?
    var term: PureReadChapterTerm?
    /// 听书防剧透生效时提供；点击“听到这里了”后由调用方确认进度并按当前位置刷新卡片。
    var onConfirmListeningProgress: (() -> Void)? = nil
}

/// 复用已读笔记。点进条目时再按需查原文，打开目录本身不请求模型。
struct PureReadBookArchive: View {
    let context: PureReadCompanionContext
    let onSelect: (PureReadCharacterCardRequest) -> Void
    let onClose: () -> Void

    @State private var insights: [PureReadChapterInsight] = []
    @State private var people: [PureReadCharacterIndex.Identity] = []
    @State private var terms: [PureReadChapterTerm] = []
    @State private var search = ""
    @State private var showingTerms = false
    @State private var loaded = false

    var body: some View {
        ReadingNavigationStack {
            List {
                Picker("查看", selection: $showingTerms) {
                    Text("人物 \(people.count)").tag(false)
                    Text("设定 \(terms.count)").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                if !loaded {
                    ProgressView()
                } else if showingTerms {
                    ForEach(terms.filter { search.isEmpty || $0.term.contains(search) }, id: \.term) { term in
                        Button {
                            onSelect(.init(title: term.term, reminder: nil, context: context, term: term))
                        } label: {
                            row(term.term, detail: term.explanation)
                        }
                    }
                } else {
                    ForEach(people.filter { search.isEmpty || $0.allNames.contains { $0.contains(search) } }, id: \.name) { person in
                        Button {
                            let read = PureReadAnchoredContext.readPrefix(context.currentChapterText ?? "", offset: context.anchor.charOffset)
                            let reminder = PureReadCharacterLookup.reminder(
                                for: person, at: context.anchor.chapterIndex, insights: insights,
                                appearsHere: person.allNames.contains { read.contains($0) }
                            )
                            onSelect(.init(title: person.name, reminder: reminder, context: context))
                        } label: {
                            row(person.name, detail: person.chapters.last.map { "最近记录 · \(context.source.title($0))" } ?? "")
                        }
                    }
                }
                if loaded, !search.isEmpty, search.count <= 18 {
                    Button("在已读原文中查「\(search)」") {
                        onSelect(.init(title: search, reminder: nil, context: context, term: .init(term: search, explanation: "")))
                    }
                } else if loaded, showingTerms ? terms.isEmpty : people.isEmpty {
                    Text("暂时没有相关笔记。可以在上方输入名字或词语，直接查已读原文。")
                        .font(.subheadline).foregroundStyle(ReadingTheme.companionMuted)
                }
            }
            .listStyle(.plain)
            .navigationTitle("人物与设定")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "查人物、地点、物品或设定")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("返回", action: onClose) } }
        }
        .task(id: context.anchor) {
            guard !context.isPrivate else { return }
            let notes = await context.engine.store.insights(bookKey: context.bookKey, upToChapter: context.anchor.chapterIndex)
                .filter { context.source.isRead($0.chapterIndex, at: context.anchor) }
            guard !Task.isCancelled else { return }
            insights = PureReadCharacterLookup.visibleInsights(notes, anchor: context.anchor, currentText: context.currentChapterText ?? "")
            people = PureReadCharacterIndex(insights: insights).identities
            var seen = Set<String>()
            terms = insights.reversed().flatMap(\.terms).filter { seen.insert($0.term).inserted }
            loaded = true
        }
    }

    private func row(_ title: String, detail: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(ReadingTheme.ink)
                Text(detail).font(.subheadline).foregroundStyle(ReadingTheme.companionMuted).lineLimit(2)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(ReadingTheme.companionMuted)
        }
    }
}

struct PureReadCharacterPaperStyle {
    let theme: PureReadTheme
    let isDark: Bool

    var ink: Color { theme.textColor }
    var quietInk: Color { ink.opacity(0.72) }
    var rule: Color { ink.opacity(0.17) }
    var accent: Color {
        isDark ? Color(red: 0.61, green: 0.74, blue: 0.93)
            : Color(red: 0.23, green: 0.36, blue: 0.55)
    }
}

struct PureReadCharacterPopover<Content: View>: View {
    let style: PureReadCharacterPaperStyle
    let onClose: () -> Void
    @ViewBuilder let content: Content

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Color.black.opacity(style.isDark ? 0.42 : 0.22)
                    .ignoresSafeArea()
                    .onTapGesture(perform: onClose)
                    .accessibilityHidden(true)

                Group {
                    if typeSize.isAccessibilitySize || geometry.size.height < 440 {
                        ScrollView { content.padding(16) }
                            .frame(maxHeight: geometry.size.height * 0.56)
                    } else {
                        content.padding(16)
                    }
                }
                .frame(maxWidth: 480)
                .foregroundStyle(style.ink)
                .tint(style.accent)
                .background {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(style.theme.backgroundColor)
                        .overlay {
                            RoundedRectangle(cornerRadius: 18)
                                .fill(.white.opacity(style.isDark ? 0.07 : 0.42))
                        }
                }
                .shadow(color: .black.opacity(0.2), radius: 18, y: 6)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .overlay(alignment: .topTrailing) {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(style.quietInk)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 14)
                    .accessibilityLabel("关闭人物卡")
                }
                .accessibilityElement(children: .contain)
                .accessibilityAction(.escape, onClose)
            }
            .environment(\.colorScheme, style.isDark ? .dark : .light)
        }
    }
}

struct PureReadCharacterCard: View {
    let request: PureReadCharacterCardRequest
    let style: PureReadCharacterPaperStyle
    let onAsk: (String, PureReadReadingAnchor) -> Void

    @State private var openedAt: TimeInterval?
    @State private var generatedIdentity: String?
    @State private var summary: String?
    @State private var mentions: [PureReadAnchoredContext.Segment] = []
    @State private var hasConfirmedMention = false
    @State private var showEvidence = false
    @State private var fallbackFinished = false

    private var identity: String? {
        request.reminder?.identity ?? request.inference?.identity ?? generatedIdentity
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(request.title)
                    .font(.system(.title3, design: .serif).weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                if request.inference != nil, let selection = request.selection {
                    Text("即「\(selection)」").font(.caption).foregroundStyle(style.quietInk).lineLimit(1)
                } else if request.term != nil {
                    Text("书内词条").font(.caption).foregroundStyle(style.quietInk)
                } else if let last = request.reminder?.lastSeen {
                    Text("时隔 \(last.gap) 章再见")
                        .font(.caption)
                        .foregroundStyle(style.quietInk)
                }
            }
            .padding(.trailing, 28)

            if let inference = request.inference {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if inference.isSpeculation {
                        Text("推测").font(.caption)
                            .foregroundStyle(style.quietInk)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(ReadingTheme.companionWarning, in: RoundedRectangle(cornerRadius: 4))
                    }
                    Text(identity ?? (inference.knownName == nil ? "可能是新出现的人物" : "指的是\(request.title)"))
                        .font(.subheadline).lineLimit(2)
                }
                if !inference.reason.isEmpty {
                    Rectangle().fill(style.rule).frame(height: 0.5)
                    Text("依据：\(inference.reason)").font(.caption).foregroundStyle(style.quietInk)
                        .lineLimit(2)
                }
            } else if let summary {
                Text(summary)
                    .font(.system(.body, design: .serif)).lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let term = request.term {
                if !term.explanation.isEmpty {
                    Text(term.explanation).font(.body).lineSpacing(4).lineLimit(5)
                } else if !fallbackFinished {
                    PureReadCompanionLoading(text: "正在查找书中来历…", accent: style.accent, ink: style.quietInk)
                } else if mentions.isEmpty {
                    Text(request.onConfirmListeningProgress != nil && !hasConfirmedMention
                         ? "到第 \(request.context.anchor.chapterIndex + 1) 章为止，还没有相关记录"
                         : "在本地已读正文里没找到更多线索")
                        .font(.subheadline).foregroundStyle(style.quietInk)
                }
            } else {
                if let identity { Text(identity).font(.subheadline) }
                if let last = request.reminder?.lastSeen {
                    if !last.actions.isEmpty {
                        Text(last.actions).font(.system(.subheadline, design: .serif)).lineSpacing(3).lineLimit(3)
                    }
                    if !fallbackFinished {
                        PureReadCompanionLoading(text: "正在整理人物小传…", accent: style.accent, ink: style.quietInk)
                    } else if identity == nil && last.actions.isEmpty {
                        Text("暂无更多已读线索").font(.subheadline).foregroundStyle(style.quietInk)
                    }
                } else if request.reminder == nil && !fallbackFinished {
                    PureReadCompanionLoading(text: "正在核对已读记录…", accent: style.accent, ink: style.quietInk)
                } else if identity == nil && fallbackFinished {
                    Text(request.reminder == nil && request.onConfirmListeningProgress != nil && !hasConfirmedMention
                         ? "到第 \(request.context.anchor.chapterIndex + 1) 章为止，还没出现过此人"
                         : "已读笔记里暂无明确身份")
                        .font(.subheadline).foregroundStyle(style.quietInk)
                }
            }

            if let first = mentions.first {
                Rectangle().fill(style.rule).frame(height: 0.5)
                evidenceRow(first, label: "最早线索")
                if let last = mentions.last, last.chapterIndex != first.chapterIndex {
                    evidenceRow(last, label: "上次提及")
                }
            }
            let evidence = request.reminder?.evidence ?? []
            if showEvidence {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(evidence, id: \.chapterIndex) { item in
                            Text(chapterNumber(item.chapterIndex)).font(.caption).foregroundStyle(style.quietInk)
                            Text(item.detail).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: 140)
            }
            if let onConfirmListeningProgress = request.onConfirmListeningProgress {
                HStack(spacing: 8) {
                    Text("为防剧透，只显示到第 \(request.context.anchor.chapterIndex + 1) 章")
                        .foregroundStyle(style.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("听到这里了", action: onConfirmListeningProgress)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(style.accent)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                }
                .font(.caption)
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
                .background(ReadingTheme.companionWarning, in: RoundedRectangle(cornerRadius: PRRadius.control, style: .continuous))
            }
            Rectangle().fill(style.rule).frame(height: 0.5)
            HStack {
                if !evidence.isEmpty {
                    Button { showEvidence.toggle() } label: {
                        Label(showEvidence ? "收起笔记" : "章节笔记", systemImage: showEvidence ? "chevron.up" : "book")
                            .font(.caption).foregroundStyle(style.quietInk).frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button {
                    let name = request.inference?.knownName ?? request.selection ?? request.title
                    request.context.track(.askFromCard)
                    onAsk(name, request.context.anchor)
                } label: {
                    Label("聊聊\(request.inference?.knownName ?? request.title)", systemImage: "arrow.right")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(style.accent)
                        .padding(.leading, 12)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            openedAt = ProcessInfo.processInfo.systemUptime
            request.context.track(request.reminder?.lastSeen == nil ? .characterCard : .reunionCard)
        }
        .onDisappear {
            if let openedAt {
                let elapsed = ProcessInfo.processInfo.systemUptime - openedAt
                request.context.track(.characterDuration, milliseconds:
                    Int(elapsed * 1000))
            }
        }
        .task(id: request.id) {
            defer { fallbackFinished = true }
            let ctx = request.context
            guard request.inference == nil, !ctx.isPrivate else { return }
            let read = PureReadAnchoredContext.readPrefix(ctx.currentChapterText ?? "", offset: ctx.anchor.charOffset)
            let hits = await ctx.source.mentions(of: request.title, at: ctx.anchor, current: ctx.currentChapterText)
            guard !Task.isCancelled else { return }
            mentions = hits.filter { $0.chapterIndex < ctx.anchor.chapterIndex }
            hasConfirmedMention = !hits.isEmpty || (!read.isEmpty && read.contains(request.title))
            var clues = mentions.map { "\(chapterNumber($0.chapterIndex))：\($0.text)" }
            if let term = request.term {
                guard term.explanation.isEmpty else { return }
                if clues.isEmpty, !read.isEmpty, read.contains(request.title) { clues = [String(read.suffix(360))] }
                guard !clues.isEmpty else { return }
                summary = await ctx.engine.characterSummary(
                    name: request.title, notes: clues, recentText: read,
                    bookKey: ctx.bookKey, bookTitle: ctx.bookTitle, isTerm: true
                )
                return
            }
            guard let reminder = request.reminder else { return }
            if reminder.lastSeen != nil {
                summary = await ctx.engine.characterSummary(
                    name: request.title,
                    notes: clues + reminder.evidence.map { "\(chapterNumber($0.chapterIndex))：\($0.detail)" },
                    recentText: read, bookKey: ctx.bookKey, bookTitle: ctx.bookTitle
                )
            } else if identity == nil {
                var evidence = clues + reminder.evidence.map(\.detail)
                if evidence.isEmpty, let text = ctx.currentChapterText {
                    let read = PureReadAnchoredContext.readPrefix(text, offset: ctx.anchor.charOffset)
                    if let name = read.range(of: request.title, options: .backwards) {
                        evidence = [String(read[..<name.lowerBound].suffix(240))
                                    + String(read[name.lowerBound...].prefix(360))]
                    }
                }
                generatedIdentity = await ctx.engine.characterIdentity(
                    name: request.title, notes: evidence,
                    bookKey: ctx.bookKey, bookTitle: ctx.bookTitle
                )
            }
        }
    }

    private func evidenceRow(_ item: PureReadAnchoredContext.Segment, label: String) -> some View {
        Button {
            request.context.onJumpToText?(item.chapterIndex, item.text)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("\(label) · \(chapterNumber(item.chapterIndex))").font(.caption.weight(.medium))
                    Spacer()
                    if request.context.onJumpToText != nil { Image(systemName: "arrow.up.right").font(.caption2) }
                }
                .foregroundStyle(style.accent)
                Text(item.text).font(.subheadline).lineLimit(2).lineSpacing(2)
                    .multilineTextAlignment(.leading).foregroundStyle(style.ink)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(request.context.onJumpToText == nil)
    }

    private func chapterNumber(_ index: Int) -> String {
        let title = request.context.source.title(index)
        guard let ordinal = title.range(of: #"^\s*第[零〇○一二三四五六七八九十百千万0-9]+[章节回卷集部篇]"#,
                                        options: .regularExpression) else { return "第\(index + 1)章" }
        return title[ordinal].trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"(?<=第)0+(?=[0-9])"#, with: "", options: .regularExpression)
    }
}

@MainActor
struct PureReadAskWhoRequest: Identifiable {
    let id = UUID()
    let selection: String
    let paragraph: String
    let paragraphStart: Int
    let context: PureReadCompanionContext
    let known: [PureReadCharacterIndex.Identity]
    let index: PureReadCharacterIndex
    let insights: [PureReadChapterInsight]
}

struct PureReadAskWhoCard: View {
    let request: PureReadAskWhoRequest
    let style: PureReadCharacterPaperStyle
    let onAsk: (String, PureReadReadingAnchor) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var result: PureReadCharacterCardRequest?
    @State private var error: String?
    @State private var stage: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let result {
                PureReadCharacterCard(request: result, style: style, onAsk: onAsk)
                    .transition(.opacity)
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(request.selection)
                            .font(.system(.title3, design: .serif).weight(.bold))
                        if error == nil {
                            Text("正在辨认").font(.caption).foregroundStyle(style.quietInk)
                        }
                    }
                    .padding(.trailing, 28)
                    if let error {
                        HStack {
                            Text(error).font(.subheadline).foregroundStyle(style.quietInk)
                            Spacer()
                            Button("重试") {
                                self.error = nil
                                stage = nil
                                attempt += 1
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(style.accent)
                            .frame(minWidth: 44, minHeight: 44)
                        }
                    } else {
                        skeleton
                        PureReadCompanionLoading(
                            text: stage ?? "正在翻第 \(request.context.anchor.chapterIndex + 1) 章上下文…",
                            accent: style.accent, ink: style.quietInk
                        )
                        .padding(.vertical, 8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(reduceMotion ? nil : PRMotion.fade, value: result?.id)
        .onAppear { request.context.track(.askWho) }
        .task(id: attempt) { await identify() }
    }

    private var skeleton: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            VStack(alignment: .leading, spacing: 9) {
                shimmer(fraction: 0.88, at: timeline.date)
                shimmer(fraction: 0.62, at: timeline.date)
            }
        }
        .accessibilityHidden(true)
    }

    private func shimmer(fraction: CGFloat, at date: Date) -> some View {
        GeometryReader { geo in
            let width = geo.size.width * fraction
            let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
            Capsule().fill(ReadingTheme.companionChip)
                .overlay {
                    if !reduceMotion {
                        LinearGradient(colors: [.clear, style.theme.backgroundColor.opacity(0.75), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: width / 2)
                            .offset(x: width * (phase * 1.5 - 0.75))
                    }
                }
                .clipShape(Capsule())
                .frame(width: width)
        }
        .frame(height: 11)
    }

    private func identify() async {
        let ctx = request.context
        do {
            let guess = try await ctx.engine.identifyCharacter(
                selection: request.selection, paragraph: request.paragraph, paragraphStart: request.paragraphStart,
                known: request.known, bookKey: ctx.bookKey, source: ctx.source, anchor: ctx.anchor,
                currentChapterText: ctx.currentChapterText,
                onProgress: { message in
                    guard !Task.isCancelled else { return }
                    stage = message
                }
            )
            guard !Task.isCancelled else { return }
            guard guess.isSpeculation else {
                error = guess.reason.isEmpty ? "无法判断" : "无法判断 · \(guess.reason)"
                return
            }
            let reminder = guess.knownName.flatMap { name in
                request.index.identity(for: .init(name: name)) ?? request.known.first { $0.name == name }
            }.map { person in
                PureReadCharacterLookup.reminder(for: person, at: ctx.anchor.chapterIndex, insights: request.insights)
            }
            result = PureReadCharacterCardRequest(
                title: guess.title, reminder: reminder, context: ctx,
                inference: guess, selection: request.selection
            )
        } catch {
            guard !Task.isCancelled else { return }
            switch error {
            case PureReadAIError.missingAPIKey: self.error = "未配置 Key"
            case PureReadAIError.httpError(401, _), PureReadAIError.httpError(403, _): self.error = "Key 无效"
            case PureReadAIError.invalidResponse: self.error = "无法判断"
            case let network as URLError: self.error = network.code == .timedOut ? "网络超时" : "网络错误"
            default: self.error = "暂时无法辨认，请重试"
            }
        }
    }
}
