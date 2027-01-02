import Foundation
import PureReadAI
import PureReadModels

/// 听书水章前瞻提示与临时加速恢复（独立小文件，避免撑大主播放控制器）。
extension PureReadAudioPlaybackController {
    struct TemporaryRateBoost: Equatable {
        let bookUrl: String
        let chapters: ClosedRange<Int>
        let boostRate: Double
        let originalRate: Double
        var isActive: Bool
    }

    func lowDensityDismissalKey(for run: PureReadLowDensityRun, book: PureReadBook) -> String {
        "\(PureReadAppContainer.companionBookKey(for: book))#\(run.dismissalKey)"
    }

    func isLowDensityHintDismissed(_ run: PureReadLowDensityRun, book: PureReadBook) -> Bool {
        dismissedLowDensityKeys.contains(lowDensityDismissalKey(for: run, book: book))
    }

    func dismissLowDensityHint(_ run: PureReadLowDensityRun, book: PureReadBook) {
        dismissedLowDensityKeys.insert(lowDensityDismissalKey(for: run, book: book))
        if upcomingLowDensityRun == run {
            upcomingLowDensityRun = nil
        }
    }

    /// 供「加速听」计算推荐档位；当前已是最高档位时返回 nil。
    var recommendedLowDensityBoostRate: Double? {
        PureReadChapterDensityEvaluator.recommendedBoostRate(from: speechRate)
    }

    /// 预约对这 N 章临时加速，不写入全局或按书记忆的语速；离开这 N 章后自动恢复原语速。
    func armLowDensityBoost(for run: PureReadLowDensityRun, book: PureReadBook) {
        guard let targetRate = recommendedLowDensityBoostRate else { return }
        let start = run.startChapter
        let end = run.startChapter + run.count - 1
        guard start <= end else { return }
        let baseOriginal = temporaryRateBoost?.originalRate ?? speechRate
        temporaryRateBoost = TemporaryRateBoost(
            bookUrl: book.bookUrl,
            chapters: start...end,
            boostRate: targetRate,
            originalRate: baseOriginal,
            isActive: false
        )
        dismissLowDensityHint(run, book: book)
        refreshUpcomingSpeech()
        Toast.show("接下来 \(run.count) 章将临时以 \(String(format: "%.1f×", targetRate)) 播放")
    }

    /// 切到指定目标章（用户主动点击「跳过」时触发，绝不自动跳章）。
    func skipToLowDensityTarget(_ run: PureReadLowDensityRun, book: PureReadBook) {
        guard run.hasTargetChapter else { return }
        skipToChapterIfUnchanged(target: run.targetChapter, book: book) { [weak self] in
            self?.dismissLowDensityHint(run, book: book)
        }
    }

    /// 进入新章节时同步临时加速状态：进入水章段应用加速，离开水章段恢复原语速（绝不写 UserDefaults）。
    func syncTemporaryRateBoost(for book: PureReadBook?, chapter: Int?) {
        guard var boost = temporaryRateBoost else { return }
        guard let book, let chapter, book.bookUrl == boost.bookUrl else {
            restoreTemporaryRateBoostIfActive()
            temporaryRateBoost = nil
            return
        }
        if boost.chapters.contains(chapter) {
            if !boost.isActive {
                boost.isActive = true
                temporaryRateBoost = boost
                applyTemporarySpeechRate(boost.boostRate)
            }
        } else if boost.isActive || chapter > boost.chapters.upperBound {
            restoreTemporaryRateBoostIfActive()
            temporaryRateBoost = nil
        }
    }

    func restoreTemporaryRateBoostIfActive() {
        guard let boost = temporaryRateBoost, boost.isActive else { return }
        applyTemporarySpeechRate(boost.originalRate)
    }

    func applyTemporarySpeechRate(_ rate: Double) {
        guard abs(speechRate - rate) > 0.001 else { return }
        isApplyingTemporaryBoostRate = true
        speechRate = rate
        isApplyingTemporaryBoostRate = false
    }

    /// 供下一章预取使用：预先按目标章节是否处于临时加速段决定基础语速。
    func effectiveBaseRate(forChapter chapter: Int, book: PureReadBook?) -> Double {
        guard let boost = temporaryRateBoost, let book, book.bookUrl == boost.bookUrl else {
            return speechRate
        }
        if boost.chapters.contains(chapter) {
            return boost.boostRate
        }
        if boost.isActive {
            return boost.originalRate
        }
        return speechRate
    }

    /// 进入第 N 章时按开关在后台评估 N+1…N+3 的密度。
    func scheduleUpcomingLowDensityCheck(for book: PureReadBook?, chapter: Int?) {
        lowDensityTask?.cancel()
        lowDensityTask = nil
        upcomingLowDensityRun = nil
        guard UserDefaults.standard.bool(forKey: PureReadChapterDensityEvaluator.settingDefaultsKey),
              let book, !book.isPrivate, let chapter,
              let evaluator = companionDensityLookahead else { return }
        lowDensityTask = Task(priority: .background) { [weak self] in
            let run = await evaluator(book, chapter)
            guard !Task.isCancelled, let self,
                  self.activeBook?.bookUrl == book.bookUrl,
                  self.currentChapterIndex == chapter else { return }
            if let run, !self.isLowDensityHintDismissed(run, book: book) {
                self.upcomingLowDensityRun = run
            } else {
                self.upcomingLowDensityRun = nil
            }
        }
    }
}
