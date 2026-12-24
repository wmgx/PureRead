import Foundation
import PureReadAI
import PureReadFoundation
import PureReadModels
import PureReadTTS

/// 听书 × AI 伴读联动：
/// - AI 朗读优化：按朗读标注逐片段跳过噪声、修正错字、多音字同音替换、句后停顿与情绪韵律近似；
///   只替换"送给合成引擎的文本"，显示文本（originalSegmentTexts）与进度分数（segmentChapterFractions）保持不变，跟读高亮不受影响。
/// - 听书确认进度：记录用户交互与停止原因，供"可能睡着了"补救提示使用。
extension PureReadAudioPlaybackController {
    static let aiOptimizationDefaultsKey = "pureread.tts.aiOptimize"

    /// 「AI 朗读优化」开关，默认开启。
    static var isAIOptimizationEnabled: Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: aiOptimizationDefaultsKey) == nil || defaults.bool(forKey: aiOptimizationDefaultsKey)
    }

    // MARK: - AI 朗读优化

    /// 新章节装载后记录基础文本，先应用内存中的朗读标注，再异步读取或生成标注。
    func prepareAIPlansForNewChapter(_ entries: [SpeakableSegmentEntry]) {
        speechEntries = entries
        aiPlans = [:]
        loadAIPlans()
    }

    /// 切换 AI 朗读优化或点击重新分析时，当前章与下一章的预取音频一起失效。
    func refreshAIPlans(forceRefresh: Bool = false) {
        loadAIPlans(forceRefresh: forceRefresh)
        refreshSpeechAudio()
    }

    private func loadAIPlans(forceRefresh: Bool = false) {
        insightLoadTask?.cancel()
        insightLoadTask = nil
        isLoadingSpeechMarks = false
        speechMarksError = nil
        guard !segments.isEmpty else { return }
        let useAI = Self.isAIOptimizationEnabled && activeBook?.isPrivate != true
        PureReadDiagnostics.shared.record(
            .info,
            category: "AI-Speech",
            message: "第\((currentChapterIndex ?? -1) + 1)章装载精听（level=\(speechLevel.rawValue)，aggr=\(speechAggressiveness.rawValue)，aiOn=\(Self.isAIOptimizationEnabled)，private=\(activeBook?.isPrivate == true)，force=\(forceRefresh)）"
        )
        let cached = (useAI && !forceRefresh) ? currentInsightCacheKey.flatMap { insightCache[$0] } : nil
        applyAIInsight(cached)
        if useAI { loadInsightsForCurrentChapter(forceRefresh: forceRefresh) }
    }

    /// 片段读完后的停顿：开启 AI 优化时使用整形结果，否则沿用用户的段落停顿设置。
    func pauseAfterSegment(_ index: Int) -> TimeInterval {
        if Self.isAIOptimizationEnabled, let plan = aiPlans[index] { return plan.pauseAfter }
        return SpeechPacingSettings.current.paragraphPause
    }

    /// 情绪近似后的语速（Edge/HTTP 引擎只能逐段调语速；音调仅系统语音生效）。
    func effectiveSpeechRate(for index: Int) -> Double {
        effectiveSpeechRate(plan: aiPlans[index])
    }

    func effectiveSpeechRate(plan: PureReadSpeechPlan?) -> Double {
        guard Self.isAIOptimizationEnabled, let plan, plan.rateDelta != 0 else { return speechRate }
        return speechRate * (1 + Double(plan.rateDelta) / 100)
    }

    func pitchMultiplier(for index: Int) -> Float? {
        guard Self.isAIOptimizationEnabled, let plan = aiPlans[index], plan.pitchDelta != 0 else { return nil }
        return Float(1 + Double(plan.pitchDelta) / 100)
    }

    private var currentInsightCacheKey: String? {
        guard let book = activeBook, let chapter = currentChapterIndex else { return nil }
        return Self.insightKey(book: book, chapter: chapter)
    }

    private static func insightKey(book: PureReadBook, chapter: Int) -> String {
        "\(PureReadAppContainer.companionBookKey(for: book))#\(chapter)"
    }

    func upcomingInsight(book: PureReadBook, chapter: Int) -> PureReadChapterInsight? {
        guard Self.isAIOptimizationEnabled, !book.isPrivate else { return nil }
        return insightCache[Self.insightKey(book: book, chapter: chapter)]
    }

    struct SpeechBrief {
        let first: Int
        let text: String
        let original: String
        let paragraphRange: ClosedRange<Int>
    }

    /// 长段或多段合并简述可能对应多个 TTS 片段。简述只读一次，保留全部原片段和定位信息供切档和回看。
    func briefSegments(
        entries: [SpeakableSegmentEntry], body: String, insight: PureReadChapterInsight?, cuts: [Int: PureReadSpeechLevel]
    ) -> [Int: SpeechBrief] {
        guard speechLevel == .brief, let briefs = insight?.speechBriefs, !briefs.isEmpty else { return [:] }
        let paragraphs = PureReadSpeechPlanner.paragraphs(in: body)
        var covering: [Int: (start: Int, range: ClosedRange<Int>, text: String, original: String)] = [:]
        for (start, text) in briefs.sorted(by: { $0.key < $1.key }) {
            let span = insight?.briefSpan(at: start) ?? 1
            let end = start + span - 1
            guard paragraphs.indices.contains(start), paragraphs.indices.contains(end) else { continue }
            let range = start...end
            guard !range.contains(where: { cuts[$0] != nil || covering[$0] != nil }) else { continue }
            let original = paragraphs[range].joined(separator: "\n")
            for p in range {
                covering[p] = (start, range, text, original)
            }
        }
        var result: [Int: SpeechBrief] = [:]
        var firstSegmentByStart: [Int: Int] = [:]
        for (index, entry) in entries.enumerated() {
            let p = entry.paragraphIndex
            guard let info = covering[p] else { continue }
            let firstIdx: Int
            if let existing = firstSegmentByStart[info.start] {
                firstIdx = existing
            } else {
                firstSegmentByStart[info.start] = index
                firstIdx = index
            }
            result[index] = SpeechBrief(
                first: firstIdx,
                text: info.text,
                original: info.original,
                paragraphRange: info.range
            )
        }
        return result
    }

    static func speechPlan(for entry: SpeakableSegmentEntry, insight: PureReadChapterInsight?, brief: SpeechBrief?) -> PureReadSpeechPlan? {
        PureReadSpeechPlanner.plan(
            spoken: brief?.text ?? entry.segment.text, display: brief?.text ?? entry.displayText,
            isParagraphEnd: brief != nil || entry.isParagraphEnd,
            insight: insight, skipClutter: false
        )
    }

    /// 先按完整原文决定略读范围，再逐片段纠音。切档和回听共用相同的标注。
    private func applyAIInsight(_ insight: PureReadChapterInsight?) {
        let marks = insight.flatMap { $0.matchesSpeechSource(activeChapterBody) ? $0 : nil }
        hasSpeechMarks = marks?.hasSpeechPlans(for: speechLevel, aggressiveness: speechAggressiveness) == true
        speechCuts = PureReadSpeechPlanner.skipLevels(in: activeChapterBody, insight: marks)
        var briefs = briefSegments(entries: speechEntries, body: activeChapterBody, insight: marks, cuts: speechCuts)
        if isPlaying, !aiPlans.isEmpty, speakingBrief == nil, let current = briefs[currentSegmentIndex] {
            // 朗读原段时标注才到达，保留这一整段，避免直接略掉还没读的后半段。
            briefs = briefs.filter { $0.value.first != current.first }
        }
        speechBriefs = briefs
        var next = segments
        var changed = false
        for (index, entry) in speechEntries.enumerated() {
            guard let plan = Self.speechPlan(for: entry, insight: marks, brief: speechBriefs[index]) else { continue }
            let oldPlan = aiPlans[index]
            aiPlans[index] = plan
            let old = segments[index]
            if old.text != plan.text || oldPlan?.rateDelta != plan.rateDelta {
                if !(isSynthesizing && index == currentSegmentIndex) {
                    invalidatePrefetch(at: index)
                }
            }
            if old.text != plan.text {
                next[index] = PureReadDialogueSegment(
                    id: old.id, text: plan.text, isDialogue: old.isDialogue, inferredSpeaker: old.inferredSpeaker
                )
                changed = true
            }
        }
        if changed { segments = next }
    }

    /// 先处理当前章的朗读标注，再准备连播的下一章。
    private func loadInsightsForCurrentChapter(forceRefresh: Bool = false) {
        guard let engine = companionEngine, let book = activeBook, !book.isPrivate, let chapter = currentChapterIndex else { return }
        let bookKey = PureReadAppContainer.companionBookKey(for: book)
        let preprocess = companionPreprocess
        let body = activeChapterBody
        let level = speechLevel
        let aggressiveness = speechAggressiveness
        insightLoadTask = Task { [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.insightLoadTask = nil
                    if self?.currentChapterIndex == chapter {
                        self?.isLoadingSpeechMarks = false
                    }
                }
            }
            let store = await engine.store
            let next = chapter + 1
            let nextKey = Self.insightKey(book: book, chapter: next)
            let cachedNext = await store.speechInsight(bookKey: bookKey, chapterIndex: next)
            guard !Task.isCancelled else { return }
            if let cachedNext { self?.insightCache[nextKey] = cachedNext }
            var current = forceRefresh ? nil : await store.speechInsight(bookKey: bookKey, chapterIndex: chapter)
            var currentError: String? = nil
            if let preprocess, !Task.isCancelled,
               forceRefresh || current?.hasSpeechPlans(for: level, aggressiveness: aggressiveness) != true || current?.matchesSpeechSource(body) != true {
                self?.isLoadingSpeechMarks = true
                self?.speechMarksError = nil
                currentError = await preprocess(book, chapter, forceRefresh)
                current = await store.speechInsight(bookKey: bookKey, chapterIndex: chapter)
            }
            guard let self, !Task.isCancelled, self.currentChapterIndex == chapter,
                  self.activeBook?.bookUrl == book.bookUrl, Self.isAIOptimizationEnabled else { return }
            self.isLoadingSpeechMarks = false
            if let current, current.matchesSpeechSource(body) && current.hasSpeechPlans(for: level, aggressiveness: aggressiveness) {
                self.speechMarksError = nil
                self.insightCache[Self.insightKey(book: book, chapter: chapter)] = current
                self.applyAIInsight(current)
                PureReadDiagnostics.shared.record(
                    .info,
                    category: "AI-Speech",
                    message: "第\(chapter + 1)章精听已生效（level=\(level.rawValue)，aggr=\(aggressiveness.rawValue)，cuts=\(self.speechCuts.count)，briefs=\(Set(self.speechBriefs.values.map(\.first)).count)，hasMarks=\(self.hasSpeechMarks)）"
                )
                if self.isPlaying {
                    self.schedulePrefetchWindow(around: self.currentSegmentIndex + 1)
                }
            } else {
                self.speechMarksError = currentError
            }
            guard !Task.isCancelled else { return }
            if cachedNext?.hasSpeechPlans(for: level, aggressiveness: aggressiveness) != true {
                _ = await preprocess?(book, next, false)
            }
            if let upcoming = await store.speechInsight(bookKey: bookKey, chapterIndex: next),
               !Task.isCancelled, upcoming != cachedNext {
                self.insightCache[nextKey] = upcoming
                self.refreshUpcomingSpeech()
            }
        }
    }

    private func invalidatePrefetch(at index: Int) {
        prefetchCache.removeValue(forKey: index)
        prefetchTasks.removeValue(forKey: index)?.cancel()
        prefetchedCount = prefetchCache.count
    }

    // MARK: - 听书确认进度

    /// 当前句在章内原文中的锚点（章节序号 + 原文字符偏移）及句子文本。
    func currentListeningAnchor() -> (anchor: PureReadReadingAnchor, sentence: String)? {
        guard let chapter = currentChapterIndex, segments.indices.contains(currentSegmentIndex) else { return nil }
        let display = originalSegmentTexts.indices.contains(currentSegmentIndex) ? originalSegmentTexts[currentSegmentIndex] : ""
        let sentence = currentSentenceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let needle = sentence.isEmpty ? display : sentence
        let body = activeChapterBody as NSString
        let fraction = segmentChapterFractions.indices.contains(currentSegmentIndex) ? segmentChapterFractions[currentSegmentIndex] : 0
        let approx = min(body.length, max(0, Int(Double(body.length) * fraction) - 400))
        var found = needle.isEmpty ? NSRange(location: NSNotFound, length: 0)
            : body.range(of: needle, options: [], range: NSRange(location: approx, length: body.length - approx))
        if found.location == NSNotFound, !needle.isEmpty { found = body.range(of: needle) }
        let utf16 = found.location != NSNotFound ? found.location : Int(Double(body.length) * fraction)
        let charOffset = String(decoding: activeChapterBody.utf16.prefix(utf16), as: UTF16.self).count
        return (PureReadReadingAnchor(chapterIndex: chapter, charOffset: charOffset), needle)
    }

    /// 用户主动操作：开始播放、暂停、拖动/跳句、切章。
    func noteListeningInteraction(paused: Bool = false) {
        guard let book = activeBook, let current = currentListeningAnchor() else { return }
        let key = PureReadAppContainer.companionBookKey(for: book)
        if paused {
            listeningTracker.noteStop(bookKey: key, anchor: current.anchor, sentence: current.sentence, reason: .userPaused)
        } else {
            listeningTracker.noteInteraction(bookKey: key, anchor: current.anchor, sentence: current.sentence)
        }
    }

    /// 非用户触发的停止（睡眠定时、自然播完）。
    func noteListeningStop(_ reason: PureReadListeningRecord.StopReason) {
        guard let book = activeBook, let current = currentListeningAnchor() else { return }
        listeningTracker.noteStop(
            bookKey: PureReadAppContainer.companionBookKey(for: book),
            anchor: current.anchor, sentence: current.sentence, reason: reason
        )
    }

    /// 该书若上次可能听睡着了，返回记录（未处理过的）。
    func pendingSleepRecovery(for book: PureReadBook) -> PureReadListeningRecord? {
        guard let record = listeningTracker.record(bookKey: PureReadAppContainer.companionBookKey(for: book)),
              record.likelyFellAsleep() else { return nil }
        return record
    }

    func acknowledgeSleepRecovery(for book: PureReadBook) {
        listeningTracker.acknowledge(bookKey: PureReadAppContainer.companionBookKey(for: book))
    }

    /// 锚点处的一小段原文，用作 `startingAtText` 定位。
    static func excerpt(in body: String, atCharOffset offset: Int) -> String {
        String(body.dropFirst(max(0, offset)).prefix(16)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension PureReadAppContainer {
    /// 给听书控制器装配伴读能力：章节笔记存储 + 后台预处理（当前章及下一章）。
    func installAudioCompanionHooks() {
        let engine = companionEngine
        let ai = aiService
        audioController.companionEngine = engine
        audioController.companionPreprocess = { [weak self] book, chapter, forceRefresh in
            guard let self, !book.isPrivate else {
                PureReadDiagnostics.shared.record(.info, category: "AI-Speech", message: "第\(chapter + 1)章跳过精听：私密书籍或容器已释放")
                return nil
            }
            let apiKey = await ai.loadAPIKey()
            guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                PureReadDiagnostics.shared.record(.info, category: "AI-Speech", message: "第\(chapter + 1)章跳过精听：未配置 API Key")
                return nil
            }
            let chapters = (try? await self.libraryStore.loadChapters(bookUrl: book.bookUrl)) ?? []
            let audio = self.audioController
            guard !Task.isCancelled, PureReadAudioPlaybackController.isAIOptimizationEnabled,
                  audio.activeBook?.bookUrl == book.bookUrl else {
                PureReadDiagnostics.shared.record(.info, category: "AI-Speech", message: "第\(chapter + 1)章跳过精听：开关关闭、已切书或任务取消")
                return nil
            }
            let isCurrent = audio.currentChapterIndex == chapter
            let activeBody = audio.activeChapterBody
            guard (isCurrent && !activeBody.isEmpty) || chapters.indices.contains(chapter) else {
                PureReadDiagnostics.shared.record(.info, category: "AI-Speech", message: "第\(chapter + 1)章跳过精听：章节索引越界（chapters=\(chapters.count)）")
                return nil
            }
            let preferredText: String?
            if isCurrent && !activeBody.isEmpty {
                preferredText = activeBody
            } else {
                preferredText = await audio.onRequestNextChapter?(chapter, .prefetch)?.body
            }
            let source: PureReadChapterSource
            if chapters.indices.contains(chapter) {
                source = self.companionChapterSource(book: book, chapters: chapters, allowFetch: !isCurrent)
            } else {
                let title = audio.currentChapterTitle.isEmpty ? book.name : audio.currentChapterTitle
                source = PureReadChapterSource(bookTitle: book.name, chapterTitles: Array(repeating: title, count: chapter + 1)) { idx in
                    idx == chapter ? activeBody : nil
                }
            }
            return await engine.prepareSpeech(
                bookKey: Self.companionBookKey(for: book),
                source: source,
                chapter: chapter,
                preferredText: preferredText,
                level: audio.speechLevel,
                aggressiveness: audio.speechAggressiveness,
                forceRefresh: forceRefresh
            )
        }
    }

    /// 从书籍详情或听书锚点开播时没有阅读页，两种加载都只取正文。
    func listeningChapterLoader(book: PureReadBook, chapters: [PureReadChapter]) -> PureReadAudioPlaybackController.NextChapterLoader {
        let source = companionChapterSource(book: book, chapters: chapters, allowFetch: true)
        return { index, _ in
            guard let body = await source.loadText(index), !body.isEmpty else { return nil }
            return (source.title(index), body)
        }
    }

    /// 从指定锚点开始听书：同章已装载时直接跳句，否则加载该章正文重新开播。
    @discardableResult
    func startListening(book: PureReadBook, anchor: PureReadReadingAnchor, sentence: String?) async -> Bool {
        let audio = audioController
        if audio.activeBook?.bookUrl == book.bookUrl, audio.currentChapterIndex == anchor.chapterIndex, !audio.segments.isEmpty {
            let needle = sentence ?? PureReadAudioPlaybackController.excerpt(in: audio.activeChapterBody, atCharOffset: anchor.charOffset)
            let index = PureReadAudioPlaybackController.findStartingSegmentIndex(in: audio.segments, matching: needle)
            audio.seekToSegment(index)
            return true
        }
        guard let body = await loadCachedOrLocalChapterBody(book: book, chapterIndex: anchor.chapterIndex), !body.isEmpty else {
            return false
        }
        let chapters = (try? await libraryStore.loadChapters(bookUrl: book.bookUrl)) ?? []
        let title = chapters.indices.contains(anchor.chapterIndex) ? chapters[anchor.chapterIndex].title : book.name
        let engine = defaultTTSEngine
        let apiKey: String? = if let id = engine?.id { await ttsConfigStore.loadAPIKey(forEngineId: id) } else { nil }
        if audio.activeBook?.bookUrl != book.bookUrl || audio.onRequestNextChapter == nil {
            audio.onRequestNextChapter = listeningChapterLoader(book: book, chapters: chapters)
            audio.onRequestPreviousChapter = nil
        }
        audio.startReading(
            book: book, bookTitle: book.name, chapterTitle: title, chapterIndex: anchor.chapterIndex,
            text: body, engine: engine, apiKey: apiKey,
            startingAtText: sentence ?? PureReadAudioPlaybackController.excerpt(in: body, atCharOffset: anchor.charOffset)
        )
        return true
    }

    /// 以自定义锚点构造伴读上下文（听书页"先看回顾"使用）。
    func companionContext(book: PureReadBook, anchor: PureReadReadingAnchor) async -> PureReadCompanionContext {
        let chapters = (try? await libraryStore.loadChapters(bookUrl: book.bookUrl)) ?? []
        let audio = audioController
        let sameChapter = audio.activeBook?.bookUrl == book.bookUrl && audio.currentChapterIndex == anchor.chapterIndex
        var source = companionChapterSource(book: book, chapters: chapters)
        source.readChapters = await chapterCacheStore.readIndices(bookUrl: book.bookUrl)
        return PureReadCompanionContext(
            engine: companionEngine,
            aiService: aiService,
            bookKey: Self.companionBookKey(for: book),
            bookTitle: book.name,
            isPrivate: book.isPrivate,
            source: source,
            anchor: anchor,
            currentChapterText: sameChapter && !audio.activeChapterBody.isEmpty ? audio.activeChapterBody : nil,
            lastReadAt: nil,
            typography: PureReadReaderPreferences().typographySpec
        )
    }
}
