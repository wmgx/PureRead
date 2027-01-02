import PureReadAI
import SwiftUI

/// 水章非打断提示卡片（照搬 `PureReadSleepRecoveryCard` 样式，绝不展示后续剧情要点，绝不自动跳章）。
struct PureReadLowDensityHintCard: View {
    enum Mode {
        case reading(onJump: (() -> Void)?)
        case listening(onSkip: (() -> Void)?, onBoost: (() -> Void)?)
    }

    let run: PureReadLowDensityRun
    let mode: Mode
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Label("接下来 \(run.count) 章信息密度较低", systemImage: "forward.end")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }

            HStack(spacing: 8) {
                switch mode {
                case .reading(let onJump):
                    if run.hasTargetChapter, let onJump {
                        actionButton("跳到第 \(run.targetChapter + 1) 章", prominent: true, action: onJump)
                    }
                    actionButton("关闭", prominent: false, action: onDismiss)
                case .listening(let onSkip, let onBoost):
                    if run.hasTargetChapter, let onSkip {
                        actionButton("跳过", prominent: true, action: onSkip)
                    }
                    if let onBoost {
                        actionButton("加速听", prominent: !(run.hasTargetChapter && onSkip != nil), action: onBoost)
                    }
                    actionButton("关闭", prominent: false, action: onDismiss)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
