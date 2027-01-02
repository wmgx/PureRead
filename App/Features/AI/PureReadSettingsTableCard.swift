import PureReadAI
import SwiftUI

/// 伴读回答附件：按 境界/势力/官职/地理/其他 分组的已读设定表卡片。
struct PureReadSettingsTableCard: View {
    let table: PureReadAnswerAttachment.SettingsTable
    let onChapter: ((Int) -> Void)?

    private var groupedEntries: [(category: PureReadAnswerAttachment.SettingsTable.Category, entries: [PureReadAnswerAttachment.SettingsTable.Entry])] {
        PureReadAnswerAttachment.SettingsTable.Category.allCases.compactMap { category in
            let items = table.entries.filter { $0.category == category }
            return items.isEmpty ? nil : (category, items)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PRSpacing.sm) {
            if let title = table.title, !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
            }

            ForEach(groupedEntries, id: \.category) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.category.rawValue)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.companionBlue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(ReadingTheme.companionBlueSoft, in: Capsule())

                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Text("名称")
                                .frame(width: 76, alignment: .leading)
                            Text("说明")
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text("出处")
                                .frame(width: 56, alignment: .trailing)
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReadingTheme.companionMuted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)

                        Rectangle()
                            .fill(ReadingTheme.companionBorder)
                            .frame(height: 0.5)

                        ForEach(Array(group.entries.enumerated()), id: \.offset) { idx, entry in
                            if idx > 0 {
                                Rectangle()
                                    .fill(ReadingTheme.companionBorder.opacity(0.6))
                                    .frame(height: 0.5)
                            }
                            HStack(alignment: .top, spacing: 8) {
                                Text(entry.name)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ReadingTheme.ink)
                                    .frame(width: 76, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(entry.description)
                                    .font(.caption)
                                    .foregroundStyle(ReadingTheme.ink)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                chapterCell(entry.chapterIndex)
                                    .frame(width: 56, alignment: .trailing)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                        }
                    }
                    .background(ReadingTheme.companionPaper.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(ReadingTheme.companionBorder.opacity(0.8), lineWidth: 0.5)
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func chapterCell(_ chapterIndex: Int) -> some View {
        let label = "第 \(chapterIndex + 1) 章"
        if let onChapter, chapterIndex >= 0 {
            Button(label) { onChapter(chapterIndex) }
                .buttonStyle(.plain)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(ReadingTheme.companionBlue)
        } else {
            Text(label)
                .font(.caption2)
                .foregroundStyle(ReadingTheme.companionMuted)
        }
    }
}
