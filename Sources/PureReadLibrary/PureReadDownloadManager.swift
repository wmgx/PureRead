import Foundation
import PureReadFoundation
import PureReadModels

/// 单本下载范围选项。
public enum PureReadDownloadScope: Sendable, Hashable {
    case wholeBook
    case fromChapter(startIndex: Int, count: Int)
}

/// 下载任务状态。
public enum PureReadDownloadState: String, Sendable, Hashable {
    case idle
    case running
    case paused
    case completed
    case completedWithFailures
    case cancelled
}

/// 单本书籍下载进度快照。
public struct PureReadDownloadTaskSnapshot: Sendable, Hashable, Identifiable {
    public var id: String { bookUrl }
    public let bookUrl: String
    public let bookTitle: String
    public var state: PureReadDownloadState
    public var totalTargetCount: Int
    public var completedCount: Int
    public var promotedFromCacheCount: Int
    public var failedChapters: [Int: String]
    public var healedCount: Int
    public var activeConcurrency: Int
    public var bytesDownloaded: Int64
    public var updatedAt: Date

    public var failedCount: Int { failedChapters.count }
    public var progress: Double {
        guard totalTargetCount > 0 else { return 0 }
        return min(1.0, Double(completedCount) / Double(totalTargetCount))
    }

    public init(
        bookUrl: String,
        bookTitle: String,
        state: PureReadDownloadState = .idle,
        totalTargetCount: Int = 0,
        completedCount: Int = 0,
        promotedFromCacheCount: Int = 0,
        failedChapters: [Int: String] = [:],
        healedCount: Int = 0,
        activeConcurrency: Int = 4,
        bytesDownloaded: Int64 = 0,
        updatedAt: Date = Date()
    ) {
        self.bookUrl = bookUrl
        self.bookTitle = bookTitle
        self.state = state
        self.totalTargetCount = totalTargetCount
        self.completedCount = completedCount
        self.promotedFromCacheCount = promotedFromCacheCount
        self.failedChapters = failedChapters
        self.healedCount = healedCount
        self.activeConcurrency = activeConcurrency
        self.bytesDownloaded = bytesDownloaded
        self.updatedAt = updatedAt
    }
}

/// 离线下载调度器：
/// - 支持整本书（从首章开始）及从当前章起 N 章，自动跳过卷标题；
/// - 滑动窗口并发调度（默认 4，可配置 1...12），已有缓存直接晋升且不占网络并发槽；
/// - 基于单调递增 `generation` 防止暂停/取消/重启时的在途协程竞态污染；
/// - 支持跨书源治愈（`healFailedChapters`），仅重试失败章节并累加 `healedCount`；
/// - 失败章节不计入成功数，并明确保留简短失败原因，不因任务结束就宣称全部成功；
/// - 切换页面不取消后台任务。
public actor PureReadDownloadManager {
    public typealias ChapterFetcher = @Sendable (_ chapter: PureReadChapter) async throws -> String
    public typealias ChapterSavedHandler = @Sendable (_ bookUrl: String, _ chapter: PureReadChapter, _ content: String) async -> Void
    public typealias SnapshotListener = @Sendable (PureReadDownloadTaskSnapshot) -> Void

    private struct ActiveJob {
        var snapshot: PureReadDownloadTaskSnapshot
        var allChapters: [PureReadChapter]
        var chapterByIndex: [Int: PureReadChapter]
        var pendingIndices: [Int]
        var inFlightIndices: [Int] = []
        var primaryFetcher: ChapterFetcher
        var fallbackFetcher: ChapterFetcher? = nil
        var healTargetIndices: Set<Int> = []
        var onChapterSaved: ChapterSavedHandler?
        var maxConcurrency: Int
        var generation: UInt64
        var task: Task<Void, Never>?
        var isPaused: Bool = false
    }

    private struct FetchDispatch: Sendable {
        let chapter: PureReadChapter
        let fetcher: ChapterFetcher
        let usedFallback: Bool
        let onChapterSaved: ChapterSavedHandler?
    }

    private enum WorkerOutcome: Sendable {
        case succeeded(index: Int, byteCount: Int64, usedFallback: Bool)
        case failed(index: Int, reason: String)
        case cancelled(index: Int)
    }

    private let cacheStore: PureReadChapterCacheStore
    private var configuredConcurrency: Int = 4
    private var generationCounter: UInt64 = 0
    private var jobs: [String: ActiveJob] = [:]
    private var listeners: [UUID: SnapshotListener] = [:]

    public init(cacheStore: PureReadChapterCacheStore) {
        self.cacheStore = cacheStore
    }

    public func setDefaultConcurrency(_ count: Int) {
        configuredConcurrency = Self.clampConcurrency(count)
    }

    public func defaultConcurrency() -> Int {
        configuredConcurrency
    }

    @discardableResult
    public func addListener(_ listener: @escaping SnapshotListener) -> UUID {
        let id = UUID()
        listeners[id] = listener
        return id
    }

    public func removeListener(_ id: UUID) {
        listeners.removeValue(forKey: id)
    }

    public func snapshot(for bookUrl: String) -> PureReadDownloadTaskSnapshot? {
        jobs[bookUrl]?.snapshot
    }

    public func allSnapshots() -> [PureReadDownloadTaskSnapshot] {
        jobs.values.map(\.snapshot).sorted { $0.bookTitle < $1.bookTitle }
    }

    /// 按范围构建目标章节索引（自动跳过卷标题，并按 `chapter.index` 保序去重）。
    public static func selectTargetChapters(
        chapters: [PureReadChapter],
        scope: PureReadDownloadScope
    ) -> [PureReadChapter] {
        var seenIndices: Set<Int> = []
        var nonVolumes: [PureReadChapter] = []
        nonVolumes.reserveCapacity(chapters.count)
        for ch in chapters where !ch.isVolume {
            if seenIndices.insert(ch.index).inserted {
                nonVolumes.append(ch)
            }
        }
        switch scope {
        case .wholeBook:
            return nonVolumes
        case let .fromChapter(startIndex, count):
            guard count > 0 else { return [] }
            return Array(nonVolumes.filter { $0.index >= startIndex }.prefix(count))
        }
    }

    /// 启动下载任务（支持自定义滑动窗口并发度与单章落盘回调，完全向后兼容原有尾随闭包调用）。
    @discardableResult
    public func startDownload(
        bookUrl: String,
        bookTitle: String,
        chapters: [PureReadChapter],
        scope: PureReadDownloadScope,
        maxConcurrency: Int? = nil,
        onChapterSaved: ChapterSavedHandler? = nil,
        fetcher: @escaping ChapterFetcher
    ) -> PureReadDownloadTaskSnapshot {
        jobs[bookUrl]?.task?.cancel()

        let requestedConcurrency = Self.clampConcurrency(maxConcurrency ?? configuredConcurrency)
        let concurrency = PureReadPowerPolicy.adjustedConcurrency(base: requestedConcurrency, minimum: 1)
        let gen = allocateGeneration()
        let targets = Self.selectTargetChapters(chapters: chapters, scope: scope)
        let pending = targets.map(\.index)

        var chapterMap: [Int: PureReadChapter] = [:]
        chapterMap.reserveCapacity(chapters.count)
        for ch in chapters {
            if let existing = chapterMap[ch.index] {
                if existing.isVolume && !ch.isVolume {
                    chapterMap[ch.index] = ch
                }
            } else {
                chapterMap[ch.index] = ch
            }
        }

        let snapshot = PureReadDownloadTaskSnapshot(
            bookUrl: bookUrl,
            bookTitle: bookTitle,
            state: pending.isEmpty ? .completed : .running,
            totalTargetCount: pending.count,
            completedCount: 0,
            promotedFromCacheCount: 0,
            failedChapters: [:],
            healedCount: 0,
            activeConcurrency: concurrency,
            bytesDownloaded: 0,
            updatedAt: Date()
        )

        var job = ActiveJob(
            snapshot: snapshot,
            allChapters: chapters,
            chapterByIndex: chapterMap,
            pendingIndices: pending,
            inFlightIndices: [],
            primaryFetcher: fetcher,
            fallbackFetcher: nil,
            healTargetIndices: [],
            onChapterSaved: onChapterSaved,
            maxConcurrency: concurrency,
            generation: gen,
            task: nil,
            isPaused: false
        )
        jobs[bookUrl] = job
        notify(snapshot)

        if !pending.isEmpty {
            let worker = Task<Void, Never> { [weak self] in
                await self?.runJob(bookUrl: bookUrl, generation: gen)
            }
            job.task = worker
            jobs[bookUrl] = job
        }
        return snapshot
    }

    public func pause(bookUrl: String) {
        guard var job = jobs[bookUrl], job.snapshot.state == .running else { return }
        job.generation = allocateGeneration()
        job.isPaused = true
        job.task?.cancel()
        job.task = nil

        // 将所有在途未提交章节按顺序回退到队首，确保 resume 时不丢失也不重复计数
        if !job.inFlightIndices.isEmpty {
            let existing = Set(job.pendingIndices)
            let toRequeue = job.inFlightIndices.filter { !existing.contains($0) }
            job.pendingIndices.insert(contentsOf: toRequeue, at: 0)
            job.inFlightIndices.removeAll()
        }

        job.snapshot.state = .paused
        job.snapshot.updatedAt = Date()
        jobs[bookUrl] = job
        notify(job.snapshot)
    }

    public func resume(bookUrl: String) {
        guard var job = jobs[bookUrl], job.snapshot.state == .paused else { return }
        let gen = allocateGeneration()
        job.generation = gen
        job.isPaused = false
        job.inFlightIndices.removeAll()
        job.snapshot.state = .running
        job.snapshot.updatedAt = Date()
        let worker = Task<Void, Never> { [weak self] in
            await self?.runJob(bookUrl: bookUrl, generation: gen)
        }
        job.task = worker
        jobs[bookUrl] = job
        notify(job.snapshot)
    }

    /// 重试失败章节（保留尚未下载的剩余 `pendingIndices` 与在途章节不丢失）。
    public func retryFailed(bookUrl: String) {
        guard var job = jobs[bookUrl],
              job.snapshot.state != .cancelled,
              !job.snapshot.failedChapters.isEmpty else {
            return
        }
        job.task?.cancel()
        let gen = allocateGeneration()
        let retryIndices = job.snapshot.failedChapters.keys.sorted()
        job.generation = gen
        job.snapshot.failedChapters.removeAll()

        if !job.inFlightIndices.isEmpty {
            let existing = Set(job.pendingIndices)
            let toRequeue = job.inFlightIndices.filter { !existing.contains($0) }
            job.pendingIndices.insert(contentsOf: toRequeue, at: 0)
            job.inFlightIndices.removeAll()
        }

        let existingPending = Set(job.pendingIndices)
        let toPrepend = retryIndices.filter { !existingPending.contains($0) }
        job.pendingIndices.insert(contentsOf: toPrepend, at: 0)
        job.healTargetIndices.subtract(retryIndices)
        if job.healTargetIndices.isEmpty {
            job.fallbackFetcher = nil
        }

        job.isPaused = false
        job.snapshot.state = .running
        job.snapshot.updatedAt = Date()
        let worker = Task<Void, Never> { [weak self] in
            await self?.runJob(bookUrl: bookUrl, generation: gen)
        }
        job.task = worker
        jobs[bookUrl] = job
        notify(job.snapshot)
    }

    /// 跨书源治愈：仅对当前 `failedChapters` 使用 `fallbackFetcher` 重试，同时保留尚未下载的 `pendingIndices` 继续走主书源；仅通过备用源治愈的章节累加 `healedCount`。
    @discardableResult
    public func healFailedChapters(
        bookUrl: String,
        fallbackFetcher: @escaping ChapterFetcher
    ) -> PureReadDownloadTaskSnapshot? {
        guard var job = jobs[bookUrl],
              job.snapshot.state != .cancelled,
              !job.snapshot.failedChapters.isEmpty else {
            return nil
        }
        job.task?.cancel()
        let gen = allocateGeneration()
        let healIndices = job.snapshot.failedChapters.keys.sorted()
        job.generation = gen
        job.snapshot.failedChapters.removeAll()

        if !job.inFlightIndices.isEmpty {
            let existing = Set(job.pendingIndices)
            let toRequeue = job.inFlightIndices.filter { !existing.contains($0) }
            job.pendingIndices.insert(contentsOf: toRequeue, at: 0)
            job.inFlightIndices.removeAll()
        }

        let existingPending = Set(job.pendingIndices)
        let toPrepend = healIndices.filter { !existingPending.contains($0) }
        job.pendingIndices.insert(contentsOf: toPrepend, at: 0)
        job.fallbackFetcher = fallbackFetcher
        job.healTargetIndices = Set(healIndices)

        job.isPaused = false
        job.snapshot.state = .running
        job.snapshot.updatedAt = Date()
        let worker = Task<Void, Never> { [weak self] in
            await self?.runJob(bookUrl: bookUrl, generation: gen)
        }
        job.task = worker
        jobs[bookUrl] = job
        notify(job.snapshot)
        return job.snapshot
    }

    public func cancel(bookUrl: String) {
        guard var job = jobs[bookUrl] else { return }
        job.generation = allocateGeneration()
        job.task?.cancel()
        job.task = nil
        job.pendingIndices.removeAll()
        job.inFlightIndices.removeAll()
        job.snapshot.failedChapters.removeAll()
        job.healTargetIndices.removeAll()
        job.fallbackFetcher = nil
        job.isPaused = false
        job.snapshot.state = .cancelled
        job.snapshot.updatedAt = Date()
        jobs[bookUrl] = job
        notify(job.snapshot)
    }

    /// 等待指定书籍当前下载任务进入非运行态（主要用于自动化测试）。
    public func waitUntilSettled(bookUrl: String) async {
        while let job = jobs[bookUrl], let task = job.task, job.snapshot.state == .running {
            await task.value
            if jobs[bookUrl]?.snapshot.state != .running { break }
        }
    }

    // MARK: - Sliding-Window Worker Loop

    private func runJob(bookUrl: String, generation myGen: UInt64) async {
        guard let initialJob = jobs[bookUrl],
              initialJob.generation == myGen,
              !initialJob.isPaused else {
            return
        }

        let limit = initialJob.maxConcurrency
        let cache = self.cacheStore

        await withTaskGroup(of: WorkerOutcome.self) { group in
            var inFlight = 0

            while inFlight < limit, !Task.isCancelled {
                guard let dispatch = await self.dequeueNextFetch(bookUrl: bookUrl, generation: myGen) else {
                    break
                }
                inFlight += 1
                group.addTask {
                    await Self.executeFetch(
                        bookUrl: bookUrl,
                        chapter: dispatch.chapter,
                        fetcher: dispatch.fetcher,
                        usedFallback: dispatch.usedFallback,
                        onChapterSaved: dispatch.onChapterSaved,
                        cacheStore: cache,
                        isStillValid: { [weak self] in
                            await self?.isCurrentGeneration(bookUrl: bookUrl, generation: myGen) ?? false
                        }
                    )
                }
            }

            while let outcome = await group.next() {
                inFlight -= 1
                self.applyOutcome(outcome, bookUrl: bookUrl, generation: myGen)

                while inFlight < limit, !Task.isCancelled {
                    guard let dispatch = await self.dequeueNextFetch(bookUrl: bookUrl, generation: myGen) else {
                        break
                    }
                    inFlight += 1
                    group.addTask {
                        await Self.executeFetch(
                            bookUrl: bookUrl,
                            chapter: dispatch.chapter,
                            fetcher: dispatch.fetcher,
                            usedFallback: dispatch.usedFallback,
                            onChapterSaved: dispatch.onChapterSaved,
                            cacheStore: cache,
                            isStillValid: { [weak self] in
                                await self?.isCurrentGeneration(bookUrl: bookUrl, generation: myGen) ?? false
                            }
                        )
                    }
                }
            }
        }

        finishJobIfCurrent(bookUrl: bookUrl, generation: myGen)
    }

    /// 依次弹出待处理章节：若已在永久下载或临时缓存中则立即完成/晋升（不占用并发网络槽），否则返回给工作组执行抓取。
    private func dequeueNextFetch(bookUrl: String, generation myGen: UInt64) async -> FetchDispatch? {
        while !Task.isCancelled {
            guard var job = jobs[bookUrl],
                  job.generation == myGen,
                  !job.isPaused else {
                return nil
            }
            guard !job.pendingIndices.isEmpty else {
                return nil
            }

            let nextIndex = job.pendingIndices.removeFirst()
            guard let chapter = job.chapterByIndex[nextIndex] else {
                jobs[bookUrl] = job
                continue
            }

            job.inFlightIndices.append(nextIndex)
            let useFallback = job.healTargetIndices.contains(nextIndex) && job.fallbackFetcher != nil
            let fetcher = useFallback ? (job.fallbackFetcher ?? job.primaryFetcher) : job.primaryFetcher
            let onSaved = job.onChapterSaved
            jobs[bookUrl] = job

            // 1. 已在永久下载目录 -> 直接计为完成，不占网络并发槽
            if await cacheStore.isDownloaded(bookUrl: bookUrl, chapterIndex: nextIndex) {
                guard isCurrentGeneration(bookUrl: bookUrl, generation: myGen) else { return nil }
                commitSuccess(
                    bookUrl: bookUrl,
                    generation: myGen,
                    chapterIndex: nextIndex,
                    promoted: false,
                    usedFallback: false,
                    bytes: 0
                )
                continue
            }

            // 2. 已有临时阅读缓存 -> 直接晋升为永久下载，不占网络并发槽
            if (try? await cacheStore.promoteTemporaryToPermanentIfAvailable(bookUrl: bookUrl, chapterIndex: nextIndex)) == true {
                let promotedText = await cacheStore.readChapter(bookUrl: bookUrl, chapterIndex: nextIndex)
                if let promotedText, let onSaved {
                    await onSaved(bookUrl, chapter, promotedText)
                }
                guard isCurrentGeneration(bookUrl: bookUrl, generation: myGen) else { return nil }
                let bytes = Int64(promotedText?.utf8.count ?? 0)
                commitSuccess(
                    bookUrl: bookUrl,
                    generation: myGen,
                    chapterIndex: nextIndex,
                    promoted: true,
                    usedFallback: false,
                    bytes: bytes
                )
                continue
            }

            guard isCurrentGeneration(bookUrl: bookUrl, generation: myGen) else { return nil }
            return FetchDispatch(chapter: chapter, fetcher: fetcher, usedFallback: useFallback, onChapterSaved: onSaved)
        }
        return nil
    }

    private static func executeFetch(
        bookUrl: String,
        chapter: PureReadChapter,
        fetcher: ChapterFetcher,
        usedFallback: Bool,
        onChapterSaved: ChapterSavedHandler?,
        cacheStore: PureReadChapterCacheStore,
        isStillValid: @escaping @Sendable () async -> Bool
    ) async -> WorkerOutcome {
        if Task.isCancelled {
            return .cancelled(index: chapter.index)
        }
        do {
            let text = try await fetcher(chapter)
            if Task.isCancelled {
                return .cancelled(index: chapter.index)
            }
            guard await isStillValid() else {
                return .cancelled(index: chapter.index)
            }
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                return .failed(index: chapter.index, reason: "正文为空")
            }
            try await cacheStore.savePermanentDownload(bookUrl: bookUrl, chapterIndex: chapter.index, content: cleaned)
            // 永久落盘已成功，无论此刻是否刚发生暂停都必须触发 onChapterSaved，避免漏建 FTS5 索引
            if let onChapterSaved {
                await onChapterSaved(bookUrl, chapter, cleaned)
            }
            return .succeeded(index: chapter.index, byteCount: Int64(cleaned.utf8.count), usedFallback: usedFallback)
        } catch is CancellationError {
            return .cancelled(index: chapter.index)
        } catch {
            if Task.isCancelled {
                return .cancelled(index: chapter.index)
            }
            return .failed(index: chapter.index, reason: briefErrorReason(error))
        }
    }

    private func applyOutcome(_ outcome: WorkerOutcome, bookUrl: String, generation myGen: UInt64) {
        guard isCurrentGeneration(bookUrl: bookUrl, generation: myGen) else { return }
        switch outcome {
        case let .succeeded(index, byteCount, usedFallback):
            commitSuccess(
                bookUrl: bookUrl,
                generation: myGen,
                chapterIndex: index,
                promoted: false,
                usedFallback: usedFallback,
                bytes: byteCount
            )
        case let .failed(index, reason):
            commitFailure(bookUrl: bookUrl, generation: myGen, chapterIndex: index, reason: reason)
        case let .cancelled(index):
            removeInFlight(bookUrl: bookUrl, generation: myGen, chapterIndex: index)
        }
    }

    private func commitSuccess(
        bookUrl: String,
        generation myGen: UInt64,
        chapterIndex: Int,
        promoted: Bool,
        usedFallback: Bool,
        bytes: Int64
    ) {
        guard var job = jobs[bookUrl],
              job.generation == myGen,
              !job.isPaused else {
            return
        }
        job.inFlightIndices.removeAll { $0 == chapterIndex }
        job.healTargetIndices.remove(chapterIndex)
        job.snapshot.completedCount += 1
        if promoted {
            job.snapshot.promotedFromCacheCount += 1
        }
        if usedFallback {
            job.snapshot.healedCount += 1
        }
        job.snapshot.bytesDownloaded += bytes
        job.snapshot.updatedAt = Date()
        jobs[bookUrl] = job
        notify(job.snapshot)
    }

    private func commitFailure(
        bookUrl: String,
        generation myGen: UInt64,
        chapterIndex: Int,
        reason: String
    ) {
        guard var job = jobs[bookUrl],
              job.generation == myGen,
              !job.isPaused else {
            return
        }
        job.inFlightIndices.removeAll { $0 == chapterIndex }
        job.healTargetIndices.remove(chapterIndex)
        job.snapshot.failedChapters[chapterIndex] = reason
        job.snapshot.updatedAt = Date()
        jobs[bookUrl] = job
        notify(job.snapshot)
    }

    private func removeInFlight(bookUrl: String, generation myGen: UInt64, chapterIndex: Int) {
        guard var job = jobs[bookUrl], job.generation == myGen else { return }
        job.inFlightIndices.removeAll { $0 == chapterIndex }
        jobs[bookUrl] = job
    }

    private func finishJobIfCurrent(bookUrl: String, generation myGen: UInt64) {
        guard var job = jobs[bookUrl],
              job.generation == myGen,
              !job.isPaused,
              !Task.isCancelled else {
            return
        }
        guard job.pendingIndices.isEmpty && job.inFlightIndices.isEmpty else {
            return
        }
        job.task = nil
        job.healTargetIndices.removeAll()
        job.fallbackFetcher = nil
        job.snapshot.state = job.snapshot.failedChapters.isEmpty ? .completed : .completedWithFailures
        job.snapshot.updatedAt = Date()
        jobs[bookUrl] = job
        notify(job.snapshot)
    }

    private func isCurrentGeneration(bookUrl: String, generation myGen: UInt64) -> Bool {
        guard let job = jobs[bookUrl] else { return false }
        return job.generation == myGen && !job.isPaused
    }

    private func allocateGeneration() -> UInt64 {
        generationCounter &+= 1
        return generationCounter
    }

    private static func clampConcurrency(_ count: Int) -> Int {
        min(12, max(1, count))
    }

    private func notify(_ snapshot: PureReadDownloadTaskSnapshot) {
        for listener in listeners.values {
            listener(snapshot)
        }
    }

    private static func briefErrorReason(_ error: Error) -> String {
        let raw = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.count <= 80 { return raw }
        return String(raw.prefix(77)) + "…"
    }
}
