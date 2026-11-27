import PureReadFoundation
import SwiftUI
import UIKit

/// 知识库视图：集中管理全部书籍的划线、批注、标签筛选、全文搜索、Markdown 导出与金句卡片预览。
struct PureReadKnowledgeHubView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var highlights: [ReadingHighlight] = []
    @State private var searchText = ""
    @State private var selectedColor: HighlightColor? = nil
    @State private var onlyWithNotes = false
    @State private var selectedForCard: ReadingHighlight? = nil
    @State private var exportedMarkdown: String? = nil

    private var filtered: [ReadingHighlight] {
        highlights.filter { item in
            if let selectedColor, item.color != selectedColor { return false }
            if onlyWithNotes && !item.hasNote { return false }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            return item.quote.lowercased().contains(q)
                || item.note.lowercased().contains(q)
                || item.bookName.lowercased().contains(q)
                || item.chapterTitle.lowercased().contains(q)
        }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    TextField("搜索摘录、批注或书名…", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                    Toggle("仅笔记", isOn: $onlyWithNotes)
                        .labelsHidden()
                        .toggleStyle(.button)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterChip(title: "全部颜色", active: selectedColor == nil) {
                            selectedColor = nil
                        }
                        ForEach(HighlightColor.allCases, id: \.self) { color in
                            filterChip(title: color.displayName, active: selectedColor == color) {
                                selectedColor = (selectedColor == color) ? nil : color
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            if filtered.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "highlighter")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("暂无划线或阅读笔记")
                            .font(.headline)
                        Text("在阅读正文中长按段落即可添加划线、写下批注或制作金句卡片。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                }
            } else {
                Section("共 \(filtered.count) 条知识摘录") {
                    ForEach(filtered) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Circle()
                                    .fill(swiftColor(item.color))
                                    .frame(width: 10, height: 10)
                                Text(item.bookName)
                                    .font(.caption.weight(.semibold))
                                Text("· \(item.chapterTitle)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    selectedForCard = item
                                } label: {
                                    Image(systemName: "rectangle.portrait.on.rectangle.portrait")
                                        .font(.caption)
                                }
                                .buttonStyle(.plain)
                            }
                            Text(item.quote)
                                .font(.subheadline)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(swiftColor(item.color).opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                            if item.hasNote {
                                Text("批注：\(item.note)")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        .swipeActions {
                            Button(role: .destructive) {
                                Task {
                                    try? await container.highlightStore.delete(id: item.id, bookUrl: item.bookUrl)
                                    await load()
                                }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("知识库")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("导出 MD") {
                    Task {
                        let md = await container.highlightStore.exportMarkdown(for: filtered)
                        if md.isEmpty {
                            Toast.show("暂无可导出的笔记", kind: .information)
                        } else {
                            UIPasteboard.general.string = md
                            exportedMarkdown = md
                            Toast.show("已复制 Markdown 到剪贴板")
                        }
                    }
                }
            }
        }
        .task { await load() }
        .sheet(item: $selectedForCard) { item in
            PureReadQuoteCardSheet(highlight: item)
        }
    }

    private func load() async {
        highlights = (try? await container.highlightStore.allHighlights()) ?? []
    }

    private func filterChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(active ? ReadingTheme.accent : Color.secondary.opacity(0.15), in: Capsule())
            .foregroundStyle(active ? .white : .primary)
    }

    private func swiftColor(_ color: HighlightColor) -> Color {
        let rgb = color.rgb(isDark: false)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

/// 金句卡片预览与复制弹窗。
struct PureReadQuoteCardSheet: View {
    @Environment(\.dismiss) private var dismiss
    let highlight: ReadingHighlight
    @State private var cardStyleIndex = 0

    private let themes: [(name: String, bg: Color, fg: Color)] = [
        ("宣纸", Color(red: 0.97, green: 0.95, blue: 0.90), Color(red: 0.16, green: 0.14, blue: 0.12)),
        ("墨韵", Color(red: 0.12, green: 0.13, blue: 0.15), Color(red: 0.92, green: 0.90, blue: 0.85)),
        ("松烟", Color(red: 0.14, green: 0.25, blue: 0.22), Color(red: 0.94, green: 0.96, blue: 0.93))
    ]

    var body: some View {
        ReadingNavigationStack {
            VStack(spacing: 20) {
                let theme = themes[cardStyleIndex]
                VStack(alignment: .leading, spacing: 18) {
                    Text("“")
                        .font(.system(size: 48, weight: .bold, design: .serif))
                        .foregroundStyle(theme.fg.opacity(0.35))
                        .padding(.bottom, -24)
                    Text(highlight.quote)
                        .font(.system(.title3, design: .serif))
                        .lineSpacing(8)
                        .foregroundStyle(theme.fg)
                    if highlight.hasNote {
                        Text(highlight.note)
                            .font(.footnote)
                            .foregroundStyle(theme.fg.opacity(0.75))
                            .padding(.top, 4)
                    }
                    Divider().overlay(theme.fg.opacity(0.2))
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("《\(highlight.bookName)》")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(theme.fg)
                            Text(highlight.chapterTitle)
                                .font(.caption2)
                                .foregroundStyle(theme.fg.opacity(0.65))
                        }
                        Spacer()
                        Text("纯阅 · PureRead")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(theme.fg.opacity(0.55))
                    }
                }
                .padding(24)
                .background(theme.bg, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
                .padding(.horizontal)

                Picker("卡片风格", selection: $cardStyleIndex) {
                    ForEach(themes.indices, id: \.self) { idx in
                        Text(themes[idx].name).tag(idx)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                Button {
                    UIPasteboard.general.string = "「\(highlight.quote)」——《\(highlight.bookName)》"
                    Toast.show("已复制金句文本")
                } label: {
                    Label("复制金句文本", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal)

                Spacer()
            }
            .padding(.top, 16)
            .navigationTitle("金句卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
