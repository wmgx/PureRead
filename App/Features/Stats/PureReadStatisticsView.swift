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
        let value: Int
        let isHighlight: Bool
        var output: Int = 0
    }

    private struct ReadingPeriodCache {
        let periodSessions: [PureReadReadingSession]
        let periodTotalSeconds: Int
        let periodListeningSeconds: Int
        let periodReadingSeconds: Int
        let periodReadingWords: Int
        let periodTotalWords: Int
        let periodTopBooks: [PureReadBookStatEntry]
        let chartBuckets: [ChartBucket]

        static let empty = ReadingPeriodCache(
            periodSessions: [],
            periodTotalSeconds: 0,
            periodListeningSeconds: 0,
            periodReadingSeconds: 0,
            periodReadingWords: 0,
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
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption2) private var axisLabelWidth: CGFloat = 38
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
    @State private var highlightTotalCount: Int = 0
    @State private var showAchievementsSheet = false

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
    private var periodReadingSeconds: Int { readingCache.periodReadingSeconds }
    private var periodReadingWords: Int { readingCache.periodReadingWords }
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
        var readingSeconds = 0
        var readingWords = 0
        var totalWords = 0
        var bookMap: [String: (title: String, sec: Int, words: Int, count: Int)] = [:]

        for s in filtered {
            totalSeconds += s.durationSeconds
            if s.isListening {
                listeningSeconds += s.durationSeconds
            } else {
                readingSeconds += s.durationSeconds
                readingWords += s.wordsRead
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
                return ChartBucket(id: id, label: label, value: byDay[intKey] ?? 0, isHighlight: offset == 0)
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
                return ChartBucket(id: "m-\(idx)", label: label, value: totals[idx], isHighlight: idx == 5)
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
                ChartBucket(id: "y-\(m)", label: "\(m)月", value: byMonth[m], isHighlight: m == curMonth)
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
                buckets = [ChartBucket(id: "all-0", label: "累计", value: 0, isHighlight: true)]
            } else {
                buckets = keys.enumerated().map { idx, ym in
                    let y = ym / 100
                    let m = ym % 100
                    let id = String(format: "%04d-%02d", y, m)
                    let short = String(format: "%02d月", m)
                    return ChartBucket(id: id, label: short, value: monthMap[ym] ?? 0, isHighlight: idx == keys.count - 1)
                }
            }
        }

        return ReadingPeriodCache(
            periodSessions: filtered,
            periodTotalSeconds: totalSeconds,
            periodListeningSeconds: listeningSeconds,
            periodReadingSeconds: readingSeconds,
            periodReadingWords: readingWords,
            periodTotalWords: totalWords,
            periodTopBooks: topBooks,
            chartBuckets: buckets
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PRSpacing.md) {
                switch dashboardMode {
                case .reading:
                    readingDashboardContent
                case .aiLedger:
                    aiLedgerDashboardContent
                }
            }
            .padding(.horizontal, PRSpacing.page)
            .padding(.vertical, PRSpacing.md)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(.bottom, container.audioController.hasActiveSession ? 96 : PRSpacing.xl)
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
                        .accessibilityLabel("导出数据")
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
                            .accessibilityLabel("分享阅读统计")
                    }
                    .disabled(snapshot == nil)
                }
            }
        }
        .task(id: dashboardMode) {
            if dashboardMode == .reading && snapshot == nil {
                let loaded = await container.statsStore.loadSessions()
                let hlCount = (try? await container.highlightStore.allHighlights().count) ?? 0
                guard !Task.isCancelled else { return }
                sessions = loaded
                highlightTotalCount = hlCount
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
        .sheet(isPresented: $showAchievementsSheet) {
            if let snap = snapshot {
                PureReadAchievementsWallSheet(
                    achievements: PureReadReadingAchievement.evaluate(
                        snapshot: snap,
                        sessions: sessions,
                        books: container.books,
                        highlightCount: highlightTotalCount
                    )
                )
            }
        }
    }

    @ViewBuilder
    private var readingDashboardContent: some View {
        if let snap = snapshot {
            readingGoals(snap)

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

            VStack(alignment: .leading, spacing: PRSpacing.md) {
                summaryMetrics(snap)
                if periodTotalSeconds > 0 {
                    Divider()
                    periodChart
                }
            }
            .statisticsSurface()
            readingVsListeningCard(snap)
            heatmapCard(snap)
            achievementsPreviewCard(snap)
            leaderboardCard
        } else {
            ProgressView("正在汇总阅读统计…")
                .frame(maxWidth: .infinity, minHeight: 220)
        }
    }

    private func achievementsPreviewCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let items = PureReadReadingAchievement.evaluate(
            snapshot: snap,
            sessions: sessions,
            books: container.books,
            highlightCount: highlightTotalCount
        )
        let unlocked = items.filter(\.unlocked)
        let previewItems = Array((unlocked + items.filter { !$0.unlocked }).prefix(4))
        return VStack(alignment: .leading, spacing: PRSpacing.sm) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("阅读成就")
                        .font(.subheadline.weight(.semibold))
                    Text("已解锁 \(unlocked.count) / \(items.count) 枚里程碑勋章")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                Spacer()
                Button {
                    PRHaptics.selection()
                    showAchievementsSheet = true
                } label: {
                    HStack(spacing: 3) {
                        Text("全部勋章")
                            .font(.caption.weight(.semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(ReadingTheme.accent)
                }
                .buttonStyle(.plain)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach(previewItems) { badge in
                    VStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(badge.unlocked ? ReadingTheme.accentSoft : ReadingTheme.separator.opacity(0.28))
                                .frame(width: 44, height: 44)
                            Image(systemName: badge.systemImage)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(badge.unlocked ? ReadingTheme.accent : ReadingTheme.tertiaryInk)
                        }
                        Text(badge.title)
                            .font(.caption2.weight(badge.unlocked ? .semibold : .regular))
                            .foregroundStyle(badge.unlocked ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .opacity(badge.unlocked ? 1 : 0.65)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                PRHaptics.selection()
                showAchievementsSheet = true
            }
        }
        .statisticsSurface()
    }

    private func readingGoals(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let minutes = snap.todaySeconds / 60
        let remaining = max(0, dailyGoalMinutes - minutes)
        let ratio = min(1, Double(minutes) / Double(max(1, dailyGoalMinutes)))
        let finished = container.books.filter { $0.status == .finished }.count
        let yearRatio = min(1, Double(finished) / Double(max(1, yearlyGoalBooks)))

        return VStack(alignment: .leading, spacing: PRSpacing.xs) {
            HStack(spacing: PRSpacing.md) {
                VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                    Text("今日阅读")
                        .font(.subheadline.weight(.semibold))
                    Text(formatDuration(snap.todaySeconds))
                        .font(.system(.largeTitle, design: .serif).weight(.semibold))
                    Text(snap.currentStreakDays > 0 ? "\(shortDateLabel) · 连续阅读 \(snap.currentStreakDays) 天" : shortDateLabel)
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                Spacer(minLength: 0)
                ZStack {
                    Circle().stroke(ReadingTheme.separator.opacity(0.65), lineWidth: 6)
                    Circle().trim(from: 0, to: ratio)
                        .stroke(ReadingTheme.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(Int((ratio * 100).rounded()))%")
                        .font(.subheadline.weight(.semibold))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                }
                .frame(width: 68, height: 68)
                .padding(PRSpacing.xxs)
                .accessibilityLabel("今日目标进度 \(Int((ratio * 100).rounded()))%")
            }
            .padding(.bottom, PRSpacing.xs)
            Divider()
            PRValueRow {
                VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                    Text("每日阅读目标")
                    Text(remaining == 0 ? "今日已达成" : "还差 \(remaining) 分钟")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            } value: {
                Menu {
                    ForEach([15, 30, 45, 60, 90, 120], id: \.self) { mins in
                        Button("\(mins) 分钟") { dailyGoalMinutes = mins }
                    }
                } label: {
                    goalValue("\(dailyGoalMinutes) 分钟")
                }
            }
            Divider()
            PRValueRow {
                VStack(alignment: .leading, spacing: PRSpacing.xxs) {
                    Text("\(String(currentYear)) 年度目标")
                    Text("已读完 \(finished) 本 · \(Int((yearRatio * 100).rounded()))%")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            } value: {
                Menu {
                    ForEach([6, 12, 24, 36, 50, 100], id: \.self) { target in
                        Button("读完 \(target) 本") { yearlyGoalBooks = target }
                    }
                } label: {
                    goalValue("\(yearlyGoalBooks) 本")
                }
            }
            ProgressView(value: yearRatio)
                .tint(ReadingTheme.accent)
                .accessibilityHidden(true)
        }
        .font(.subheadline)
        .monospacedDigit()
        .statisticsSurface()
    }

    private func goalValue(_ text: String) -> some View {
        HStack(spacing: PRSpacing.xxs) {
            Text(text)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.semibold))
        }
        .font(.subheadline.weight(.medium))
        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
        .contentShape(Rectangle())
    }

    private func readingVsListeningCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let todayRead = max(0, snap.todaySeconds - snap.todayListeningSeconds)
        let periodRead = max(0, periodTotalSeconds - periodListeningSeconds)
        return VStack(alignment: .leading, spacing: PRSpacing.sm) {
            PRValueRow {
                Text("看书与听书")
                    .font(.subheadline.weight(.semibold))
            } value: {
                legend("看书", "听书")
            }
            distributionRow(title: "今日", readingSeconds: todayRead, listeningSeconds: snap.todayListeningSeconds)
            distributionRow(title: "本周期（\(period.rawValue)）", readingSeconds: periodRead, listeningSeconds: periodListeningSeconds)
        }
        .statisticsSurface()
    }

    private func legend(_ first: String, _ second: String) -> some View {
        HStack(spacing: PRSpacing.xxs) {
            Circle().fill(ReadingTheme.accent).frame(width: 8, height: 8)
            Text(first).padding(.trailing, PRSpacing.xs)
            Circle().fill(ReadingTheme.coral).frame(width: 8, height: 8)
            Text(second)
        }
        .font(.caption)
        .foregroundStyle(ReadingTheme.secondaryInk)
    }

    private func distributionRow(title: String, readingSeconds: Int, listeningSeconds: Int) -> some View {
        let sum = readingSeconds + listeningSeconds
        let total = max(1, sum)
        let readRatio = CGFloat(readingSeconds) / CGFloat(total)
        return VStack(alignment: .leading, spacing: 5) {
            PRValueRow {
                Text(title).font(.caption).foregroundStyle(ReadingTheme.secondaryInk)
            } value: {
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

    private func summaryMetrics(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let periodLabel: String = {
            switch period {
            case .week: return "近 7 天阅读"
            case .month: return "近 30 天阅读"
            case .year: return "\(String(currentYear)) 年累计"
            case .all: return "历史累计"
            }
        }()
        let wpm = periodReadingSeconds >= 30
            ? Int((Double(periodReadingWords) / (Double(periodReadingSeconds) / 60.0)).rounded())
            : snap.wordsPerMinute

        return LazyVGrid(columns: metricColumns, alignment: .leading, spacing: PRSpacing.md) {
            quadMetric(title: periodLabel, value: formatDuration(periodTotalSeconds))
            quadMetric(title: "最长连续", value: "\(snap.longestStreakDays) 天")
            quadMetric(title: "周期字数", value: formatWords(periodTotalWords))
            quadMetric(title: "估算语速", value: "\(wpm) 字/分")
        }
    }

    private var metricColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: PRSpacing.sm), count: typeSize.isAccessibilitySize ? 1 : 2)
    }

    private func quadMetric(title: String, value: String, valueColor: Color = ReadingTheme.ink) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(valueColor)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var periodChart: some View {
        let title: String = {
            switch period {
            case .week: return "近 7 天"
            case .month: return "近 30 天 · 每 5 天"
            case .year: return "\(currentYear) 年各月"
            case .all: return "历史月度趋势"
            }
        }()
        let picked = chartBuckets.first { $0.id == selectedBucketID }

        return VStack(alignment: .leading, spacing: PRSpacing.sm) {
            PRValueRow {
                Text(title)
                    .font(.subheadline.weight(.semibold))
            } value: {
                if let picked {
                    Text("\(readingBucketTitle(picked)) · \(formatDuration(picked.value))")
                        .font(.caption.weight(.medium))
                } else {
                    Text(formatDuration(periodTotalSeconds))
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
            }
            trendChart(chartBuckets, selection: $selectedBucketID, format: shortBarValue)
        }
    }

    private func readingBucketTitle(_ bucket: ChartBucket) -> String {
        switch period {
        case .week: return bucket.label == "今" ? "今天" : "周\(bucket.label)"
        case .month: return "\(bucket.label) 起"
        case .year: return bucket.label
        case .all: return bucket.id
        }
    }

    /// 两张趋势图共用等宽的命中区域。窄列隐藏柱顶数字，具体值始终可点选或横滑查看。
    private func trendChart(_ buckets: [ChartBucket], selection: Binding<String?>, format: @escaping (Int) -> String) -> some View {
        let peak = max(1, buckets.map(\.value).max() ?? 0)
        let count = max(1, buckets.count)
        func toggle(_ bucket: ChartBucket) {
            selection.wrappedValue = selection.wrappedValue == bucket.id ? nil : bucket.id
        }
        return GeometryReader { geo in
            let width = geo.size.width / CGFloat(count)
            let dense = width < axisLabelWidth
            let gap = min(PRSpacing.sm, width * 0.24)
            VStack(spacing: PRSpacing.xs) {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(buckets) { bucket in
                        let active = selection.wrappedValue.map { $0 == bucket.id } ?? bucket.isHighlight
                        let height = bucket.value == 0 ? 5 : max(8, 100 * CGFloat(bucket.value) / CGFloat(peak))
                        VStack(spacing: PRSpacing.xxs) {
                            if !dense, bucket.value > 0 {
                                Text(format(bucket.value))
                                    .font(.caption2.monospacedDigit())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            trendBar(bucket, active: active)
                                .frame(width: min(44, width - gap), height: height)
                        }
                        .foregroundStyle(active ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                        .frame(width: width, height: dense ? 104 : 128, alignment: .bottom)
                        .contentShape(Rectangle())
                        .onTapGesture { toggle(bucket) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(bucket.label)
                        .accessibilityValue(dashboardMode == .reading ? formatDuration(bucket.value) : "\(bucket.value) Token")
                        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: PRSpacing.sm)
                        .onChanged { drag in
                            guard width > 0, !buckets.isEmpty,
                                  abs(drag.translation.width) > abs(drag.translation.height) * 1.5 else { return }
                            let index = min(count - 1, max(0, Int(drag.location.x / width)))
                            if selection.wrappedValue != buckets[index].id {
                                selection.wrappedValue = buckets[index].id
                            }
                        }
                )
                trendAxis(buckets, dense: dense, select: toggle)
                    .font(.caption2.monospacedDigit())
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(ReadingTheme.secondaryInk)
                    .accessibilityHidden(true)
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: buckets.count > 12 || typeSize.isAccessibilitySize ? 140 : 156)
    }

    private func trendBar(_ bucket: ChartBucket, active: Bool) -> some View {
        let ratio = CGFloat(bucket.output) / CGFloat(max(1, bucket.value))
        return GeometryReader { geo in
            VStack(spacing: 0) {
                if bucket.output > 0 {
                    Rectangle()
                        .fill(ReadingTheme.coral.opacity(active ? 1 : 0.58))
                        .frame(height: geo.size.height * ratio)
                }
                if bucket.value == 0 {
                    Rectangle().fill(active ? ReadingTheme.secondaryInk : ReadingTheme.separator)
                } else if bucket.value > bucket.output {
                    Rectangle().fill(ReadingTheme.accent.opacity(active ? 1 : 0.42))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: PRRadius.cover, style: .continuous))
        }
    }

    @ViewBuilder
    private func trendAxis(_ buckets: [ChartBucket], dense: Bool, select: @escaping (ChartBucket) -> Void) -> some View {
        if dense, buckets.count > 1 {
            let last = buckets.count - 1
            let steps = min(last, typeSize.isAccessibilitySize ? 2 : 4)
            HStack(spacing: 0) {
                ForEach(0...steps, id: \.self) { index in
                    if index > 0 { Spacer(minLength: 0) }
                    let bucket = buckets[index * last / steps]
                    Text(bucket.label)
                        .onTapGesture { select(bucket) }
                }
            }
        } else {
            HStack(spacing: 0) {
                ForEach(buckets) { bucket in
                    Text(bucket.label)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { select(bucket) }
                }
            }
        }
    }

    private func heatmapCard(_ snap: PureReadReadingStatsSnapshot) -> some View {
        let weeks = stride(from: 0, to: snap.heatmapDays.count, by: 7).map { start in
            Array(snap.heatmapDays[start..<min(start + 7, snap.heatmapDays.count)])
        }
        let monthLabels = recentMonthLabels()

        return VStack(alignment: .leading, spacing: 12) {
            PRValueRow {
                Text("12 周阅读热力图")
                    .font(.subheadline.weight(.semibold))
            } value: {
                if let picked = selectedHeatmapDay {
                    Text("\(picked.dayKey) · \(formatDuration(picked.totalSeconds))")
                        .font(.caption.weight(.medium))
                } else {
                    Text("点按查看当天时长")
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
                    ForEach(0..<7, id: \.self) { index in
                        Text(["一", "", "三", "", "五", "", "日"][index])
                            .font(.caption2)
                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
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
                                    .accessibilityLabel(day.dayKey)
                                    .accessibilityValue(formatDuration(day.totalSeconds))
                                    .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
                                    .onTapGesture {
                                        withAnimation(PRMotion.quickFade) {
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
        .statisticsSurface()
    }

    private var leaderboardCard: some View {
        let books = periodTopBooks
        let longest = max(1, books.first?.totalSeconds ?? 0)
        return VStack(alignment: .leading, spacing: PRSpacing.md) {
            rankingHeader("书籍阅读时长（\(period.rawValue)）", count: "共 \(books.count) 本")
            if books.isEmpty {
                Text("当前周期暂无阅读记录。")
                    .font(.footnote)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            } else {
                ForEach(Array(books.prefix(8).enumerated()), id: \.element.id) { index, entry in
                    rankingRow(entry.bookTitle, value: formatDuration(entry.totalSeconds),
                               ratio: Double(entry.totalSeconds) / Double(longest), rank: index + 1)
                }
            }
        }
        .statisticsSurface()
    }

    private func rankingHeader(_ title: String, count: String) -> some View {
        PRValueRow {
            Text(title)
                .font(.subheadline.weight(.semibold))
        } value: {
            Text(count)
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk)
        }
    }

    private func rankingRow(_ title: String, value: String, ratio: Double, rank: Int? = nil, muted: Bool = false) -> some View {
        VStack(spacing: PRSpacing.xs) {
            PRValueRow {
                HStack(alignment: .firstTextBaseline, spacing: PRSpacing.xs) {
                    if let rank {
                        Text("\(rank)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ReadingTheme.secondaryInk)
                    }
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(muted ? ReadingTheme.secondaryInk : ReadingTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } value: {
                Text(value)
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
            ProgressView(value: min(1, max(0, ratio)))
                .tint(muted ? ReadingTheme.secondaryInk : ReadingTheme.accent)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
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

    @ViewBuilder
    private var aiLedgerDashboardContent: some View {
        if let snap = aiSnapshot {
            if !hasAIAPIKey && snap.totalRequests == 0 && allTimeAIRequestCount == 0 {
                aiBYOKOnboardingCard
            } else {
                Picker("统计周期", selection: $aiPeriod) {
                    ForEach(PureReadAIAnalyticsPeriod.allCases) { p in
                        Text(p.rawValue).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: aiPeriod) { _ in selectedAIBucketID = nil }

                if snap.totalRequests == 0 {
                    aiEmptyPeriodCard
                } else {
                    aiHeroTokenCard(snap)
                    aiTokenTrendCard(snap)
                    aiEfficiencyQuadCard(snap)
                    aiTopBooksCard(snap)
                    if !snap.byFeature.isEmpty { aiFeatureBreakdownCard(snap) }
                    if !snap.byModel.isEmpty { aiModelBreakdownCard(snap) }
                }
            }
            if showBudgetShortcut {
                aiBudgetShortcutRow
            }
        } else {
            ProgressView("正在汇总 AI 账本…")
                .frame(maxWidth: .infinity, minHeight: 220)
        }
    }

    private var aiBYOKOnboardingCard: some View {
        VStack(alignment: .leading, spacing: PRSpacing.sm) {
            Text("尚未配置 AI 服务")
                .font(.headline)
            Text("填写自己的 API Key 后，纯阅会直接连接模型服务。这里会显示伴读、释义和章节整理的用量与估算费用，记录只保存在本机。")
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            if showBudgetShortcut {
                NavigationLink {
                    PureReadAISettingsAndUsageView()
                } label: {
                    Text("去配置 AI 服务")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReadingTheme.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(ReadingTheme.accentFill, in: RoundedRectangle(cornerRadius: PRRadius.control, style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                Text("请在 AI 设置中填写接口地址和 API Key。")
                    .font(.caption)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
        }
        .padding(PRSpacing.sm)
        .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.panel, style: .continuous))
    }

    private var aiEmptyPeriodCard: some View {
        VStack(alignment: .leading, spacing: PRSpacing.xs) {
            Text("\(aiPeriodDisplayTitle)暂无 AI 调用记录")
                .font(.headline)
            Text("使用 AI 伴读或划词解释后，可以在这里查看用量和费用。")
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.secondaryInk)
            if aiPeriod != .all && allTimeAIRequestCount > 0 {
                Button("查看全部记录") {
                    withAnimation(PRMotion.quickFade) { aiPeriod = .all }
                }
                .frame(minHeight: 44)
            }
        }
        .statisticsSurface()
    }

    private func aiHeroTokenCard(_ snap: PureReadAIAnalyticsSnapshot) -> some View {
        let inputRatio = Double(snap.totalPromptTokens) / Double(max(1, snap.totalTokens))
        let inputPercent = Int((inputRatio * 100).rounded())
        let outputPercent = snap.totalTokens > 0 ? 100 - inputPercent : 0
        return VStack(alignment: .leading, spacing: PRSpacing.sm) {
            PRValueRow {
                Text("\(aiPeriodDisplayTitle)用量")
                    .font(.subheadline.weight(.semibold))
            } value: {
                if let cost = snap.estimatedCostYuan {
                    Text("约 \(formatYuan(cost))")
                        .font(.subheadline.weight(.medium))
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: PRSpacing.xs) {
                Text(formatTokens(snap.totalTokens))
                    .font(.system(.largeTitle, design: .serif).weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text("Token")
                    .font(.subheadline)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }

            VStack(spacing: PRSpacing.xs) {
                PRValueRow {
                    Text("输入 \(formatTokens(snap.totalPromptTokens)) · \(inputPercent)%")
                } value: {
                    Text("输出 \(formatTokens(snap.totalCompletionTokens)) · \(outputPercent)%")
                }
                .font(.caption)
                GeometryReader { geo in
                    Capsule()
                        .fill(snap.totalTokens > 0 ? ReadingTheme.coral : ReadingTheme.separator)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(ReadingTheme.accent)
                                .frame(width: geo.size.width * inputRatio)
                        }
                        .clipShape(Capsule())
                }
                .frame(height: 6)
            }

            if snap.totalCachedTokens > 0 {
                PRValueRow {
                    Text("缓存命中 \(formatTokens(snap.totalCachedTokens)) Token")
                } value: {
                    if let savings = snap.estimatedCacheSavingsYuan, savings > 0 {
                        Text("约省 \(formatYuan(savings))")
                    }
                }
                .font(.caption)
                .foregroundStyle(ReadingTheme.secondaryInk)
            }
            Divider()
            PRValueRow {
                Text("今日 \(formatTokens(snap.todayTokens))")
            } value: {
                Text("本月 \(formatTokens(snap.monthTokens))")
            }
            .font(.caption)
            .foregroundStyle(ReadingTheme.secondaryInk)
        }
        .monospacedDigit()
        .statisticsSurface()
    }

    private func aiTokenTrendCard(_ snap: PureReadAIAnalyticsSnapshot) -> some View {
        let buckets = snap.buckets.suffix(30)
        let picked = buckets.first { $0.id == selectedAIBucketID }
            ?? buckets.first(where: \.isHighlight)
            ?? buckets.max { $0.totalTokens < $1.totalTokens }
        let columns = buckets.map { bucket in
            ChartBucket(id: bucket.id, label: shortAIBucketAxisLabel(bucket.label), value: bucket.totalTokens,
                        isHighlight: picked?.id == bucket.id, output: bucket.completionTokens)
        }
        return VStack(alignment: .leading, spacing: PRSpacing.sm) {
            PRValueRow {
                Text("\(aiPeriodDisplayTitle) Token 趋势")
                    .font(.subheadline.weight(.semibold))
            } value: {
                legend("输入", "输出")
            }
            if let picked {
                PRValueRow {
                    Text("\(formatAIBucketTitle(picked.label)) · \(picked.requests) 次请求")
                } value: {
                    Text("\(formatTokens(picked.totalTokens)) Token")
                        .fontWeight(.semibold)
                }
                .font(.caption.monospacedDigit())
                trendChart(columns, selection: $selectedAIBucketID, format: formatTokens)
                PRValueRow {
                    Text("输入 \(formatTokens(picked.promptTokens)) · 输出 \(formatTokens(picked.completionTokens))")
                } value: {
                    if picked.cachedTokens > 0 {
                        Text("缓存 \(formatTokens(picked.cachedTokens))")
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(ReadingTheme.secondaryInk)
            } else {
                Text("当前周期暂无时间趋势数据。")
                    .font(.footnote)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            }
        }
        .statisticsSurface()
    }

    private func aiEfficiencyQuadCard(_ snap: PureReadAIAnalyticsSnapshot) -> some View {
        let successColor: Color = {
            guard snap.totalRequests > 0 else { return ReadingTheme.ink }
            if snap.successRate >= 0.95 { return ReadingTheme.statusHealthy }
            if snap.successRate >= 0.80 { return ReadingTheme.statusWarning }
            return ReadingTheme.statusDanger
        }()
        let cacheColor: Color = snap.cacheHitRate > 0 ? ReadingTheme.statusHealthy : ReadingTheme.ink

        return LazyVGrid(columns: metricColumns, alignment: .leading, spacing: PRSpacing.md) {
            quadMetric(title: "调用次数", value: "\(snap.totalRequests) 次")
            quadMetric(title: "成功率", value: String(format: "%.1f%%", snap.successRate * 100.0), valueColor: successColor)
            quadMetric(title: "平均耗时", value: "\(snap.averageLatencyMs)\u{00a0}ms")
            quadMetric(title: "缓存命中率", value: String(format: "%.1f%%", snap.cacheHitRate * 100.0), valueColor: cacheColor)
        }
        .statisticsSurface()
    }

    private func aiTopBooksCard(_ snap: PureReadAIAnalyticsSnapshot) -> some View {
        let rows = buildAIBookLeaderboardRows(snap)
        let topTokens = max(1, rows.map(\.totalTokens).max() ?? 1)
        let topRequests = max(1, rows.map(\.requests).max() ?? 1)
        return VStack(alignment: .leading, spacing: PRSpacing.md) {
            rankingHeader("各书 AI 用量（\(aiPeriodDisplayTitle)）", count: "共 \(rows.count) 项")
            if rows.isEmpty {
                Text("当前周期暂无书籍用量记录。")
                    .font(.footnote)
                    .foregroundStyle(ReadingTheme.secondaryInk)
            } else {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    let ratio = row.totalTokens > 0
                        ? Double(row.totalTokens) / Double(topTokens)
                        : Double(row.requests) / Double(topRequests)
                    rankingRow(row.title, value: "\(row.requests) 次 · \(formatTokens(row.totalTokens)) Token",
                               ratio: ratio, rank: index + 1, muted: row.isUnattributed)
                }
            }
        }
        .statisticsSurface()
    }

    private func aiFeatureBreakdownCard(_ snap: PureReadAIAnalyticsSnapshot) -> some View {
        let items = snap.byFeature
        let maxTokens = max(1, items.map(\.totalTokens).max() ?? 1)
        let maxRequests = max(1, items.map(\.requests).max() ?? 1)
        return VStack(alignment: .leading, spacing: PRSpacing.md) {
            rankingHeader("按功能", count: "共 \(items.count) 项")
            ForEach(items) { item in
                let ratio = item.totalTokens > 0
                    ? Double(item.totalTokens) / Double(maxTokens)
                    : Double(item.requests) / Double(maxRequests)
                rankingRow(item.taskKind.isEmpty ? "通用对话" : item.taskKind,
                           value: "\(item.requests) 次 · \(formatTokens(item.totalTokens))\u{00a0}Token · \(item.averageLatencyMs)\u{00a0}ms",
                           ratio: ratio)
            }
        }
        .statisticsSurface()
    }

    private func aiModelBreakdownCard(_ snap: PureReadAIAnalyticsSnapshot) -> some View {
        let items = snap.byModel
        let maxTokens = max(1, items.map(\.totalTokens).max() ?? 1)
        let maxRequests = max(1, items.map(\.requests).max() ?? 1)
        return VStack(alignment: .leading, spacing: PRSpacing.md) {
            rankingHeader("按模型", count: "共 \(items.count) 个")
            ForEach(items) { item in
                let ratio = item.totalTokens > 0
                    ? Double(item.totalTokens) / Double(maxTokens)
                    : Double(item.requests) / Double(maxRequests)
                rankingRow(item.model.isEmpty ? "默认模型" : item.model,
                           value: "\(item.requests) 次 · \(formatTokens(item.totalTokens))\u{00a0}Token · \(item.averageLatencyMs)\u{00a0}ms",
                           ratio: ratio)
            }
        }
        .statisticsSurface()
    }

    private var aiBudgetShortcutRow: some View {
        let input = inputPricePerM.trimmingCharacters(in: .whitespacesAndNewlines)
        let output = outputPricePerM.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = parsedInputPricePerM > 0 || parsedOutputPricePerM > 0
            ? "每百万 Token 输入 ¥\(parsedInputPricePerM > 0 ? input : "0")，输出 ¥\(parsedOutputPricePerM > 0 ? output : "0")"
            : "设置每日、每月限额和费用估算单价"
        return NavigationLink {
            PureReadAIUsageAndBudgetView()
        } label: {
            PureReadSettingsRow(
                title: "设置用量上限与参考单价",
                icon: "gauge.medium",
                subtitle: summary,
                showsSeparator: false
            )
            .monospacedDigit()
            .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
        }
        .buttonStyle(PureReadPressStyle())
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

}

private extension View {
    func statisticsSurface() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(PRSpacing.md)
            .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: PRRadius.card, style: .continuous))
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

// MARK: - 纯本地阅读成就勋章墙

struct PureReadAchievementsWallSheet: View {
    @Environment(\.dismiss) private var dismiss
    let achievements: [PureReadReadingAchievement]

    @State private var selectedBadge: PureReadReadingAchievement? = nil
    @State private var shareImage: UIImage? = nil
    @State private var showShareSheet = false

    private var unlockedBadges: [PureReadReadingAchievement] {
        achievements.filter(\.unlocked)
    }

    private var completionRatio: Double {
        guard !achievements.isEmpty else { return 0 }
        return Double(unlockedBadges.count) / Double(achievements.count)
    }

    var body: some View {
        ReadingNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PRSpacing.lg) {
                    summaryHeader
                    badgeGrid
                }
                .padding(.horizontal, PRSpacing.md)
                .padding(.vertical, PRSpacing.md)
            }
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationTitle("阅读成就")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        PRHaptics.selection()
                        shareImage = renderAchievementsPoster()
                        showShareSheet = true
                    } label: {
                        Label("分享成就图", systemImage: "square.and.arrow.up")
                    }
                }
            }
            .alert(
                selectedBadge?.title ?? "",
                isPresented: Binding(
                    get: { selectedBadge != nil },
                    set: { if !$0 { selectedBadge = nil } }
                )
            ) {
                Button("知道了", role: .cancel) { selectedBadge = nil }
            } message: {
                if let badge = selectedBadge {
                    Text("\(badge.subtitle)\n当前进度：\(badge.progressLabel)\(badge.unlocked ? "（已达成）" : "")")
                }
            }
            .sheet(isPresented: $showShareSheet) {
                if let img = shareImage {
                    PureReadActivityShareSheet(items: [img])
                }
            }
        }
    }

    private var summaryHeader: some View {
        VStack(alignment: .leading, spacing: PRSpacing.sm) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("已解锁 \(unlockedBadges.count) / \(achievements.count) 枚成就")
                        .font(.headline)
                        .foregroundStyle(ReadingTheme.ink)
                    Text("基于本机阅读时长、完本书籍与笔记实时结算")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.secondaryInk)
                }
                Spacer()
                Text("\(Int((completionRatio * 100).rounded()))%")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .foregroundStyle(ReadingTheme.accent)
            }
            ProgressView(value: completionRatio)
                .tint(ReadingTheme.accent)
        }
        .statisticsSurface()
    }

    private var badgeGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)
        return LazyVGrid(columns: columns, spacing: 12) {
            ForEach(achievements) { badge in
                Button {
                    PRHaptics.selection()
                    selectedBadge = badge
                } label: {
                    VStack(spacing: 8) {
                        ZStack(alignment: .bottomTrailing) {
                            Circle()
                                .fill(badge.unlocked ? ReadingTheme.accentSoft : ReadingTheme.separator.opacity(0.22))
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            badge.unlocked ? ReadingTheme.accent.opacity(0.45) : ReadingTheme.separator.opacity(0.35),
                                            lineWidth: 1.2
                                        )
                                )
                                .frame(width: 54, height: 54)
                                .overlay(
                                    Image(systemName: badge.systemImage)
                                        .font(.title3.weight(.semibold))
                                        .foregroundStyle(badge.unlocked ? ReadingTheme.accent : ReadingTheme.tertiaryInk)
                                )
                            if badge.unlocked {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(ReadingTheme.accent)
                                    .background(Circle().fill(ReadingTheme.surface).padding(2))
                                    .offset(x: 2, y: 2)
                            }
                        }

                        Text(badge.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(badge.unlocked ? ReadingTheme.ink : ReadingTheme.secondaryInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)

                        ProgressView(value: badge.progressFraction)
                            .tint(badge.unlocked ? ReadingTheme.accent : ReadingTheme.tertiaryInk)
                            .scaleEffect(x: 1, y: 0.7, anchor: .center)

                        Text(badge.progressLabel)
                            .font(.system(size: 10, design: .rounded))
                            .foregroundStyle(ReadingTheme.secondaryInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(ReadingTheme.surface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(
                                        badge.unlocked ? ReadingTheme.accent.opacity(0.26) : ReadingTheme.separator.opacity(0.3),
                                        lineWidth: 0.8
                                    )
                            )
                    )
                    .opacity(badge.unlocked ? 1.0 : 0.72)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func renderAchievementsPoster() -> UIImage {
        let size = CGSize(width: 900, height: 1240)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            let colors = [
                UIColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1).cgColor,
                UIColor(red: 0.17, green: 0.19, blue: 0.24, alpha: 1).cgColor
            ]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
                ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            } else {
                UIColor(red: 0.12, green: 0.14, blue: 0.18, alpha: 1).setFill()
                ctx.fill(rect)
            }

            let eyebrowAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 28, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.72)
            ]
            ("纯阅 · 本地阅读成就墙" as NSString).draw(at: CGPoint(x: 64, y: 70), withAttributes: eyebrowAttr)

            let heroAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 72, weight: .bold),
                .foregroundColor: UIColor.white
            ]
            ("\(unlockedBadges.count) / \(achievements.count) 枚已解锁" as NSString).draw(at: CGPoint(x: 64, y: 128), withAttributes: heroAttr)

            // 进度条
            let barRect = CGRect(x: 64, y: 234, width: size.width - 128, height: 16)
            UIColor.white.withAlphaComponent(0.16).setFill()
            UIBezierPath(roundedRect: barRect, cornerRadius: 8).fill()
            let fillWidth = max(16, barRect.width * CGFloat(completionRatio))
            UIColor(red: 0.94, green: 0.75, blue: 0.36, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: barRect.minX, y: barRect.minY, width: fillWidth, height: barRect.height), cornerRadius: 8).fill()

            // 两列勋章列表（优先展示已解锁，再展示进行中）
            let ordered = unlockedBadges + achievements.filter { !$0.unlocked }
            let cardW: CGFloat = (size.width - 128 - 24) / 2
            let cardH: CGFloat = 112
            let startY: CGFloat = 292
            for (idx, badge) in ordered.prefix(12).enumerated() {
                let col = idx % 2
                let row = idx / 2
                let x = 64 + CGFloat(col) * (cardW + 24)
                let y = startY + CGFloat(row) * (cardH + 18)
                let cardRect = CGRect(x: x, y: y, width: cardW, height: cardH)
                UIColor.white.withAlphaComponent(badge.unlocked ? 0.14 : 0.06).setFill()
                UIBezierPath(roundedRect: cardRect, cornerRadius: 18).fill()

                let iconTint = badge.unlocked
                    ? UIColor(red: 0.96, green: 0.78, blue: 0.40, alpha: 1)
                    : UIColor.white.withAlphaComponent(0.35)
                if let symbol = UIImage(systemName: badge.systemImage)?
                    .withTintColor(iconTint, renderingMode: .alwaysOriginal) {
                    symbol.draw(in: CGRect(x: x + 20, y: y + 32, width: 42, height: 42))
                }

                let titleAttr: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 28, weight: .semibold),
                    .foregroundColor: badge.unlocked ? UIColor.white : UIColor.white.withAlphaComponent(0.55)
                ]
                (badge.title as NSString).draw(
                    in: CGRect(x: x + 78, y: y + 22, width: cardW - 94, height: 36),
                    withAttributes: titleAttr
                )

                let subAttr: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 22, weight: .regular),
                    .foregroundColor: UIColor.white.withAlphaComponent(badge.unlocked ? 0.78 : 0.42)
                ]
                let subLine = badge.unlocked ? "✓ \(badge.progressLabel)" : badge.progressLabel
                (subLine as NSString).draw(
                    in: CGRect(x: x + 78, y: y + 62, width: cardW - 94, height: 30),
                    withAttributes: subAttr
                )
            }

            let footerAttr: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 24, weight: .medium),
                .foregroundColor: UIColor.white.withAlphaComponent(0.55)
            ]
            ("PureRead · 纯粹的本地阅读记录" as NSString).draw(at: CGPoint(x: 64, y: size.height - 84), withAttributes: footerAttr)
        }
    }
}
