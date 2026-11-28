import PureReadLibrary
import SwiftUI

/// 阅读统计仪表盘：深色今日主卡、每日阅读目标进度环、12 周热力图、可点按 14 天趋势柱图与真封面书籍时长排行。
struct PureReadStatisticsView: View {
    @EnvironmentObject private var container: PureReadAppContainer
    @AppStorage("pureread.dailyGoalMinutes") private var dailyGoalMinutes: Int = 30
    @State private var snapshot: PureReadReadingStatsSnapshot? = nil
    @State private var selectedDayKey: String? = nil

    private var todayLabel: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: Date())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let snap = snapshot {
                    heroTodayCard(snap)
                    dailyGoalCard(snap)
                    kpiGrid(snap)
                    trendChartCard(snap)
                    heatmapCard(snap)
                    leaderboardCard(snap)
                } else {
                    ProgressView("正在汇总阅读统计…")
                        .frame(maxWidth: .infinity, minHeight: 220)
                }
            }
            .padding(20)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(.bottom, container.audioController.hasActiveSession ? 96 : 24)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle("阅读统计")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            snapshot = await container.statsStore.snapshot()
        }
    }

    private func heroTodayCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("今日阅读")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                Text(todayLabel)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.65))
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(formatDuration(snap.todaySeconds))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Spacer()
                if snap.currentStreakDays > 0 {
                    Label("连续 \(snap.currentStreakDays) 天", systemImage: "flame.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.16), in: Capsule())
                }
            }

            HStack(spacing: 16) {
                Text("累计阅读 \(formatDuration(snap.totalSeconds))")
                Text("·")
                Text("均速 \(snap.wordsPerMinute) 字/分")
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.72))
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.emphasisSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
        }
        .shadow(color: .black.opacity(0.08), radius: 16, y: 6)
    }

    private func dailyGoalCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let goalSec = max(60, dailyGoalMinutes * 60)
        let ratio = min(1.0, Double(snap.todaySeconds) / Double(goalSec))
        let pct = Int((ratio * 100).rounded())

        return HStack(spacing: 16) {
            ZStack {
                Circle()
                    .stroke(ReadingTheme.separator.opacity(0.65), lineWidth: 7)
                Circle()
                    .trim(from: 0, to: ratio)
                    .stroke(ReadingTheme.accent, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(pct)%")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(ReadingTheme.ink)
            }
            .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 4) {
                Text("每日阅读目标")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Text(ratio >= 1 ? "今日目标已达成" : "距离 \(dailyGoalMinutes) 分钟目标还差 \(formatDuration(max(0, goalSec - snap.todaySeconds)))")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }

            Spacer(minLength: 4)

            Menu {
                ForEach([15, 30, 45, 60, 90, 120], id: \.self) { mins in
                    Button("\(mins) 分钟") { dailyGoalMinutes = mins }
                }
            } label: {
                Text("\(dailyGoalMinutes) 分钟")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ReadingTheme.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(ReadingTheme.accentSoft, in: Capsule())
            }
        }
        .padding(16)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
        }
    }

    private func kpiGrid(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        return LazyVGrid(columns: columns, spacing: 12) {
            statTile(title: "累计字数", value: formatWords(snap.totalWords), subtitle: "书架共 \(container.books.count) 本", icon: "text.book.closed")
            statTile(title: "最长连续", value: "\(snap.longestStreakDays) 天", subtitle: "当前连续 \(snap.currentStreakDays) 天", icon: "trophy")
        }
    }

    private func statTile(title: String, value: String, subtitle: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                Spacer()
                Image(systemName: icon).font(.caption).foregroundStyle(ReadingTheme.accent)
            }
            Text(value)
                .font(.title3.weight(.bold))
                .foregroundStyle(ReadingTheme.ink)
                .monospacedDigit()
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
        }
    }

    private func trendChartCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let maxSec = max(60, snap.recent14Days.map(\.totalSeconds).max() ?? 60)
        let activeDay = snap.recent14Days.first { $0.dayKey == selectedDayKey } ?? snap.recent14Days.last

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("近 14 天趋势")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                if let activeDay {
                    Text("\(activeDay.dayKey) · \(formatDuration(activeDay.totalSeconds))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(snap.recent14Days) { day in
                    let ratio = CGFloat(day.totalSeconds) / CGFloat(maxSec)
                    let isSelected = activeDay?.dayKey == day.dayKey
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            selectedDayKey = day.dayKey
                        }
                    } label: {
                        VStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(
                                    day.totalSeconds > 0
                                        ? (isSelected ? ReadingTheme.accent : ReadingTheme.accent.opacity(0.7))
                                        : ReadingTheme.separator.opacity(0.55)
                                )
                                .frame(height: max(6, ratio * 96))
                            Text(String(day.dayKey.suffix(2)))
                                .font(.system(size: 9, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(height: 120, alignment: .bottom)
        }
        .padding(16)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
        }
    }

    private func heatmapCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let rows = Array(repeating: GridItem(.fixed(14), spacing: 4), count: 7)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("近 12 周阅读热力图")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text("84 天")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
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
                Text("少").font(.caption2).foregroundStyle(ReadingTheme.secondaryInk)
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(heatmapColor(level: level))
                        .frame(width: 10, height: 10)
                }
                Text("多").font(.caption2).foregroundStyle(ReadingTheme.secondaryInk)
            }
        }
        .padding(16)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
        }
    }

    private func leaderboardCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let maxBookSec = max(1, snap.topBooks.first?.totalSeconds ?? 1)
        return VStack(alignment: .leading, spacing: 12) {
            Text("书籍时长排行")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
            if snap.topBooks.isEmpty {
                Text("完成首次阅读后自动生成书籍阅读时长排行。")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            } else {
                ForEach(Array(snap.topBooks.prefix(10).enumerated()), id: \.element.id) { idx, item in
                    let matchedBook = container.books.first { $0.bookUrl == item.bookUrl || $0.name == item.bookTitle }
                    HStack(spacing: 12) {
                        Text("\(idx + 1)")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .frame(width: 18)

                        PureReadBookCoverView(
                            title: item.bookTitle,
                            author: matchedBook?.author ?? "",
                            coverURL: matchedBook?.customCoverUrl ?? matchedBook?.coverUrl,
                            cornerRadius: 5
                        )
                        .frame(width: 30, height: 42)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.bookTitle)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ReadingTheme.ink)
                                    .lineLimit(1)
                                Spacer()
                                Text(formatDuration(item.totalSeconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(ReadingTheme.accentSoft)
                                    Capsule().fill(ReadingTheme.accentFill)
                                        .frame(width: geo.size.width * (CGFloat(item.totalSeconds) / CGFloat(maxBookSec)))
                                }
                            }
                            .frame(height: 3.5)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(16)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(ReadingTheme.separator.opacity(0.45), lineWidth: 0.5)
        }
    }

    private func heatmapColor(level: Int) -> Color {
        switch level {
        case 0: return ReadingTheme.separator.opacity(0.55)
        case 1: return ReadingTheme.accent.opacity(0.24)
        case 2: return ReadingTheme.accent.opacity(0.45)
        case 3: return ReadingTheme.accent.opacity(0.70)
        default: return ReadingTheme.accent.opacity(0.95)
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) 秒" }
        let mins = seconds / 60
        if mins < 60 { return "\(mins) 分钟" }
        let h = mins / 60
        let m = mins % 60
        return m == 0 ? "\(h) 小时" : "\(h) 时 \(m) 分"
    }

    private func formatWords(_ words: Int) -> String {
        if words >= 10_000 {
            return String(format: "%.1f 万字", Double(words) / 10_000.0)
        }
        return "\(words) 字"
    }
}
