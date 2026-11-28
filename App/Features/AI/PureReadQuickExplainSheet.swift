import PureReadAI
import PureReadFoundation
import PureReadModels
import SwiftUI
import UIKit

enum PureReadQuickExplainMode: String, Sendable {
    case explain = "AI 释义"
    case translate = "AI 翻译"
}

/// 划词 / 长按选段触发的轻量半屏精解/翻译浮卡（42% 高度，不打断阅读心流，支持流式输出与按需一键联网查历史原型）。
struct PureReadQuickExplainSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    let chapterTitle: String
    let chapterIndex: Int
    let chapterBody: String
    let selectedText: String
    var mode: PureReadQuickExplainMode = .explain

    @State private var answerText: String = ""
    @State private var citations: [PureReadWebCitation] = []
    @State private var useWebResearch: Bool = false
    @State private var isStreaming: Bool = false
    @State private var errorMessage: String? = nil
    @State private var streamTask: Task<Void, Never>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(mode.rawValue) · 「\(selectedText)」")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    } else if answerText.isEmpty && isStreaming {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(useWebResearch ? "正在联网考据并生成简明解释…" : "正在结合本章语境流式解读…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(answerText)
                            .font(.subheadline)
                            .lineSpacing(5)
                            .textSelection(.enabled)
                    }

                    if !citations.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(citations) { cite in
                                    if let url = URL(string: cite.url) {
                                        Link(destination: url) {
                                            Label(cite.title, systemImage: "globe")
                                                .font(.caption2)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(ReadingTheme.accent.opacity(0.14), in: Capsule())
                                                .foregroundStyle(ReadingTheme.accent)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                Button {
                    useWebResearch.toggle()
                    runStream()
                } label: {
                    Label(useWebResearch ? "已联网考据" : "联网查原型", systemImage: "globe")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(useWebResearch ? ReadingTheme.accent : .secondary)

                Spacer()

                if isStreaming {
                    Button("停止") {
                        streamTask?.cancel()
                        isStreaming = false
                    }
                    .font(.caption.weight(.medium))
                    .buttonStyle(.bordered)
                } else if !answerText.isEmpty {
                    Button {
                        Task { await saveAsNote() }
                    } label: {
                        Label("存为笔记", systemImage: "highlighter")
                            .font(.caption.weight(.medium))
                    }
                    .readingProminentButtonStyle()
                }
            }
        }
        .padding(18)
        .onAppear { runStream() }
        .onDisappear { streamTask?.cancel() }
        .readingScrollableHalfSheet(fraction: 0.42)
    }

    private func runStream() {
        streamTask?.cancel()
        answerText = ""
        citations = []
        errorMessage = nil
        isStreaming = true

        streamTask = Task {
            do {
                var webHits: [PureReadWebCitation] = []
                if useWebResearch {
                    webHits = await container.webSearchService.searchEncyclopedia(query: selectedText, limit: 3)
                    await MainActor.run { self.citations = webHits }
                }

                let prompt = mode == .translate
                    ? "请将以下原文精准流畅地翻译为现代自然中文：\n「\(selectedText)」"
                    : selectedText
                let stream = try await container.aiService.streamRequest(
                    bookTitle: book.name,
                    chapterTitle: chapterTitle,
                    chapterIndex: chapterIndex,
                    chapterText: chapterBody,
                    task: .explain,
                    userQuestion: prompt,
                    webCitations: webHits,
                    useFastModel: true
                )
                for try await chunk in stream {
                    await MainActor.run { self.answerText += chunk }
                }
                await MainActor.run { self.isStreaming = false }
            } catch is CancellationError {
                await MainActor.run { self.isStreaming = false }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.isStreaming = false
                }
            }
        }
    }

    private func saveAsNote() async {
        let hl = ReadingHighlight(
            bookUrl: book.bookUrl,
            bookName: book.name,
            bookAuthor: book.author,
            chapterIndex: chapterIndex,
            chapterTitle: chapterTitle,
            startOffset: 0,
            length: selectedText.count,
            quote: selectedText,
            note: answerText,
            tags: useWebResearch ? ["AI轻解", "考据"] : ["AI轻解"],
            color: .sky,
            style: .marker
        )
        try? await container.highlightStore.upsert(hl)
        Toast.show("已保存到知识库")
    }
}
