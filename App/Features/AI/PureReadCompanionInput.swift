import PureReadAI
import SwiftUI

extension PureReadAskTurn {
    var isPassage: Bool {
        if case .passage = reference { return true }
        return false
    }
}

extension PureReadAskTurn.Reference {
    var suggestedQuestion: String {
        switch self {
        case .passage: return "解释这段话"
        case .character: return "这个人和主角是什么关系？"
        case .highlights: return "结合这些划线和批注，帮我梳理我关注的线索。"
        case .term: return "这个词在书里是什么意思？"
        }
    }
}

/// 输入时可以移除引用，发送后点击长引文可展开。
struct PureReadCompanionQuote: View {
    let reference: PureReadAskTurn.Reference
    var onRemove: (() -> Void)?
    @State private var expanded = false

    var body: some View {
        HStack(spacing: PRSpacing.xs) {
            Text(reference.label)
                .font(.subheadline)
                .lineLimit(expanded ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, PRSpacing.xs)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(ReadingTheme.companionBlue.opacity(0.65))
                        .frame(width: 2.5)
                }
                .onTapGesture {
                    if onRemove == nil {
                        withAnimation(PRMotion.snappy) { expanded.toggle() }
                    }
                }
            if let onRemove {
                Spacer(minLength: 0)
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移除引用")
            }
        }
        .foregroundStyle(ReadingTheme.secondaryInk)
    }
}

/// 可直接点的问题：一行文字加细分隔线，空白页和回答后的追问共用。
struct PureReadCompanionQuestionRow: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: PRSpacing.xs) {
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.ink)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: PRSpacing.xs)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ReadingTheme.companionMuted.opacity(0.7))
            }
            .padding(.vertical, PRSpacing.xs)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .overlay(alignment: .top) {
            Rectangle().fill(ReadingTheme.companionBorder).frame(height: 0.5)
        }
    }
}

/// 编辑历史消息重发时显示在输入框顶部的提示条。
struct PureReadComposerEditingBanner: View {
    let affectedFollowingCount: Int
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "pencil")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(ReadingTheme.companionBlue)
            Text(affectedFollowingCount > 0 ? "正在编辑 · 重发将替换后续 \(affectedFollowingCount) 轮" : "正在编辑问题")
                .font(.caption.weight(.medium))
                .foregroundStyle(ReadingTheme.ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("取消", action: onCancel)
                .font(.caption.weight(.semibold))
                .foregroundStyle(ReadingTheme.companionMuted)
                .frame(minWidth: 44, minHeight: 32, alignment: .trailing)
                .contentShape(Rectangle())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(ReadingTheme.companionBlueSoft.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// 输入栏上方的上下文追问建议胶囊。
struct PureReadFollowUpChips: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        let action: () -> Void
    }

    let items: [Item]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: PRSpacing.xs) {
                ForEach(items) { item in
                    Button {
                        PRHaptics.tap(intensity: 0.7)
                        item.action()
                    } label: {
                        HStack(spacing: 4) {
                            Text(item.title)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(ReadingTheme.companionMuted)
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(ReadingTheme.surface, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(ReadingTheme.companionBorder, lineWidth: 0.75)
                        }
                    }
                    .buttonStyle(PureReadPressStyle(scale: 0.97))
                }
            }
            .padding(.horizontal, PRSpacing.md)
            .padding(.vertical, 4)
        }
        .frame(maxWidth: 712)
    }
}
