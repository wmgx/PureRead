import PureReadAI
import PureReadFoundation
import PureReadModels
import SwiftUI
import UIKit

enum PureReadQuickExplainMode: String, CaseIterable, Identifiable, Sendable {
    case explain = "AI 释义"
    case translate = "AI 翻译"

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .explain: return "释义"
        case .translate: return "译文"
        }
    }
}

private enum PureReadTranslateTargetLanguage: String, CaseIterable, Identifiable {
    case simplifiedChinese = "简体中文"
    case modernVernacular = "现代白话"
    case english = "English"
    case japanese = "日本語"

    var id: String { rawValue }

    var promptInstruction: String {
        switch self {
        case .simplifiedChinese:
            return "请结合当前上下文，将以下原文精准流畅地翻译为自然地道的简体中文，仅输出译文正文："
        case .modernVernacular:
            return "请结合当前上下文，将以下文言/古风/晦涩原文转化为流畅易懂、贴合语境的现代白话文，仅输出白话译文："
        case .english:
            return "Translate the following excerpt faithfully and naturally into literary English based on the surrounding context. Output only the translation:"
        case .japanese:
            return "以下の抜粋を文脈に沿って自然で正確な日本語に翻訳してください。訳文のみを出力してください："
        }
    }
}

/// 严格并发安全的流式文本中继（避免在 `@Sendable onPartial` 闭包内捕获非 Sendable View）。
@MainActor
private final class QuickExplainStreamRelay: ObservableObject {
    @Published var rawExplainStream: String = ""
    @Published var rawTranslateStream: String = ""
}

private struct QuickExplainDetentModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            content
                .readingScrollableHalfSheet(fraction: 0.58)
        }
    }
}

/// 划词 / 长按选段触发的多卡片结构化精解与译文半屏工作台（支持防剧透语境裁剪、SQLite KV 缓存、联网查原型与一键转入多轮讨论）。
struct PureReadQuickExplainSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    let chapterTitle: String
    let chapterBody: String
    let selectedText: String
    let initialMode: PureReadQuickExplainMode
    var visibleEndUTF16Offset: Int? = nil
    var onSaveAsHighlight: ((String, String) -> Void)? = nil
    var onContinueInDiscussion: ((String, String) -> Void)? = nil

    private let chapterIndex: Int

    @AppStorage("pureread.translateTargetLanguage") private var targetLanguageRaw: String = PureReadTranslateTargetLanguage.modernVernacular.rawValue
    @StateObject private var streamRelay = QuickExplainStreamRelay()

    @State private var mode: PureReadQuickExplainMode
    @State private var isQuoteExpanded: Bool = false
    @State private var useWebResearch: Bool = false

    @State private var explainResult: PureReadQuickExplainResult? = nil
    @State private var citations: [PureReadWebCitation] = []
    @State private var isLoadingExplain: Bool = false
    @State private var explainError: String? = nil
    @State private var explainTask: Task<Void, Never>? = nil

    @State private var translatedText: String = ""
    @State private var translateReasoning: String? = nil
    @State private var isLoadingTranslate: Bool = false
    @State private var translateError: String? = nil
    @State private var translateTask: Task<Void, Never>? = nil

    @State private var copiedFeedback: Bool = false
    @State private var savedNoteFeedback: Bool = false
    @State private var followUpInput: String = ""
    @State private var hasAPIKey: Bool = true
    @State private var showAISettings: Bool = false

    /// Track E 标准入口签名（防剧透位移 + 存为笔记回调 + 转入伴读追问回调）。
    init(
        book: PureReadBook,
        chapterTitle: String,
        chapterBody: String,
        selectedText: String,
        initialMode: PureReadQuickExplainMode = .explain,
        visibleEndUTF16Offset: Int? = nil,
        onSaveAsHighlight: ((String, String) -> Void)? = nil,
        onContinueInDiscussion: ((String, String) -> Void)? = nil
    ) {
        self.book = book
        self.chapterTitle = chapterTitle
        self.chapterBody = chapterBody
        self.selectedText = selectedText
        self.initialMode = initialMode
        self.visibleEndUTF16Offset = visibleEndUTF16Offset
        self.onSaveAsHighlight = onSaveAsHighlight
        self.onContinueInDiscussion = onContinueInDiscussion
        self.chapterIndex = book.currentChapterIndex
        self._mode = State(initialValue: initialMode)
    }

    /// 兼容显式传入 `chapterIndex` 与 `initialMode` 的调用方式。
    init(
        book: PureReadBook,
        chapterTitle: String,
        chapterIndex: Int,
        chapterBody: String,
        selectedText: String,
        initialMode: PureReadQuickExplainMode,
        visibleEndUTF16Offset: Int? = nil,
        onSaveAsHighlight: ((String, String) -> Void)? = nil,
        onContinueInDiscussion: ((String, String) -> Void)? = nil
    ) {
        self.book = book
        self.chapterTitle = chapterTitle
        self.chapterBody = chapterBody
        self.selectedText = selectedText
        self.initialMode = initialMode
        self.visibleEndUTF16Offset = visibleEndUTF16Offset
        self.onSaveAsHighlight = onSaveAsHighlight
        self.onContinueInDiscussion = onContinueInDiscussion
        self.chapterIndex = chapterIndex
        self._mode = State(initialValue: initialMode)
    }

    /// 100% 向后兼容旧版阅读器 `mode:` 参数调用签名。
    init(
        book: PureReadBook,
        chapterTitle: String,
        chapterIndex: Int,
        chapterBody: String,
        selectedText: String,
        mode: PureReadQuickExplainMode = .explain,
        visibleEndUTF16Offset: Int? = nil,
        onSaveAsHighlight: ((String, String) -> Void)? = nil,
        onContinueInDiscussion: ((String, String) -> Void)? = nil
    ) {
        self.book = book
        self.chapterTitle = chapterTitle
        self.chapterBody = chapterBody
        self.selectedText = selectedText
        self.initialMode = mode
        self.visibleEndUTF16Offset = visibleEndUTF16Offset
        self.onSaveAsHighlight = onSaveAsHighlight
        self.onContinueInDiscussion = onContinueInDiscussion
        self.chapterIndex = chapterIndex
        self._mode = State(initialValue: mode)
    }

    private var cleanSelection: String {
        selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var targetLanguage: PureReadTranslateTargetLanguage {
        PureReadTranslateTargetLanguage(rawValue: targetLanguageRaw) ?? .modernVernacular
    }

    private var safeSurroundingContext: String {
        PureReadAIService.clampContextForAntiSpoiler(
            chapterBody: chapterBody,
            selection: cleanSelection,
            visibleEndUTF16Offset: visibleEndUTF16Offset
        )
    }

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        quoteCard
                        if !hasAPIKey {
                            missingAPIKeyCard
                        } else if mode == .explain {
                            AnyView(explainSection)
                        } else {
                            AnyView(translateSection)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .frame(maxWidth: 740)
                    .frame(maxWidth: .infinity)
                }
                .readingDismissKeyboardOnScroll()

                if !cleanSelection.isEmpty {
                    Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
                    followUpInputBar
                }
            }
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    Picker("选句模式", selection: $mode) {
                        ForEach(PureReadQuickExplainMode.allCases) { item in
                            Text(item.shortTitle).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 160)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        if mode == .explain {
                            startExplain(forceRefresh: true)
                        } else {
                            startTranslate()
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(mode == .explain ? isLoadingExplain : isLoadingTranslate)
                    .accessibilityLabel(mode == .explain ? "重新生成释义" : "重新翻译")
                }
            }
            .task {
                await refreshAPIKeyState()
                if hasAPIKey {
                    if mode == .explain {
                        startExplain(forceRefresh: false)
                    } else {
                        startTranslate()
                    }
                }
            }
            .onChange(of: mode) { nextMode in
                guard hasAPIKey else { return }
                if nextMode == .explain {
                    if explainResult == nil && !isLoadingExplain {
                        startExplain(forceRefresh: false)
                    }
                } else {
                    if translatedText.isEmpty && !isLoadingTranslate {
                        startTranslate()
                    }
                }
            }
            .onChange(of: targetLanguageRaw) { _ in
                guard mode == .translate, hasAPIKey else { return }
                startTranslate()
            }
            .onChange(of: showAISettings) { presented in
                if !presented {
                    Task {
                        await refreshAPIKeyState()
                        if hasAPIKey {
                            if mode == .explain && explainResult == nil {
                                startExplain(forceRefresh: false)
                            } else if mode == .translate && translatedText.isEmpty {
                                startTranslate()
                            }
                        }
                    }
                }
            }
            .onDisappear {
                explainTask?.cancel()
                translateTask?.cancel()
            }
            .sheet(isPresented: $showAISettings) {
                ReadingNavigationStack {
                    PureReadAISettingsAndUsageView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { showAISettings = false }
                            }
                        }
                }
                .environmentObject(container)
            }
        }
        .modifier(QuickExplainDetentModifier())
    }

    // MARK: - Block 1: Quote Card

    private var quoteCard: some View {
        let isLong = cleanSelection.count > 85
        return HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(ReadingTheme.accent)
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 6) {
                Text(cleanSelection.isEmpty ? "（未选中文本）" : cleanSelection)
                    .font(.system(.subheadline, design: .serif))
                    .lineSpacing(4)
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(isQuoteExpanded || !isLong ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                HStack(spacing: 8) {
                    if !chapterTitle.isEmpty {
                        Text(chapterTitle)
                            .font(.caption2)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if isLong {
                        Button(isQuoteExpanded ? "收起" : "展开原文") {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                isQuoteExpanded.toggle()
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                        .buttonStyle(.plain)
                    }
                    HStack(spacing: 3) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.caption2)
                        Text("防剧透")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(Color(uiColor: .systemTeal))
                    .fixedSize()
                }

                if mode == .explain {
                    HStack(spacing: 8) {
                        Button {
                            useWebResearch.toggle()
                            if hasAPIKey {
                                startExplain(forceRefresh: true)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "globe")
                                    .font(.caption2.weight(.semibold))
                                Text(useWebResearch ? "已联网查原型" : "联网查原型")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(useWebResearch ? ReadingTheme.onAccent : ReadingTheme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                useWebResearch ? ReadingTheme.accentFill : ReadingTheme.accentSoft,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isLoadingExplain)

                        if useWebResearch && !citations.isEmpty {
                            Text("已引用 \(citations.count) 条百科来源")
                                .font(.caption2)
                                .foregroundStyle(ReadingTheme.secondaryInk)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Block 2, 3, 4: Explain Mode

    @ViewBuilder
    private var explainSection: some View {
        let preview = PureReadAIStreamingFormatter.previewExplainStream(streamRelay.rawExplainStream)

        if isLoadingExplain {
            explainStreamingCard(preview: preview)
        }

        if let explainError {
            errorCard(message: explainError) {
                startExplain(forceRefresh: true)
            }
        }

        if let result = explainResult, !isLoadingExplain {
            explainResultCard(result)
        }

        let activeNote = isLoadingExplain ? preview.note : explainResult?.historicalOrContextNote
        if (activeNote != nil && !(activeNote?.isEmpty ?? true)) || !citations.isEmpty {
            backgroundAllusionCard(note: activeNote, citations: citations)
        }

        if !cleanSelection.isEmpty && (!isLoadingExplain || explainResult != nil) {
            quickFollowUpChipsBar
        }
    }

    private func explainStreamingCard(
        preview: (brief: String?, detail: String?, note: String?, reasoning: String?)
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(useWebResearch ? "正在联网考据并结合本章语境解析…" : "正在结合本章语境解析…")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.accent)
                Spacer(minLength: 4)
                Button("停止") {
                    explainTask?.cancel()
                    isLoadingExplain = false
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(ReadingTheme.secondaryInk)
                .buttonStyle(.plain)
            }

            if let reasoning = preview.reasoning, !reasoning.isEmpty {
                QuickExplainReasoningDisclosure(reasoning: reasoning, isStreaming: true)
            }

            if let brief = preview.brief, !brief.isEmpty {
                Text(brief)
                    .font(.headline)
                    .lineSpacing(4)
                    .foregroundStyle(ReadingTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let detail = preview.detail, !detail.isEmpty, detail != preview.brief {
                if preview.brief != nil {
                    Divider()
                }
                PureReadMarkdownText(detail, font: .subheadline, lineSpacing: 5, foregroundColor: ReadingTheme.ink.opacity(0.9))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func explainResultCard(_ result: PureReadQuickExplainResult) -> some View {
        let formatted = formattedExplanationText(result)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label("核心释义", systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.accent)
                Spacer()
                inlineActionButtons(copyText: formatted, noteText: formatted)
            }

            if let reasoning = result.reasoning, !reasoning.isEmpty {
                QuickExplainReasoningDisclosure(reasoning: reasoning, isStreaming: false)
            }

            Text(result.brief)
                .font(.headline)
                .lineSpacing(4)
                .foregroundStyle(ReadingTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if !result.detail.isEmpty && result.detail != result.brief {
                Divider()
                PureReadMarkdownText(result.detail, font: .subheadline, lineSpacing: 5, foregroundColor: ReadingTheme.ink)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func backgroundAllusionCard(note: String?, citations: [PureReadWebCitation]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("背景与典故", systemImage: "book.closed")
                .font(.caption.weight(.semibold))
                .foregroundStyle(ReadingTheme.coral)

            if let note, !note.isEmpty {
                PureReadMarkdownText(note, font: .subheadline, lineSpacing: 4, foregroundColor: ReadingTheme.ink)
            }

            if !citations.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(citations) { cite in
                            if let url = URL(string: cite.url) {
                                Link(destination: url) {
                                    Label(cite.title, systemImage: "globe")
                                        .font(.caption2.weight(.medium))
                                        .lineLimit(1)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(ReadingTheme.surface.opacity(0.9), in: Capsule())
                                        .foregroundStyle(ReadingTheme.coral)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.coral.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Block 4: Quick Follow-Up Chips

    private var quickFollowUpChipsBar: some View {
        let prompts = [
            "分析这段的潜台词与人物意图",
            "这段和前文伏笔有关联吗？",
            "结合人物关系再细讲"
        ]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(prompts, id: \.self) { chip in
                    Button {
                        triggerContinueInDiscussion(question: chip)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "bubble.left.and.text.bubble.right")
                                .font(.caption2)
                            Text(chip)
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(ReadingTheme.accent)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(ReadingTheme.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Translate Mode

    @ViewBuilder
    private var translateSection: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(PureReadTranslateTargetLanguage.allCases) { lang in
                    let selected = lang == targetLanguage
                    Button {
                        targetLanguageRaw = lang.rawValue
                    } label: {
                        Text(lang.rawValue)
                            .font(.caption.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.ink)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(selected ? ReadingTheme.accentFill : ReadingTheme.flatCard, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if isLoadingTranslate {
            let split = PureReadAIStreamingFormatter.splitReasoning(streamRelay.rawTranslateStream)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在翻译为\(targetLanguage.rawValue)…")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                    Spacer()
                    Button("停止") {
                        translateTask?.cancel()
                        isLoadingTranslate = false
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .buttonStyle(.plain)
                }
                if let reasoning = split.reasoning, !reasoning.isEmpty {
                    QuickExplainReasoningDisclosure(reasoning: reasoning, isStreaming: true)
                }
                if !split.content.isEmpty {
                    Text(split.content)
                        .font(.body)
                        .lineSpacing(5)
                        .foregroundStyle(ReadingTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else if let translateError {
            errorCard(message: translateError) {
                startTranslate()
            }
        } else if !translatedText.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Label("译文 · \(targetLanguage.rawValue)", systemImage: "character.bubble")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.accent)
                    Spacer()
                    inlineActionButtons(
                        copyText: translatedText,
                        noteText: "【\(targetLanguage.rawValue)】\(translatedText)"
                    )
                }
                if let translateReasoning, !translateReasoning.isEmpty {
                    QuickExplainReasoningDisclosure(reasoning: translateReasoning, isStreaming: false)
                }
                PureReadMarkdownText(translatedText, font: .body, lineSpacing: 5, foregroundColor: ReadingTheme.ink)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    // MARK: - Block 5: Sticky Bottom Follow-Up Bar

    private var followUpInputBar: some View {
        let canSend = !followUpInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(spacing: 8) {
            TextField("对这段还有疑问？直接追问…", text: $followUpInput)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .submitLabel(.send)
                .onSubmit { submitFollowUpInput() }

            Button {
                submitFollowUpInput()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(canSend ? ReadingTheme.accent : ReadingTheme.tertiaryInk)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("发送追问")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(ReadingTheme.canvas)
    }

    // MARK: - Shared Card Helpers

    private func inlineActionButtons(copyText: String, noteText: String) -> some View {
        HStack(spacing: 12) {
            Button {
                UIPasteboard.general.string = copyText
                copiedFeedback = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    copiedFeedback = false
                }
            } label: {
                Label(copiedFeedback ? "已复制" : "复制", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(copiedFeedback ? Color(uiColor: .systemGreen) : ReadingTheme.secondaryInk)
            }
            .buttonStyle(.plain)

            Button {
                saveNote(noteText: noteText)
            } label: {
                Label(savedNoteFeedback ? "已存笔记" : "存为笔记", systemImage: savedNoteFeedback ? "checkmark" : "highlighter")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(savedNoteFeedback ? Color(uiColor: .systemGreen) : ReadingTheme.accent)
            }
            .buttonStyle(.plain)
        }
    }

    private var missingAPIKeyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("尚未配置 AI 密钥", systemImage: "key.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
            Text("完成 AI 接口与密钥配置后，即可使用划词精解、典故考据与多语种文学翻译。")
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk)
            Button("去配置 AI") {
                showAISettings = true
            }
            .font(.caption.weight(.semibold))
            .readingProminentButtonStyle()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func errorCard(message: String, onRetry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
            HStack(spacing: 10) {
                Button("重试", action: onRetry)
                    .font(.caption.weight(.semibold))
                    .readingSecondaryButtonStyle()
                Button("AI 设置") { showAISettings = true }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .buttonStyle(.plain)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Actions

    private func refreshAPIKeyState() async {
        let key = await container.aiService.loadAPIKey()
        hasAPIKey = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func startExplain(forceRefresh: Bool) {
        guard !cleanSelection.isEmpty else { return }
        explainTask?.cancel()
        explainError = nil
        isLoadingExplain = true
        streamRelay.rawExplainStream = ""
        if forceRefresh {
            explainResult = nil
        }

        let targetBook = book
        let targetChapterTitle = chapterTitle
        let selection = cleanSelection
        let context = safeSurroundingContext
        let wantWeb = useWebResearch
        let aiService = container.aiService
        let webSearchService = container.webSearchService
        let relay = streamRelay

        explainTask = Task { @MainActor in
            do {
                var webContext: String? = nil
                if wantWeb {
                    let hits = await webSearchService.searchEncyclopedia(query: selection, limit: 3)
                    try Task.checkCancellation()
                    self.citations = hits
                    if !hits.isEmpty {
                        webContext = hits.map { "【\($0.title)】\($0.snippet)" }.joined(separator: "\n")
                    }
                } else {
                    self.citations = []
                }

                let result = try await aiService.explainSelectionStructured(
                    book: targetBook,
                    chapterTitle: targetChapterTitle,
                    selection: selection,
                    surroundingContext: context,
                    webContext: webContext,
                    forceRefresh: forceRefresh || wantWeb,
                    onPartial: { partial in
                        Task { @MainActor in
                            relay.rawExplainStream = partial
                        }
                    }
                )
                try Task.checkCancellation()
                self.explainResult = result
                self.isLoadingExplain = false
            } catch is CancellationError {
                self.isLoadingExplain = false
            } catch {
                self.explainError = error.localizedDescription
                self.isLoadingExplain = false
            }
        }
    }

    private func startTranslate() {
        guard !cleanSelection.isEmpty else { return }
        translateTask?.cancel()
        translateError = nil
        translatedText = ""
        translateReasoning = nil
        streamRelay.rawTranslateStream = ""
        isLoadingTranslate = true

        let targetBook = book
        let targetChapterTitle = chapterTitle
        let targetChapterIndex = chapterIndex
        let selection = cleanSelection
        let context = safeSurroundingContext
        let prompt = "\(targetLanguage.promptInstruction)\n「\(selection)」"
        let aiService = container.aiService
        let relay = streamRelay

        translateTask = Task { @MainActor in
            do {
                let stream = try await aiService.streamRequest(
                    bookTitle: targetBook.name,
                    chapterTitle: targetChapterTitle,
                    chapterIndex: targetChapterIndex,
                    chapterText: context,
                    task: .explain,
                    userQuestion: prompt,
                    webCitations: [],
                    useFastModel: true,
                    feature: .selectionExplain,
                    bookUrl: targetBook.bookUrl
                )
                for try await chunk in stream {
                    try Task.checkCancellation()
                    relay.rawTranslateStream += chunk
                }
                let split = PureReadAIStreamingFormatter.splitReasoning(relay.rawTranslateStream)
                self.translateReasoning = split.reasoning
                self.translatedText = split.content
                self.isLoadingTranslate = false
            } catch is CancellationError {
                self.isLoadingTranslate = false
            } catch {
                self.translateError = error.localizedDescription
                self.isLoadingTranslate = false
            }
        }
    }

    private func formattedExplanationText(_ result: PureReadQuickExplainResult) -> String {
        var lines: [String] = [result.brief]
        if !result.detail.isEmpty && result.detail != result.brief {
            lines.append(result.detail)
        }
        if let note = result.historicalOrContextNote, !note.isEmpty {
            lines.append("背景与典故：\(note)")
        }
        return lines.joined(separator: "\n")
    }

    private func saveNote(noteText: String) {
        if let onSaveAsHighlight {
            onSaveAsHighlight(cleanSelection, noteText)
            savedNoteFeedback = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                savedNoteFeedback = false
            }
            return
        }
        Task {
            let hl = ReadingHighlight(
                bookUrl: book.bookUrl,
                bookName: book.name,
                bookAuthor: book.author,
                chapterIndex: chapterIndex,
                chapterTitle: chapterTitle,
                startOffset: 0,
                length: cleanSelection.count,
                quote: cleanSelection,
                note: noteText,
                tags: useWebResearch ? ["AI轻解", "考据"] : ["AI轻解"],
                color: .sky,
                style: .marker
            )
            try? await container.highlightStore.upsert(hl)
            await MainActor.run {
                savedNoteFeedback = true
                Toast.show("已保存到知识库")
            }
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            await MainActor.run { savedNoteFeedback = false }
        }
    }

    private func submitFollowUpInput() {
        let q = followUpInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        followUpInput = ""
        triggerContinueInDiscussion(question: q)
    }

    private func triggerContinueInDiscussion(question: String) {
        let selection = cleanSelection
        dismiss()
        if let onContinueInDiscussion {
            onContinueInDiscussion(selection, question)
        }
    }
}

private struct QuickExplainReasoningDisclosure: View {
    let reasoning: String
    let isStreaming: Bool
    @State private var isExpanded: Bool = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Text(reasoning)
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
                .textSelection(.enabled)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "brain.head.profile")
                    .font(.caption2)
                Text(isStreaming ? "思考过程（生成中…）" : "思考过程")
                    .font(.caption2.weight(.medium))
            }
            .foregroundStyle(ReadingTheme.secondaryInk)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(ReadingTheme.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(0.6), lineWidth: 0.5)
        }
    }
}
