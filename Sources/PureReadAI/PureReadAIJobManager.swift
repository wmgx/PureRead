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
        public var lore: [PureReadWorldLoreCard]
        public var foreshadowings: [PureReadForeshadowingThread]

        public init(
            characters: [PureReadCharacterProfile],
            digests: [PureReadChapterDigest],
            lore: [PureReadWorldLoreCard] = [],
            foreshadowings: [PureReadForeshadowingThread] = []
        ) {
            self.characters = characters
            self.digests = digests
            self.lore = lore
            self.foreshadowings = foreshadowings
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
          "roleTier": "主角|核心|配角|龙套",
          "personality": "性格特征(15字内)",
          "summary": "60字以内当前状态简介",
          "chapterIndices": [0],
          "relations": [{"targetName": "关联人物名", "label": "关系(如父子/君臣/宿敌)"}]
        }
      ],
      "lore": [
        {
          "name": "势力/地点/体系/器物/设定词条名",
          "aliases": ["别称"],
          "category": "势力|地点|体系|器物|设定",
          "summary": "50字以内设定释义",
          "chapterIndices": [0]
        }
      ],
      "foreshadowings": [
        {
          "title": "伏笔悬念短标题",
          "summary": "伏笔要点",
          "plantedChapterIndex": 0,
          "resolvedChapterIndex": null,
          "isResolved": false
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
        return "书籍：《\(bookTitle)》\n请提取以下章节的核心摘要、出场主要人物（最多 8 位重要人物），以及值得收录的世界观设定词条与伏笔线索：\n\n\(body)"
    }

    private nonisolated static func extractJSONObjectDictionary(from raw: String) -> [String: Any]? {
        let stripped = PureReadAIStreamingFormatter.stripMarkdownCodeFences(
            PureReadAIStreamingFormatter.splitReasoning(raw).content
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }
        let candidate = PureReadAIStreamingFormatter.extractBalancedJSONObject(from: stripped) ?? stripped
        guard let data = candidate.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    public nonisolated static func parseExtractionJSONStrict(_ raw: String, chapterIndices: [Int]) throws -> BatchExtractionPayload {
        guard let obj = extractJSONObjectDictionary(from: raw) else {
            throw PureReadAIError.invalidResponse
        }
        let hasDigestsKey = obj["digests"] is [[String: Any]]
        let hasCharsKey = obj["characters"] is [[String: Any]]
        let hasLoreKey = (obj["lore"] is [[String: Any]]) || (obj["worldLore"] is [[String: Any]])
        let hasForeshadowKey = (obj["foreshadowings"] is [[String: Any]]) || (obj["foreshadowing"] is [[String: Any]])
        guard hasDigestsKey || hasCharsKey || hasLoreKey || hasForeshadowKey else {
            throw PureReadAIError.invalidResponse
        }
        return parseExtractionJSON(raw, chapterIndices: chapterIndices)
    }

    public nonisolated static func parseExtractionJSON(_ raw: String, chapterIndices: [Int]) -> BatchExtractionPayload {
        guard let obj = extractJSONObjectDictionary(from: raw) else {
            return BatchExtractionPayload(characters: [], digests: [])
        }

        let defaultChapter = chapterIndices.first ?? 0
        let rawDigests = obj["digests"] as? [[String: Any]] ?? []
        let digests: [PureReadChapterDigest] = rawDigests.compactMap { item in
            guard let summary = (item["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !summary.isEmpty else { return nil }
            let idx = (item["chapterIndex"] as? Int) ?? defaultChapter
            let title = (item["chapterTitle"] as? String) ?? "第 \(idx + 1) 章"
            return PureReadChapterDigest(chapterIndex: idx, chapterTitle: title, summary: summary)
        }

        let rawChars = obj["characters"] as? [[String: Any]] ?? []
        let characters: [PureReadCharacterProfile] = rawChars.compactMap { item in
            guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            let aliases = (item["aliases"] as? [String] ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != name }
            let roleTitle = ((item["roleTitle"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let faction = ((item["faction"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let roleTier = ((item["roleTier"] as? String) ?? (item["tier"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let personality = ((item["personality"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = ((item["summary"] as? String) ?? (item["bio"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let chapters = (item["chapterIndices"] as? [Int]) ?? [defaultChapter]
            let sortedChapters = Array(Set(chapters)).sorted()
            let firstSeen = (item["firstSeenChapterIndex"] as? Int) ?? sortedChapters.first ?? defaultChapter
            let lastUpdated = (item["lastUpdatedChapterIndex"] as? Int) ?? sortedChapters.last ?? firstSeen
            let rawRels = (item["relations"] as? [[String: Any]]) ?? (item["relationships"] as? [[String: Any]]) ?? []
            let rels = rawRels.compactMap { r -> PureReadCharacterRelation? in
                guard let target = (r["targetName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !target.isEmpty,
                      let label = ((r["label"] as? String) ?? (r["relation"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !label.isEmpty else { return nil }
                return PureReadCharacterRelation(targetName: target, label: label)
            }
            return PureReadCharacterProfile(
                name: name,
                aliases: aliases,
                roleTitle: roleTitle,
                faction: faction,
                roleTier: roleTier,
                personality: personality,
                summary: summary,
                firstSeenChapterIndex: firstSeen,
                lastUpdatedChapterIndex: max(firstSeen, lastUpdated),
                appearanceChapterIndices: sortedChapters,
                relations: rels
            )
        }

        let rawLore = (obj["lore"] as? [[String: Any]]) ?? (obj["worldLore"] as? [[String: Any]]) ?? []
        let lore: [PureReadWorldLoreCard] = rawLore.compactMap { item in
            guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            let aliases = (item["aliases"] as? [String] ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0 != name }
            let category = PureReadWorldLoreCategory.normalize((item["category"] as? String) ?? (item["type"] as? String))
            let summary = ((item["summary"] as? String) ?? (item["description"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let chapters = (item["chapterIndices"] as? [Int]) ?? [defaultChapter]
            let sortedChapters = Array(Set(chapters)).sorted()
            let firstSeen = (item["firstSeenChapterIndex"] as? Int) ?? sortedChapters.first ?? defaultChapter
            let lastUpdated = (item["lastUpdatedChapterIndex"] as? Int) ?? sortedChapters.last ?? firstSeen
            return PureReadWorldLoreCard(
                name: name,
                aliases: aliases,
                category: category,
                summary: summary,
                firstSeenChapterIndex: firstSeen,
                lastUpdatedChapterIndex: max(firstSeen, lastUpdated),
                appearanceChapterIndices: sortedChapters
            )
        }

        let rawForeshadowings = (obj["foreshadowings"] as? [[String: Any]])
            ?? (obj["foreshadowing"] as? [[String: Any]])
            ?? (obj["threads"] as? [[String: Any]])
            ?? []
        let foreshadowings: [PureReadForeshadowingThread] = rawForeshadowings.compactMap { item in
            guard let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else { return nil }
            let summary = ((item["summary"] as? String) ?? (item["detail"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let planted = (item["plantedChapterIndex"] as? Int)
                ?? (item["introducedChapterIndex"] as? Int)
                ?? defaultChapter
            let resolvedChapter = item["resolvedChapterIndex"] as? Int
            let isResolved: Bool
            if let boolVal = item["isResolved"] as? Bool {
                isResolved = boolVal
            } else if let statusStr = (item["status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                isResolved = ["resolved", "closed", "已回收", "已解"].contains(statusStr)
            } else {
                isResolved = resolvedChapter != nil
            }
            return PureReadForeshadowingThread(
                title: title,
                summary: summary,
                plantedChapterIndex: planted,
                resolvedChapterIndex: isResolved ? resolvedChapter : nil,
                isResolved: isResolved
            )
        }

        return BatchExtractionPayload(
            characters: characters,
            digests: digests,
            lore: lore,
            foreshadowings: foreshadowings
        )
    }

    private nonisolated static func isGenericSummaryStub(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let genericPhrases = ["暂无", "未知", "无", "路人", "配角", "龙套", "出场人物", "普通人物", "一般人物"]
        if genericPhrases.contains(trimmed) { return true }
        return trimmed.count <= 8 && (trimmed.contains("配角") || trimmed.contains("路人") || trimmed.contains("龙套"))
    }

    public nonisolated static func merge(wiki: PureReadBookWiki, with batch: BatchExtractionPayload) -> PureReadBookWiki {
        var result = wiki

        // 1. 合并章节精要
        var digestMap = Dictionary(uniqueKeysWithValues: result.digests.map { ($0.chapterIndex, $0) })
        for d in batch.digests { digestMap[d.chapterIndex] = d }
        result.digests = digestMap.values.sorted { $0.chapterIndex < $1.chapterIndex }

        // 2. 合并人物档案（支持姓名或别名重叠自动归并，防止小模型用极短泛泛描述覆盖丰富小传）
        var mergedCharacters = result.characters
        for incoming in batch.characters {
            let incomingName = incoming.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !incomingName.isEmpty else { continue }
            let incomingAliases = Set(
                incoming.aliases
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
            let specificIncomingAliases = incomingAliases.filter {
                !PureReadEntityMentionMatcher.genericExcludedTerms.contains($0)
            }
            let incomingNameIsSpecific = !PureReadEntityMentionMatcher.genericExcludedTerms.contains(incomingName)

            let matchIdx = mergedCharacters.firstIndex { existing in
                let existingName = existing.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let specificExistingAliases = Set(
                    existing.aliases
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty && !PureReadEntityMentionMatcher.genericExcludedTerms.contains($0) }
                )
                let existingNameIsSpecific = !PureReadEntityMentionMatcher.genericExcludedTerms.contains(existingName)
                return existingName == incomingName
                    || (incomingNameIsSpecific && specificExistingAliases.contains(incomingName))
                    || (existingNameIsSpecific && specificIncomingAliases.contains(existingName))
                    || (!specificIncomingAliases.isEmpty && !specificIncomingAliases.isDisjoint(with: specificExistingAliases))
            }

            if let idx = matchIdx {
                var existing = mergedCharacters[idx]
                let canonicalName = existing.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let allAliases = Set(
                    (existing.aliases + incoming.aliases + [incomingName])
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty && $0 != canonicalName }
                )
                existing.aliases = allAliases.sorted()
                if !incoming.roleTitle.isEmpty { existing.roleTitle = incoming.roleTitle }
                if !incoming.faction.isEmpty { existing.faction = incoming.faction }
                existing.roleTier = PureReadCharacterProfile.pickRicherRoleTier(existing.roleTier, incoming.roleTier)
                if !incoming.personality.isEmpty && (existing.personality.isEmpty || incoming.personality.count >= existing.personality.count) {
                    existing.personality = incoming.personality
                }

                // 简介退化保护：已有丰富小传（>= 24 字）时，禁止被极短/泛泛描述覆盖。
                let incomingSummary = incoming.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                if !incomingSummary.isEmpty {
                    let existingSummary = existing.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isMuchShorterDegradation = existingSummary.count >= 24
                        && incomingSummary.count < 20
                        && incomingSummary.count < existingSummary.count / 2
                    let isGenericOverwrite = existingSummary.count >= 16 && isGenericSummaryStub(incomingSummary)
                    if !isMuchShorterDegradation && !isGenericOverwrite {
                        existing.summary = incomingSummary
                    }
                }

                existing.firstSeenChapterIndex = min(existing.firstSeenChapterIndex, incoming.firstSeenChapterIndex)
                existing.appearanceChapterIndices = Array(Set(existing.appearanceChapterIndices + incoming.appearanceChapterIndices)).sorted()
                existing.lastUpdatedChapterIndex = max(
                    existing.lastUpdatedChapterIndex,
                    max(incoming.lastUpdatedChapterIndex, existing.appearanceChapterIndices.max() ?? existing.firstSeenChapterIndex)
                )

                var relByTarget: [String: PureReadCharacterRelation] = [:]
                for rel in existing.relations {
                    let target = rel.targetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let label = rel.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !target.isEmpty, !label.isEmpty, target != canonicalName, target != incomingName else { continue }
                    relByTarget[target] = PureReadCharacterRelation(targetName: target, label: label)
                }
                for rel in incoming.relations {
                    let target = rel.targetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let label = rel.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !target.isEmpty, !label.isEmpty, target != canonicalName, target != incomingName else { continue }
                    relByTarget[target] = PureReadCharacterRelation(targetName: target, label: label)
                }
                existing.relations = relByTarget.values.sorted { $0.targetName < $1.targetName }
                mergedCharacters[idx] = existing
            } else {
                var fresh = incoming
                fresh.name = incomingName
                fresh.aliases = Array(incomingAliases.subtracting([incomingName])).sorted()
                fresh.relations = fresh.deduplicatedRelations
                mergedCharacters.append(fresh)
            }
        }
        result.characters = mergedCharacters.sorted { lhs, rhs in
            if lhs.appearanceChapterIndices.count != rhs.appearanceChapterIndices.count {
                return lhs.appearanceChapterIndices.count > rhs.appearanceChapterIndices.count
            }
            return lhs.firstSeenChapterIndex < rhs.firstSeenChapterIndex
        }
        result.normalizeAllCharacterRelations()

        // 3. 合并世界观设定词条
        for card in batch.lore {
            result.upsertLore(card)
        }

        // 4. 合并伏笔线索
        var mergedForeshadowings = result.foreshadowings
        for incoming in batch.foreshadowings {
            let cleanTitle = incoming.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { continue }
            if let idx = mergedForeshadowings.firstIndex(where: { existing in
                let existingTitle = existing.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if existingTitle == cleanTitle { return true }
                guard min(existingTitle.count, cleanTitle.count) >= 3 else { return false }
                return existingTitle.contains(cleanTitle) || cleanTitle.contains(existingTitle)
            }) {
                var existing = mergedForeshadowings[idx]
                existing.plantedChapterIndex = min(existing.plantedChapterIndex, incoming.plantedChapterIndex)
                let newSummary = incoming.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                if !newSummary.isEmpty && (existing.summary.isEmpty || newSummary.count >= existing.summary.count) {
                    existing.summary = newSummary
                }
                if incoming.isResolved {
                    existing.isResolved = true
                    if let resolved = incoming.resolvedChapterIndex {
                        existing.resolvedChapterIndex = existing.resolvedChapterIndex.map { min($0, resolved) } ?? resolved
                    }
                }
                mergedForeshadowings[idx] = existing
            } else {
                mergedForeshadowings.append(incoming)
            }
        }
        result.foreshadowings = mergedForeshadowings.sorted { lhs, rhs in
            if lhs.isResolved != rhs.isResolved { return !lhs.isResolved }
            if lhs.plantedChapterIndex != rhs.plantedChapterIndex {
                return lhs.plantedChapterIndex < rhs.plantedChapterIndex
            }
            return lhs.title < rhs.title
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
