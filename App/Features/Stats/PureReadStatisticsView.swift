import PureReadLibrary
import SwiftUI

/// 阅读统计 2.5 仪表盘：累计与今日时长、连续打卡天数、12 周阅读热力图、近 14 天趋势柱状图与书籍阅读排行（兼容 iOS 15+）。
struct PureReadStatisticsView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @State private var snapshot: PureReadReadingStatsSnapshot? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let snap = snapshot {
                    kpiGrid(snap)
                    heatmapCard(snap)
                    trendChartCard(snap)
                    leaderboardCard(snap)
                } else {
                    ProgressView("正在汇总阅读统计…")
                        .frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding()
        }
        .background(ReadingTheme.groupedCanvas.ignoresSafeArea())
        .navigationTitle("阅读统计 2.5")
        .task {
            snapshot = await container.statsStore.snapshot()
        }
    }

    private func kpiGrid(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        return LazyVGrid(columns: columns, spacing: 12) {
            statTile(title: "累计阅读", value: formatDuration(snap.totalSeconds), subtitle: "总字数约 \(snap.totalWords) 字", icon: "clock.fill")
            statTile(title: "今日阅读", value: formatDuration(snap.todaySeconds), subtitle: "均速 \(snap.wordsPerMinute) 字/分", icon: "sun.max.fill")
            statTile(title: "当前连续", value: "\(snap.currentStreakDays) 天", subtitle: "保持专注节奏", icon: "flame.fill")
            statTile(title: "最长纪录", value: "\(snap.longestStreakDays) 天", subtitle: "书架共 \(container.books.count) 本", icon: "trophy.fill")
        }
    }

    private func statTile(title: String, value: String, subtitle: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: icon).font(.caption).foregroundStyle(ReadingTheme.accent)
            }
            Text(value)
                .font(.title3.weight(.bold))
                .monospacedDigit()
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func heatmapCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let rows = Array(repeating: GridItem(.fixed(14), spacing: 4), count: 7)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("近 12 周阅读热力图").font(.headline)
                Spacer()
                Text("84 天").font(.caption).foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(rows: rows, spacing: 4) {
                    ForEach(snap.heatmapDays) { day in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(heatmapColor(level: day.intensityLevel))
                            .frame(width: 14, height: 14)
                    }
                }
                .padding(.vertical, 4)
            }
            HStack(spacing: 4) {
                Text("少").font(.caption2).foregroundStyle(.secondary)
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(heatmapColor(level: level))
                        .frame(width: 10, height: 10)
                }
                Text("多").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func trendChartCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let maxSec = max(60, snap.recent14Days.map(\.totalSeconds).max() ?? 60)
        return VStack(alignment: .leading, spacing: 10) {
            Text("近 14 天阅读趋势").font(.headline)
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(snap.recent14Days) { day in
                    let ratio = CGFloat(day.totalSeconds) / CGFloat(maxSec)
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(day.totalSeconds > 0 ? ReadingTheme.accent : Color.secondary.opacity(0.16))
                            .frame(height: max(6, ratio * 96))
                        Text(String(day.dayKey.suffix(2)))
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 118, alignment: .bottom)
        }
        .padding(16)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func leaderboardCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("书籍时长排行").font(.headline)
            if snap.topBooks.isEmpty {
                Text("开始阅读书籍后，这里会自动累计每本书的真实阅读时长与阅读会话。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(snap.topBooks.prefix(10).enumerated()), id: \.element.id) { idx, item in
                    HStack {
                        Text("\(idx + 1)")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .frame(width: 22)
                            .foregroundStyle(idx < 3 ? ReadingTheme.accent : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.bookTitle).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text("\(item.sessionCount) 次阅读 · 约 \(item.totalWords) 字")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(formatDuration(item.totalSeconds))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(ReadingTheme.accent)
                    }
                    if idx + 1 < min(10, snap.topBooks.count) {
                        Divider()
                    }
                }
            }
        }
        .padding(16)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func heatmapColor(level: Int) -> Color {
        switch level {
        case 0: return Color.secondary.opacity(0.14)
        case 1: return ReadingTheme.accent.opacity(0.30)
        case 2: return ReadingTheme.accent.opacity(0.55)
        case 3: return ReadingTheme.accent.opacity(0.78)
        default: return ReadingTheme.accent
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) 秒" }
        let mins = seconds / 60
        if mins < 60 { return "\(mins) 分钟" }
        let hours = mins / 60
        let remMins = mins % 60
        return "\(hours) 小时 \(remMins) 分"
    }
}
