import PureReadAI
import SwiftUI

/// 伴读面板内嵌的「书内找位置」子视图：在已读范围内检索并校验原文候选，点按直跳原文并关闭面板。
struct PureReadPassageLocatorView: View {
    let context: PureReadCompanionContext
    let hasAPIKey: Bool
    let onOpenAISettings: () -> Void
    let onJumpAndClose: (Int, String) -> Void
    let onClose: () -> Void

    @State private var query = ""
    @State private var isSearching = false
    @State private var progressText: String? = nil
    @State private var results: [PureReadLocatedPassage] = []
    @State private var hasSearched = false
    @State private var errorMessage: String? = nil
    @State private var searchTask: Task<Void, Never>? = nil
    @FocusState private var isQueryFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(ReadingTheme.companionBorder).frame(height: 0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: PRSpacing.md) {
                    if !hasAPIKey {
                        PureReadAIKeyMissingCard(
                            message: "配置 API Key 后即可书内找位置。",
                            onConfigure: onOpenAISettings
                        )
                    } else {
                        searchBar
                        contentBody
                    }
                }
                .padding(.horizontal, PRSpacing.page)
                .padding(.vertical, PRSpacing.md)
            }
        }
        .background(ReadingTheme.companionPaper.ignoresSafeArea())
        .onAppear {
            if hasAPIKey { isQueryFocused = true }
        }
        .onDisappear {
            searchTask?.cancel()
        }
    }

    private var header: some View {
        HStack {
            Button(action: onClose) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                    Text("返回")
                        .font(.subheadline)
                }
                .foregroundStyle(ReadingTheme.companionBlue)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Text("书内找位置")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)

            Spacer()

            Color.clear.frame(width: 48, height: 44)
        }
        .padding(.horizontal, PRSpacing.md)
    }

    private var searchBar: some View {
        VStack(alignment: .leading, spacing: PRSpacing.xs) {
            HStack(spacing: PRSpacing.xs) {
                TextField("描述想找的情节，如“主角第一次拿到那把剑”", text: $query)
                    .font(.body)
                    .focused($isQueryFocused)
                    .submitLabel(.search)
                    .onSubmit(runSearch)
                    .frame(minHeight: 44)

                Button {
                    PRHaptics.tap()
                    runSearch()
                } label: {
                    Text(isSearching ? "检索中" : "查找")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                }
                .readingProminentButtonStyle()
                .disabled(isSearching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, PRSpacing.sm)
            .padding(.vertical, PRSpacing.xxs)
            .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous)
                    .strokeBorder(ReadingTheme.companionBorder, lineWidth: 0.5)
            )

            Text("仅在截至第 \(context.anchor.chapterIndex + 1) 章的已读原文内检索，结果均经原文核对。")
                .font(.caption)
                .foregroundStyle(ReadingTheme.companionMuted)
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        if isSearching {
            PureReadCompanionLoading(text: progressText ?? "正在已读范围内查找…")
                .padding(.vertical, PRSpacing.sm)
        } else if let errorMessage {
            Text(errorMessage)
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.statusDanger)
                .padding(PRSpacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
        } else if !results.isEmpty {
            VStack(alignment: .leading, spacing: PRSpacing.xs) {
                Text("找到 \(results.count) 处匹配，点按直跳原文")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.companionMuted)

                ForEach(results) { item in
                    Button {
                        PRHaptics.selection()
                        onJumpAndClose(item.chapterIndex, item.jumpText)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(item.chapterTitle)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.companionBlue)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.companionBlue)
                            }
                            Text(item.excerpt)
                                .font(.subheadline)
                                .foregroundStyle(ReadingTheme.ink)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            if !item.reason.isEmpty {
                                Text(item.reason)
                                    .font(.caption)
                                    .foregroundStyle(ReadingTheme.companionMuted)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .padding(PRSpacing.sm)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous)
                                .strokeBorder(ReadingTheme.companionBorder, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        } else if hasSearched {
            VStack(alignment: .leading, spacing: 6) {
                Text("在已读范围内没有找到匹配的位置")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ReadingTheme.ink)
                Text("可以换一个更具体的关键词、人物名或物品名称再试。")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.companionMuted)
            }
            .padding(PRSpacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
        }
    }

    private func runSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchTask?.cancel()
        isQueryFocused = false
        isSearching = true
        progressText = "正在已读范围内查找…"
        errorMessage = nil
        hasSearched = false
        results = []

        searchTask = Task {
            do {
                let found = try await context.engine.locatePassages(
                    bookKey: context.bookKey,
                    query: trimmed,
                    source: context.source,
                    anchor: context.anchor,
                    currentChapterText: context.currentChapterText,
                    onProgress: { label in
                        progressText = label
                    }
                )
                guard !Task.isCancelled else { return }
                results = found
                hasSearched = true
                isSearching = false
            } catch is CancellationError {
                isSearching = false
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                isSearching = false
            }
        }
    }
}
