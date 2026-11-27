import PureReadAI
import PureReadFoundation
import PureReadModels
import SwiftUI
import UIKit

/// AI 3.0 阅读伴读工作台：防剧透本章摘要、人物关系脉络、段落典故精解与自由提问，支持一键转存知识库。
struct PureReadAICompanionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: PureReadAppContainer

    let book: PureReadBook
    let chapterTitle: String
    let chapterIndex: Int
    let chapterBody: String
    let initialExcerpt: String?

    @State private var selectedTask: PureReadAITaskKind = .summary
    @State private var customQuestion: String = ""
    @State private var messages: [PureReadAIMessage] = []
    @State private var isLoading = false
    @State private var errorMessage: String? = nil
    @State private var showAISettings = false

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 0) {
                Picker("伴读模式", selection: $selectedTask) {
                    ForEach(PureReadAITaskKind.allCases) { task in
                        Text(task.rawValue).tag(task)
                    }
                }
                .pickerStyle(.segmented)
                .padding()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if messages.isEmpty && !isLoading {
                            VStack(spacing: 10) {
                                Image(systemName: "sparkles")
                                    .font(.largeTitle)
                                    .foregroundStyle(ReadingTheme.accent)
                                Text("纯阅 AI 3.0 防剧透伴读")
                                    .font(.headline)
                                Text("上下文严格锁定在《\(book.name)》第 \(chapterIndex + 1) 章及之前，绝不剧透后续剧情。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                Button("立即生成\(selectedTask.rawValue)") {
                                    Task { await runTask() }
                                }
                                .buttonStyle(.borderedProminent)
                                .padding(.top, 4)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(28)
                        }

                        ForEach(messages) { msg in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(msg.role == "user" ? "你的提问" : "AI 伴读")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(msg.role == "user" ? .secondary : ReadingTheme.accent)
                                    Spacer()
                                    if msg.role == "assistant" {
                                        Button {
                                            UIPasteboard.general.string = msg.content
                                            Toast.show("已复制 AI 回复")
                                        } label: {
                                            Image(systemName: "doc.on.doc").font(.caption)
                                        }
                                        Button {
                                            Task { await saveAsHighlightNote(msg.content) }
                                        } label: {
                                            Image(systemName: "highlighter").font(.caption)
                                        }
                                    }
                                }
                                Text(msg.content)
                                    .font(.subheadline)
                                    .textSelection(.enabled)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                msg.role == "user"
                                    ? Color.secondary.opacity(0.10)
                                    : ReadingTheme.accent.opacity(0.09),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                        }

                        if isLoading {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("AI 正在阅读本章并组织回复…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 8)
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 12)
                }

                Divider()

                HStack(spacing: 8) {
                    TextField(selectedTask == .explain ? "输入要解释的词句或典故…" : "输入追问或留空直接执行…", text: $customQuestion)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        Task { await runTask() }
                    } label: {
                        Image(systemName: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isLoading)
                }
                .padding()
            }
            .navigationTitle("AI 伴读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showAISettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                if let initialExcerpt, !initialExcerpt.isEmpty {
                    selectedTask = .explain
                    customQuestion = initialExcerpt
                }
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
            }
        }
    }

    private func runTask() async {
        isLoading = true
        errorMessage = nil
        let q = customQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        let promptPreview = q.isEmpty ? "【\(selectedTask.rawValue)】\(chapterTitle)" : "【\(selectedTask.rawValue)】\(q)"
        messages.append(PureReadAIMessage(role: "user", content: promptPreview))
        customQuestion = ""
        defer { isLoading = false }

        do {
            let reply = try await container.aiService.sendRequest(
                bookTitle: book.name,
                chapterTitle: chapterTitle,
                chapterIndex: chapterIndex,
                chapterText: chapterBody,
                task: selectedTask,
                userQuestion: q.isEmpty ? nil : q
            )
            messages.append(PureReadAIMessage(role: "assistant", content: reply))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveAsHighlightNote(_ content: String) async {
        let hl = ReadingHighlight(
            bookUrl: book.bookUrl,
            bookName: book.name,
            bookAuthor: book.author,
            chapterIndex: chapterIndex,
            chapterTitle: chapterTitle,
            startOffset: 0,
            length: min(80, chapterTitle.count),
            quote: initialExcerpt ?? chapterTitle,
            note: content,
            tags: ["AI伴读", selectedTask.rawValue],
            color: .lavender,
            style: .marker
        )
        try? await container.highlightStore.upsert(hl)
        Toast.show("已转存到知识库")
    }
}
