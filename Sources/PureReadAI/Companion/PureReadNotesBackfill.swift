import Foundation

/// 手动补齐已读章节笔记前的估算，供用户确认用量。
public struct PureReadNotesPlan: Equatable, Sendable {
    public let chapters: [Int]
    /// 正文不在本机、无法整理的章数。
    public let unavailable: Int
    public let estimatedTokens: Int
}

public struct PureReadNotesBackfill: Equatable, Sendable {
    let id: UUID
    public let total: Int
    public internal(set) var done = 0
    public internal(set) var failed = 0
    public internal(set) var isRunning = true
    /// 连续失败而自动停止的原因。
    public internal(set) var stopReason: String?
}

/// 补齐由引擎持有，关闭面板后继续；每章完成即保存，暂停后再开始只处理剩余章节。
extension PureReadCompanionEngine {
    static let backfillConcurrency = 3
    static let backfillFailureLimit = 3

    /// 当前位置之前、已读但没有笔记的章节。
    public func chaptersMissingNotes(
        bookKey: String, source: PureReadChapterSource, anchor: PureReadReadingAnchor
    ) async -> [Int] {
        let existing = Set(await store.insights(bookKey: bookKey, upToChapter: anchor.chapterIndex).map(\.chapterIndex))
        return (0..<anchor.chapterIndex).filter { source.isRead($0, at: anchor) && !existing.contains($0) }
    }

    public func planNotesBackfill(
        bookKey: String, source: PureReadChapterSource, anchor: PureReadReadingAnchor
    ) async -> PureReadNotesPlan {
        let missing = await chaptersMissingNotes(bookKey: bookKey, source: source, anchor: anchor)
        var chapters: [Int] = []
        var characters = 0
        for index in missing {
            if Task.isCancelled { break }
            guard let text = await source.loadText(index), !text.isEmpty else { continue }
            chapters.append(index)
            characters += min(text.count, PureReadChapterPreprocessor.maxChapterChars)
        }
        // 有实际记录时按平均用量估算，否则按一字一 Token 加提示词和输出粗估。
        let records = await service.loadUsageRecords().filter { $0.taskKind == Self.notesTaskKind && $0.succeeded }
        let tokens = records.count >= 3
            ? records.map(\.totalTokens).reduce(0, +) / records.count * chapters.count
            : characters + chapters.count * 1_800
        return .init(chapters: chapters, unavailable: missing.count - chapters.count, estimatedTokens: tokens)
    }

    public func notesBackfill(bookKey: String) -> PureReadNotesBackfill? { backfills[bookKey] }

    public func startNotesBackfill(bookKey: String, source: PureReadChapterSource, chapters: [Int]) {
        guard !chapters.isEmpty, backfills[bookKey]?.isRunning != true else { return }
        let job = PureReadNotesBackfill(id: UUID(), total: chapters.count)
        backfills[bookKey] = job
        backfillTasks[bookKey] = Task(priority: .utility) {
            await self.runNotesBackfill(job.id, bookKey: bookKey, source: source, chapters: chapters)
        }
    }

    public func pauseNotesBackfill(bookKey: String) {
        backfillTasks.removeValue(forKey: bookKey)?.cancel()
        backfills[bookKey]?.isRunning = false
    }

    public func pauseAllNotesBackfills() {
        for key in Array(backfillTasks.keys) { pauseNotesBackfill(bookKey: key) }
    }

    private func runNotesBackfill(_ id: UUID, bookKey: String, source: PureReadChapterSource, chapters: [Int]) async {
        // 从前往后整理，后面的章节能沿用前面已确定的人物名。
        var remaining = chapters.makeIterator()
        var consecutiveFailures = 0
        await withTaskGroup(of: Bool.self) { group in
            func addNext() {
                guard let index = remaining.next() else { return }
                group.addTask {
                    _ = await self.preprocess(bookKey: bookKey, source: source, chapters: [index])
                    return await self.store.insight(bookKey: bookKey, chapterIndex: index) != nil
                }
            }
            for _ in 0..<Self.backfillConcurrency { addNext() }
            for await succeeded in group {
                // 已暂停，或同一本书又开始了新任务。
                guard !Task.isCancelled, backfills[bookKey]?.id == id else { group.cancelAll(); return }
                if succeeded {
                    backfills[bookKey]?.done += 1
                    consecutiveFailures = 0
                } else {
                    backfills[bookKey]?.failed += 1
                    consecutiveFailures += 1
                }
                if consecutiveFailures >= Self.backfillFailureLimit {
                    backfills[bookKey]?.stopReason = lastNotesError[bookKey] ?? "连续多章整理失败"
                    group.cancelAll()
                    break
                }
                addNext()
            }
        }
        guard backfills[bookKey]?.id == id else { return }
        backfills[bookKey]?.isRunning = false
        backfillTasks[bookKey] = nil
    }
}
