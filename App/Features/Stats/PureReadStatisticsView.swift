import PureReadAI
import PureReadLibrary
import SwiftUI
import UIKit

/// 阅读统计与 AI 账本仪表盘：真实周/月/年/全部分期统计、看书与听书真实时长占比、动态周期柱状图、12 周热力图、周期书籍排行榜、AI Token 算力趋势账本与战报/CSV 导出。
struct PureReadStatisticsView: View {
    enum DashboardMode: String, CaseIterable, Identifiable {
        case reading = "阅读统计"
        case aiLedger = "AI 账本"
        var id: String { rawValue }
    }

    enum Period: String, CaseIterable, Identifiable {
        case week = "周"
        case month = "月"
        case year = "年"
        case all = "全部"
        var id: String { rawValue }
    }

    struct ChartBucket: Identifiable {
        let id: String
        let label: String
        let seconds: Int
        let isHighlight: Bool
    }

    private struct ReadingPeriodCache {
        let periodSessions: [PureReadReadingSession]
        let periodTotalSeconds: Int
        let periodListeningSeconds: Int
        let periodTotalWords: Int
        let periodTopBooks: [PureReadBookStatEntry]
        let chartBuckets: [ChartBucket]

        static let empty = ReadingPeriodCache(
            periodSessions: [],
            periodTotalSeconds: 0,
            periodListeningSeconds: 0,
            periodTotalWords: 0,
            periodTopBooks: [],
            chartBuckets: []
        )
    }

    private struct AIAnalyticsLoadKey: Equatable {
        let mode: DashboardMode
        let period: PureReadAIAnalyticsPeriod
        let inputPrice: String
        let outputPrice: String
        let reloadTick: Int
    }

    private struct AIBookLeaderboardRow: Identifiable {
        let id: String
        let title: String
        let requests: Int
        let totalTokens: Int
        let isUnattributed: Bool
    }

    @EnvironmentObject private var container: PureReadAppContainer
    @AppStorage("pureread.dailyGoalMinutes") private var dailyGoalMinutes: Int = 30
    @AppStorage("pureread.yearlyGoalBooks") private var yearlyGoalBooks: Int = 24
    @AppStorage("pureread.aiPriceInputPerM") private var inputPricePerM: String = ""
    @AppStorage("pureread.aiPriceOutputPerM") private var outputPricePerM: String = ""

    @State private var dashboardMode: DashboardMode
    @State private var sessions: [PureReadReadingSession] = []
    @State private var snapshot: PureReadReadingStatsSnapshot? = nil
    @State private var period: Period = .week
    @State private var readingCache: ReadingPeriodCache = .empty
    @State private var selectedBucketID: String? = nil
    @State private var selectedHeatmapDay: PureReadHeatmapDay? = nil
    @State private var showShareCardSheet = false

    @State private var aiPeriod: PureReadAIAnalyticsPeriod = .week
    @State private var aiSnapshot: PureReadAIAnalyticsSnapshot? = nil
    @State private var allTimeAIRequestCount: Int = 0
    @State private var hasAIAPIKey: Bool = false
    @State private var hasLoadedAIOnce: Bool = false
    @State private var aiReloadTick: Int = 0
    @State private var selectedAIBucketID: String? = nil

    var showBudgetShortcut: Bool = true

    init(initialMode: DashboardMode = .reading, showBudgetShortcut: Bool = true) {
        _dashboardMode = State(initialValue: initialMode)
        self.showBudgetShortcut = showBudgetShortcut
    }

    private var shortDateLabel: String {
        let comps = Calendar.current.dateComponents([.month, .day], from: Date())
        return "\(comps.month ?? 1)月\(comps.day ?? 1)日"
    }

    private var currentYear: Int {
        Calendar.current.component(.year, from: Date())
    }

    private var periodSessions: [PureReadReadingSession] { readingCache.periodSessions }
    private var periodTotalSeconds: Int { readingCache.periodTotalSeconds }
    private var periodListeningSeconds: Int { readingCache.periodListeningSeconds }
    private var periodTotalWords: Int { readingCache.periodTotalWords }
    private var periodTopBooks: [PureReadBookStatEntry] { readingCache.periodTopBooks }
    private var chartBuckets: [ChartBucket] { readingCache.chartBuckets }

    private static func parseUnitPrice(_ raw: String) -> Double {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed), value.isFinite, value >= 0 else { return 0 }
        return value
    }

    private var parsedInputPricePerM: Double {
        Self.parseUnitPrice(inputPricePerM)
    }

    private var parsedOutputPricePerM: Double {
        Self.parseUnitPrice(outputPricePerM)
    }

    private var aiLoadKey: AIAnalyticsLoadKey {
        AIAnalyticsLoadKey(
            mode: dashboardMode,
            period: aiPeriod,
            inputPrice: inputPricePerM,
            outputPrice: outputPricePerM,
            reloadTick: aiReloadTick
        )
    }

    private static func computeReadingPeriodCache(
        sessions: [PureReadReadingSession],
        period: Period,
        now: Date = Date()
    ) -> ReadingPeriodCache {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: now)
        let curYear = cal.component(.year, from: now)

        let filtered: [PureReadReadingSession]
        switch period {
        case .week:
            let start = cal.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
            filtered = sessions.filter { $0.startedAt >= start }
        case .month:
            let start = cal.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart
            filtered = sessions.filter { $0.startedAt >= start }
        case .year:
            let yearStart = cal.date(from: DateComponents(year: curYear, month: 1, day: 1)) ?? todayStart
            filtered = sessions.filter { $0.startedAt >= yearStart }
        case .all:
            filtered = sessions
        }

        var totalSeconds = 0
        var listeningSeconds = 0
        var totalWords = 0
        var bookMap: [String: (title: String, sec: Int, words: Int, count: Int)] = [:]

        for s in filtered {
            totalSeconds += s.durationSeconds
            if s.isListening {
                listeningSeconds += s.durationSeconds
            }
            totalWords += s.wordsRead
            var entry = bookMap[s.bookUrl] ?? (s.bookTitle, 0, 0, 0)
            entry.sec += s.durationSeconds
            entry.words += s.wordsRead
            entry.count += 1
            bookMap[s.bookUrl] = entry
        }

        let topBooks = bookMap.map { url, v in
            PureReadBookStatEntry(
                bookUrl: url,
                bookTitle: v.title,
                totalSeconds: v.sec,
                totalWords: v.words,
                sessionCount: v.count
            )
        }.sorted { $0.totalSeconds > $1.totalSeconds }

        let buckets: [ChartBucket]
        let weekdayNames = ["", "日", "一", "二", "三", "四", "五", "六"]

        switch period {
        case .week:
            var byDay: [Int: Int] = [:]
            for s in filtered {
                let c = cal.dateComponents([.year, .month, .day], from: s.startedAt)
                let key = (c.year ?? 0) * 10_000 + (c.month ?? 0) * 100 + (c.day ?? 0)
                byDay[key, default: 0] += s.durationSeconds
            }
            buckets = (-6...0).map { offset in
                let d = cal.date(byAdding: .day, value: offset, to: todayStart) ?? todayStart
                let c = cal.dateComponents([.year, .month, .day, .weekday], from: d)
                let intKey = (c.year ?? 0) * 10_000 + (c.month ?? 0) * 100 + (c.day ?? 0)
                let id = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
                let weekday = c.weekday ?? 0
                let label = offset == 0 ? "今" : (weekdayNames.indices.contains(weekday) ? weekdayNames[weekday] : "")
                return ChartBucket(id: id, label: label, seconds: byDay[intKey] ?? 0, isHighlight: offset == 0)
            }

        case .month:
            let windowStart = cal.date(byAdding: .day, value: -29, to: todayStart) ?? todayStart
            var totals = Array(repeating: 0, count: 6)
            for s in filtered {
                let dayStart = cal.startOfDay(for: s.startedAt)
                if let diff = cal.dateComponents([.day], from: windowStart, to: dayStart).day,
                   diff >= 0 && diff < 30 {
                    totals[diff / 5] += s.durationSeconds
                }
            }
            buckets = (0..<6).map { idx in
                let startOffset = -((5 - idx) * 5) - 4
                let startD = cal.date(byAdding: .day, value: startOffset, to: todayStart) ?? todayStart
                let label = "\(cal.component(.month, from: startD))/\(cal.component(.day, from: startD))"
                return ChartBucket(id: "m-\(idx)", label: label, seconds: totals[idx], isHighlight: idx == 5)
            }

        case .year:
            let curMonth = cal.component(.month, from: now)
            var byMonth = Array(repeating: 0, count: 13)
            for s in filtered {
                let c = cal.dateComponents([.year, .month], from: s.startedAt)
                if c.year == curYear, let m = c.month, (1...12).contains(m) {
                    byMonth[m] += s.durationSeconds
                }
            }
            buckets = (1...12).map { m in
                ChartBucket(id: "y-\(m)", label: "\(m)月", seconds: byMonth[m], isHighlight: m == curMonth)
            }

        case .all:
            var monthMap: [Int: Int] = [:]
            for s in sessions {
                let c = cal.dateComponents([.year, .month], from: s.startedAt)
                let ym = (c.year ?? 0) * 100 + (c.month ?? 0)
                monthMap[ym, default: 0] += s.durationSeconds
            }
            let keys = Array(monthMap.keys.sorted().suffix(8))
            if keys.isEmpty {
                buckets = [ChartBucket(id: "all-0", label: "累计", seconds: 0, isHighlight: true)]
            } else {
                buckets = keys.enumerated().map { idx, ym in
                    let y = ym / 100
                    let m = ym % 100
                    let id = String(format: "%04d-%02d", y, m)
                    let short = String(format: "%02d月", m)
                    return ChartBucket(id: id, label: short, seconds: monthMap[ym] ?? 0, isHighlight: idx == keys.count - 1)
                }
            }
        }

        return ReadingPeriodCache(
            periodSessions: filtered,
            periodTotalSeconds: totalSeconds,
            periodListeningSeconds: listeningSeconds,
            periodTotalWords: totalWords,
            periodTopBooks: topBooks,
            chartBuckets: buckets
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch dashboardMode {
                case .reading:
                    readingDashboardContent
                case .aiLedger:
                    aiLedgerDashboardContent
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(.bottom, container.audioController.hasActiveSession ? 96 : 24)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationTitle(dashboardMode.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("统计维度", selection: $dashboardMode) {
                    ForEach(DashboardMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 176)
            }

            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Menu {
                    if dashboardMode == .reading {
                        Button {
                            UIPasteboard.general.string = buildCSVReport()
                            Toast.show("已复制阅读统计 CSV 数据")
                        } label: {
                            Label("复制 CSV 表格", systemImage: "tablecells")
                        }
                        Button {
                            if let snap = snapshot {
                                UIPasteboard.general.string = buildTextReport(snap)
                                Toast.show("已复制纯文本战报")
                            }
                        } label: {
                            Label("复制纯文本战报", systemImage: "doc.text")
                        }
                    } else {
                        Button {
                            if let aiSnap = aiSnapshot, aiSnap.totalRequests > 0 {
                                UIPasteboard.general.string = aiSnap.buildCSVReport()
                                Toast.show("已复制 AI 账本 CSV 数据")
                            }
                        } label: {
                            Label("复制 AI 账本 CSV", systemImage: "tablecells")
                        }
                        Button {
                            if let aiSnap = aiSnapshot, aiSnap.totalRequests > 0 {
                                UIPasteboard.general.string = aiSnap.buildTextSummary()
                                Toast.show("已复制 AI 用量摘要")
                            }
                        } label: {
                            Label("复制 AI 用量摘要", systemImage: "doc.text")
                        }
                    }
                } label: {
                    Image(systemName: "arrow.down.doc")
                }
                .disabled(
                    dashboardMode == .reading
                        ? (snapshot == nil)
                        : ((aiSnapshot?.totalRequests ?? 0) == 0)
                )

                if dashboardMode == .reading {
                    Button {
                        showShareCardSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(snapshot == nil)
                }
            }
        }
        .task(id: dashboardMode) {
            if dashboardMode == .reading && snapshot == nil {
                let loaded = await container.statsStore.loadSessions()
                guard !Task.isCancelled else { return }
                sessions = loaded
                snapshot = PureReadReadingStatsStore.computeSnapshot(sessions: loaded)
                readingCache = Self.computeReadingPeriodCache(sessions: loaded, period: period)
            }
        }
        .task(id: aiLoadKey) {
            guard dashboardMode == .aiLedger else { return }
            let key = await container.aiService.loadAPIKey().trimmingCharacters(in: .whitespacesAndNewlines)
            let loaded = await container.aiService.loadAnalytics(
                period: aiPeriod,
                inputPricePerM: parsedInputPricePerM,
                outputPricePerM: parsedOutputPricePerM
            )
            let allTimeRequests: Int
            if aiPeriod == .all || loaded.totalRequests > 0 {
                allTimeRequests = loaded.totalRequests
            } else {
                let allSnap = await container.aiService.loadAnalytics(
                    period: .all,
                    inputPricePerM: 0,
                    outputPricePerM: 0
                )
                allTimeRequests = allSnap.totalRequests
            }
            guard !Task.isCancelled else { return }
            hasAIAPIKey = !key.isEmpty
            aiSnapshot = loaded
            allTimeAIRequestCount = allTimeRequests
            hasLoadedAIOnce = true
        }
        .onAppear {
            if dashboardMode == .aiLedger && hasLoadedAIOnce {
                aiReloadTick &+= 1
            }
        }
        .sheet(isPresented: $showShareCardSheet) {
            if let snap = snapshot {
                PureReadStatsShareCardSheet(
                    snapshot: snap,
                    periodTitle: period.rawValue,
                    periodSeconds: periodTotalSeconds,
                    topBooks: Array(periodTopBooks.prefix(3))
                )
            }
        }
    }

    @ViewBuilder
    private var readingDashboardContent: some View {
        if let snap = snapshot {
            heroTodayCard(snap)

            Picker("统计周期", selection: $period) {
                ForEach(Period.allCases) { p in
                    Text(p.rawValue).tag(p)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: period) { newPeriod in
                selectedBucketID = nil
                readingCache = Self.computeReadingPeriodCache(sessions: sessions, period: newPeriod)
            }

            dailyGoalCard(snap)
            yearlyGoalCard
            readingVsListeningCard(snap)
            summaryQuadCard(snap)
            periodChartCard
            heatmapCard(snap)
            leaderboardCard
        } else {
            ProgressView("正在汇总阅读统计…")
                .frame(maxWidth: .infinity, minHeight: 220)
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
        let goalMins = max(1, dailyGoalMinutes)
        let todayMins = snap.todaySeconds / 60
        let remainingMins = max(0, goalMins - todayMins)
        let ratio = min(1.0, Double(todayMins) / Double(goalMins))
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

                Text("\(todayMins) / \(goalMins) 分钟 · \(pct)%")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(ReadingTheme.ink)

                Text(remainingMins == 0 ? "今日阅读目标已达成" : "距离今日目标还差 \(remainingMins) 分钟")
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
        let todayRead = max(0, snap.todaySeconds - snap.todayListeningSeconds)
        let periodRead = max(0, periodTotalSeconds - periodListeningSeconds)
        return VStack(alignment: .leading, spacing: 12) {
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

            distributionRow(title: "今日", readingSeconds: todayRead, listeningSeconds: snap.todayListeningSeconds)
            distributionRow(title: "本周期（\(period.rawValue)）", readingSeconds: periodRead, listeningSeconds: periodListeningSeconds)
        }
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func distributionRow(title: String, readingSeconds: Int, listeningSeconds: Int) -> some View {
        let sum = readingSeconds + listeningSeconds
        let total = max(1, sum)
        let readRatio = CGFloat(readingSeconds) / CGFloat(total)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
                Spacer()
                Text("看 \(formatDuration(readingSeconds)) · 听 \(formatDuration(listeningSeconds))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(ReadingTheme.ink)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(ReadingTheme.separator.opacity(0.65))
                    if sum > 0 {
                        HStack(spacing: 1) {
                            if readingSeconds > 0 {
                                Capsule().fill(ReadingTheme.accent)
                                    .frame(width: max(4, geo.size.width * readRatio))
                            }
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
        let periodLabel: String = {
            switch period {
            case .week: return "近 7 天阅读"
            case .month: return "近 30 天阅读"
            case .year: return "\(currentYear) 累计"
            case .all: return "历史累计"
            }
        }()
        let wpm = periodTotalSeconds >= 30 ? Int((Double(periodTotalWords) / (Double(periodTotalSeconds) / 60.0)).rounded()) : snap.wordsPerMinute

        return VStack(spacing: 14) {
            HStack(spacing: 0) {
                quadMetric(title: periodLabel, value: formatDuration(periodTotalSeconds))
                quadMetric(title: "最长连续", value: "\(snap.longestStreakDays) 天")
            }
            Rectangle().fill(ReadingTheme.separator.opacity(0.8)).frame(height: 0.5)
            HStack(spacing: 0) {
                quadMetric(title: "周期字数", value: formatWords(periodTotalWords))
                quadMetric(title: "估算语速", value: "\(wpm) 字/分")
            }
        }
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func quadMetric(title: String, value: String, valueColor: Color = ReadingTheme.ink) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(valueColor)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var periodChartCard: some View {
        let buckets = chartBuckets
        let maxSec = max(60, buckets.map(\.seconds).max() ?? 60)
        let title: String = {
            switch period {
            case .week: return "最近 7 天"
            case .month: return "最近 30 天（每 5 日汇总）"
            case .year: return "\(currentYear) 年度月度趋势"
            case .all: return "历史月度趋势"
            }
        }()

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text(formatDuration(periodTotalSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }

            GeometryReader { geo in
                HStack(alignment: .bottom, spacing: buckets.count > 8 ? 5 : 10) {
                    ForEach(buckets) { bucket in
                        let isSelected = selectedBucketID == bucket.id || (selectedBucketID == nil && bucket.isHighlight)
                        let ratio = CGFloat(bucket.seconds) / CGFloat(maxSec)
                        VStack(spacing: 6) {
                            Text(bucket.seconds > 0 ? shortBarValue(bucket.seconds) : "")
                                .font(.system(size: buckets.count > 8 ? 8 : 10, weight: .medium).monospacedDigit())
                                .foregroundStyle(isSelected ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                .lineLimit(1)
                                .frame(height: 14)
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(
                                    bucket.seconds > 0
                                        ? (isSelected ? ReadingTheme.accent : ReadingTheme.accent.opacity(0.45))
                                        : ReadingTheme.separator.opacity(0.65)
                                )
                                .frame(height: max(8, ratio * 104))
                            Text(bucket.label)
                                .font(.system(size: buckets.count > 8 ? 9 : 11, weight: bucket.isHighlight ? .semibold : .regular))
                                .foregroundStyle(bucket.isHighlight ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.12)) {
                                selectedBucketID = (selectedBucketID == bucket.id) ? nil : bucket.id
                            }
                        }
                    }
                }
                .frame(height: 146, alignment: .bottom)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { val in
                            guard !buckets.isEmpty,
                                  abs(val.translation.width) > abs(val.translation.height) * 1.5 else {
                                return
                            }
                            let idx = min(buckets.count - 1, max(0, Int((val.location.x / max(1, geo.size.width)) * CGFloat(buckets.count))))
                            if selectedBucketID != buckets[idx].id {
                                selectedBucketID = buckets[idx].id
                            }
                        }
                )
            }
            .frame(height: 146)
        }
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func heatmapCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let weeks = stride(from: 0, to: snap.heatmapDays.count, by: 7).map { start in
            Array(snap.heatmapDays[start..<min(start + 7, snap.heatmapDays.count)])
        }
        let monthLabels = recentMonthLabels()

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("12 周阅读热力图")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                if let picked = selectedHeatmapDay {
                    Text("\(picked.dayKey) · \(formatDuration(picked.totalSeconds))")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                } else {
                    Text("最近 84 天（点击格子查看）")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }

            HStack(spacing: 0) {
                Spacer().frame(width: 24)
                ForEach(monthLabels, id: \.self) { label in
                    Text(label)
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            HStack(alignment: .top, spacing: 6) {
                VStack(spacing: 4) {
                    ForEach(["一", "", "三", "", "五", "", "日"], id: \.self) { w in
                        Text(w)
                            .font(.system(size: 10))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .frame(width: 18, height: 15, alignment: .leading)
                    }
                }

                HStack(alignment: .top, spacing: 4) {
                    ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                        VStack(spacing: 4) {
                            ForEach(week) { day in
                                let picked = selectedHeatmapDay?.dayKey == day.dayKey
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(heatmapColor(level: day.intensityLevel))
                                    .overlay {
                                        if picked {
                                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                                .strokeBorder(ReadingTheme.ink, lineWidth: 1.4)
                                        }
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 15)
                                    .onTapGesture {
                                        withAnimation(.easeInOut(duration: 0.12)) {
                                            selectedHeatmapDay = picked ? nil : day
                                        }
                                    }
                            }
                            if week.count < 7 {
                                ForEach(0..<(7 - week.count), id: \.self) { _ in
                                    Color.clear.frame(maxWidth: .infinity).frame(height: 15)
                                }
                            }
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                Spacer()
                Text("少").font(.caption2).foregroundStyle(ReadingTheme.secondaryInk)
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(heatmapColor(level: level))
                        .frame(width: 11, height: 11)
                }
                Text("多").font(.caption2).foregroundStyle(ReadingTheme.secondaryInk)
            }
        }
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var leaderboardCard: some View {
        let books = periodTopBooks
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("书籍阅读时长榜（\(period.rawValue)）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text("共 \(books.count) 本")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }

            if books.isEmpty {
                Text("当前周期暂无阅读记录。")
                    .font(.footnote)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            } else {
                let topSec = max(1, books.first?.totalSeconds ?? 1)
                ForEach(Array(books.prefix(8).enumerated()), id: \.element.id) { idx, entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("\(idx + 1)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(idx == 0 ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                .frame(width: 18, alignment: .leading)
                            Text(entry.bookTitle)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(formatDuration(entry.totalSeconds))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(ReadingTheme.separator.opacity(0.65))
                                Capsule().fill(ReadingTheme.accent)
                                    .frame(width: max(8, geo.size.width * CGFloat(entry.totalSeconds) / CGFloat(topSec)))
                            }
                        }
                        .frame(height: 5)
                    }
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
        case 1: return ReadingTheme.accent.opacity(0.28)
        case 2: return ReadingTheme.accent.opacity(0.52)
        case 3: return ReadingTheme.accent.opacity(0.78)
        default: return ReadingTheme.accent
        }
    }

    private func recentMonthLabels() -> [String] {
        let cal = Calendar.current
        let now = Date()
        return (-2...0).map { offset in
            let d = cal.date(byAdding: .month, value: offset, to: now) ?? now
            return "\(cal.component(.month, from: d))月"
        }
    }

    private func shortBarValue(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        return String(format: "%.1fh", Double(seconds) / 3600.0)
    }

    private func formatDuration(_ seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m) 分钟" }
        return "\(seconds) 秒"
    }

    private func formatWords(_ words: Int) -> String {
        if words >= 10000 { return String(format: "%.1f 万字", Double(words) / 10000.0) }
        return "\(words) 字"
    }

    private func formatTokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000.0) }
        if n >= 1_000 { return String(format: "%.1fk", Double(n) / 1_000.0) }
        return "\(n)"
    }

    private func formatYuan(_ value: Double) -> String {
        if value > 0 && value < 0.01 {
            return String(format: "¥%.3f", value)
        }
        return String(format: "¥%.2f", value)
    }

    private func buildTextReport(_ snap: PureReadReadingStatsSnapshot) -> String {
        "【纯阅阅读统计（\(period.rawValue)）】\n今日阅读：\(formatDuration(snap.todaySeconds))\n周期累计：\(formatDuration(periodTotalSeconds))（听书 \(formatDuration(periodListeningSeconds))）\n连续阅读：\(snap.currentStreakDays) 天（最长 \(snap.longestStreakDays) 天）\n周期字数：\(formatWords(periodTotalWords))"
    }

    private func buildCSVReport() -> String {
        let df = ISO8601DateFormatter()
        var lines = ["date,book_title,mode,duration_seconds,words_read"]
        for s in periodSessions {
            let cleanTitle = s.bookTitle.replacingOccurrences(of: ",", with: " ")
            lines.append("\(df.string(from: s.startedAt)),\(cleanTitle),\(s.isListening ? "listen" : "read"),\(s.durationSeconds),\(s.wordsRead)")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - AI 账本仪表盘

    private var aiPeriodDisplayTitle: String {
        switch aiPeriod {
        case .week: return "近 7 天"
        case .month: return "近 30 天"
        case .year: return "近 12 个月"
        case .all: return "历史累计"
        }
    }

    private var aiLedgerDashboardContent: AnyView {
        guard let aiSnap = aiSnapshot else {
            return AnyView(
                ProgressView("正在汇总 AI 账本…")
                    .frame(maxWidth: .infinity, minHeight: 220)
            )
        }
        let showEmptyOnboarding = !hasAIAPIKey && aiSnap.totalRequests == 0 && allTimeAIRequestCount == 0

        return AnyView(
            VStack(alignment: .leading, spacing: 16) {
                if !showEmptyOnboarding {
                    Picker("统计周期", selection: $aiPeriod) {
                        ForEach(PureReadAIAnalyticsPeriod.allCases) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: aiPeriod) { _ in
                        selectedAIBucketID = nil
                    }
                }

                if showEmptyOnboarding {
                    aiBYOKOnboardingCard
                    if showBudgetShortcut {
                        aiBudgetShortcutRow
                    }
                } else if aiSnap.totalRequests == 0 {
                    aiEmptyPeriodCard
                    if showBudgetShortcut {
                        aiBudgetShortcutRow
                    }
                } else {
                    aiLedgerCardsPrimaryGroup(aiSnap)
                    aiLedgerCardsSecondaryGroup(aiSnap)
                }
            }
        )
    }

    private func aiLedgerCardsPrimaryGroup(_ aiSnap: PureReadAIAnalyticsSnapshot) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 16) {
                aiHeroTokenCard(aiSnap)
                aiTokenTrendCard(aiSnap)
                aiEfficiencyQuadCard(aiSnap)
            }
        )
    }

    private func aiLedgerCardsSecondaryGroup(_ aiSnap: PureReadAIAnalyticsSnapshot) -> AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 16) {
                aiTopBooksCard(aiSnap)
                aiFeatureBreakdownCard(aiSnap)
                aiModelBreakdownCard(aiSnap)
                if showBudgetShortcut {
                    aiBudgetShortcutRow
                }
            }
        )
    }

    private var aiBYOKOnboardingCard: AnyView {
        AnyView(
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(ReadingTheme.accent)
                    .frame(width: 42, height: 42)
                    .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(ReadingTheme.separator.opacity(0.55), lineWidth: 0.5)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text("尚未配置 AI 服务")
                        .font(.headline)
                        .foregroundStyle(ReadingTheme.ink)
                    Text("使用个人 API Key · 用量记录仅保存在本机")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }

            Text("纯阅不中转你的请求，直接使用你自己的模型服务与 API Key。所有伴读、轻解与章节分析的 Token 消耗、缓存命中与估算费用都会仅保存在本机，清晰可控。")
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)

            if showBudgetShortcut {
                NavigationLink {
                    PureReadAISettingsAndUsageView()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "key.fill")
                            .font(.subheadline.weight(.semibold))
                        Text("去配置 AI 服务")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(ReadingTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(ReadingTheme.accentFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                Text("请返回上一页配置接口地址与 API Key 后即可开始记录。")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        )
    }

    private var aiEmptyPeriodCard: AnyView {
        AnyView(
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "tray")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .frame(width: 40, height: 40)
                    .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(ReadingTheme.separator.opacity(0.55), lineWidth: 0.5)
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text("当前周期暂无 AI 调用记录")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                    Text("周期：\(aiPeriodDisplayTitle)")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }

            Text("阅读时可随时唤起 AI 伴读或划词轻解，调用完成后将自动沉淀趋势图表、书籍算力消耗与缓存节省明细。")
                .font(.footnote)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)

            if aiPeriod != .all && allTimeAIRequestCount > 0 {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        aiPeriod = .all
                    }
                } label: {
                    Label("切换至「全部」查看历史记录", systemImage: "clock.arrow.circlepath")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ReadingTheme.ink)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(ReadingTheme.surface, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(ReadingTheme.separator.opacity(0.6), lineWidth: 0.5)
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        )
    }

    private func aiHeroTokenCard(_ snap: PureReadAIAnalyticsSnapshot) -> AnyView {
        let total = max(1, snap.totalTokens)
        let promptRatio = CGFloat(snap.totalPromptTokens) / CGFloat(total)
        let promptPct = snap.totalTokens > 0 ? Int((Double(snap.totalPromptTokens) / Double(total) * 100.0).rounded()) : 0
        let completionPct = snap.totalTokens > 0 ? max(0, 100 - promptPct) : 0
        let cacheHitPct = Int((snap.cacheHitRate * 100.0).rounded())

        return AnyView(VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("\(aiPeriodDisplayTitle) AI 算力消耗")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.76))
                Spacer()
                if showBudgetShortcut {
                    NavigationLink {
                        PureReadAIUsageAndBudgetView(showStatisticsShortcut: false)
                    } label: {
                        HStack(spacing: 4) {
                            if let cost = snap.estimatedCostYuan {
                                Text("约 \(formatYuan(cost))")
                            } else {
                                Text("配置单价可估费")
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(snap.estimatedCostYuan != nil ? 0.96 : 0.88))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(snap.estimatedCostYuan != nil ? 0.18 : 0.14), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                } else if let cost = snap.estimatedCostYuan {
                    Text("约 \(formatYuan(cost))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.96))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.18), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(formatTokens(snap.totalTokens))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Text("token")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.72))
                Spacer()
            }

            if snap.totalCachedTokens > 0 {
                let cacheText: String = {
                    if let savings = snap.estimatedCacheSavingsYuan, savings > 0 {
                        return "缓存命中 \(cacheHitPct)% · 约省 \(formatYuan(savings))"
                    }
                    return "缓存命中 \(cacheHitPct)% · \(formatTokens(snap.totalCachedTokens)) token"
                }()

                Label(cacheText, systemImage: "bolt.fill")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.16), in: Capsule())
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Circle().fill(Color.white.opacity(0.92)).frame(width: 6, height: 6)
                        Text("输入 \(formatTokens(snap.totalPromptTokens))")
                    }
                    HStack(spacing: 4) {
                        Circle().fill(ReadingTheme.coral).frame(width: 6, height: 6)
                        Text("输出 \(formatTokens(snap.totalCompletionTokens))")
                    }
                    Spacer()
                    if snap.totalTokens > 0 {
                        Text("\(promptPct)% / \(completionPct)%")
                            .foregroundStyle(.white.opacity(0.68))
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.84))

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        if snap.totalTokens > 0 {
                            HStack(spacing: 2) {
                                if snap.totalPromptTokens > 0 {
                                    let rawW = geo.size.width * promptRatio
                                    let clampedW = snap.totalCompletionTokens > 0
                                        ? min(max(4, rawW), max(4, geo.size.width - 6))
                                        : geo.size.width
                                    Capsule()
                                        .fill(Color.white.opacity(0.92))
                                        .frame(width: clampedW)
                                }
                                if snap.totalCompletionTokens > 0 {
                                    Capsule()
                                        .fill(ReadingTheme.coral)
                                }
                            }
                        }
                    }
                }
                .frame(height: 6)
            }

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 0.5)

            HStack(spacing: 8) {
                Text("今日 \(formatTokens(snap.todayTokens))")
                Text("·")
                Text("本月 \(formatTokens(snap.monthTokens))")
                Spacer()
                Text("\(snap.totalRequests) 次调用")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.74))
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReadingTheme.emphasisSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
        })
    }

    private func aiTokenTrendCard(_ snap: PureReadAIAnalyticsSnapshot) -> AnyView {
        let displayBuckets: [PureReadAITokenBucket] = snap.buckets.count > 30
            ? Array(snap.buckets.suffix(30))
            : snap.buckets
        let maxTokens = displayBuckets.map(\.totalTokens).max() ?? 0
        let activeBucket: PureReadAITokenBucket? = {
            if let sel = selectedAIBucketID, let found = displayBuckets.first(where: { $0.id == sel }) {
                return found
            }
            return displayBuckets.first(where: \.isHighlight)
                ?? displayBuckets.max(by: { $0.totalTokens < $1.totalTokens })
                ?? displayBuckets.last
        }()
        let isDense = displayBuckets.count > 12
        let barSpacing: CGFloat = displayBuckets.count > 18 ? 2 : (displayBuckets.count > 9 ? 4 : 10)
        let barCorner: CGFloat = displayBuckets.count > 18 ? 3 : 5
        let chartTitle: String = {
            switch aiPeriod {
            case .week: return "近 7 天 Token 趋势"
            case .month: return "近 30 天 Token 趋势"
            case .year: return "近 12 个月 Token 趋势"
            case .all: return "历史月度 Token 趋势"
            }
        }()

        return AnyView(VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(chartTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Circle().fill(ReadingTheme.accent).frame(width: 7, height: 7)
                        Text("输入")
                    }
                    HStack(spacing: 4) {
                        Circle().fill(ReadingTheme.coral).frame(width: 7, height: 7)
                        Text("输出")
                    }
                }
                .font(.caption2)
                .foregroundStyle(ReadingTheme.secondaryInk)
            }

            if let picked = activeBucket {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(formatAIBucketTitle(picked.label))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.ink)
                        Text("· \(picked.requests) 次请求")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ReadingTheme.secondaryInk)
                        Spacer()
                        Text("\(formatTokens(picked.totalTokens)) token")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(ReadingTheme.ink)
                    }
                    HStack(spacing: 10) {
                        Text("输入 \(formatTokens(picked.promptTokens))")
                        Text("输出 \(formatTokens(picked.completionTokens))")
                        if picked.cachedTokens > 0 {
                            Text("缓存 \(formatTokens(picked.cachedTokens))")
                        }
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(ReadingTheme.secondaryInk)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(ReadingTheme.separator.opacity(0.55), lineWidth: 0.5)
                )
            }

            if displayBuckets.isEmpty {
                Text("当前周期暂无时间趋势数据。")
                    .font(.footnote)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            } else {
                VStack(spacing: 6) {
                    GeometryReader { geo in
                        HStack(alignment: .bottom, spacing: barSpacing) {
                            ForEach(displayBuckets) { bucket in
                                let isSelected = activeBucket?.id == bucket.id
                                let barHeight: CGFloat = {
                                    guard maxTokens > 0, bucket.totalTokens > 0 else { return 6 }
                                    return max(10, (CGFloat(bucket.totalTokens) / CGFloat(maxTokens)) * 108)
                                }()
                                let completionHeight: CGFloat = {
                                    guard bucket.totalTokens > 0, bucket.completionTokens > 0 else { return 0 }
                                    let raw = barHeight * (CGFloat(bucket.completionTokens) / CGFloat(bucket.totalTokens))
                                    if bucket.promptTokens > 0 {
                                        return min(max(2, raw), max(2, barHeight - 2))
                                    }
                                    return barHeight
                                }()

                                VStack(spacing: 6) {
                                    if !isDense {
                                        Text(bucket.totalTokens > 0 ? formatTokens(bucket.totalTokens) : "")
                                            .font(.system(size: displayBuckets.count > 8 ? 8 : 10, weight: .medium).monospacedDigit())
                                            .foregroundStyle(isSelected ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.7)
                                            .frame(height: 14)
                                    }

                                    if maxTokens > 0 && bucket.totalTokens > 0 {
                                        VStack(spacing: 0) {
                                            if completionHeight > 0 {
                                                Rectangle()
                                                    .fill(ReadingTheme.coral.opacity(isSelected ? 1.0 : 0.62))
                                                    .frame(height: completionHeight)
                                            }
                                            if bucket.promptTokens > 0 {
                                                Rectangle()
                                                    .fill(ReadingTheme.accent.opacity(isSelected ? 1.0 : 0.45))
                                                    .frame(maxHeight: .infinity)
                                            }
                                        }
                                        .frame(height: barHeight)
                                        .clipShape(RoundedRectangle(cornerRadius: barCorner, style: .continuous))
                                    } else {
                                        RoundedRectangle(cornerRadius: barCorner, style: .continuous)
                                            .fill(
                                                isSelected
                                                    ? ReadingTheme.secondaryInk.opacity(0.45)
                                                    : ReadingTheme.separator.opacity(0.65)
                                            )
                                            .frame(height: 6)
                                    }

                                    if !isDense {
                                        Text(shortAIBucketAxisLabel(bucket.label))
                                            .font(.system(size: displayBuckets.count > 8 ? 9 : 11, weight: isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.75)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    withAnimation(.easeInOut(duration: 0.12)) {
                                        selectedAIBucketID = (selectedAIBucketID == bucket.id) ? nil : bucket.id
                                    }
                                }
                            }
                        }
                        .frame(height: isDense ? 114 : 148, alignment: .bottom)
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 12)
                                .onChanged { val in
                                    guard !displayBuckets.isEmpty,
                                          abs(val.translation.width) > abs(val.translation.height) * 1.5 else {
                                        return
                                    }
                                    let width = max(1, geo.size.width)
                                    let idx = min(displayBuckets.count - 1, max(0, Int((val.location.x / width) * CGFloat(displayBuckets.count))))
                                    let targetID = displayBuckets[idx].id
                                    if selectedAIBucketID != targetID {
                                        selectedAIBucketID = targetID
                                    }
                                }
                        )
                    }
                    .frame(height: isDense ? 114 : 148)

                    if isDense {
                        let ticks = denseAxisTickLabels(from: displayBuckets)
                        HStack {
                            ForEach(Array(ticks.enumerated()), id: \.offset) { idx, label in
                                Text(label)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(ReadingTheme.secondaryInk)
                                    .lineLimit(1)
                                if idx < ticks.count - 1 {
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous)))
    }

    private func aiEfficiencyQuadCard(_ snap: PureReadAIAnalyticsSnapshot) -> AnyView {
        let successColor: Color = {
            guard snap.totalRequests > 0 else { return ReadingTheme.ink }
            if snap.successRate >= 0.95 { return ReadingTheme.statusHealthy }
            if snap.successRate >= 0.80 { return ReadingTheme.statusWarning }
            return ReadingTheme.statusDanger
        }()
        let cacheColor: Color = snap.cacheHitRate > 0 ? ReadingTheme.statusHealthy : ReadingTheme.ink

        return AnyView(VStack(spacing: 14) {
            HStack(spacing: 0) {
                quadMetric(title: "调用次数", value: "\(snap.totalRequests) 次")
                quadMetric(title: "成功率", value: String(format: "%.1f%%", snap.successRate * 100.0), valueColor: successColor)
            }
            Rectangle().fill(ReadingTheme.separator.opacity(0.8)).frame(height: 0.5)
            HStack(spacing: 0) {
                quadMetric(title: "平均耗时", value: "\(snap.averageLatencyMs) ms")
                quadMetric(title: "缓存命中", value: String(format: "%.1f%%", snap.cacheHitRate * 100.0), valueColor: cacheColor)
            }
        }
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous)))
    }

    private func aiTopBooksCard(_ snap: PureReadAIAnalyticsSnapshot) -> AnyView {
        let rows = buildAIBookLeaderboardRows(snap)
        let topTokens = max(1, rows.map(\.totalTokens).max() ?? 1)
        let topRequests = max(1, rows.map(\.requests).max() ?? 1)

        return AnyView(VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("各书 AI 用量排行（\(aiPeriodDisplayTitle)）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text("共 \(rows.count) 项")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if rows.isEmpty {
                Text("当前周期暂无书籍维度 AI 消耗记录。")
                    .font(.footnote)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            } else {
                ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                    let ratio: CGFloat = row.totalTokens > 0
                        ? CGFloat(row.totalTokens) / CGFloat(topTokens)
                        : CGFloat(row.requests) / CGFloat(topRequests)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("\(idx + 1)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(idx == 0 ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                                .frame(width: 20, alignment: .leading)
                            Text(row.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(row.isUnattributed ? ReadingTheme.secondaryInk : ReadingTheme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text("\(row.requests) 次 · \(formatTokens(row.totalTokens))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(ReadingTheme.separator.opacity(0.65))
                                Capsule()
                                    .fill(row.isUnattributed ? ReadingTheme.secondaryInk.opacity(0.5) : ReadingTheme.accent)
                                    .frame(width: max(8, geo.size.width * min(1, max(0, ratio))))
                            }
                        }
                        .frame(height: 5)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous)))
    }

    private func aiFeatureBreakdownCard(_ snap: PureReadAIAnalyticsSnapshot) -> AnyView {
        let items = snap.byFeature
        let maxTok = max(1, items.map(\.totalTokens).max() ?? 1)
        let maxReq = max(1, items.map(\.requests).max() ?? 1)

        return AnyView(VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("按功能维度")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text("共 \(items.count) 项")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }

            if items.isEmpty {
                Text("暂无功能分类记录。")
                    .font(.footnote)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            } else {
                ForEach(items) { item in
                    let ratio: CGFloat = item.totalTokens > 0
                        ? CGFloat(item.totalTokens) / CGFloat(maxTok)
                        : CGFloat(item.requests) / CGFloat(maxReq)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(item.taskKind.isEmpty ? "通用对话" : item.taskKind)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text("\(item.requests) 次 · \(formatTokens(item.totalTokens)) · \(item.averageLatencyMs) ms")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(ReadingTheme.separator.opacity(0.65))
                                Capsule()
                                    .fill(ReadingTheme.accent)
                                    .frame(width: max(8, geo.size.width * min(1, max(0, ratio))))
                            }
                        }
                        .frame(height: 5)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous)))
    }

    private func aiModelBreakdownCard(_ snap: PureReadAIAnalyticsSnapshot) -> AnyView {
        let items = snap.byModel
        let maxTok = max(1, items.map(\.totalTokens).max() ?? 1)
        let maxReq = max(1, items.map(\.requests).max() ?? 1)

        return AnyView(VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("按模型维度")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text("共 \(items.count) 个")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }

            if items.isEmpty {
                Text("暂无模型分布记录。")
                    .font(.footnote)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            } else {
                ForEach(items) { item in
                    let ratio: CGFloat = item.totalTokens > 0
                        ? CGFloat(item.totalTokens) / CGFloat(maxTok)
                        : CGFloat(item.requests) / CGFloat(maxReq)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(item.model.isEmpty ? "默认模型" : item.model)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ReadingTheme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text("\(item.requests) 次 · \(formatTokens(item.totalTokens)) · \(item.averageLatencyMs) ms")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ReadingTheme.secondaryInk)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(ReadingTheme.separator.opacity(0.65))
                                Capsule()
                                    .fill(ReadingTheme.coral)
                                    .frame(width: max(8, geo.size.width * min(1, max(0, ratio))))
                            }
                        }
                        .frame(height: 5)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 18, style: .continuous)))
    }

    private var aiBudgetShortcutRow: AnyView {
        let trimmedInputPrice = inputPricePerM.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOutputPrice = outputPricePerM.trimmingCharacters(in: .whitespacesAndNewlines)
        return AnyView(NavigationLink {
            PureReadAIUsageAndBudgetView(showStatisticsShortcut: false)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "gauge.medium")
                    .font(.body.weight(.medium))
                    .foregroundStyle(ReadingTheme.accent)
                    .frame(width: 28, height: 28)
                    .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(ReadingTheme.separator.opacity(0.55), lineWidth: 0.5)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text("设置用量上限与参考单价")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ReadingTheme.ink)
                    if parsedInputPricePerM > 0 || parsedOutputPricePerM > 0 {
                        Text("当前参考单价 ¥\(parsedInputPricePerM > 0 ? trimmedInputPrice : "0") / ¥\(parsedOutputPricePerM > 0 ? trimmedOutputPrice : "0")（每百万 token）")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)
                    } else {
                        Text("配置日/月预算上限、后台暂停比例与估费单价")
                            .font(.caption)
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.secondaryInk.opacity(0.65))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReadingTheme.flatCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain))
    }

    private func buildAIBookLeaderboardRows(_ snap: PureReadAIAnalyticsSnapshot) -> [AIBookLeaderboardRow] {
        var rows: [AIBookLeaderboardRow] = snap.topBooks.map { entry in
            let trimmed = entry.bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let isUnknown = trimmed.isEmpty || trimmed == "未知书籍"
            return AIBookLeaderboardRow(
                id: entry.id,
                title: isUnknown ? "通用 / 连通测试" : trimmed,
                requests: entry.requests,
                totalTokens: entry.totalTokens,
                isUnattributed: isUnknown
            )
        }

        if snap.topBooks.count < 20 {
            let attributedRequests = snap.topBooks.reduce(0) { $0 + $1.requests }
            let attributedTokens = snap.topBooks.reduce(0) { $0 + $1.totalTokens }
            let unattributedRequests = max(0, snap.totalRequests - attributedRequests)
            let unattributedTokens = max(0, snap.totalTokens - attributedTokens)
            if unattributedRequests > 0 || unattributedTokens > 0 {
                if let existingIdx = rows.firstIndex(where: \.isUnattributed) {
                    let prev = rows[existingIdx]
                    rows[existingIdx] = AIBookLeaderboardRow(
                        id: prev.id,
                        title: "通用 / 连通测试",
                        requests: prev.requests + unattributedRequests,
                        totalTokens: prev.totalTokens + unattributedTokens,
                        isUnattributed: true
                    )
                } else {
                    rows.append(
                        AIBookLeaderboardRow(
                            id: "__unattributed__",
                            title: "通用 / 连通测试",
                            requests: unattributedRequests,
                            totalTokens: unattributedTokens,
                            isUnattributed: true
                        )
                    )
                }
            }
        }

        rows.sort {
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
            return $0.requests > $1.requests
        }
        return Array(rows.prefix(10))
    }

    private func formatAIBucketTitle(_ label: String) -> String {
        if label.count == 7, label.contains("-") {
            let parts = label.split(separator: "-")
            if parts.count == 2, let m = Int(parts[1]) {
                return "\(parts[0])年\(m)月"
            }
        }
        return label
    }

    private func shortAIBucketAxisLabel(_ label: String) -> String {
        if label.count == 7, label.contains("-") {
            let parts = label.split(separator: "-")
            if parts.count == 2, let m = Int(parts[1]) {
                return "\(m)月"
            }
        }
        return label
    }

    private func denseAxisTickLabels(from buckets: [PureReadAITokenBucket]) -> [String] {
        guard !buckets.isEmpty else { return [] }
        let last = buckets.count - 1
        let indices = [0, last / 4, last / 2, (last * 3) / 4, last]
        var seen = Set<Int>()
        return indices.compactMap { idx in
            guard idx >= 0, idx <= last, seen.insert(idx).inserted else { return nil }
            return shortAIBucketAxisLabel(buckets[idx].label)
        }
    }
}

// MARK: - 可视化阅读统计战报卡片分享页

struct PureReadStatsShareCardSheet: View {
    @Environment(\.dismiss) private var dismiss
    let snapshot: PureReadReadingStatsSnapshot
    let periodTitle: String
    let periodSeconds: Int
    let topBooks: [PureReadBookStatEntry]

    @State private var shareImage: UIImage? = nil
    @State private var showActivitySheet = false

    static func formatShareDuration(_ sec: Int) -> String {
        if sec < 60 { return "0 分钟" }
        let h = Double(sec) / 3600.0
        if h >= 1.0 { return String(format: "%.1f 小时", h) }
        return "\(sec / 60) 分钟"
    }

    private func formatHours(_ sec: Int) -> String {
        Self.formatShareDuration(sec)
    }

    var body: some View {
        ReadingNavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack {
                            Text("纯阅 · 阅读战报")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.75))
                            Spacer()
                            Text(periodTitle)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(.white.opacity(0.18), in: Capsule())
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("累计阅读时长")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.7))
                            Text(formatHours(periodSeconds))
                                .font(.system(size: 36, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                        }
                        HStack(spacing: 18) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("连续打卡").font(.caption2).foregroundStyle(.white.opacity(0.65))
                                Text("\(snapshot.currentStreakDays) 天").font(.headline).foregroundStyle(.white)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("今日阅读").font(.caption2).foregroundStyle(.white.opacity(0.65))
                                Text(formatHours(snapshot.todaySeconds)).font(.headline).foregroundStyle(.white)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("估算语速").font(.caption2).foregroundStyle(.white.opacity(0.65))
                                Text("\(snapshot.wordsPerMinute) 字/分").font(.headline).foregroundStyle(.white)
                            }
                        }
                        if !topBooks.isEmpty {
                            Divider().overlay(.white.opacity(0.2))
                            VStack(alignment: .leading, spacing: 6) {
                                Text("最常阅读").font(.caption2).foregroundStyle(.white.opacity(0.65))
                                ForEach(topBooks) { b in
                                    HStack {
                                        Text("《\(b.bookTitle)》").font(.caption.weight(.medium)).foregroundStyle(.white).lineLimit(1)
                                        Spacer()
                                        Text(formatHours(b.totalSeconds)).font(.caption2).foregroundStyle(.white.opacity(0.75))
                                    }
                                }
                            }
                        }
                    }
                    .padding(24)
                    .background(
                        LinearGradient(
                            colors: [Color(red: 0.11, green: 0.12, blue: 0.15), Color(red: 0.20, green: 0.21, blue: 0.25)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                    )
                    .padding(.horizontal, 20)

                    Button {
                        shareImage = renderCardImage()
                        showActivitySheet = true
                    } label: {
                        Label("保存或分享战报图片", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .readingProminentButtonStyle()
                    .padding(.horizontal, 20)
                }
                .padding(.vertical, 20)
            }
            .navigationTitle("分享阅读战报")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: $showActivitySheet) {
                if let img = shareImage {
                    PureReadActivityShareSheet(items: [img])
                }
            }
        }
    }

    private func renderCardImage() -> UIImage {
        let size = CGSize(width: 900, height: 1120)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            UIColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 1).setFill()
            ctx.fill(rect)

            let titleAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 30, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.75)
            ]
            ("纯阅 · 阅读战报（\(periodTitle)）" as NSString).draw(at: CGPoint(x: 64, y: 76), withAttributes: titleAttr)

            let heroAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 92, weight: .bold),
                .foregroundColor: UIColor.white
            ]
            (formatHours(periodSeconds) as NSString).draw(at: CGPoint(x: 64, y: 170), withAttributes: heroAttr)

            let metaAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 34, weight: .medium),
                .foregroundColor: UIColor.white.withAlphaComponent(0.88)
            ]
            ("连续阅读 \(snapshot.currentStreakDays) 天 · 今日 \(formatHours(snapshot.todaySeconds))" as NSString).draw(at: CGPoint(x: 64, y: 316), withAttributes: metaAttr)

            let rowStyle = NSMutableParagraphStyle()
            rowStyle.lineBreakMode = .byTruncatingTail
            let rowAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 32, weight: .medium),
                .foregroundColor: UIColor.white.withAlphaComponent(0.9),
                .paragraphStyle: rowStyle
            ]
            var y: CGFloat = 440
            for (idx, b) in topBooks.prefix(8).enumerated() {
                ("\(idx + 1). 《\(b.bookTitle)》  \(formatHours(b.totalSeconds))" as NSString).draw(
                    in: CGRect(x: 64, y: y, width: size.width - 128, height: 48),
                    withAttributes: rowAttr
                )
                y += 66
            }
        }
    }
}
