import PureReadAI
import SwiftUI

/// "上次可能听睡着了"补救提示卡：不打断当前界面，三个选项 + 关闭。任一操作后由调用方 acknowledge。
struct PureReadSleepRecoveryCard: View {
    let record: PureReadListeningRecord
    let onJumpBack: () -> Void
    let onContinueFromStop: () -> Void
    let onRecap: () -> Void
    let onDismiss: () -> Void

    private var sentencePreview: String {
        let trimmed = record.lastInteractionSentence.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 18 ? String(trimmed.prefix(18)) + "…" : trimmed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Label("上次可能在『\(sentencePreview)』附近睡着了", systemImage: "moon.zzz")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button {
                    track(.sleepIgnored)
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭提示")
            }
            HStack(spacing: 8) {
                actionButton("回到那里", prominent: true, action: { track(.sleepBack); onJumpBack() })
                actionButton("从停止处继续", prominent: false, action: { track(.sleepIgnored); onContinueFromStop() })
                actionButton("先看回顾", prominent: false, action: { track(.sleepIgnored); onRecap() })
            }
        }
        .onAppear { track(.sleepShown) }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func track(_ event: PureReadUsageEvent) {
        PureReadLocalUsage.track(event, book: record.bookKey, chapter: record.lastInteractionAnchor.chapterIndex)
    }

    @ViewBuilder
    private func actionButton(_ title: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        let label = Text(title).font(.caption.weight(.semibold)).lineLimit(1).frame(maxWidth: .infinity)
        if prominent {
            Button(action: action) { label }.readingProminentButtonStyle()
        } else {
            Button(action: action) { label }.buttonStyle(.bordered).tint(ReadingTheme.accent)
        }
    }
}

extension PureReadCompanionContext {
    /// 换用自定义锚点（例如听书"最后一次操作位置"）。锚点不在当前章时不再携带当前章正文，避免越界。
    func withAnchor(_ anchor: PureReadReadingAnchor) -> PureReadCompanionContext {
        withAnchor(
            anchor,
            currentChapterText: anchor.chapterIndex == self.anchor.chapterIndex ? currentChapterText : nil
        )
    }

    /// 换用自定义锚点并显式指定同章正文（或传 nil 清空当前章正文，避免坐标系差异导致越界）。
    func withAnchor(_ anchor: PureReadReadingAnchor, currentChapterText: String?) -> PureReadCompanionContext {
        PureReadCompanionContext(
            engine: engine,
            aiService: aiService,
            bookKey: bookKey,
            bookTitle: bookTitle,
            isPrivate: isPrivate,
            source: source,
            anchor: anchor,
            currentChapterText: currentChapterText,
            lastReadAt: lastReadAt, typography: typography, onJumpToText: onJumpToText, highlights: highlights
        )
    }
}
