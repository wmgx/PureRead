import Foundation
import PureReadModels
import PureReadStorage

/// 单次真实阅读 / 听书会话记录。
public struct PureReadReadingSession: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let bookUrl: String
    public let bookTitle: String
    public let startedAt: Date
    public let durationSeconds: Int
    public let wordsRead: Int
    public let isListening: Bool

    public init(
        id: UUID = UUID(),
        bookUrl: String,
        bookTitle: String,
        startedAt: Date = Date(),
        durationSeconds: Int,
        wordsRead: Int = 0,
        isListening: Bool = false
    ) {
        self.id = id
        self.bookUrl = bookUrl
        self.bookTitle = bookTitle
        self.startedAt = startedAt
        self.durationSeconds = max(0, durationSeconds)
        self.wordsRead = max(0, wordsRead)
        self.isListening = isListening
    }

    private enum CodingKeys: String, CodingKey {
        case id, bookUrl, bookTitle, startedAt, durationSeconds, wordsRead, isListening
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        bookUrl = try c.decode(String.self, forKey: .bookUrl)
        bookTitle = try c.decode(String.self, forKey: .bookTitle)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        durationSeconds = max(0, try c.decode(Int.self, forKey: .durationSeconds))
        wordsRead = max(0, (try? c.decodeIfPresent(Int.self, forKey: .wordsRead)) ?? 0)
        isListening = (try? c.decodeIfPresent(Bool.self, forKey: .isListening)) ?? false
    }
}

/// 每日热力图单元格。
public struct PureReadHeatmapDay: Identifiable, Hashable, Sendable {
    public var id: String { dayKey }
    public let dayKey: String
    public let date: Date
    public let totalSeconds: Int
    public let intensityLevel: Int // 0...4

    public init(dayKey: String, date: Date, totalSeconds: Int, intensityLevel: Int) {
        self.dayKey = dayKey
        self.date = date
        self.totalSeconds = totalSeconds
        self.intensityLevel = intensityLevel
    }
}

/// 单本书阅读排行条目。
public struct PureReadBookStatEntry: Identifiable, Hashable, Sendable {
    public var id: String { bookUrl }
    public let bookUrl: String
    public let bookTitle: String
    public let totalSeconds: Int
    public let totalWords: Int
    public let sessionCount: Int

    public init(bookUrl: String, bookTitle: String, totalSeconds: Int, totalWords: Int, sessionCount: Int) {
        self.bookUrl = bookUrl
        self.bookTitle = bookTitle
        self.totalSeconds = totalSeconds
        self.totalWords = totalWords
        self.sessionCount = sessionCount
    }
}

/// 阅读统计 2.5 汇总快照。
public struct PureReadReadingStatsSnapshot: Sendable, Hashable {
    public let totalSeconds: Int
    public let todaySeconds: Int
    public let totalListeningSeconds: Int
    public let todayListeningSeconds: Int
    public let totalWords: Int
    public let currentStreakDays: Int
    public let longestStreakDays: Int
    public let wordsPerMinute: Int
    public let heatmapDays: [PureReadHeatmapDay]
    public let recent14Days: [PureReadHeatmapDay]
    public let topBooks: [PureReadBookStatEntry]
}

/// 阅读统计 2.5 引擎：记录真实阅读时长与字数，计算 12 周热力图、连续打卡天数、阅读速度与书单排行。
public actor PureReadReadingStatsStore {
    private let kvStore: PureReadKeyValueEngine
    private let namespace = "reading_stats"
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(kvStore: PureReadKeyValueEngine) {
        self.kvStore = kvStore
    }

    public func loadSessions() async -> [PureReadReadingSession] {
        guard let data = try? await kvStore.readValue(forKey: "sessions", namespace: namespace),
              let list = try? decoder.decode([PureReadReadingSession].self, from: data) else {
            return []
        }
        return list
    }

    public func recordSession(_ session: PureReadReadingSession) async {
        guard session.durationSeconds >= 5 else { return }
        var list = await loadSessions()
        list.append(session)
        if list.count > 5000 {
            list = Array(list.suffix(5000))
        }
        if let data = try? encoder.encode(list) {
            try? await kvStore.writeValue(data, forKey: "sessions", namespace: namespace)
        }
    }

    public func deleteSessions(forBookUrl bookUrl: String) async {
        let filtered = (await loadSessions()).filter { $0.bookUrl != bookUrl }
        if let data = try? encoder.encode(filtered) {
            try? await kvStore.writeValue(data, forKey: "sessions", namespace: namespace)
        }
    }

    public func clearAllSessions() async {
        if let data = try? encoder.encode([PureReadReadingSession]()) {
            try? await kvStore.writeValue(data, forKey: "sessions", namespace: namespace)
        }
    }

    /// 幂等合并备份恢复的阅读记录（相同 `id` 原地更新，重复导入不会翻倍）。
    public func mergeImportedSessions(_ sessions: [PureReadReadingSession]) async {
        let valid = sessions.filter { $0.durationSeconds >= 1 }
        guard !valid.isEmpty else { return }
        var list = await loadSessions()
        var indexByID: [UUID: Int] = [:]
        for (idx, item) in list.enumerated() {
            indexByID[item.id] = idx
        }
        for item in valid {
            if let existingIdx = indexByID[item.id] {
                list[existingIdx] = item
            } else {
                indexByID[item.id] = list.count
                list.append(item)
            }
        }
        list.sort { $0.startedAt < $1.startedAt }
        if list.count > 5000 {
            list = Array(list.suffix(5000))
        }
        if let data = try? encoder.encode(list) {
            try? await kvStore.writeValue(data, forKey: "sessions", namespace: namespace)
        }
    }

    public func snapshot(asOf now: Date = Date(), calendar: Calendar = .current) async -> PureReadReadingStatsSnapshot {
        let sessions = await loadSessions()
        return Self.computeSnapshot(sessions: sessions, asOf: now, calendar: calendar)
    }

    public nonisolated static func computeSnapshot(
        sessions: [PureReadReadingSession],
        asOf now: Date = Date(),
        calendar: Calendar = .current
    ) -> PureReadReadingStatsSnapshot {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"

        var dailySeconds: [String: Int] = [:]
        var dailyListeningSeconds: [String: Int] = [:]
        var bookMap: [String: (title: String, seconds: Int, words: Int, count: Int)] = [:]
        var totalSeconds = 0
        var totalListeningSeconds = 0
        var readingSecondsForWPM = 0
        var totalWords = 0

        for s in sessions {
            totalSeconds += s.durationSeconds
            totalWords += s.wordsRead
            let key = formatter.string(from: s.startedAt)
            dailySeconds[key, default: 0] += s.durationSeconds
            if s.isListening {
                totalListeningSeconds += s.durationSeconds
                dailyListeningSeconds[key, default: 0] += s.durationSeconds
            }
            if !(s.isListening && s.wordsRead == 0) {
                readingSecondsForWPM += s.durationSeconds
            }

            var entry = bookMap[s.bookUrl] ?? (s.bookTitle, 0, 0, 0)
            entry.seconds += s.durationSeconds
            entry.words += s.wordsRead
            entry.count += 1
            bookMap[s.bookUrl] = entry
        }

        let todayStart = calendar.startOfDay(for: now)
        let todayKey = formatter.string(from: todayStart)
        let todaySec = dailySeconds[todayKey, default: 0]
        let todayListenSec = dailyListeningSeconds[todayKey, default: 0]

        // 12 周热力图（严格从周一对齐至今日，确保每一行对应周一至周日）
        let todayWeekday = calendar.component(.weekday, from: todayStart)
        let daysSinceMonday = (todayWeekday + 5) % 7
        let startOffset = -(11 * 7 + daysSinceMonday)
        var heatmap: [PureReadHeatmapDay] = []
        heatmap.reserveCapacity(84)
        for offset in stride(from: startOffset, through: 0, by: 1) {
            let dayDate = calendar.date(byAdding: .day, value: offset, to: todayStart) ?? todayStart
            let key = formatter.string(from: dayDate)
            let secs = dailySeconds[key, default: 0]
            let level: Int
            switch secs {
            case 0: level = 0
            case 1..<600: level = 1
            case 600..<1800: level = 2
            case 1800..<3600: level = 3
            default: level = 4
            }
            heatmap.append(PureReadHeatmapDay(dayKey: key, date: dayDate, totalSeconds: secs, intensityLevel: level))
        }

        // 连续打卡天数
        var currentStreak = 0
        for offset in 0..<365 {
            let dayDate = calendar.date(byAdding: .day, value: -offset, to: todayStart) ?? todayStart
            let key = formatter.string(from: dayDate)
            if dailySeconds[key, default: 0] > 0 {
                currentStreak += 1
            } else if offset == 0 {
                // 今天还没读完不算断签，允许检查昨天
                continue
            } else {
                break
            }
        }

        // 最长连续阅读天数
        let activeDayKeys = dailySeconds.filter { $0.value > 0 }.keys.sorted()
        var longestStreak = 0
        var run = 0
        var prevDate: Date?
        for key in activeDayKeys {
            guard let d = formatter.date(from: key) else { continue }
            if let prev = prevDate,
               let diff = calendar.dateComponents([.day], from: prev, to: d).day,
               diff == 1 {
                run += 1
            } else {
                run = 1
            }
            longestStreak = max(longestStreak, run)
            prevDate = d
        }

        let wpm = readingSecondsForWPM >= 30
            ? Int((Double(totalWords) / (Double(readingSecondsForWPM) / 60.0)).rounded())
            : 0
        let topBooks = bookMap.map { url, val in
            PureReadBookStatEntry(
                bookUrl: url,
                bookTitle: val.title,
                totalSeconds: val.seconds,
                totalWords: val.words,
                sessionCount: val.count
            )
        }.sorted { $0.totalSeconds > $1.totalSeconds }

        return PureReadReadingStatsSnapshot(
            totalSeconds: totalSeconds,
            todaySeconds: todaySec,
            totalListeningSeconds: totalListeningSeconds,
            todayListeningSeconds: todayListenSec,
            totalWords: totalWords,
            currentStreakDays: currentStreak,
            longestStreakDays: longestStreak,
            wordsPerMinute: wpm,
            heatmapDays: heatmap,
            recent14Days: Array(heatmap.suffix(14)),
            topBooks: topBooks
        )
    }
}

/// 纯端侧阅读里程碑成就勋章。
public struct PureReadReadingAchievement: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let systemImage: String
    public let unlocked: Bool
    public let progressFraction: Double
    public let progressLabel: String

    public init(
        id: String,
        title: String,
        subtitle: String,
        systemImage: String,
        unlocked: Bool,
        progressFraction: Double,
        progressLabel: String
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.unlocked = unlocked
        self.progressFraction = min(1, max(0, progressFraction))
        self.progressLabel = progressLabel
    }

    public static func evaluate(
        snapshot: PureReadReadingStatsSnapshot,
        sessions: [PureReadReadingSession],
        books: [PureReadBook],
        highlightCount: Int,
        calendar: Calendar = .current
    ) -> [PureReadReadingAchievement] {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"

        var dailySeconds: [String: Int] = [:]
        var lateNightSessions = 0
        for s in sessions {
            let key = formatter.string(from: s.startedAt)
            dailySeconds[key, default: 0] += s.durationSeconds
            let hour = calendar.component(.hour, from: s.startedAt)
            if hour >= 23 || hour < 4 {
                lateNightSessions += 1
            }
        }
        let maxDailyMinutes = (dailySeconds.values.max() ?? 0) / 60
        let finishedCount = books.filter { $0.status == .finished }.count
        let distinctFormats = Set(books.map(\.kind)).count
        let listeningHours = Double(snapshot.totalListeningSeconds) / 3600.0
        let totalWordsWan = Double(snapshot.totalWords) / 10_000.0

        func make(
            id: String,
            title: String,
            subtitle: String,
            icon: String,
            current: Double,
            target: Double,
            label: String
        ) -> PureReadReadingAchievement {
            PureReadReadingAchievement(
                id: id,
                title: title,
                subtitle: subtitle,
                systemImage: icon,
                unlocked: current >= target,
                progressFraction: target > 0 ? min(1, current / target) : 0,
                progressLabel: label
            )
        }

        return [
            make(
                id: "first_read",
                title: "初卷开篇",
                subtitle: "开启第一段完整阅读时光",
                icon: "book.pages",
                current: Double(snapshot.totalSeconds),
                target: 60,
                label: snapshot.totalSeconds >= 60 ? "已达成" : "\(snapshot.totalSeconds)/60 秒"
            ),
            make(
                id: "streak_7",
                title: "七日连签",
                subtitle: "连续 7 天保持阅读习惯",
                icon: "flame",
                current: Double(snapshot.longestStreakDays),
                target: 7,
                label: "\(min(snapshot.longestStreakDays, 7))/7 天"
            ),
            make(
                id: "streak_30",
                title: "月度坚守",
                subtitle: "连续 30 天与书相伴",
                icon: "flame.fill",
                current: Double(snapshot.longestStreakDays),
                target: 30,
                label: "\(min(snapshot.longestStreakDays, 30))/30 天"
            ),
            make(
                id: "streak_100",
                title: "百日成习",
                subtitle: "连续 100 天不断更阅读",
                icon: "crown",
                current: Double(snapshot.longestStreakDays),
                target: 100,
                label: "\(min(snapshot.longestStreakDays, 100))/100 天"
            ),
            make(
                id: "finish_1",
                title: "初尝全卷",
                subtitle: "完整读完第 1 本书",
                icon: "checkmark.seal",
                current: Double(finishedCount),
                target: 1,
                label: "\(min(finishedCount, 1))/1 本"
            ),
            make(
                id: "finish_10",
                title: "博览群书",
                subtitle: "累计读完 10 本书",
                icon: "books.vertical",
                current: Double(finishedCount),
                target: 10,
                label: "\(min(finishedCount, 10))/10 本"
            ),
            make(
                id: "finish_50",
                title: "汗牛充栋",
                subtitle: "累计读完 50 本书",
                icon: "building.columns",
                current: Double(finishedCount),
                target: 50,
                label: "\(min(finishedCount, 50))/50 本"
            ),
            make(
                id: "words_1m",
                title: "百万字阅历",
                subtitle: "累计阅读达到 100 万字",
                icon: "text.book.closed",
                current: totalWordsWan,
                target: 100,
                label: String(format: "%.1f/100 万字", min(totalWordsWan, 100))
            ),
            make(
                id: "deep_2h",
                title: "深度沉浸",
                subtitle: "单日累计阅读达到 2 小时",
                icon: "hourglass",
                current: Double(maxDailyMinutes),
                target: 120,
                label: "\(min(maxDailyMinutes, 120))/120 分钟"
            ),
            make(
                id: "night_owl",
                title: "深夜书虫",
                subtitle: "23:00–04:00 深夜阅读满 5 次",
                icon: "moon.stars",
                current: Double(lateNightSessions),
                target: 5,
                label: "\(min(lateNightSessions, 5))/5 次"
            ),
            make(
                id: "audio_5h",
                title: "听书达人",
                subtitle: "累计听书时长达到 5 小时",
                icon: "headphones",
                current: listeningHours,
                target: 5,
                label: String(format: "%.1f/5.0 小时", min(listeningHours, 5))
            ),
            make(
                id: "notes_20",
                title: "笔耕不辍",
                subtitle: "沉淀划线或想法笔记 20 条",
                icon: "highlighter",
                current: Double(highlightCount),
                target: 20,
                label: "\(min(highlightCount, 20))/20 条"
            ),
            make(
                id: "multi_format",
                title: "多格式通吃",
                subtitle: "书架收藏至少 3 种书籍格式",
                icon: "square.stack.3d.up",
                current: Double(distinctFormats),
                target: 3,
                label: "\(min(distinctFormats, 3))/3 种"
            )
        ]
    }
}
