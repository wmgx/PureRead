import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// 后台全书/已读进度增量 AI 分析调度器（独立 actor，零主线程阻塞，每批落盘 Checkpoint 支持断点续跑）。
public actor PureReadAIJobManager {
    public typealias ChapterTextLoader = @Sendable (_ chapterIndex: Int) async -> (title: String, body: String)?
    public typealias SnapshotListener = @Sendable (PureReadAIAnalysisJobSnapshot) -> Void
    public typealias WikiListener = @Sendable (PureReadBookWiki) -> Void

    private struct JobEntry {
        var snapshot: PureReadAIAnalysisJobSnapshot
        var targetIndices: [Int]
        var maxTargetChapterIndex: Int
        var loader: ChapterTextLoader
        var task: Task<Void, Never>?
        var isPaused: Bool = false
    }

    private let aiService: PureReadAIService
    private var jobs: [String: JobEntry] = [:]
    private var snapshotListeners: [UUID: SnapshotListener] = [:]
    private var wikiListeners: [UUID: WikiListener] = [:]
    private let batchSize = 3

    public init(aiService: PureReadAIService) {
        self.aiService = aiService
    }

    @discardableResult
    public func addSnapshotListener(_ listener: @escaping SnapshotListener) -> UUID {
        let id = UUID()
        snapshotListeners[id] = listener
        return id
    }

    @discardableResult
    public func addWikiListener(_ listener: @escaping WikiListener) -> UUID {
        let id = UUID()
        wikiListeners[id] = listener
        return id
    }

    public func snapshot(for bookUrl: String) -> PureReadAIAnalysisJobSnapshot? {
        jobs[bookUrl]?.snapshot
    }

    /// 启动或断点续跑后台分析任务（默认限定在 `0...upToChapterIndex` 防剧透范围内）。
    @discardableResult
    public func startOrResumeAnalysis(
        bookUrl: String,
        bookTitle: String,
        chapterIndices: [Int],
        loader: @escaping ChapterTextLoader
    ) async -> PureReadAIAnalysisJobSnapshot {
        jobs[bookUrl]?.task?.cancel()

        let existingWiki = await aiService.loadWiki(bookUrl: bookUrl)
        let alreadyDone = Set(existingWiki.analyzedChapterIndices)
        let pending = chapterIndices.filter { !alreadyDone.contains($0) }.sorted()
        let doneCount = chapterIndices.count - pending.count
        let maxTarget = chapterIndices.max() ?? (existingWiki.analyzedChapterIndices.max() ?? 0)
        let needsRecapSynthesis = !existingWiki.digests.isEmpty && (
            existingWiki.overallRecap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || (existingWiki.overallRecapChapterIndex ?? -1) < maxTarget
        )
        let shouldRunWorker = !pending.isEmpty || needsRecapSynthesis

        let initialSnap = PureReadAIAnalysisJobSnapshot(
            bookUrl: bookUrl,
            bookTitle: bookTitle,
            state: shouldRunWorker ? .running : .completed,
            totalTargetChapters: chapterIndices.count,
            completedChapters: doneCount,
            currentBatchTitle: !pending.isEmpty
                ? "正在同步回顾与图鉴…"
                : (needsRecapSynthesis ? "正在汇总已读前情回顾…" : "回顾与图鉴已同步"),
            lastError: nil
        )

        var entry = JobEntry(
            snapshot: initialSnap,
            targetIndices: pending,
            maxTargetChapterIndex: maxTarget,
            loader: loader,
            task: nil,
            isPaused: false
        )
        jobs[bookUrl] = entry
        emitSnapshot(initialSnap)

        if shouldRunWorker {
            let worker: Task<Void, Never> = Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                await self.runJobLoop(bookUrl: bookUrl)
            }
            entry.task = worker
            jobs[bookUrl] = entry
        }
        return initialSnap
    }

    public func pause(bookUrl: String) {
        guard var entry = jobs[bookUrl], entry.snapshot.state == .running else { return }
        entry.isPaused = true
        entry.task?.cancel()
        entry.task = nil
        entry.snapshot.state = .paused
        entry.snapshot.currentBatchTitle = "已暂停（进度已保存，可随时断点继续）"
        jobs[bookUrl] = entry
        emitSnapshot(entry.snapshot)
    }

    public func cancel(bookUrl: String) {
        guard var entry = jobs[bookUrl] else { return }
        entry.task?.cancel()
        entry.task = nil
        entry.snapshot.state = .idle
        jobs[bookUrl] = entry
        emitSnapshot(entry.snapshot)
    }

    // MARK: - 后台 Map-Reduce 循环（零主线程阻塞 + 后台任务保活）

    private func runJobLoop(bookUrl: String) async {
        while !Task.isCancelled {
            guard var entry = jobs[bookUrl], !entry.isPaused else { return }
            guard !entry.targetIndices.isEmpty else {
                // 所有章节提取完毕后，在同一共享管线中同步更新「全部已读」总览回顾，让回顾与图鉴一步到位
                await synthesizeOverallRecapIfNeeded(
                    bookUrl: bookUrl,
                    bookTitle: entry.snapshot.bookTitle,
                    upToChapterIndex: entry.maxTargetChapterIndex
                )
                guard var doneEntry = jobs[bookUrl], !doneEntry.isPaused else { return }
                doneEntry.task = nil
                doneEntry.snapshot.state = .completed
                doneEntry.snapshot.currentBatchTitle = "回顾与图鉴已同步"
                jobs[bookUrl] = doneEntry
                emitSnapshot(doneEntry.snapshot)
                return
            }

            let batch = Array(entry.targetIndices.prefix(batchSize))
            let loader = entry.loader
            let bookTitle = entry.snapshot.bookTitle
            entry.snapshot.currentBatchTitle = "正在分析第 \(batch.first! + 1)~\(batch.last! + 1) 章…"
            jobs[bookUrl] = entry
            emitSnapshot(entry.snapshot)

            // 加载本批章节正文
            var batchChapters: [(index: Int, title: String, excerpt: String)] = []
            for idx in batch {
                if let loaded = await loader(idx) {
                    let trimmed = String(loaded.body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1800))
                    if !trimmed.isEmpty {
                        batchChapters.append((idx, loaded.title, trimmed))
                    }
                }
            }

            if batchChapters.isEmpty {
                guard var failedEntry = jobs[bookUrl] else { return }
                failedEntry.task = nil
                failedEntry.snapshot.state = .failed
                failedEntry.snapshot.lastError = "未能读取第 \(batch.first! + 1)~\(batch.last! + 1) 章正文，请检查缓存或网络后重试"
                jobs[bookUrl] = failedEntry
                emitSnapshot(failedEntry.snapshot)
                return
            }

            #if canImport(UIKit)
            let bgTaskID = await MainActor.run {
                UIApplication.shared.beginBackgroundTask(withName: "PureReadAIAnalysisBatch")
            }
            defer {
                if bgTaskID != .invalid {
                    Task { @MainActor in UIApplication.shared.endBackgroundTask(bgTaskID) }
                }
            }
            #endif

            do {
                let promptUser = Self.buildBatchExtractionPrompt(bookTitle: bookTitle, chapters: batchChapters)
                let rawJSON = try await aiService.sendRawMessages(
                    system: Self.extractionSystemPrompt,
                    user: promptUser,
                    taskKind: "后台全书增量分析",
                    useFastModel: true,
                    feature: .characterCard,
                    isBackground: true
                )
                let parsed = try Self.parseExtractionJSONStrict(rawJSON, chapterIndices: batch)
                await markBatchDone(bookUrl: bookUrl, indices: batch, parsed: parsed)
            } catch is CancellationError {
                return
            } catch {
                guard var failedEntry = jobs[bookUrl] else { return }
                failedEntry.task = nil
                failedEntry.snapshot.state = .failed
                failedEntry.snapshot.lastError = error.localizedDescription
                jobs[bookUrl] = failedEntry
                emitSnapshot(failedEntry.snapshot)
                return
            }
        }
    }

    private func markBatchDone(
        bookUrl: String,
        indices: [Int],
        parsed: BatchExtractionPayload?
    ) async {
        var wiki = await aiService.loadWiki(bookUrl: bookUrl)
        var doneSet = Set(wiki.analyzedChapterIndices)
        indices.forEach { doneSet.insert($0) }
        wiki.analyzedChapterIndices = doneSet.sorted()

        if let parsed {
            wiki = Self.merge(wiki: wiki, with: parsed)
        }
        await aiService.saveWiki(wiki)
        emitWiki(wiki)

        guard var entry = jobs[bookUrl] else { return }
        let batchSet = Set(indices)
        entry.targetIndices.removeAll { batchSet.contains($0) }
        entry.snapshot.completedChapters = min(entry.snapshot.totalTargetChapters, entry.snapshot.completedChapters + indices.count)
        jobs[bookUrl] = entry
        emitSnapshot(entry.snapshot)
    }

    private func synthesizeOverallRecapIfNeeded(
        bookUrl: String,
        bookTitle: String,
        upToChapterIndex: Int
    ) async {
        var wiki = await aiService.loadWiki(bookUrl: bookUrl)
        let scopedDigests = wiki.digests
            .filter { $0.chapterIndex <= upToChapterIndex }
            .sorted { $0.chapterIndex < $1.chapterIndex }
        guard !scopedDigests.isEmpty else { return }
        let maxCovered = scopedDigests.last?.chapterIndex ?? upToChapterIndex
        let alreadyUpToDate = !wiki.overallRecap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (wiki.overallRecapChapterIndex ?? -1) >= maxCovered
        if alreadyUpToDate { return }

        if var entry = jobs[bookUrl] {
            entry.snapshot.currentBatchTitle = "正在汇总全部已读回顾（1~\(maxCovered + 1) 章）…"
            jobs[bookUrl] = entry
            emitSnapshot(entry.snapshot)
        }

        let digestLines = scopedDigests.suffix(120).map { d in
            "第 \(d.chapterIndex + 1) 章《\(d.chapterTitle)》：\(d.summary)"
        }.joined(separator: "\n")
        let charHints = wiki.characters.prefix(12).map { c in
            let role = !c.faction.isEmpty ? c.faction : c.roleTitle
            return role.isEmpty ? c.name : "\(c.name)（\(role)）"
        }.joined(separator: "、")
        let userPrompt = """
        书籍：《\(bookTitle)》
        当前阅读进度：第 1 章 至 第 \(maxCovered + 1) 章（共 \(scopedDigests.count) 章已整理摘要）
        主要出场人物：\(charHints.isEmpty ? "见各章摘要" : charHints)

        分章剧情脉络：
        \(digestLines)

        请基于以上全部已读章节摘要，整理一份清晰流畅的「已读全部回顾」：
        1. 用 1 段话概述截至目前的故事主线；
        2. 按阶段梳理 3~5 个关键剧情转折；
        3. 简述当前局势与待解悬念。
        严禁提及第 \(maxCovered + 1) 章之后的任何情节。
        """

        do {
            let recap = try await aiService.sendRawMessages(
                system: "你是严谨的中文阅读伴读助手，擅长基于已读章节摘要汇总条理清晰、无剧透的全程前情回顾。直接输出正文，不要寒暄。",
                user: userPrompt,
                taskKind: "全书已读回顾汇总",
                useFastModel: false,
                feature: .recap,
                isBackground: true
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !recap.isEmpty else { return }
            wiki = await aiService.loadWiki(bookUrl: bookUrl)
            wiki.overallRecap = recap
            wiki.overallRecapChapterIndex = maxCovered
            wiki.overallRecapUpdatedAt = Date()
            wiki.updatedAt = Date()
            await aiService.saveWiki(wiki)
            emitWiki(wiki)
        } catch {
            if var entry = jobs[bookUrl] {
                entry.snapshot.lastError = "总览回顾汇总失败（章节与图鉴已保存）：\(error.localizedDescription)"
                jobs[bookUrl] = entry
                emitSnapshot(entry.snapshot)
            }
        }
    }

    // MARK: - 结构化抽取与增量合并（支持单元测试）

    public struct BatchExtractionPayload: Sendable {
        public var characters: [PureReadCharacterProfile]
        public var digests: [PureReadChapterDigest]

        public init(characters: [PureReadCharacterProfile], digests: [PureReadChapterDigest]) {
            self.characters = characters
            self.digests = digests
        }
    }

    private static let extractionSystemPrompt = """
    你是严谨的小说结构化信息抽取引擎。请仅基于提供章节内容输出纯 JSON（不要输出 Markdown 代码块或其他说明文字），字段格式如下：
    {
      "digests": [{"chapterIndex": 0, "chapterTitle": "章名", "summary": "40字以内精要"}],
      "characters": [
        {
          "name": "人物正名",
          "aliases": ["别名"],
          "roleTitle": "身份头衔(8字内)",
          "faction": "阵营/势力",
          "summary": "60字以内当前状态简介",
          "chapterIndices": [0],
          "relations": [{"targetName": "关联人物名", "label": "关系(如父子/君臣/宿敌)"}]
        }
      ]
    }
    """

    private static func buildBatchExtractionPrompt(
        bookTitle: String,
        chapters: [(index: Int, title: String, excerpt: String)]
    ) -> String {
        let body = chapters.map { ch in
            "### [chapterIndex=\(ch.index)] \(ch.title)\n\(ch.excerpt)"
        }.joined(separator: "\n\n")
        return "书籍：《\(bookTitle)》\n请提取以下章节的核心摘要与出场主要人物（最多 8 位重要人物）：\n\n\(body)"
    }

    public nonisolated static func parseExtractionJSONStrict(_ raw: String, chapterIndices: [Int]) throws -> BatchExtractionPayload {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PureReadAIError.invalidResponse
        }
        let hasDigestsKey = obj["digests"] is [[String: Any]]
        let hasCharsKey = obj["characters"] is [[String: Any]]
        guard hasDigestsKey || hasCharsKey else {
            throw PureReadAIError.invalidResponse
        }
        return parseExtractionJSON(raw, chapterIndices: chapterIndices)
    }

    public nonisolated static func parseExtractionJSON(_ raw: String, chapterIndices: [Int]) -> BatchExtractionPayload {
        // 兼容模型偶尔包裹 ```json ... ``` 的情况
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}") {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return BatchExtractionPayload(characters: [], digests: [])
        }

        let defaultChapter = chapterIndices.first ?? 0
        let rawDigests = obj["digests"] as? [[String: Any]] ?? []
        let digests: [PureReadChapterDigest] = rawDigests.compactMap { item in
            guard let summary = item["summary"] as? String, !summary.isEmpty else { return nil }
            let idx = (item["chapterIndex"] as? Int) ?? defaultChapter
            let title = (item["chapterTitle"] as? String) ?? "第 \(idx + 1) 章"
            return PureReadChapterDigest(chapterIndex: idx, chapterTitle: title, summary: summary)
        }

        let rawChars = obj["characters"] as? [[String: Any]] ?? []
        let characters: [PureReadCharacterProfile] = rawChars.compactMap { item in
            guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            let aliases = item["aliases"] as? [String] ?? []
            let roleTitle = (item["roleTitle"] as? String) ?? ""
            let faction = (item["faction"] as? String) ?? ""
            let summary = (item["summary"] as? String) ?? ""
            let chapters = (item["chapterIndices"] as? [Int]) ?? [defaultChapter]
            let rawRels = item["relations"] as? [[String: Any]] ?? []
            let rels = rawRels.compactMap { r -> PureReadCharacterRelation? in
                guard let target = r["targetName"] as? String, !target.isEmpty,
                      let label = r["label"] as? String, !label.isEmpty else { return nil }
                return PureReadCharacterRelation(targetName: target, label: label)
            }
            return PureReadCharacterProfile(
                name: name,
                aliases: aliases,
                roleTitle: roleTitle,
                faction: faction,
                summary: summary,
                firstSeenChapterIndex: chapters.min() ?? defaultChapter,
                appearanceChapterIndices: Array(Set(chapters)).sorted(),
                relations: rels
            )
        }
        return BatchExtractionPayload(characters: characters, digests: digests)
    }

    public nonisolated static func merge(wiki: PureReadBookWiki, with batch: BatchExtractionPayload) -> PureReadBookWiki {
        var result = wiki

        // 合并章节精要
        var digestMap = Dictionary(uniqueKeysWithValues: result.digests.map { ($0.chapterIndex, $0) })
        for d in batch.digests { digestMap[d.chapterIndex] = d }
        result.digests = digestMap.values.sorted { $0.chapterIndex < $1.chapterIndex }

        // 合并人物档案（按名字去重，累加出场章节，按关联对象去重关系边避免同一人堆叠近似标签）
        var charMap = Dictionary(uniqueKeysWithValues: result.characters.map { ($0.name, $0) })
        for incoming in batch.characters {
            if var existing = charMap[incoming.name] {
                existing.aliases = Array(Set(existing.aliases + incoming.aliases)).sorted()
                if !incoming.roleTitle.isEmpty { existing.roleTitle = incoming.roleTitle }
                if !incoming.faction.isEmpty { existing.faction = incoming.faction }
                if !incoming.summary.isEmpty { existing.summary = incoming.summary }
                existing.firstSeenChapterIndex = min(existing.firstSeenChapterIndex, incoming.firstSeenChapterIndex)
                existing.appearanceChapterIndices = Array(Set(existing.appearanceChapterIndices + incoming.appearanceChapterIndices)).sorted()
                var relByTarget: [String: PureReadCharacterRelation] = [:]
                for rel in existing.relations {
                    let target = rel.targetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let label = rel.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !target.isEmpty, !label.isEmpty, target != existing.name else { continue }
                    relByTarget[target] = PureReadCharacterRelation(targetName: target, label: label)
                }
                for rel in incoming.relations {
                    let target = rel.targetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let label = rel.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !target.isEmpty, !label.isEmpty, target != existing.name else { continue }
                    relByTarget[target] = PureReadCharacterRelation(targetName: target, label: label)
                }
                existing.relations = relByTarget.values.sorted { $0.targetName < $1.targetName }
                charMap[incoming.name] = existing
            } else {
                var fresh = incoming
                fresh.relations = fresh.deduplicatedRelations
                charMap[incoming.name] = fresh
            }
        }
        result.characters = charMap.values.sorted { lhs, rhs in
            if lhs.appearanceChapterIndices.count != rhs.appearanceChapterIndices.count {
                return lhs.appearanceChapterIndices.count > rhs.appearanceChapterIndices.count
            }
            return lhs.firstSeenChapterIndex < rhs.firstSeenChapterIndex
        }
        return result
    }

    private func emitSnapshot(_ snap: PureReadAIAnalysisJobSnapshot) {
        for listener in snapshotListeners.values { listener(snap) }
    }

    private func emitWiki(_ wiki: PureReadBookWiki) {
        for listener in wikiListeners.values { listener(wiki) }
    }
}
