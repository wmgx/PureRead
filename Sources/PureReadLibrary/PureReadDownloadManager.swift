import Foundation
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
        failedChapters: [Int: String] = [:]
    ) {
        self.bookUrl = bookUrl
        self.bookTitle = bookTitle
        self.state = state
        self.totalTargetCount = totalTargetCount
        self.completedCount = completedCount
        self.promotedFromCacheCount = promotedFromCacheCount
        self.failedChapters = failedChapters
    }
}

/// 离线下载调度器：
/// - 支持整本书（从首章开始）及从当前章起 N 章，自动跳过卷标题；
/// - 已有临时阅读缓存的正文直接转永久下载，不重复发起网络请求；
/// - 支持暂停、继续、取消及仅重试失败章节；
/// - 失败章节不计入成功数，并明确保留简短失败原因，不因任务结束就宣称全部成功；
/// - 切换页面不取消后台任务。
public actor PureReadDownloadManager {
    public typealias ChapterFetcher = @Sendable (_ chapter: PureReadChapter) async throws -> String
    public typealias SnapshotListener = @Sendable (PureReadDownloadTaskSnapshot) -> Void

    private struct ActiveJob {
        var snapshot: PureReadDownloadTaskSnapshot
        var allChapters: [PureReadChapter]
        var pendingIndices: [Int]
        var fetcher: ChapterFetcher
        var task: Task<Void, Never>?
        var isPaused: Bool = false
    }

    private let cacheStore: PureReadChapterCacheStore
    private var jobs: [String: ActiveJob] = [:]
    private var listeners: [UUID: SnapshotListener] = [:]

    public init(cacheStore: PureReadChapterCacheStore) {
        self.cacheStore = cacheStore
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

    /// 按范围构建目标章节索引（自动跳过卷标题）。
    public static func selectTargetChapters(
        chapters: [PureReadChapter],
        scope: PureReadDownloadScope
    ) -> [PureReadChapter] {
        let nonVolumes = chapters.filter { !$0.isVolume }
        switch scope {
        case .wholeBook:
            return nonVolumes
        case let .fromChapter(startIndex, count):
            guard count > 0 else { return [] }
            return Array(nonVolumes.filter { $0.index >= startIndex }.prefix(count))
        }
    }

    /// 启动下载任务。
    @discardableResult
    public func startDownload(
        bookUrl: String,
        bookTitle: String,
        chapters: [PureReadChapter],
        scope: PureReadDownloadScope,
        fetcher: @escaping ChapterFetcher
    ) -> PureReadDownloadTaskSnapshot {
        jobs[bookUrl]?.task?.cancel()

        let targets = Self.selectTargetChapters(chapters: chapters, scope: scope)
        let pending = targets.map(\.index)
        let snapshot = PureReadDownloadTaskSnapshot(
            bookUrl: bookUrl,
            bookTitle: bookTitle,
            state: pending.isEmpty ? .completed : .running,
            totalTargetCount: pending.count,
            completedCount: 0,
            promotedFromCacheCount: 0,
            failedChapters: [:]
        )

        var job = ActiveJob(
            snapshot: snapshot,
            allChapters: chapters,
            pendingIndices: pending,
            fetcher: fetcher,
            task: nil,
            isPaused: false
        )
        jobs[bookUrl] = job
        notify(snapshot)

        if !pending.isEmpty {
            let worker = Task<Void, Never> { [weak self] in
                await self?.runJob(bookUrl: bookUrl)
            }
            job.task = worker
            jobs[bookUrl] = job
        }
        return snapshot
    }

    public func pause(bookUrl: String) {
        guard var job = jobs[bookUrl], job.snapshot.state == .running else { return }
        job.isPaused = true
        job.task?.cancel()
        job.task = nil
        job.snapshot.state = .paused
        jobs[bookUrl] = job
        notify(job.snapshot)
    }

    public func resume(bookUrl: String) {
        guard var job = jobs[bookUrl], job.snapshot.state == .paused else { return }
        job.isPaused = false
        job.snapshot.state = .running
        let worker = Task<Void, Never> { [weak self] in
            await self?.runJob(bookUrl: bookUrl)
        }
        job.task = worker
        jobs[bookUrl] = job
        notify(job.snapshot)
    }

    /// 仅重试失败章节。
    public func retryFailed(bookUrl: String) {
        guard var job = jobs[bookUrl], !job.snapshot.failedChapters.isEmpty else { return }
        job.task?.cancel()
        let retryIndices = job.snapshot.failedChapters.keys.sorted()
        job.snapshot.failedChapters.removeAll()
        job.pendingIndices = retryIndices
        job.isPaused = false
        job.snapshot.state = .running
        let worker = Task<Void, Never> { [weak self] in
            await self?.runJob(bookUrl: bookUrl)
        }
        job.task = worker
        jobs[bookUrl] = job
        notify(job.snapshot)
    }

    public func cancel(bookUrl: String) {
        guard var job = jobs[bookUrl] else { return }
        job.task?.cancel()
        job.task = nil
        job.pendingIndices.removeAll()
        job.snapshot.state = .cancelled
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

    // MARK: - Worker Loop

    private func runJob(bookUrl: String) async {
        while !Task.isCancelled {
            guard var job = jobs[bookUrl], !job.isPaused else { return }
            guard !job.pendingIndices.isEmpty else {
                job.task = nil
                job.snapshot.state = job.snapshot.failedChapters.isEmpty ? .completed : .completedWithFailures
                jobs[bookUrl] = job
                notify(job.snapshot)
                return
            }

            let nextIndex = job.pendingIndices.removeFirst()
            let fetcher = job.fetcher
            let chapter = job.allChapters.first(where: { $0.index == nextIndex })
            jobs[bookUrl] = job

            guard let chapter else { continue }

            // 1. 已在永久下载目录或临时阅读缓存中 -> 直接转永久，不重复请求
            if await cacheStore.isDownloaded(bookUrl: bookUrl, chapterIndex: nextIndex) {
                incrementCompleted(bookUrl: bookUrl, promoted: false)
                continue
            }
            if (try? await cacheStore.promoteTemporaryToPermanentIfAvailable(bookUrl: bookUrl, chapterIndex: nextIndex)) == true {
                incrementCompleted(bookUrl: bookUrl, promoted: true)
                continue
            }

            // 2. 发起实际抓取并写入 Application Support
            do {
                let text = try await fetcher(chapter)
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else {
                    recordFailure(bookUrl: bookUrl, chapterIndex: nextIndex, reason: "正文为空")
                    continue
                }
                try await cacheStore.savePermanentDownload(bookUrl: bookUrl, chapterIndex: nextIndex, content: cleaned)
                incrementCompleted(bookUrl: bookUrl, promoted: false)
            } catch is CancellationError {
                // 恢复未完成章节到队列头部以便 resume 继续
                requeueIfPaused(bookUrl: bookUrl, chapterIndex: nextIndex)
                return
            } catch {
                if Task.isCancelled {
                    requeueIfPaused(bookUrl: bookUrl, chapterIndex: nextIndex)
                    return
                }
                let reason = Self.briefErrorReason(error)
                recordFailure(bookUrl: bookUrl, chapterIndex: nextIndex, reason: reason)
            }
        }
    }

    private func incrementCompleted(bookUrl: String, promoted: Bool) {
        guard var job = jobs[bookUrl] else { return }
        job.snapshot.completedCount += 1
        if promoted {
            job.snapshot.promotedFromCacheCount += 1
        }
        jobs[bookUrl] = job
        notify(job.snapshot)
    }

    private func recordFailure(bookUrl: String, chapterIndex: Int, reason: String) {
        guard var job = jobs[bookUrl] else { return }
        job.snapshot.failedChapters[chapterIndex] = reason
        jobs[bookUrl] = job
        notify(job.snapshot)
    }

    private func requeueIfPaused(bookUrl: String, chapterIndex: Int) {
        guard var job = jobs[bookUrl], job.isPaused else { return }
        if !job.pendingIndices.contains(chapterIndex) {
            job.pendingIndices.insert(chapterIndex, at: 0)
            jobs[bookUrl] = job
        }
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
