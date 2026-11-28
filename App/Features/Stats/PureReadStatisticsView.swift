import PureReadLibrary
import SwiftUI
import UIKit

/// 阅读统计仪表盘：纯白底 + 扁平 `#F4F4F5` 卡片体系、简洁今日主卡、周/月/年/全部切换、每日/年度目标、看听分布、7 天柱图与带月/周坐标轴的 12 周热力图。
struct PureReadStatisticsView: View {
    enum Period: String, CaseIterable, Identifiable {
        case week = "周"
        case month = "月"
        case year = "年"
        case all = "全部"
        var id: String { rawValue }
    }

    @EnvironmentObject private var container: PureReadAppContainer
    @AppStorage("pureread.dailyGoalMinutes") private var dailyGoalMinutes: Int = 30
    @AppStorage("pureread.yearlyGoalBooks") private var yearlyGoalBooks: Int = 24

    @State private var snapshot: PureReadReadingStatsSnapshot? = nil
    @State private var period: Period = .week
    @State private var selectedDayKey: String? = nil

    private var shortDateLabel: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f.string(from: Date())
    }

    private var currentYear: Int {
        Calendar.current.component(.year, from: Date())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let snap = snapshot {
                    heroTodayCard(snap)

                    Picker("统计周期", selection: $period) {
                        ForEach(Period.allCases) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)

                    dailyGoalCard(snap)
                    yearlyGoalCard
                    readingVsListeningCard(snap)
                    summaryQuadCard(snap)
                    sevenDayChartCard(snap)
                    heatmapCard(snap)
                    leaderboardCard(snap)
                } else {
                    ProgressView("正在汇总阅读统计…")
                        .frame(maxWidth: .infinity, minHeight: 220)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(.bottom, container.audioController.hasActiveSession ? 96 : 24)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle("阅读统计")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    if let snap = snapshot {
                        let report = buildTextReport(snap)
                        UIPasteboard.general.string = report
                        Toast.show("已复制阅读统计报告")
                    }
                } label: {
                    Image(systemName: "arrow.down.doc")
                }
                Button {
                    if let snap = snapshot {
                        let report = buildTextReport(snap)
                        UIPasteboard.general.string = report
                        Toast.show("已复制分享文案")
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .task {
            snapshot = await container.statsStore.snapshot()
        }
    }

    private func heroTodayCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("今日阅读")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.76))
                Spacer()
                Text(shortDateLabel)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.68))
            }

            HStack(alignment: .firstTextBaseline) {
                Text(formatDuration(snap.todaySeconds))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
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
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.emphasisSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
        }
    }

    private func dailyGoalCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let goalSec = max(60, dailyGoalMinutes * 60)
        let todayMins = snap.todaySeconds / 60
        let ratio = min(1.0, Double(snap.todaySeconds) / Double(goalSec))
        let pct = Int((ratio * 100).rounded())

        return HStack(spacing: 18) {
            ZStack {
                Circle()
                    .stroke(ReadingTheme.separator.opacity(0.75), lineWidth: 8)
                Circle()
                    .trim(from: 0, to: ratio)
                    .stroke(ReadingTheme.accent, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(pct)%")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(ReadingTheme.ink)
            }
            .frame(width: 76, height: 76)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("每日阅读目标")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                    Spacer()
                    Menu {
                        ForEach([15, 30, 45, 60, 90, 120], id: \.self) { mins in
                            Button("\(mins) 分钟") { dailyGoalMinutes = mins }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("\(dailyGoalMinutes) 分钟")
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(ReadingTheme.surface, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(ReadingTheme.separator.opacity(0.6), lineWidth: 0.5)
                        }
                    }
                }

                Text("\(todayMins) / \(dailyGoalMinutes) 分钟 · \(pct)%")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(ReadingTheme.ink)

                Text(ratio >= 1 ? "今日阅读目标已达成" : "距离今日目标还差 \(formatDuration(max(0, goalSec - snap.todaySeconds)))")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .lineLimit(1)
            }
        }
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var yearlyGoalCard: some View {
        let finishedCount = container.books.filter { $0.status == .finished }.count
        let ratio = min(1.0, Double(finishedCount) / Double(max(1, yearlyGoalBooks)))
        let pct = Int((ratio * 100).rounded())

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(String(currentYear)) 年度目标")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Menu {
                    ForEach([6, 12, 24, 36, 50, 100], id: \.self) { target in
                        Button("读完 \(target) 本") { yearlyGoalBooks = target }
                    }
                } label: {
                    Label("调整目标", systemImage: "pencil")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(ReadingTheme.surface, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(ReadingTheme.separator.opacity(0.6), lineWidth: 0.5)
                        }
                }
            }

            HStack(spacing: 14) {
                Text("已读完 \(finishedCount) / \(yearlyGoalBooks) 本")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text("\(pct)%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(ReadingTheme.separator.opacity(0.7))
                    Capsule().fill(ReadingTheme.accent)
                        .frame(width: max(ratio > 0 ? 6 : 0, geo.size.width * ratio))
                }
            }
            .frame(height: 6)
        }
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func readingVsListeningCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("看书与听书分布")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Circle().fill(ReadingTheme.accent).frame(width: 7, height: 7)
                        Text("看书")
                    }
                    HStack(spacing: 4) {
                        Circle().fill(ReadingTheme.coral).frame(width: 7, height: 7)
                        Text("听书")
                    }
                }
                .font(.caption2)
                .foregroundStyle(ReadingTheme.secondaryInk)
            }

            distributionRow(title: "今日", readingSeconds: snap.todaySeconds, listeningSeconds: 0)
            distributionRow(title: "累计", readingSeconds: snap.totalSeconds, listeningSeconds: 0)
        }
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func distributionRow(title: String, readingSeconds: Int, listeningSeconds: Int) -> some View {
        let total = max(1, readingSeconds + listeningSeconds)
        let readRatio = CGFloat(readingSeconds) / CGFloat(total)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                Spacer()
                Text(formatDuration(readingSeconds + listeningSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ReadingTheme.ink)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(ReadingTheme.separator.opacity(0.65))
                    if readingSeconds + listeningSeconds > 0 {
                        HStack(spacing: 1) {
                            Capsule().fill(ReadingTheme.accent)
                                .frame(width: max(4, geo.size.width * readRatio))
                            if listeningSeconds > 0 {
                                Capsule().fill(ReadingTheme.coral)
                            }
                        }
                    }
                }
            }
            .frame(height: 6)
        }
    }

    private func summaryQuadCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let recent7Sec = snap.recent14Days.suffix(7).reduce(0) { $0 + $1.totalSeconds }
        let periodLabel: String = {
            switch period {
            case .week: return "近 7 天阅读"
            case .month: return "近 30 天阅读"
            case .year: return "\(currentYear) 累计"
            case .all: return "历史累计"
            }
        }()
        let periodSec = period == .week ? recent7Sec : snap.totalSeconds

        return VStack(spacing: 14) {
            HStack(spacing: 0) {
                quadMetric(title: periodLabel, value: formatDuration(periodSec))
                quadMetric(title: "连续阅读", value: "\(snap.currentStreakDays) 天")
            }
            Rectangle().fill(ReadingTheme.separator.opacity(0.8)).frame(height: 0.5)
            HStack(spacing: 0) {
                quadMetric(title: "累计字数", value: formatWords(snap.totalWords))
                quadMetric(title: "估算语速", value: "\(snap.wordsPerMinute) 字/分")
            }
        }
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func quadMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(ReadingTheme.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sevenDayChartCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let days = Array(snap.recent14Days.suffix(7))
        let maxSec = max(60, days.map(\.totalSeconds).max() ?? 60)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("最近 7 天")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text("每日阅读时长")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }

            HStack(alignment: .bottom, spacing: 10) {
                ForEach(Array(days.enumerated()), id: \.element.id) { idx, day in
                    let isToday = idx == days.count - 1
                    let isSelected = selectedDayKey == day.dayKey || (selectedDayKey == nil && isToday)
                    let ratio = CGFloat(day.totalSeconds) / CGFloat(maxSec)
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { selectedDayKey = day.dayKey }
                    } label: {
                        VStack(spacing: 6) {
                            Text(day.totalSeconds > 0 ? shortBarValue(day.totalSeconds) : "")
                                .font(.system(size: 10, weight: .medium).monospacedDigit())
                                .foregroundStyle(isSelected ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                .frame(height: 14)
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(
                                    day.totalSeconds > 0
                                        ? (isSelected ? ReadingTheme.accent : ReadingTheme.accent.opacity(0.45))
                                        : ReadingTheme.separator.opacity(0.65)
                                )
                                .frame(height: max(8, ratio * 104))
                            Text(weekdayShortLabel(from: day.dayKey, isToday: isToday))
                                .font(.system(size: 11, weight: isToday ? .semibold : .regular))
                                .foregroundStyle(isToday ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(height: 146, alignment: .bottom)
        }
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func heatmapCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let weekColumns = stride(from: 0, to: snap.heatmapDays.count, by: 7).map { start in
            Array(snap.heatmapDays[start..<min(start + 7, snap.heatmapDays.count)])
        }
        let activeDays = snap.heatmapDays.filter { $0.intensityLevel > 0 }.count
        let months = recentMonthLabels()

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("阅读热力图")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text("近 12 周 · 活跃 \(activeDays) 天")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }

            HStack {
                Spacer().frame(width: 22)
                ForEach(months, id: \.self) { m in
                    Text(m)
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .trailing, spacing: 0) {
                    Text("一").frame(maxHeight: .infinity)
                    Spacer().frame(maxHeight: .infinity)
                    Text("三").frame(maxHeight: .infinity)
                    Spacer().frame(maxHeight: .infinity)
                    Text("五").frame(maxHeight: .infinity)
                    Spacer().frame(maxHeight: .infinity)
                    Spacer().frame(maxHeight: .infinity)
                }
                .font(.system(size: 10))
                .foregroundStyle(ReadingTheme.secondaryInk)
                .frame(width: 16)

                HStack(spacing: 4) {
                    ForEach(Array(weekColumns.enumerated()), id: \.offset) { _, week in
                        VStack(spacing: 4) {
                            ForEach(week) { day in
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(heatmapColor(level: day.intensityLevel))
                                    .aspectRatio(1, contentMode: .fit)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }

            HStack(spacing: 4) {
                Spacer()
                Text("少").font(.caption2).foregroundStyle(ReadingTheme.secondaryInk)
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(heatmapColor(level: level))
                        .frame(width: 10, height: 10)
                }
                Text("多").font(.caption2).foregroundStyle(ReadingTheme.secondaryInk)
            }
        }
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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
                            cornerRadius: 4
                        )
                        .frame(width: 28, height: 40)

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
                                    Capsule().fill(ReadingTheme.separator.opacity(0.65))
                                    Capsule().fill(ReadingTheme.accent)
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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

    private func recentMonthLabels() -> [String] {
        let cal = Calendar.current
        let now = Date()
        return [-2, -1, 0].compactMap { offset in
            guard let dt = cal.date(byAdding: .month, value: offset, to: now) else { return nil }
            return "\(cal.component(.month, from: dt))月"
        }
    }

    private func weekdayShortLabel(from dayKey: String, isToday: Bool) -> String {
        if isToday { return "今天" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let dt = f.date(from: dayKey) else { return String(dayKey.suffix(2)) }
        let wd = Calendar.current.component(.weekday, from: dt)
        let names = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        return names.indices.contains(wd) ? names[wd] : String(dayKey.suffix(2))
    }

    private func shortBarValue(_ seconds: Int) -> String {
        let mins = seconds / 60
        if mins >= 60 { return String(format: "%.1f时", Double(mins) / 60.0) }
        return "\(max(1, mins))分"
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

    private func buildTextReport(_ snap: PureReadReadingStatsSnapshot) -> String {
        "【纯阅阅读报告】今日阅读 \(formatDuration(snap.todaySeconds))，累计阅读 \(formatDuration(snap.totalSeconds))，连续打卡 \(snap.currentStreakDays) 天，均速 \(snap.wordsPerMinute) 字/分。"
    }
}
