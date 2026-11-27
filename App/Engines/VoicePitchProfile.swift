import Accelerate
import Foundation

struct VoicePitchProfile: Codable, Sendable {
    static let sampleRate = 16_000
    static let algorithmVersion = 2
    var hz: Double?
    var voicedRatio: Double
    var time = Date()
    var version: Int? = Self.algorithmVersion

    private enum CodingKeys: String, CodingKey { case hz, voicedRatio, time, version }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(hz, forKey: .hz)
        try values.encode(voicedRatio, forKey: .voicedRatio)
        try values.encode(time, forKey: .time)
        try values.encodeIfPresent(version, forKey: .version)
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }

    static func measure(_ samples: [Float]) -> Self {
        let minimumHz = 60.0, maximumHz = 500.0
        let frame = Int(ceil(2.5 * Double(sampleRate) / minimumHz))
        let step = sampleRate / 100
        let minLag = Int(Double(sampleRate) / maximumHz)
        let maxLag = Int(ceil(Double(sampleRate) / minimumHz))
        guard samples.count >= frame else { return .init(hz: nil, voicedRatio: 0) }

        var pitches: [Double] = []
        var active = 0
        samples.withUnsafeBufferPointer { (samples: UnsafeBufferPointer<Float>) -> Void in
            guard let base = samples.baseAddress else { return }
            let starts = stride(from: 0, through: samples.count - frame, by: step)
            let rms = starts.map { start in
                (Double(energy(base + start, count: frame)) / Double(frame)).squareRoot()
            }
            // Frames quieter than one tenth of the sample's median RMS count as silence.
            let silence = max(0.000001, (median(rms) ?? 0) * 0.1)
            var correlation = [Float](repeating: 0, count: maxLag + 2)
            for (start, volume) in zip(starts, rms) where volume > silence {
                active += 1
                if let hz = pitch(base + start, frame: frame, lags: minLag...maxLag, correlation: &correlation),
                   (minimumHz...maximumHz).contains(hz) {
                    pitches.append(hz)
                }
            }
        }
        let ratio = active == 0 ? 0 : Double(pitches.count) / Double(active)
        return .init(hz: pitches.count >= 30 ? median(pitches) : nil, voicedRatio: ratio)
    }

    private static func energy(_ signal: UnsafePointer<Float>, count: Int) -> Float {
        var power: Float = 0
        vDSP_svesq(signal, 1, &power, vDSP_Length(count))
        return power
    }

    private static func pitch(_ signal: UnsafePointer<Float>, frame: Int, lags: ClosedRange<Int>,
                              correlation: inout [Float]) -> Double? {
        for lag in (lags.lowerBound - 1)...(lags.upperBound + 1) {
            let count = frame - lag
            let leftPower = energy(signal, count: count)
            let rightPower = energy(signal + lag, count: count)
            let scale = leftPower.squareRoot() * rightPower.squareRoot()
            var dot: Float = 0
            vDSP_dotpr(signal, 1, signal + lag, 1, &dot, vDSP_Length(count))
            correlation[lag] = scale > 0 ? dot / scale : 0
        }
        guard let lag = lags.first(where: { index in
            correlation[index] > 0.85 &&
            correlation[index] >= correlation[index - 1] &&
            correlation[index] >= correlation[index + 1]
        }) else { return nil }
        let left = Double(correlation[lag - 1])
        let center = Double(correlation[lag])
        let right = Double(correlation[lag + 1])
        let curvature = left - 2 * center + right
        let correction = curvature < 0 ? (left - right) / (2 * curvature) : 0
        let offset = max(-0.5, min(0.5, correction))
        return Double(sampleRate) / (Double(lag) + offset)
    }
}

#if os(iOS) && !SWIFT_PACKAGE
import AVFoundation
import os

@MainActor enum VoicePitchMeasurement {
    private static let logger = Logger(subsystem: "top.wmgx.purereader", category: "VoicePitch")
    private static let sample = "今天天气不错，我们一起去城外走走吧。"
    private static let failureCooldownSeconds: TimeInterval = 600
    private static var pending: Task<Void, Never>?
    private static var transientFailures: [String: Date] = [:]

    private static func failureKey(engineKey: String, id: String) -> String {
        engineKey + "\u{0}" + id
    }

    private static func isInFailureCooldown(engineKey: String, id: String, now: Date = Date()) -> Bool {
        let key = failureKey(engineKey: engineKey, id: id)
        guard let failedAt = transientFailures[key] else { return false }
        if now.timeIntervalSince(failedAt) >= failureCooldownSeconds {
            transientFailures.removeValue(forKey: key)
            return false
        }
        return true
    }

    static func profiles(_ engineKey: String) -> [String: VoicePitchProfile] {
        guard let data = UserDefaults.standard.data(forKey: "voicePitch." + engineKey) else { return [:] }
        let stored = (try? JSONDecoder().decode([String: VoicePitchProfile].self, from: data)) ?? [:]
        return stored.filter { $0.value.version == VoicePitchProfile.algorithmVersion }
    }

    @discardableResult
    static func enqueue(
        audioFetcher: (@Sendable (_ voiceId: String, _ text: String) async throws -> Data)? = nil,
        engineKey: String,
        ids: [String],
        finished: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        let previous = pending
        let task = Task(priority: .utility) {
            await previous?.value
            var profiles = profiles(engineKey)
            for id in ids where profiles[id] == nil && !isInFailureCooldown(engineKey: engineKey, id: id) {
                let samples: [Float]
                if let audioFetcher {
                    samples = await remoteSamples(fetcher: audioFetcher, voice: id)
                } else {
                    samples = await systemSamples(voice: id)
                }
                // Do not permanently poison UserDefaults with hz=nil on transient network/synthesis failures,
                // but cool down failed voices in memory so a broken voice never loops or stalls casting.
                guard !samples.isEmpty else {
                    transientFailures[failureKey(engineKey: engineKey, id: id)] = Date()
                    logger.warning("声音=\(id, privacy: .public) 采样为空，已进入冷却稍后重试")
                    continue
                }
                transientFailures.removeValue(forKey: failureKey(engineKey: engineKey, id: id))
                let profile = await Task.detached(priority: .utility) { VoicePitchProfile.measure(samples) }.value
                profiles[id] = profile
                if let data = try? JSONEncoder().encode(profiles) {
                    UserDefaults.standard.set(data, forKey: "voicePitch." + engineKey)
                }
                let hz = profile.hz.map { String(format: "%.1f", $0) } ?? "—"
                logger.info("声音=\(id, privacy: .public) 音高=\(hz, privacy: .public)Hz 浊音=\(String(format: "%.3f", profile.voicedRatio), privacy: .public)")
            }
            finished()
        }
        pending = task
        return task
    }

    private nonisolated static func remoteSamples(
        fetcher: @Sendable (String, String) async throws -> Data,
        voice: String
    ) async -> [Float] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let data = try await fetcher(voice, sample)
            try data.write(to: url)
            let file = try AVAudioFile(forReading: url)
            guard let capacity = AVAudioFrameCount(exactly: file.length), capacity > 0,
                  let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity) else { return [] }
            try file.read(into: pcm)
            return resample(pcm)
        } catch { return [] }
    }

    private static func systemSamples(voice: String) async -> [Float] {
        guard let voice = AVSpeechSynthesisVoice(identifier: voice) else { return [] }
        let synth = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: sample)
        utterance.voice = voice
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        let callback: AVSpeechSynthesizer.BufferCallback = makeCallback(continuation)
        synth.write(utterance, toBufferCallback: callback)
        var samples: [Float] = []
        for await chunk in stream { samples += chunk }
        withExtendedLifetime(synth) {}
        return samples
    }

    private nonisolated static func makeCallback(_ continuation: AsyncStream<[Float]>.Continuation) -> AVSpeechSynthesizer.BufferCallback {
        return { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { continuation.finish(); return }
            guard pcm.frameLength > 1 else { continuation.finish(); return }
            continuation.yield(resample(pcm))
        }
    }

    private nonisolated static func resample(_ pcm: AVAudioPCMBuffer) -> [Float] {
        guard pcm.frameLength > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: Double(VoicePitchProfile.sampleRate), channels: 1)
        else { return [] }
        if pcm.format == format, let channel = pcm.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: channel, count: Int(pcm.frameLength)))
        }
        guard let converter = AVAudioConverter(from: pcm.format, to: format),
              let capacity = AVAudioFrameCount(exactly: ceil(Double(pcm.frameLength) * format.sampleRate / pcm.format.sampleRate) + 32),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return [] }
        var sent = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, status in
            status.pointee = sent ? .endOfStream : .haveData
            if sent { return nil }
            sent = true
            return pcm
        }
        guard status != .error, let channel = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}
#endif
