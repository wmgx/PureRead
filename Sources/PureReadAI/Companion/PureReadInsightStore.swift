import Foundation

/// 每本书的伴读数据（书籍类型、章节笔记和问答历史），以 JSON 存储在 Application Support 下。
public actor PureReadInsightStore {
    private let rootURL: URL
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
    /// 内存缓存：bookKey -> (chapterIndex -> insight)
    private var cache: [String: [Int: PureReadChapterInsight]] = [:]
    private var loadedBooks: Set<String> = []
    /// 独立存储的前瞻章节密度（绝不混入 cache/ch-*.json，不进入回顾、问答、人物、搜索路径）。
    private var densityCache: [String: [Int: PureReadDensityAssessment]] = [:]
    private var loadedDensityBooks: Set<String> = []

    public init(rootURL: URL? = nil) {
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.rootURL = base.appendingPathComponent("PureReadAIInsights", isDirectory: true)
        }
    }

    // MARK: 书籍类型

    public func genre(bookKey: String) -> PureReadBookGenre? {
        guard let data = try? Data(contentsOf: genreURL(bookKey)) else { return nil }
        return try? decoder.decode(StoredGenre.self, from: data).genre
    }

    public func saveGenre(_ genre: PureReadBookGenre, bookKey: String, isManual: Bool) {
        ensureDir(bookDir(bookKey))
        let stored = StoredGenre(genre: genre, isManual: isManual)
        if let data = try? encoder.encode(stored) {
            try? data.write(to: genreURL(bookKey), options: .atomic)
        }
    }

    public func isGenreManual(bookKey: String) -> Bool {
        guard let data = try? Data(contentsOf: genreURL(bookKey)) else { return false }
        return (try? decoder.decode(StoredGenre.self, from: data).isManual) ?? false
    }

    // MARK: 章节笔记

    public func insight(bookKey: String, chapterIndex: Int) -> PureReadChapterInsight? {
        loadIfNeeded(bookKey)
        guard let item = cache[bookKey]?[chapterIndex], !item.summary.isEmpty else { return nil }
        return item
    }

    public func speechInsight(bookKey: String, chapterIndex: Int) -> PureReadChapterInsight? {
        loadIfNeeded(bookKey)
        guard let item = cache[bookKey]?[chapterIndex], item.speechAnalyzed != false else { return nil }
        return item
    }

    /// 只采用本书前文读法一致的词。展示时限于已读章，朗读时只取当前章出现的词。
    public func pronunciations(bookKey: String, before index: Int, in text: String? = nil,
                               readChapters: Set<Int>? = nil) -> [PureReadPolyphoneFix] {
        loadIfNeeded(bookKey)
        var words: [String: PureReadPolyphoneFix] = [:]
        var ambiguous = Set<String>()
        for chapter in (cache[bookKey] ?? [:]).values where chapter.chapterIndex < index {
            if let readChapters, !readChapters.contains(chapter.chapterIndex) { continue }
            for fix in chapter.polyphones {
                if let prior = words[fix.word], prior.reading != fix.reading { ambiguous.insert(fix.word) }
                words[fix.word] = fix
            }
        }
        return words.values.filter { !ambiguous.contains($0.word) && (text?.contains($0.word) ?? true) }
            .sorted { $0.word < $1.word }
    }

    /// 返回 [0, upToChapter] 范围内已有的章节笔记，按章节顺序。
    public func insights(bookKey: String, upToChapter: Int) -> [PureReadChapterInsight] {
        loadIfNeeded(bookKey)
        return (cache[bookKey] ?? [:]).values
            .filter { $0.chapterIndex <= upToChapter && !$0.summary.isEmpty }
            .sorted { $0.chapterIndex < $1.chapterIndex }
    }

    public func save(_ new: PureReadChapterInsight, bookKey: String) {
        loadIfNeeded(bookKey)
        var insight = new
        let existing = cache[bookKey]?[new.chapterIndex]
        // 阅读笔记（原始正文）与朗读标注（净化后朗读正文）可能各自独立完成且指纹不同，合并时互不覆盖。
        if new.summary.isEmpty {
            let speechFP = new.speechSourceFingerprint ?? new.sourceFingerprint
            if let existing {
                if !existing.summary.isEmpty {
                    insight = existing
                }
                let existingSpeechFP = existing.speechSourceFingerprint ?? existing.sourceFingerprint
                let sameStrategy = existing.speechMode == new.speechMode
                insight.speechAnalyzed = new.speechAnalyzed
                insight.roleDialoguesAnalyzed = new.roleDialoguesAnalyzed
                insight.speechSourceFingerprint = speechFP
                insight.speechMode = new.speechMode
                insight.noiseParagraphs = new.noiseParagraphs
                insight.speechCuts = new.speechCuts
                insight.speechBriefs = new.speechBriefs ?? ((existingSpeechFP == speechFP && sameStrategy) ? existing.speechBriefs : nil)
                insight.speechBriefSpans = new.speechBriefs != nil
                    ? new.speechBriefSpans
                    : ((existingSpeechFP == speechFP && sameStrategy) ? existing.speechBriefSpans : nil)
                insight.typoFixes = new.typoFixes
                insight.dialogues = new.dialogues
                insight.polyphones = new.polyphones
                insight.pauseAfterPhrases = new.pauseAfterPhrases
            } else {
                insight.speechSourceFingerprint = speechFP
            }
        } else if let existing,
                  new.speechAnalyzed != true,
                  existing.speechAnalyzed == true,
                  existing.sourceFingerprint == new.sourceFingerprint || existing.speechSourceFingerprint != nil {
            insight.speechAnalyzed = existing.speechAnalyzed
            insight.roleDialoguesAnalyzed = existing.roleDialoguesAnalyzed
            insight.speechSourceFingerprint = existing.speechSourceFingerprint ?? existing.sourceFingerprint
            insight.speechMode = existing.speechMode
            insight.noiseParagraphs = existing.noiseParagraphs
            insight.speechCuts = existing.speechCuts
            insight.speechBriefs = existing.speechBriefs
            insight.speechBriefSpans = existing.speechBriefSpans
            insight.typoFixes = existing.typoFixes
            insight.dialogues = existing.dialogues
            insight.polyphones = existing.polyphones
            insight.pauseAfterPhrases = existing.pauseAfterPhrases
        }
        cache[bookKey, default: [:]][insight.chapterIndex] = insight
        ensureDir(bookDir(bookKey))
        if let data = try? encoder.encode(insight) {
            try? data.write(to: chapterURL(bookKey, insight.chapterIndex), options: .atomic)
        }
    }

    // MARK: 问书会话

    public func askHistory(bookKey: String) throws -> PureReadAskHistory {
        do {
            var history = try decoder.decode(PureReadAskHistory.self, from: Data(contentsOf: askSessionsURL(bookKey)))
            history.sessions.sort { $0.updatedAt > $1.updatedAt }
            return history
        } catch CocoaError.fileReadNoSuchFile {
            let legacyURL = bookDir(bookKey).appendingPathComponent("ask-history.json")
            let legacy: [PureReadAskTurn]
            do {
                legacy = try decoder.decode([PureReadAskTurn].self, from: Data(contentsOf: legacyURL))
            } catch CocoaError.fileReadNoSuchFile {
                return .init()
            }
            var history = PureReadAskHistory()
            let ordered = legacy.sorted { $0.createdAt < $1.createdAt }
            let questions = ordered.filter { !$0.question.hasPrefix("续读回顾 · ") }
            history.recaps = ordered.filter { $0.question.hasPrefix("续读回顾 · ") }
            if let first = questions.first {
                history.sessions = [.init(title: "之前的对话", createdAt: first.createdAt,
                                          updatedAt: questions.last?.createdAt, turns: questions)]
            }
            try saveAskHistory(history, bookKey: bookKey)
            try? fileManager.removeItem(at: legacyURL)
            return history
        }
    }

    public func createAskSession(_ session: PureReadAskSession, bookKey: String) throws {
        var history = try askHistory(bookKey: bookKey)
        guard !history.sessions.contains(where: { $0.id == session.id }) else { return }
        history.sessions.append(session)
        try saveAskHistory(history, bookKey: bookKey)
    }

    public func appendAskTurn(_ turn: PureReadAskTurn, sessionID: UUID, bookKey: String) throws {
        var history = try askHistory(bookKey: bookKey)
        guard let index = history.sessions.firstIndex(where: { $0.id == sessionID }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        history.sessions[index].append(turn)
        try saveAskHistory(history, bookKey: bookKey)
    }

    public func setWebSearch(_ enabled: Bool, sessionID: UUID, bookKey: String) throws {
        var history = try askHistory(bookKey: bookKey)
        guard let index = history.sessions.firstIndex(where: { $0.id == sessionID }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        history.sessions[index].webSearchEnabled = enabled
        try saveAskHistory(history, bookKey: bookKey)
    }

    public func setPinned(_ pinned: Bool, sessionID: UUID, bookKey: String) throws {
        var history = try askHistory(bookKey: bookKey)
        guard let index = history.sessions.firstIndex(where: { $0.id == sessionID }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        history.sessions[index].isPinned = pinned
        try saveAskHistory(history, bookKey: bookKey)
    }

    public func renameAskSession(id: UUID, title: String, bookKey: String) throws {
        var history = try askHistory(bookKey: bookKey)
        guard let index = history.sessions.firstIndex(where: { $0.id == id }) else { return }
        history.sessions[index].title = title
        history.sessions[index].updatedAt = Date()
        try saveAskHistory(history, bookKey: bookKey)
    }

    public func deleteAskSession(id: UUID, bookKey: String) throws {
        var history = try askHistory(bookKey: bookKey)
        history.sessions.removeAll { $0.id == id }
        try saveAskHistory(history, bookKey: bookKey)
    }

    public func deleteAskTurn(id: UUID, sessionID: UUID, bookKey: String) throws {
        var history = try askHistory(bookKey: bookKey)
        guard let index = history.sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        history.sessions[index].removeTurn(id: id)
        try saveAskHistory(history, bookKey: bookKey)
    }

    public func replaceAskTurn(_ turn: PureReadAskTurn, sessionID: UUID, bookKey: String) throws {
        var history = try askHistory(bookKey: bookKey)
        guard let index = history.sessions.firstIndex(where: { $0.id == sessionID }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        history.sessions[index].replaceTurn(turn)
        try saveAskHistory(history, bookKey: bookKey)
    }

    public func truncateAskTurns(from id: UUID, sessionID: UUID, bookKey: String) throws {
        var history = try askHistory(bookKey: bookKey)
        guard let index = history.sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        history.sessions[index].truncateTurns(from: id)
        try saveAskHistory(history, bookKey: bookKey)
    }

    public func appendRecapTurn(_ turn: PureReadAskTurn, bookKey: String) throws {
        var history = try askHistory(bookKey: bookKey)
        guard !history.recaps.contains(where: { $0.id == turn.id }) else { return }
        history.recaps.append(turn)
        history.recaps.sort { $0.createdAt < $1.createdAt }
        try saveAskHistory(history, bookKey: bookKey)
    }

    public func deleteRecapTurn(id: UUID, bookKey: String) throws {
        var history = try askHistory(bookKey: bookKey)
        history.recaps.removeAll { $0.id == id }
        try saveAskHistory(history, bookKey: bookKey)
    }

    public func clearAskHistory(bookKey: String) throws {
        _ = try askHistory(bookKey: bookKey)
        try saveAskHistory(.init(), bookKey: bookKey)
    }

    private func askSessionsURL(_ bookKey: String) -> URL {
        bookDir(bookKey).appendingPathComponent("ask-sessions.json")
    }

    private func saveAskHistory(_ history: PureReadAskHistory, bookKey: String) throws {
        try fileManager.createDirectory(at: bookDir(bookKey), withIntermediateDirectories: true)
        try encoder.encode(history).write(to: askSessionsURL(bookKey), options: .atomic)
    }

    // MARK: 前瞻章节密度（与章节笔记完全隔离，防剧透）

    public func densityAssessment(bookKey: String, chapterIndex: Int) -> PureReadDensityAssessment? {
        loadDensityIfNeeded(bookKey)
        return densityCache[bookKey]?[chapterIndex]
    }

    public func saveDensityAssessment(_ assessment: PureReadDensityAssessment, bookKey: String) {
        loadDensityIfNeeded(bookKey)
        densityCache[bookKey, default: [:]][assessment.chapterIndex] = assessment
        persistDensityMap(bookKey)
    }

    public func removeDensityAssessment(bookKey: String, chapterIndex: Int) {
        loadDensityIfNeeded(bookKey)
        guard densityCache[bookKey]?.removeValue(forKey: chapterIndex) != nil else { return }
        persistDensityMap(bookKey)
    }

    public func deleteBook(bookKey: String) {
        cache[bookKey] = nil
        loadedBooks.remove(bookKey)
        densityCache[bookKey] = nil
        loadedDensityBooks.remove(bookKey)
        try? fileManager.removeItem(at: bookDir(bookKey))
    }

    public func deleteAll() {
        cache.removeAll()
        loadedBooks.removeAll()
        densityCache.removeAll()
        loadedDensityBooks.removeAll()
        try? fileManager.removeItem(at: rootURL)
    }

    // MARK: 内部

    private struct StoredGenre: Codable {
        var genre: PureReadBookGenre
        var isManual: Bool
    }

    private func loadIfNeeded(_ bookKey: String) {
        guard !loadedBooks.contains(bookKey) else { return }
        loadedBooks.insert(bookKey)
        var map: [Int: PureReadChapterInsight] = [:]
        let dir = bookDir(bookKey)
        let files = (try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix("ch-") {
            guard let data = try? Data(contentsOf: file),
                  let item = try? decoder.decode(PureReadChapterInsight.self, from: data),
                  item.version == PureReadChapterInsight.currentVersion else { continue }
            map[item.chapterIndex] = item
        }
        cache[bookKey] = map
    }

    private func loadDensityIfNeeded(_ bookKey: String) {
        guard !loadedDensityBooks.contains(bookKey) else { return }
        loadedDensityBooks.insert(bookKey)
        guard let data = try? Data(contentsOf: densityLookaheadURL(bookKey)),
              let items = try? decoder.decode([PureReadDensityAssessment].self, from: data) else {
            densityCache[bookKey] = [:]
            return
        }
        var map: [Int: PureReadDensityAssessment] = [:]
        for item in items { map[item.chapterIndex] = item }
        densityCache[bookKey] = map
    }

    private func persistDensityMap(_ bookKey: String) {
        let items = (densityCache[bookKey] ?? [:]).values.sorted { $0.chapterIndex < $1.chapterIndex }
        let url = densityLookaheadURL(bookKey)
        if items.isEmpty {
            try? fileManager.removeItem(at: url)
            return
        }
        ensureDir(bookDir(bookKey))
        if let data = try? encoder.encode(items) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func bookDir(_ bookKey: String) -> URL {
        rootURL.appendingPathComponent(Self.safeName(bookKey), isDirectory: true)
    }

    private func genreURL(_ bookKey: String) -> URL {
        bookDir(bookKey).appendingPathComponent("genre.json")
    }

    private func chapterURL(_ bookKey: String, _ index: Int) -> URL {
        bookDir(bookKey).appendingPathComponent("ch-\(index).json")
    }

    private func densityLookaheadURL(_ bookKey: String) -> URL {
        bookDir(bookKey).appendingPathComponent("density-lookahead.json")
    }

    private func ensureDir(_ url: URL) {
        try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// bookKey 可能是 URL，转为安全的目录名。
    static func safeName(_ key: String) -> String {
        "b-" + PureReadTextFingerprint.of(key)
    }
}
