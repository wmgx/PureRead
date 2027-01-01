import Combine
import Foundation
import PureReadFoundation
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif
#if os(iOS) && !SWIFT_PACKAGE
import SwiftUI
import UIKit
#endif

/// 可与听书朗读实时混音的本地合成背景氛围音类型。
enum AmbientSoundKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case off
    case rain
    case study
    case fireplace
    case wind

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "关闭"
        case .rain: "细雨"
        case .study: "静谧书房"
        case .fireplace: "壁炉暖火"
        case .wind: "山谷微风"
        }
    }

    var subtitle: String {
        switch self {
        case .off: "不播放背景氛围音"
        case .rain: "窗外轻柔雨滴白噪音"
        case .study: "温润粉红噪音助专注"
        case .fireplace: "低频暖流与柴火轻响"
        case .wind: "舒缓起伏的林间微风"
        }
    }

    var icon: String {
        switch self {
        case .off: "speaker.slash"
        case .rain: "cloud.rain"
        case .study: "book.closed"
        case .fireplace: "flame"
        case .wind: "wind"
        }
    }

    static let storageKey = "ambientSoundKind"
    static let volumeStorageKey = "ambientSoundVolume"
    static let volumeRange: ClosedRange<Float> = 0.05...0.5
    static let defaultVolume: Float = 0.18

    static func clampedVolume(_ value: Float) -> Float {
        guard value.isFinite else { return defaultVolume }
        return min(max(value, volumeRange.lowerBound), volumeRange.upperBound)
    }

    static func load(from defaults: UserDefaults = .standard) -> AmbientSoundKind {
        guard let raw = defaults.string(forKey: storageKey),
              let kind = AmbientSoundKind(rawValue: raw) else { return .off }
        return kind
    }

    static func save(_ kind: AmbientSoundKind, to defaults: UserDefaults = .standard) {
        defaults.set(kind.rawValue, forKey: storageKey)
    }

    static func loadVolume(from defaults: UserDefaults = .standard) -> Float {
        guard defaults.object(forKey: volumeStorageKey) != nil else { return defaultVolume }
        return clampedVolume(defaults.float(forKey: volumeStorageKey))
    }

    static func saveVolume(_ volume: Float, to defaults: UserDefaults = .standard) {
        defaults.set(clampedVolume(volume), forKey: volumeStorageKey)
    }
}

#if canImport(AVFoundation)
/// 本地零资源立体声白噪音合成器（Voss-McCartney 粉红噪音、褐噪、雨滴与柴火包络），输出无缝循环 PCM 缓冲。
private enum AmbientNoiseSynthesizer {
    static let sampleRate: Double = 44_100
    static let loopDuration: Double = 8.0
    static let crossfadeDuration: Double = 0.4

    private struct SplitMix64 {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        }

        mutating func nextUInt64() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        /// 返回 `[0, 1)` 均匀分布随机数。
        mutating func nextUnit() -> Float {
            Float(nextUInt64() >> 40) / Float(1 << 24)
        }

        /// 返回 `[-1, 1]` 均匀分布随机数。
        mutating func nextSigned() -> Float {
            nextUnit() * 2.0 - 1.0
        }
    }

    private struct VossPinkGenerator {
        private var rows = [Float](repeating: 0, count: 16)
        private var runningSum: Float = 0
        private var counter: UInt32 = 0
        private var rng: SplitMix64

        init(seed: UInt64) {
            rng = SplitMix64(seed: seed)
            for index in rows.indices {
                let sample = rng.nextSigned()
                rows[index] = sample
                runningSum += sample
            }
        }

        mutating func next() -> Float {
            counter &+= 1
            let changedRow = counter.trailingZeroBitCount
            if changedRow < rows.count {
                runningSum -= rows[changedRow]
                let sample = rng.nextSigned()
                rows[changedRow] = sample
                runningSum += sample
            }
            let white = rng.nextSigned()
            return (runningSum + white) / Float(rows.count + 1)
        }
    }

    static func makeStereoBuffer(kind: AmbientSoundKind) -> AVAudioPCMBuffer? {
        guard kind != .off,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return nil }
        let loopFrames = Int(sampleRate * loopDuration)
        let fadeFrames = Int(sampleRate * crossfadeDuration)
        let totalFrames = loopFrames + fadeFrames

        var left = [Float](repeating: 0, count: totalFrames)
        var right = [Float](repeating: 0, count: totalFrames)

        switch kind {
        case .off:
            return nil
        case .study:
            synthesizeStudyPink(left: &left, right: &right, count: totalFrames)
        case .rain:
            synthesizeRain(left: &left, right: &right, count: totalFrames)
        case .fireplace:
            synthesizeFireplace(left: &left, right: &right, count: totalFrames, loopFrames: loopFrames)
        case .wind:
            synthesizeWind(left: &left, right: &right, count: totalFrames, loopFrames: loopFrames)
        }

        // 等功率首尾交叉淡变，确保循环接缝完全无咔嗒声。
        for index in 0..<fadeFrames {
            let t = Float(index) / Float(fadeFrames)
            let fadeIn = sin(t * Float.pi * 0.5)
            let fadeOut = cos(t * Float.pi * 0.5)
            left[index] = left[index] * fadeIn + left[loopFrames + index] * fadeOut
            right[index] = right[index] * fadeIn + right[loopFrames + index] * fadeOut
        }

        normalizeStereo(left: &left, right: &right, count: loopFrames, targetRMS: 0.15)

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(loopFrames)),
              let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(loopFrames)
        for index in 0..<loopFrames {
            channels[0][index] = left[index]
            channels[1][index] = right[index]
        }
        return buffer
    }

    private static func synthesizeStudyPink(left: inout [Float], right: inout [Float], count: Int) {
        var pinkL = VossPinkGenerator(seed: 0x570D_1E01)
        var pinkR = VossPinkGenerator(seed: 0x570D_1E02)
        var lpL: Float = 0
        var lpR: Float = 0
        let alpha: Float = 0.24
        for index in 0..<count {
            let rawL = pinkL.next()
            let rawR = pinkR.next()
            lpL += alpha * (rawL - lpL)
            lpR += alpha * (rawR - lpR)
            left[index] = lpL * 0.84 + lpR * 0.16
            right[index] = lpR * 0.84 + lpL * 0.16
        }
    }

    private static func synthesizeRain(left: inout [Float], right: inout [Float], count: Int) {
        var pinkL = VossPinkGenerator(seed: 0xBA1D_0001)
        var pinkR = VossPinkGenerator(seed: 0xBA1D_0002)
        var dropRNG = SplitMix64(seed: 0xBA1D_0003)

        // 双级柔和低通 + 轻度高通，去除超低频轰鸣与 >3.5kHz 刺耳嘶嘶杂音，呈现温润窗外细雨底幕。
        var hpStateL: Float = 0
        var hpStateR: Float = 0
        var lp1L: Float = 0
        var lp2L: Float = 0
        var lp1R: Float = 0
        var lp2R: Float = 0

        for index in 0..<count {
            let pL = pinkL.next()
            let pR = pinkR.next()

            // 高通去轰鸣（~110 Hz）
            hpStateL += 0.016 * (pL - hpStateL)
            hpStateR += 0.016 * (pR - hpStateR)
            let cleanL = pL - hpStateL
            let cleanR = pR - hpStateR

            // 二阶柔和低通（滚降高频刺耳嘶声）
            lp1L += 0.24 * (cleanL - lp1L)
            lp2L += 0.22 * (lp1L - lp2L)
            lp1R += 0.24 * (cleanR - lp1R)
            lp2R += 0.22 * (lp1R - lp2R)

            // 极缓自然雨势呼吸起伏
            let breath = 0.90 + 0.10 * sin(Float(2.0 * Double.pi * Double(index) / Double(max(count, 1))))
            left[index] = (lp2L * 0.78 + lp2R * 0.22) * breath
            right[index] = (lp2R * 0.78 + lp2L * 0.22) * breath
        }

        // 叠加柔和的滤波微雨滴（严格有界攻击-衰减包络，无未滤波白噪、无高频尖峰正弦）。
        let dropCount = Int(Double(count) / sampleRate * 9.0)
        for _ in 0..<dropCount {
            let start = Int(dropRNG.nextUnit() * Float(max(count - 2200, 1)))
            let duration = 500 + Int(dropRNG.nextUnit() * 1100)
            let amp = 0.018 + dropRNG.nextUnit() * 0.032
            let pan = 0.15 + dropRNG.nextUnit() * 0.70
            let gainL = amp * cos(pan * Float.pi * 0.5)
            let gainR = amp * sin(pan * Float.pi * 0.5)
            let decay = 5.5 / Float(duration)
            let attackFrames: Float = 55.0
            let cutoff: Float = 0.10 + dropRNG.nextUnit() * 0.14
            var dropLP1: Float = 0
            var dropLP2: Float = 0

            for step in 0..<duration where start + step < count {
                let attack = min(1.0, Float(step) / attackFrames)
                let env = attack * exp(-Float(step) * decay)
                let raw = dropRNG.nextSigned()
                dropLP1 += cutoff * (raw - dropLP1)
                dropLP2 += cutoff * (dropLP1 - dropLP2)
                let sample = dropLP2 * env
                left[start + step] += sample * gainL
                right[start + step] += sample * gainR
            }
        }

        // 软限幅防削波爆音
        for index in 0..<count {
            left[index] = tanh(left[index] * 1.15) * 0.87
            right[index] = tanh(right[index] * 1.15) * 0.87
        }
    }

    private static func synthesizeFireplace(left: inout [Float], right: inout [Float], count: Int, loopFrames: Int) {
        var rngL = SplitMix64(seed: 0xF1AE_0001)
        var rngR = SplitMix64(seed: 0xF1AE_0002)
        var crackleRNG = SplitMix64(seed: 0xF1AE_0003)
        var brownL: Float = 0
        var brownR: Float = 0
        var smoothL: Float = 0
        var smoothR: Float = 0

        for index in 0..<count {
            brownL = 0.992 * brownL + 0.055 * rngL.nextSigned()
            brownR = 0.992 * brownR + 0.055 * rngR.nextSigned()
            smoothL += 0.045 * (brownL - smoothL)
            smoothR += 0.045 * (brownR - smoothR)

            let phase = Float(2.0 * Double.pi * Double(index % loopFrames) / Double(loopFrames))
            let flickerL = 0.82 + 0.18 * sin(phase * 2.0) + 0.10 * sin(phase * 5.0 + 0.7)
            let flickerR = 0.82 + 0.18 * sin(phase * 2.0 + 0.5) + 0.10 * sin(phase * 3.0 + 1.3)

            left[index] = (smoothL * 0.82 + smoothR * 0.18) * flickerL
            right[index] = (smoothR * 0.82 + smoothL * 0.18) * flickerR
        }

        // 叠加稀疏柔和的木柴噼啪声。
        let crackleCount = Int(Double(count) / sampleRate * 7.5)
        for _ in 0..<crackleCount {
            let start = Int(crackleRNG.nextUnit() * Float(max(count - 900, 1)))
            let duration = 180 + Int(crackleRNG.nextUnit() * 520)
            let amp = 0.06 + crackleRNG.nextUnit() * 0.14
            let pan = 0.15 + crackleRNG.nextUnit() * 0.70
            let gainL = amp * cos(pan * Float.pi * 0.5)
            let gainR = amp * sin(pan * Float.pi * 0.5)
            var prev: Float = 0
            let decay = 6.5 / Float(duration)
            for step in 0..<duration where start + step < count {
                let white = crackleRNG.nextSigned()
                let hp = white - 0.82 * prev
                prev = white
                let env = exp(-Float(step) * decay)
                let sample = hp * env
                left[start + step] += sample * gainL
                right[start + step] += sample * gainR
            }
        }
    }

    private static func synthesizeWind(left: inout [Float], right: inout [Float], count: Int, loopFrames: Int) {
        var pinkL = VossPinkGenerator(seed: 0x01D0_0001)
        var pinkR = VossPinkGenerator(seed: 0x01D0_0002)
        var lp1L: Float = 0
        var lp2L: Float = 0
        var lp1R: Float = 0
        var lp2R: Float = 0

        for index in 0..<count {
            let phase = Float(2.0 * Double.pi * Double(index % loopFrames) / Double(loopFrames))
            let swellL = 0.5 + 0.5 * sin(phase * 1.0 + 0.2)
            let swellR = 0.5 + 0.5 * sin(phase * 1.0 + 1.1)
            let gustL = 0.5 + 0.5 * sin(phase * 2.0 + 0.8)
            let gustR = 0.5 + 0.5 * sin(phase * 3.0 + 0.4)

            let alphaL: Float = 0.035 + 0.085 * (0.65 * swellL + 0.35 * gustL)
            let alphaR: Float = 0.035 + 0.085 * (0.65 * swellR + 0.35 * gustR)

            let rawL = pinkL.next()
            let rawR = pinkR.next()

            lp1L += alphaL * (rawL - lp1L)
            lp2L += alphaL * (lp1L - lp2L)
            lp1R += alphaR * (rawR - lp1R)
            lp2R += alphaR * (lp1R - lp2R)

            let envL: Float = 0.55 + 0.45 * swellL
            let envR: Float = 0.55 + 0.45 * swellR

            left[index] = (lp2L * 0.80 + lp2R * 0.20) * envL
            right[index] = (lp2R * 0.80 + lp2L * 0.20) * envR
        }
    }

    private static func normalizeStereo(left: inout [Float], right: inout [Float], count: Int, targetRMS: Float) {
        guard count > 0 else { return }
        var sumSq: Double = 0
        for index in 0..<count {
            let l = Double(left[index])
            let r = Double(right[index])
            sumSq += l * l + r * r
        }
        let rms = Float(sqrt(sumSq / Double(count * 2)))
        guard rms > 0.0001 else { return }
        let gain = targetRMS / rms
        for index in 0..<count {
            left[index] = tanh(left[index] * gain) * 0.90
            right[index] = tanh(right[index] * gain) * 0.90
        }
    }
}
#endif

/// 音频会话中断处理决策结果。
enum SpeechInterruptionDecision: Equatable, Sendable {
    case ignore
    case pause
}

/// 集中式音频会话中断决策策略：
/// - 未开启「与其他音频同时播放」（`ignoresAudioFocus == false`）时，所有中断均暂停。
/// - 开启「与其他音频同时播放」且关闭「来电时暂停」时，忽略中断。
/// - 同时开启「与其他音频同时播放」与「来电时暂停」时，仅在实际存在活跃通话（CallKit）且非系统挂起/路由断开等非通话原因时暂停。
enum SpeechInterruptionPolicy {
    static func decision(
        ignoresAudioFocus: Bool,
        pausesForPhoneCalls: Bool,
        hasActivePhoneCall: Bool,
        isNonCallReason: Bool
    ) -> SpeechInterruptionDecision {
        if !ignoresAudioFocus {
            return .pause
        }
        guard pausesForPhoneCalls else {
            return .ignore
        }
        if isNonCallReason {
            return .ignore
        }
        return hasActivePhoneCall ? .pause : .ignore
    }
}

#if canImport(AVFoundation)
/// 统一氛围混音音频图：在共享 `AVAudioEngine` 中承载本地氛围白噪音循环节点，与朗读音频会话协同工作且互不抢占。
@MainActor
final class UnifiedSpeechAudioEngine {
    static let shared = UnifiedSpeechAudioEngine()
    static let graphFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!

    private var engine: AVAudioEngine?
    private var ambientPlayer: AVAudioPlayerNode?
    private var ambientMixer: AVAudioMixerNode?
    private var ambientVolume: Float = AmbientSoundKind.defaultVolume
    private(set) var isAmbientActive = false

    /// 当 `PureReadAudioPlaybackController` 持有 `AVAudioSession` 时为 `true`，避免氛围音独立修改音频会话或重复响应中断。
    var isCoordinatedExternally = false

    /// 引擎硬件配置变更（如蓝牙耳机切换）通知。
    var onConfigurationChanged: (() -> Void)?

    private let observerBag = LockedObserverBag()

    private init() {}

    deinit {
        observerBag.removeAll()
    }

    func setAmbientVolume(_ volume: Float) {
        let clamped = min(max(volume, 0), 1)
        ambientVolume = clamped
        ambientMixer?.outputVolume = clamped
    }

    func currentAmbientVolume() -> Float {
        ambientMixer?.outputVolume ?? ambientVolume
    }

    func playAmbientBuffer(_ buffer: AVAudioPCMBuffer, initialVolume: Float = 0) -> Bool {
        do {
            try ensureGraphRunning()
            guard let ambientPlayer, let ambientMixer else { return false }
            ambientPlayer.stop()
            ambientMixer.outputVolume = min(max(initialVolume, 0), 1)
            ambientPlayer.scheduleBuffer(buffer, at: nil, options: [.loops], completionHandler: nil)
            ambientPlayer.play()
            isAmbientActive = true
            return true
        } catch {
            isAmbientActive = false
            return false
        }
    }

    func pauseAmbient() {
        ambientPlayer?.pause()
        isAmbientActive = false
        stopEngineIfIdle()
    }

    func stopAmbient() {
        ambientPlayer?.stop()
        isAmbientActive = false
        stopEngineIfIdle()
    }

    func resetGraphAfterMediaReset() {
        ambientPlayer?.stop()
        engine?.stop()
        engine = nil
        ambientPlayer = nil
        ambientMixer = nil
        isAmbientActive = false
    }

    private func stopEngineIfIdle() {
        guard !isAmbientActive else { return }
        engine?.stop()
    }

    private func ensureGraphRunning() throws {
        if engine == nil {
            buildGraph()
        }
        guard let engine else { throw CocoaError(.fileReadUnknown) }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    private func buildGraph() {
        let newEngine = AVAudioEngine()
        let format = Self.graphFormat
        let newAmbientMixer = AVAudioMixerNode()
        let newAmbientPlayer = AVAudioPlayerNode()

        newEngine.attach(newAmbientMixer)
        newEngine.attach(newAmbientPlayer)
        newEngine.connect(newAmbientPlayer, to: newAmbientMixer, format: format)
        newEngine.connect(newAmbientMixer, to: newEngine.mainMixerNode, format: format)
        newAmbientMixer.outputVolume = ambientVolume
        newEngine.prepare()

        self.engine = newEngine
        self.ambientPlayer = newAmbientPlayer
        self.ambientMixer = newAmbientMixer

        #if os(iOS)
        let center = NotificationCenter.default
        observerBag.replace(key: "config", with: center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: newEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.engine?.stop()
                self.engine = nil
                self.ambientPlayer = nil
                self.ambientMixer = nil
                self.isAmbientActive = false
                self.onConfigurationChanged?()
            }
        })
        #endif
    }
}
#endif

/// 全局可混音氛围白噪音播放器：纯本地合成，接入统一 `UnifiedSpeechAudioEngine` 音频图，与朗读共享音频会话且互不中断。
@MainActor
final class AmbientNoisePlayer: ObservableObject {
    static let shared = AmbientNoisePlayer(useSharedAudioEngine: true)

    private let defaults: UserDefaults
    private let useSharedAudioEngine: Bool
    @Published var kind: AmbientSoundKind {
        didSet {
            AmbientSoundKind.save(kind, to: defaults)
        }
    }
    @Published var volume: Float {
        didSet {
            let clamped = AmbientSoundKind.clampedVolume(volume)
            if abs(clamped - volume) > 0.0001 {
                volume = clamped
                return
            }
            AmbientSoundKind.saveVolume(clamped, to: defaults)
            #if canImport(AVFoundation)
            applyVolume()
            #endif
        }
    }
    @Published private(set) var isPlaying = false

    #if canImport(AVFoundation)
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var bufferCache: [AmbientSoundKind: AVAudioPCMBuffer] = [:]
    private var activeKind: AmbientSoundKind = .off
    private var prepareTask: Task<Void, Never>?
    private var fadeTask: Task<Void, Never>?
    private var isDucked = false
    private let observerBag = LockedObserverBag()
    private var shouldResumeAfterInterruption = false
    #endif

    init(defaults: UserDefaults = .standard, useSharedAudioEngine: Bool = false) {
        self.defaults = defaults
        self.useSharedAudioEngine = useSharedAudioEngine
        self.kind = AmbientSoundKind.load(from: defaults)
        self.volume = AmbientSoundKind.loadVolume(from: defaults)
        #if os(iOS)
        observeAudioNotifications()
        if useSharedAudioEngine {
            let previous = UnifiedSpeechAudioEngine.shared.onConfigurationChanged
            UnifiedSpeechAudioEngine.shared.onConfigurationChanged = { [weak self] in
                previous?()
                guard let self, self.isPlaying, self.kind != .off else { return }
                self.startIfEnabled()
            }
        }
        #endif
    }

    deinit {
        #if canImport(AVFoundation)
        prepareTask?.cancel()
        fadeTask?.cancel()
        observerBag.removeAll()
        #endif
    }

    func setKind(_ newKind: AmbientSoundKind) {
        guard kind != newKind || (newKind == .off && isPlaying) else { return }
        kind = newKind
        if newKind == .off {
            stop()
        } else if isPlaying {
            startIfEnabled()
        }
    }

    func setVolume(_ newVolume: Float) {
        let clamped = AmbientSoundKind.clampedVolume(newVolume)
        volume = clamped
    }

    func startIfEnabled() {
        let requested = kind
        guard requested != .off else {
            stop()
            return
        }
        #if canImport(AVFoundation)
        if useSharedAudioEngine {
            if isPlaying, activeKind == requested, UnifiedSpeechAudioEngine.shared.isAmbientActive {
                applyVolume()
                return
            }
        } else if isPlaying, activeKind == requested, engine?.isRunning == true, playerNode?.isPlaying == true {
            applyVolume()
            return
        }
        prepareTask?.cancel()
        if let cached = bufferCache[requested] {
            playBuffer(cached, for: requested)
            return
        }
        prepareTask = Task { [weak self] in
            let generated = await Task.detached(priority: .userInitiated) {
                AmbientNoiseSynthesizer.makeStereoBuffer(kind: requested)
            }.value
            guard !Task.isCancelled, let self, self.kind == requested, let generated else { return }
            self.bufferCache[requested] = generated
            self.playBuffer(generated, for: requested)
        }
        #endif
    }

    func setDucked(_ ducked: Bool) {
        #if canImport(AVFoundation)
        guard isDucked != ducked else { return }
        isDucked = ducked
        guard isPlaying else { return }
        rampVolume(to: targetVolume(), duration: 0.35)
        #endif
    }

    func fadeOutAndStop(duration: TimeInterval = 0.8) {
        #if canImport(AVFoundation)
        guard isPlaying else { stop(); return }
        fadeTask?.cancel()
        let start = currentOutputVolume()
        let steps = max(Int(duration / 0.05), 1)
        fadeTask = Task { @MainActor [weak self] in
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, let self else { return }
                let ratio = Float(steps - step) / Float(steps)
                self.setOutputVolume(start * ratio)
            }
            guard !Task.isCancelled else { return }
            self?.stop()
        }
        #else
        stop()
        #endif
    }

    func stop(deactivateSession: Bool = true) {
        #if canImport(AVFoundation)
        prepareTask?.cancel()
        prepareTask = nil
        fadeTask?.cancel()
        fadeTask = nil
        shouldResumeAfterInterruption = false
        if useSharedAudioEngine {
            UnifiedSpeechAudioEngine.shared.stopAmbient()
        } else {
            playerNode?.stop()
            engine?.stop()
        }
        activeKind = .off
        #if os(iOS)
        if deactivateSession && (!useSharedAudioEngine || !UnifiedSpeechAudioEngine.shared.isCoordinatedExternally) {
            PureReadAudioSessionCoordinator.shared.release(owner: "ambient")
        }
        #endif
        #endif
        isPlaying = false
    }

    #if canImport(AVFoundation)
    private func playBuffer(_ buffer: AVAudioPCMBuffer, for targetKind: AmbientSoundKind) {
        #if os(iOS)
        ensureAudioSessionActive()
        #endif
        fadeTask?.cancel()

        if useSharedAudioEngine {
            guard UnifiedSpeechAudioEngine.shared.playAmbientBuffer(buffer, initialVolume: 0) else {
                isPlaying = false
                return
            }
            activeKind = targetKind
            isPlaying = true
            rampVolume(to: targetVolume(), duration: 0.45)
            return
        }

        let engine = ensureEngine(format: buffer.format)
        guard let playerNode else { return }

        playerNode.stop()
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                isPlaying = false
                return
            }
        }
        playerNode.volume = 0
        playerNode.scheduleBuffer(buffer, at: nil, options: [.loops], completionHandler: nil)
        playerNode.play()
        activeKind = targetKind
        isPlaying = true
        rampVolume(to: targetVolume(), duration: 0.45)
    }

    private func ensureEngine(format: AVAudioFormat) -> AVAudioEngine {
        if let engine, let playerNode {
            if !engine.attachedNodes.contains(playerNode) {
                engine.attach(playerNode)
                engine.connect(playerNode, to: engine.mainMixerNode, format: format)
            }
            return engine
        }
        let newEngine = AVAudioEngine()
        let newNode = AVAudioPlayerNode()
        newEngine.attach(newNode)
        newEngine.connect(newNode, to: newEngine.mainMixerNode, format: format)
        newEngine.prepare()
        self.engine = newEngine
        self.playerNode = newNode
        #if os(iOS)
        attachEngineConfigurationObserver(for: newEngine)
        #endif
        return newEngine
    }

    private func targetVolume() -> Float {
        var effective = isDucked ? volume * 0.72 : volume
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiMuteSpeech") {
            effective = 0
        }
        #endif
        return effective
    }

    private func currentOutputVolume() -> Float {
        if useSharedAudioEngine {
            return UnifiedSpeechAudioEngine.shared.currentAmbientVolume()
        }
        return playerNode?.volume ?? targetVolume()
    }

    private func setOutputVolume(_ value: Float) {
        if useSharedAudioEngine {
            UnifiedSpeechAudioEngine.shared.setAmbientVolume(value)
        } else {
            playerNode?.volume = value
        }
    }

    private func applyVolume() {
        fadeTask?.cancel()
        setOutputVolume(targetVolume())
    }

    private func rampVolume(to target: Float, duration: TimeInterval) {
        fadeTask?.cancel()
        let start = currentOutputVolume()
        guard duration > 0.04, abs(target - start) > 0.002 else {
            setOutputVolume(target)
            return
        }
        let steps = max(Int(duration / 0.05), 1)
        fadeTask = Task { @MainActor [weak self] in
            for step in 1...steps {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard !Task.isCancelled, let self else { return }
                let t = Float(step) / Float(steps)
                self.setOutputVolume(start + (target - start) * t)
            }
        }
    }
    #endif

    #if os(iOS)
    private func ensureAudioSessionActive() {
        // 朗读会话活跃时由 ReaderSpeechController 集中管理 AVAudioSession，避免覆盖其混音/专注策略。
        if useSharedAudioEngine, UnifiedSpeechAudioEngine.shared.isCoordinatedExternally { return }
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback {
            try? session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
        }
        if (try? session.setActive(true)) != nil {
            PureReadAudioSessionCoordinator.shared.acquire(owner: "ambient")
        }
    }

    private func attachEngineConfigurationObserver(for targetEngine: AVAudioEngine) {
        let center = NotificationCenter.default
        // Scope strictly to our own engine instance so offline AVAudioEngine instances
        // (such as pitch shifting) never trigger false ambient restarts.
        observerBag.replace(key: "config", with: center.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: targetEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying, self.kind != .off else { return }
                self.engine?.stop()
                self.engine = nil
                self.playerNode = nil
                self.startIfEnabled()
            }
        })
    }

    private func observeAudioNotifications() {
        let center = NotificationCenter.default
        observerBag.replace(key: "interruption", with: center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                self?.handleInterruption(rawType: rawType, rawOptions: rawOptions)
            }
        })
        observerBag.replace(key: "routeChange", with: center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, let rawReason,
                      AVAudioSession.RouteChangeReason(rawValue: rawReason) == .oldDeviceUnavailable else { return }
                if self.useSharedAudioEngine, UnifiedSpeechAudioEngine.shared.isCoordinatedExternally { return }
                if self.isPlaying { self.stop() }
            }
        })
        observerBag.replace(key: "mediaReset", with: center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.useSharedAudioEngine, UnifiedSpeechAudioEngine.shared.isCoordinatedExternally { return }
                let wasPlaying = self.isPlaying
                if self.useSharedAudioEngine {
                    UnifiedSpeechAudioEngine.shared.resetGraphAfterMediaReset()
                } else {
                    self.engine = nil
                    self.playerNode = nil
                }
                self.isPlaying = false
                if wasPlaying, self.kind != .off {
                    self.startIfEnabled()
                }
            }
        })
        #if !SWIFT_PACKAGE
        observerBag.replace(key: "background", with: center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                // 未与听书联动时的独立氛围音试听在退后台时自动静音并释放音频会话，避免后台偷跑耗电。
                if !self.useSharedAudioEngine || !UnifiedSpeechAudioEngine.shared.isCoordinatedExternally {
                    self.stop()
                }
            }
        })
        observerBag.replace(key: "memoryWarning", with: center.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Release inactive synthesized PCM buffers (~2.8MB each) under memory pressure.
                let keep = self.isPlaying ? self.activeKind : .off
                self.bufferCache = self.bufferCache.filter { $0.key == keep }
            }
        })
        #endif
    }

    private func handleInterruption(rawType: UInt?, rawOptions: UInt) {
        // 朗读控制器活跃期间由其集中响应中断并通过状态联动同步氛围音，消除双监听竞态。
        if useSharedAudioEngine, UnifiedSpeechAudioEngine.shared.isCoordinatedExternally { return }
        guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            shouldResumeAfterInterruption = isPlaying
            if isPlaying {
                if useSharedAudioEngine {
                    UnifiedSpeechAudioEngine.shared.pauseAmbient()
                } else {
                    playerNode?.pause()
                    engine?.pause()
                }
                isPlaying = false
            }
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            let resume = shouldResumeAfterInterruption
            shouldResumeAfterInterruption = false
            if resume, options.contains(.shouldResume), kind != .off {
                startIfEnabled()
            }
        @unknown default:
            break
        }
    }
    #endif
}

#if os(iOS) && !SWIFT_PACKAGE
/// 简洁的氛围白噪音选择与混音调节面板（弹窗载体），固定高度内部滚动，不拉成全屏。
struct AmbientSoundPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var player: AmbientNoisePlayer

    init(player: AmbientNoisePlayer = .shared) {
        self.player = player
    }

    var body: some View {
        ReadingNavigationStack {
            AmbientSoundPickerContent(player: player, usesReaderPanelCards: false)
                .background(ReadingTheme.canvas.ignoresSafeArea())
                .navigationTitle("背景氛围音")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
        .readingScrollableHalfSheet(fraction: 0.60)
    }
}

/// 可复用的氛围白噪音滚动内容视图，同时供阅读器底部面板与弹窗载体使用。
struct AmbientSoundPickerContent: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var player: AmbientNoisePlayer
    let usesReaderPanelCards: Bool

    init(player: AmbientNoisePlayer = .shared, usesReaderPanelCards: Bool = false) {
        self.player = player
        self.usesReaderPanelCards = usesReaderPanelCards
    }

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    private var cardFill: Color {
        if usesReaderPanelCards {
            return Color(uiColor: colorScheme == .dark ? .tertiarySystemBackground : .secondarySystemBackground)
        }
        return ReadingTheme.surface
    }

    private var iconInactiveFill: Color {
        if usesReaderPanelCards {
            return Color(uiColor: colorScheme == .dark ? .secondarySystemBackground : .systemBackground)
        }
        return ReadingTheme.groupedCanvas
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                statusHeader
                soundGrid
                volumeCard
                Text("纯本地实时合成，不消耗流量；朗读开启时自动伴奏混音，暂停或结束听书时自动静音。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .accessibilityIdentifier("ambient.scrollView")
        .onDisappear {
            // 非听书联动状态下的独立试听在面板关闭后自动静音，避免后台持续占用音频引擎。
            if !UnifiedSpeechAudioEngine.shared.isCoordinatedExternally, player.isPlaying {
                player.stop()
            }
        }
    }

    private var statusHeader: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(player.kind == .off ? iconInactiveFill : ReadingTheme.accentFill)
                    .frame(width: 44, height: 44)
                Image(systemName: player.kind.icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(player.kind == .off ? ReadingTheme.accent : ReadingTheme.onAccent)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(player.kind == .off ? "未开启氛围音" : player.kind.title)
                    .font(.headline)
                    .foregroundStyle(ReadingTheme.ink)
                Text(player.isPlaying ? "正在播放 · 混音音量 \(Int((player.volume * 100).rounded()))%" : player.kind.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Spacer(minLength: 8)

            if player.kind != .off {
                Button {
                    PRHaptics.tap()
                    if player.isPlaying {
                        player.stop()
                    } else {
                        player.startIfEnabled()
                    }
                } label: {
                    Label(player.isPlaying ? "静音" : "试听", systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.subheadline.weight(.medium))
                }
                .readingSecondaryButtonStyle()
                .controlSize(.small)
                .accessibilityIdentifier("ambient.togglePreview")
            }
        }
        .padding(14)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(ReadingTheme.separator, lineWidth: 0.5)
        }
    }

    private var soundGrid: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(AmbientSoundKind.allCases) { option in
                let selected = player.kind == option
                Button {
                    PRHaptics.tap()
                    player.setKind(option)
                    if option != .off {
                        player.startIfEnabled()
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: option.icon)
                                .font(.system(size: 18, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? ReadingTheme.onAccent : ReadingTheme.accent)
                                .frame(width: 34, height: 34)
                                .background(
                                    selected ? ReadingTheme.accentFill : iconInactiveFill,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(ReadingTheme.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        Text(option.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ReadingTheme.ink)
                            .lineLimit(1)
                        Text(option.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(cardFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                selected ? ReadingTheme.selectionBorder : ReadingTheme.separator,
                                lineWidth: selected ? 1.5 : 0.5
                            )
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("ambient.option.\(option.rawValue)")
            }
        }
    }

    private var volumeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("混音音量", systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ReadingTheme.ink)
                Spacer()
                Text("\(Int((player.volume * 100).rounded()))%")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.1")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(
                    value: Binding(
                        get: { Double(player.volume) },
                        set: { player.setVolume(Float($0)) }
                    ),
                    in: Double(AmbientSoundKind.volumeRange.lowerBound)...Double(AmbientSoundKind.volumeRange.upperBound),
                    step: 0.01
                )
                .tint(ReadingTheme.accent)
                .disabled(player.kind == .off)
                .accessibilityLabel("氛围音混音音量")
                .accessibilityIdentifier("ambient.volumeSlider")
                Image(systemName: "speaker.wave.3")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(16)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(ReadingTheme.separator, lineWidth: 0.5)
        }
        .opacity(player.kind == .off ? 0.55 : 1.0)
    }
}
#endif
