import SwiftUI
import UIKit

/// 原生跟手文字选择画布：
/// - 仅在文本/排版签名真正变化且无活跃选区时更新 `attributedText`，彻底解决拖动选区手柄时因 SwiftUI 重绘导致选择态丢失的问题；
/// - 通过 `selectedText` 实时回传选区内容，供外层阅读器自动锁定翻页手势并弹出跟手操作浮条（复制 / 划线 / 净化 / AI 轻解）。
struct PureReadSelectableTextCanvas: UIViewRepresentable {
    let text: String
    var chapterTitle: String? = nil
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let paragraphSpacing: CGFloat
    let textColor: UIColor
    @Binding var selectedText: String?
    let clearSelectionToken: UUID
    var onTap: ((CGPoint) -> Void)? = nil

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        @Binding var selectedText: String?
        var onTap: ((CGPoint) -> Void)?
        weak var textView: UITextView?
        var lastRenderSignature: String = ""
        var lastClearToken: UUID = UUID()
        var lastSelectionActiveAt: Date = .distantPast

        init(selectedText: Binding<String?>, onTap: ((CGPoint) -> Void)?) {
            self._selectedText = selectedText
            self.onTap = onTap
        }

        @MainActor
        func textViewDidChangeSelection(_ textView: UITextView) {
            let range = textView.selectedRange
            guard range.length > 0,
                  let nsText = textView.text as NSString?,
                  range.location + range.length <= nsText.length else {
                if selectedText != nil {
                    lastSelectionActiveAt = Date()
                    selectedText = nil
                }
                return
            }
            lastSelectionActiveAt = Date()
            let picked = nsText.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = picked.isEmpty ? nil : picked
            if selectedText != normalized {
                selectedText = normalized
            }
        }

        @MainActor
        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let tv = textView else { return }
            // 若当前存在选区，或刚刚点击取消选区，严禁误触发翻页/唤出菜单
            guard tv.selectedRange.length == 0,
                  selectedText == nil,
                  Date().timeIntervalSince(lastSelectionActiveAt) > 0.25 else {
                return
            }
            onTap?(gesture.location(in: tv))
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(selectedText: $selectedText, onTap: onTap)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.dataDetectorTypes = []
        tv.delegate = context.coordinator
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        tv.addGestureRecognizer(tap)
        context.coordinator.textView = tv
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.textView = uiView

        if context.coordinator.lastClearToken != clearSelectionToken {
            context.coordinator.lastClearToken = clearSelectionToken
            if uiView.selectedRange.length > 0 {
                context.coordinator.lastSelectionActiveAt = Date()
                uiView.selectedRange = NSRange(location: 0, length: 0)
            }
            if selectedText != nil {
                DispatchQueue.main.async { self.selectedText = nil }
            }
        }

        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        textColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        let signature = "\(text.hashValue)|\(text.count)|\(chapterTitle ?? "")|\(Int(fontSize * 10))|\(Int(lineSpacing * 10))|\(Int(paragraphSpacing * 10))|\(Int(r * 255))-\(Int(g * 255))-\(Int(b * 255))"

        // 拖动选择期间若正文和排版未变，严禁重写 attributedText，保证选区手柄 100% 跟手不丢失
        guard context.coordinator.lastRenderSignature != signature else { return }
        context.coordinator.lastRenderSignature = signature

        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = paragraphSpacing
        style.alignment = .justified
        style.lineBreakMode = .byWordWrapping

        let attributed = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: UIFont.systemFont(ofSize: fontSize),
                .foregroundColor: textColor,
                .paragraphStyle: style
            ]
        )
        if let title = chapterTitle, !title.isEmpty, text.hasPrefix(title) {
            let titleRange = NSRange(location: 0, length: (title as NSString).length)
            let titleStyle = NSMutableParagraphStyle()
            titleStyle.lineSpacing = max(4, lineSpacing * 0.5)
            titleStyle.paragraphSpacing = paragraphSpacing + 10
            titleStyle.alignment = .left
            attributed.addAttributes([
                .font: UIFont.boldSystemFont(ofSize: fontSize + 5),
                .paragraphStyle: titleStyle
            ], range: titleRange)
        }
        uiView.attributedText = attributed
    }
}

/// 选中文字时浮现在阅读器底部的轻量操作栏（复制 / 划线 / 净化 / AI 轻解 / 取消）。
struct PureReadSelectionActionBar: View {
    let selectedText: String
    let onCopy: () -> Void
    let onHighlight: () -> Void
    let onReplaceRule: () -> Void
    let onAIExplain: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            actionButton("复制", icon: "doc.on.doc", action: onCopy)
            actionButton("划线", icon: "highlighter", action: onHighlight)
            actionButton("净化", icon: "wand.and.stars", action: onReplaceRule)
            actionButton("AI 轻解", icon: "sparkles", action: onAIExplain)
            Divider().frame(height: 22)
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 36)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
        }
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func actionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                Text(title).font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }
}
