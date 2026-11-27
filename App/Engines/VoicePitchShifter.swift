import Foundation
#if canImport(AVFoundation)
@preconcurrency import AVFoundation
#endif
import PureReadFoundation

/// 本地音高与语速微调变体，用于在不增加外部 TTS 音色的前提下区分同性别多角色。
struct VoicePitchVariant: Codable, Hashable, Sendable {
    static let semitoneRange: ClosedRange<Float> = -3.5...3.5
    static let rateRange: ClosedRange<Float> = 0.90...1.10

    let baseVoiceID: String
    let semitones: Float
    let rateMultiplier: Float

    var isIdentity: Bool {
        abs(semitones) < 0.05 && abs(rateMultiplier - 1.0) < 0.01
    }

    /// 供 `AVAudioUnitTimePitch.pitch` 使用的音分偏移（1 半音 = 100 音分）。
    var pitchCents: Float {
        semitones * 100
    }

    /// 供 `AVSpeechUtterance.pitchMultiplier` 使用的等效基频倍率。
    var systemPitchMultiplier: Float {
        min(max(pow(2.0, semitones / 12.0), 0.5), 2.0)
    }

    /// 用于缓存与去重的稳定槽位标识。
    var slotKey: String {
        let semiBucket = Int((semitones * 10).rounded())
        let rateBucket = Int((rateMultiplier * 100).rounded())
        return "\(baseVoiceID)#\(semiBucket)#\(rateBucket)"
    }

    private static let encodedSeparator = "\u{1F}pitch="

    /// 将音高与语速微调编码到音色标识中；原声直接返回原始 `baseVoiceID`，保证零侵入兼容。
    var encodedVoiceID: String {
        guard !isIdentity else { return baseVoiceID }
        let semi = String(format: "%.2f", semitones)
        let rate = String(format: "%.3f", rateMultiplier)
        return "\(baseVoiceID)\(Self.encodedSeparator)\(semi),\(rate)"
    }

    static func decode(_ value: String?) -> VoicePitchVariant? {
        guard let value, let marker = value.range(of: Self.encodedSeparator) else { return nil }
        let base = String(value[..<marker.lowerBound])
        let payload = value[marker.upperBound...].split(separator: ",")
        guard !base.isEmpty, payload.count == 2,
              let semi = Float(payload[0]), let rate = Float(payload[1]) else { return nil }
        let variant = VoicePitchVariant(baseVoiceID: base, semitones: semi, rateMultiplier: rate)
        return variant.isIdentity ? nil : variant
    }

    static func rawVoiceID(_ value: String?) -> String? {
        guard let value else { return nil }
        guard let marker = value.range(of: Self.encodedSeparator) else { return value }
        return String(value[..<marker.lowerBound])
    }

    init(baseVoiceID: String, semitones: Float = 0, rateMultiplier: Float = 1.0) {
        self.baseVoiceID = baseVoiceID
        let safeSemitones = semitones.isFinite ? semitones : 0
        let safeRate = rateMultiplier.isFinite ? rateMultiplier : 1.0
        self.semitones = min(max(safeSemitones, Self.semitoneRange.lowerBound), Self.semitoneRange.upperBound)
        self.rateMultiplier = min(max(safeRate, Self.rateRange.lowerBound), Self.rateRange.upperBound)
    }

    static func identity(_ baseVoiceID: String) -> VoicePitchVariant {
        VoicePitchVariant(baseVoiceID: baseVoiceID, semitones: 0, rateMultiplier: 1.0)
    }
}

/// 当章节内同性别发言角色多于可用音色时，基于年龄与频次自动分配细微音高/语速偏移，消除声线撞车。
enum VoicePoolExpander {
    static let enabledKey = "speechVoicePitchExpansion"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    struct RoleDescriptor: Hashable, Sendable {
        let name: String
        let gender: DialogueGender
        let age: DialogueAge
        let lineCount: Int
        let preferredVoiceID: String?
        let isManualVoice: Bool

        init(
            name: String,
            gender: DialogueGender = .unknown,
            age: DialogueAge = .unknown,
            lineCount: Int = 1,
            preferredVoiceID: String? = nil,
            isManualVoice: Bool = false
        ) {
            self.name = name
            self.gender = gender
            self.age = age
            self.lineCount = max(lineCount, 0)
            self.preferredVoiceID = preferredVoiceID
            self.isManualVoice = isManualVoice
        }
    }

    private struct PitchOffset: Hashable, Sendable {
        let semitones: Float
        let rateMultiplier: Float
        var bucket: Int { Int((semitones * 10).rounded()) }
    }

    private struct SlotKey: Hashable, Sendable {
        let voiceID: String
        let bucket: Int
    }

    /// 为同一性别（或单组）角色列表与可用基音色池计算不撞车的音高/语速变体。
    /// `availableVoices` 若已按基频从低到高排序，会自动按年龄段（老年偏低、少儿偏高）进行自然匹配。
    static func expand(
        roles: [RoleDescriptor],
        availableVoices: [String],
        enabled: Bool = true
    ) -> [String: VoicePitchVariant] {
        var baseVoices: [String] = []
        var seenVoices = Set<String>()
        for id in availableVoices where !id.isEmpty && seenVoices.insert(id).inserted {
            baseVoices.append(id)
        }

        let orderedRoles = roles.sorted { lhs, rhs in
            if lhs.isManualVoice != rhs.isManualVoice { return lhs.isManualVoice }
            if lhs.lineCount != rhs.lineCount { return lhs.lineCount > rhs.lineCount }
            return lhs.name < rhs.name
        }

        var result: [String: VoicePitchVariant] = [:]
        var usedSlots = Set<SlotKey>()
        var voiceUsage: [String: Int] = [:]

        // 1. 保留用户手动指定的角色声音，并占用其原声槽位避免自动角色与之撞车。
        for role in orderedRoles where role.isManualVoice {
            guard let manual = role.preferredVoiceID, !manual.isEmpty else { continue }
            result[role.name] = .identity(manual)
            usedSlots.insert(SlotKey(voiceID: manual, bucket: 0))
            voiceUsage[manual, default: 0] += 1
        }

        guard !baseVoices.isEmpty else {
            for role in orderedRoles where result[role.name] == nil {
                if let preferred = role.preferredVoiceID, !preferred.isEmpty {
                    result[role.name] = .identity(preferred)
                }
            }
            return result
        }

        // 2. 未启用扩声时，仅分配原始音色，不做音高/语速偏移。
        if !enabled {
            for (index, role) in orderedRoles.enumerated() where result[role.name] == nil {
                let voice: String
                if let preferred = role.preferredVoiceID, !preferred.isEmpty {
                    voice = preferred
                } else {
                    voice = baseVoices[index % baseVoices.count]
                }
                result[role.name] = .identity(voice)
            }
            return result
        }

        // 3. 启用扩声：先尽量为高频核心角色分配原声（0 半音），超出音色数量后再分配自然的音高微调槽位。
        for role in orderedRoles where result[role.name] == nil {
            let target = targetVoiceIndex(for: role.age, voiceCount: baseVoices.count)

            if let preferred = role.preferredVoiceID,
               baseVoices.contains(preferred),
               !usedSlots.contains(SlotKey(voiceID: preferred, bucket: 0)) {
                result[role.name] = .identity(preferred)
                usedSlots.insert(SlotKey(voiceID: preferred, bucket: 0))
                voiceUsage[preferred, default: 0] += 1
                continue
            }

            let freeIdentity = baseVoices.enumerated()
                .filter { !usedSlots.contains(SlotKey(voiceID: $0.element, bucket: 0)) }
                .min { lhs, rhs in
                    let leftDist = abs(Double(lhs.offset) - target)
                    let rightDist = abs(Double(rhs.offset) - target)
                    if leftDist != rightDist { return leftDist < rightDist }
                    return lhs.offset < rhs.offset
                }

            if let freeIdentity {
                let voice = freeIdentity.element
                result[role.name] = .identity(voice)
                usedSlots.insert(SlotKey(voiceID: voice, bucket: 0))
                voiceUsage[voice, default: 0] += 1
                continue
            }

            // 所有基音色原声槽位已被占用，按使用次数均衡 + 年龄基频亲和度挑选变体槽位。
            let rankedVoices = baseVoices.enumerated().sorted { lhs, rhs in
                let leftUse = voiceUsage[lhs.element, default: 0]
                let rightUse = voiceUsage[rhs.element, default: 0]
                if leftUse != rightUse { return leftUse < rightUse }
                let leftDist = abs(Double(lhs.offset) - target)
                let rightDist = abs(Double(rhs.offset) - target)
                if leftDist != rightDist { return leftDist < rightDist }
                return lhs.offset < rhs.offset
            }.map(\.element)

            let candidateOffsets = offsets(for: role.age) + fallbackOffsets
            var assigned: VoicePitchVariant?

            outer: for voice in rankedVoices {
                for offset in candidateOffsets {
                    let key = SlotKey(voiceID: voice, bucket: offset.bucket)
                    if !usedSlots.contains(key) {
                        assigned = VoicePitchVariant(
                            baseVoiceID: voice,
                            semitones: offset.semitones,
                            rateMultiplier: offset.rateMultiplier
                        )
                        usedSlots.insert(key)
                        voiceUsage[voice, default: 0] += 1
                        break outer
                    }
                }
            }

            if let assigned {
                result[role.name] = assigned
            } else {
                let fallbackVoice = rankedVoices[0]
                let fallbackOffset = offsets(for: role.age).first ?? PitchOffset(semitones: -1.0, rateMultiplier: 0.99)
                result[role.name] = VoicePitchVariant(
                    baseVoiceID: fallbackVoice,
                    semitones: fallbackOffset.semitones,
                    rateMultiplier: fallbackOffset.rateMultiplier
                )
                voiceUsage[fallbackVoice, default: 0] += 1
            }
        }

        return result
    }

    /// 结合角色名册、本章发言频次与实测音高档案，为章节内的角色按性别分组生成音高微调变体。
    static func chapterVariants(
        roster: [String: DialogueAIStore.Role],
        counts: [String: Int],
        engineKey: String,
        candidates: [DialogueVoiceOption],
        profiles: [String: VoicePitchProfile],
        preferred: [String: String],
        enabled: Bool = isEnabled()
    ) -> [String: VoicePitchVariant] {
        let groupedVoices = Dictionary(grouping: candidates) { option -> DialogueGender in
            if option.gender != .unknown { return option.gender }
            if let hz = profiles[option.id]?.hz { return hz < 165 ? .male : .female }
            return option.defaultGender ?? .unknown
        }.mapValues { voices -> [String] in
            let measured = voices.compactMap { voice -> (Double, String)? in
                guard let hz = profiles[voice.id]?.hz else { return nil }
                return (hz, voice.id)
            }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.1)
            let unmeasured = voices.filter { profiles[$0.id]?.hz == nil }.map(\.id).sorted()
            return measured + unmeasured
        }

        let allVoices = candidates.map(\.id)
        let descriptors: [RoleDescriptor] = counts.keys.compactMap { name in
            guard let role = roster[name] else { return nil }
            let gender = role.gender ?? role.character.sex
            let manual = role.voices[engineKey]
            return RoleDescriptor(
                name: role.character.name,
                gender: gender,
                age: role.age,
                lineCount: counts[name, default: 0],
                preferredVoiceID: manual ?? preferred[role.character.name],
                isManualVoice: manual != nil
            )
        }

        var output: [String: VoicePitchVariant] = [:]
        let byGender = Dictionary(grouping: descriptors, by: \.gender)
        for gender in DialogueGender.allCases {
            guard let group = byGender[gender], !group.isEmpty else { continue }
            let pool = (groupedVoices[gender]?.isEmpty == false ? groupedVoices[gender] : nil) ?? allVoices
            let assigned = expand(roles: group, availableVoices: pool, enabled: enabled)
            for (name, variant) in assigned {
                output[name] = variant
            }
        }
        return output
    }

    private static func targetVoiceIndex(for age: DialogueAge, voiceCount: Int) -> Double {
        guard voiceCount > 1 else { return 0 }
        let top = Double(voiceCount - 1)
        switch age {
        case .child, .teen: return top
        case .young: return top * 0.65
        case .adult, .unknown: return top * 0.35
        case .elder: return 0
        }
    }

    private static func offsets(for age: DialogueAge) -> [PitchOffset] {
        switch age {
        case .child:
            return [
                PitchOffset(semitones: 2.8, rateMultiplier: 1.06),
                PitchOffset(semitones: 2.0, rateMultiplier: 1.04),
                PitchOffset(semitones: 3.2, rateMultiplier: 1.08),
                PitchOffset(semitones: 1.4, rateMultiplier: 1.03),
                PitchOffset(semitones: 1.0, rateMultiplier: 1.02),
                PitchOffset(semitones: -1.0, rateMultiplier: 1.01)
            ]
        case .teen:
            return [
                PitchOffset(semitones: 1.8, rateMultiplier: 1.04),
                PitchOffset(semitones: 2.6, rateMultiplier: 1.05),
                PitchOffset(semitones: 1.0, rateMultiplier: 1.02),
                PitchOffset(semitones: 3.0, rateMultiplier: 1.06),
                PitchOffset(semitones: -1.0, rateMultiplier: 1.01),
                PitchOffset(semitones: -1.8, rateMultiplier: 0.99)
            ]
        case .young:
            return [
                PitchOffset(semitones: 1.8, rateMultiplier: 1.03),
                PitchOffset(semitones: 1.0, rateMultiplier: 1.02),
                PitchOffset(semitones: -1.0, rateMultiplier: 0.98),
                PitchOffset(semitones: 2.6, rateMultiplier: 1.05),
                PitchOffset(semitones: -1.8, rateMultiplier: 0.96),
                PitchOffset(semitones: 3.0, rateMultiplier: 1.06)
            ]
        case .adult:
            return [
                PitchOffset(semitones: -1.0, rateMultiplier: 0.99),
                PitchOffset(semitones: 1.0, rateMultiplier: 1.01),
                PitchOffset(semitones: -1.8, rateMultiplier: 0.96),
                PitchOffset(semitones: 1.8, rateMultiplier: 1.03),
                PitchOffset(semitones: -2.8, rateMultiplier: 0.94),
                PitchOffset(semitones: 3.0, rateMultiplier: 1.05)
            ]
        case .elder:
            return [
                PitchOffset(semitones: -1.8, rateMultiplier: 0.94),
                PitchOffset(semitones: -2.8, rateMultiplier: 0.91),
                PitchOffset(semitones: -1.0, rateMultiplier: 0.96),
                PitchOffset(semitones: -3.2, rateMultiplier: 0.90),
                PitchOffset(semitones: 1.0, rateMultiplier: 0.95),
                PitchOffset(semitones: 1.8, rateMultiplier: 0.97)
            ]
        case .unknown:
            return [
                PitchOffset(semitones: -1.0, rateMultiplier: 0.99),
                PitchOffset(semitones: 1.0, rateMultiplier: 1.02),
                PitchOffset(semitones: -1.8, rateMultiplier: 0.96),
                PitchOffset(semitones: 1.8, rateMultiplier: 1.03),
                PitchOffset(semitones: -2.8, rateMultiplier: 0.94),
                PitchOffset(semitones: 3.0, rateMultiplier: 1.05)
            ]
        }
    }

    private static let fallbackOffsets: [PitchOffset] = [
        PitchOffset(semitones: 2.4, rateMultiplier: 1.04),
        PitchOffset(semitones: -2.4, rateMultiplier: 0.95),
        PitchOffset(semitones: 3.4, rateMultiplier: 1.07),
        PitchOffset(semitones: -3.4, rateMultiplier: 0.91),
        PitchOffset(semitones: 0.6, rateMultiplier: 1.01),
        PitchOffset(semitones: -0.6, rateMultiplier: 0.99)
    ]
}

#if canImport(AVFoundation)
/// 基于 `AVAudioEngine` 离线渲染的本地音高与语速处理器，将 MP3/WAV/M4A 音频数据转为变调 WAV 数据。
final class LocalAudioPitchProcessor: Sendable {
    static let shared = LocalAudioPitchProcessor()

    init() {}

    /// 异步执行离线变调，避免阻塞主线程。
    func processAsync(_ data: Data, variant: VoicePitchVariant, fileExtension: String? = nil) async -> Data {
        guard !variant.isIdentity, !data.isEmpty else { return data }
        return await Task.detached(priority: .userInitiated) { [self] in
            self.process(data, variant: variant, fileExtension: fileExtension)
        }.value
    }

    /// 同步离线变调：若变体为原声或渲染异常，安全回退返回原始音频数据。
    func process(_ data: Data, variant: VoicePitchVariant, fileExtension: String? = nil) -> Data {
        guard !variant.isIdentity, !data.isEmpty else { return data }

        let tempDir = FileManager.default.temporaryDirectory
        let token = UUID().uuidString
        let ext = fileExtension ?? Self.detectExtension(from: data)
        let inputURL = tempDir.appendingPathComponent("pureread-pitch-in-\(token).\(ext)")

        defer {
            try? FileManager.default.removeItem(at: inputURL)
        }

        do {
            try data.write(to: inputURL, options: .atomic)
            let inputFile = try AVAudioFile(forReading: inputURL)
            guard inputFile.length > 0,
                  let inputFrameCount = AVAudioFrameCount(exactly: inputFile.length),
                  let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFile.processingFormat, frameCapacity: inputFrameCount) else {
                return data
            }
            try inputFile.read(into: inputBuffer)
            guard inputBuffer.frameLength > 0 else { return data }

            let format = inputFile.processingFormat
            let maxFrames: AVAudioFrameCount = 4096
            let engine = AVAudioEngine()
            // 先切换为离线手动渲染模式，再构建节点图，避免绑定硬件音频设备干扰正在播放的朗读会话。
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: maxFrames)

            let player = AVAudioPlayerNode()
            let timePitch = AVAudioUnitTimePitch()
            timePitch.pitch = variant.pitchCents
            timePitch.rate = variant.rateMultiplier
            timePitch.overlap = 8.0

            engine.attach(player)
            engine.attach(timePitch)
            engine.connect(player, to: timePitch, format: format)
            engine.connect(timePitch, to: engine.mainMixerNode, format: format)
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)

            try engine.start()
            player.scheduleBuffer(inputBuffer, at: nil, options: [], completionHandler: nil)
            player.play()

            let tailFrames = AVAudioFramePosition(format.sampleRate * 0.12)
            let targetFrames = AVAudioFramePosition(ceil(Double(inputBuffer.frameLength) / Double(variant.rateMultiplier))) + tailFrames

            guard let renderBuffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: maxFrames) else {
                player.stop()
                engine.stop()
                return data
            }

            let channelCount = max(Int(format.channelCount), 1)
            let sampleRate = UInt32(max(format.sampleRate.rounded(), 8000))
            // Encode 16-bit PCM WAV directly in memory without creating a second temporary disk file.
            var pcmPayload = Data()
            pcmPayload.reserveCapacity(Int(targetFrames) * channelCount * 2)

            var retryGuard = 0
            while engine.manualRenderingSampleTime < targetFrames {
                let remaining = targetFrames - engine.manualRenderingSampleTime
                let framesToRender = min(maxFrames, AVAudioFrameCount(max(remaining, 1)))
                let status = try engine.renderOffline(framesToRender, to: renderBuffer)
                switch status {
                case .success:
                    let count = Int(renderBuffer.frameLength)
                    if count > 0, let channels = renderBuffer.floatChannelData {
                        var interleaved = [Int16](repeating: 0, count: count * channelCount)
                        for frame in 0..<count {
                            for ch in 0..<channelCount {
                                let clamped = max(-1.0, min(1.0, channels[ch][frame]))
                                interleaved[frame * channelCount + ch] = Int16((clamped * 32767.0).rounded())
                            }
                        }
                        interleaved.withUnsafeBufferPointer { ptr in
                            if let base = ptr.baseAddress {
                                pcmPayload.append(UnsafeRawPointer(base).assumingMemoryBound(to: UInt8.self), count: ptr.count * 2)
                            }
                        }
                    }
                case .insufficientDataFromInputNode:
                    break
                case .cannotDoInCurrentContext:
                    retryGuard += 1
                    if retryGuard > 16 {
                        player.stop()
                        engine.stop()
                        return data
                    }
                    continue
                case .error:
                    player.stop()
                    engine.stop()
                    return data
                @unknown default:
                    player.stop()
                    engine.stop()
                    return data
                }
                if status == .insufficientDataFromInputNode {
                    break
                }
            }

            player.stop()
            engine.stop()

            guard !pcmPayload.isEmpty else { return data }
            return Self.wrapPCMAsWAV(pcmPayload, sampleRate: sampleRate, channels: UInt16(channelCount), bitsPerSample: 16)
        } catch {
            return data
        }
    }

    private static func wrapPCMAsWAV(_ pcm: Data, sampleRate: UInt32, channels: UInt16, bitsPerSample: UInt16) -> Data {
        let dataSize = UInt32(min(pcm.count, Int(UInt32.max - 36)))
        let chunkSize = 36 + dataSize
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        var wav = Data(capacity: 44 + pcm.count)
        wav.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        var le = chunkSize.littleEndian
        wav.append(Data(bytes: &le, count: 4))
        wav.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        wav.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        var subchunk1: UInt32 = UInt32(16).littleEndian
        wav.append(Data(bytes: &subchunk1, count: 4))
        var audioFormat: UInt16 = UInt16(1).littleEndian
        wav.append(Data(bytes: &audioFormat, count: 2))
        var ch = channels.littleEndian
        wav.append(Data(bytes: &ch, count: 2))
        var sr = sampleRate.littleEndian
        wav.append(Data(bytes: &sr, count: 4))
        var br = byteRate.littleEndian
        wav.append(Data(bytes: &br, count: 4))
        var ba = blockAlign.littleEndian
        wav.append(Data(bytes: &ba, count: 2))
        var bps = bitsPerSample.littleEndian
        wav.append(Data(bytes: &bps, count: 2))
        wav.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        var subchunk2 = dataSize.littleEndian
        wav.append(Data(bytes: &subchunk2, count: 4))
        wav.append(pcm)
        return wav
    }

    /// 供 `AVAudioEngine` 实时播放使用的解码器：将压缩音频（MP3/M4A/AAC/WAV/FLAC）解码为目标标准 PCM 缓冲，
    /// 由共享管线中的 `AVAudioUnitTimePitch` 实时变调，避免向磁盘渲染体积膨胀 10× 的离线 WAV。
    func decodeToPCMBuffer(
        _ data: Data,
        targetFormat: AVAudioFormat? = nil,
        fileExtension: String? = nil
    ) -> AVAudioPCMBuffer? {
        guard !data.isEmpty else { return nil }
        let tempDir = FileManager.default.temporaryDirectory
        let token = UUID().uuidString
        let ext = fileExtension ?? Self.detectExtension(from: data)
        let inputURL = tempDir.appendingPathComponent("pureread-decode-\(token).\(ext)")
        defer { try? FileManager.default.removeItem(at: inputURL) }

        do {
            try data.write(to: inputURL)
            let inputFile = try AVAudioFile(forReading: inputURL)
            guard inputFile.length > 0,
                  let inputFrameCount = AVAudioFrameCount(exactly: inputFile.length),
                  let inputBuffer = AVAudioPCMBuffer(
                      pcmFormat: inputFile.processingFormat,
                      frameCapacity: inputFrameCount
                  ) else {
                return nil
            }
            try inputFile.read(into: inputBuffer)
            guard inputBuffer.frameLength > 0 else { return nil }

            guard let targetFormat else { return inputBuffer }
            if inputBuffer.format.sampleRate == targetFormat.sampleRate,
               inputBuffer.format.channelCount == targetFormat.channelCount,
               inputBuffer.format.commonFormat == targetFormat.commonFormat,
               inputBuffer.format.isInterleaved == targetFormat.isInterleaved {
                return inputBuffer
            }

            guard let converter = AVAudioConverter(from: inputBuffer.format, to: targetFormat) else {
                return nil
            }
            let ratio = targetFormat.sampleRate / max(inputBuffer.format.sampleRate, 1)
            let estimatedFrames = AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 4096
            guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: max(estimatedFrames, 1)) else {
                return nil
            }
            var consumed = false
            var convertError: NSError?
            let status = converter.convert(to: outputBuffer, error: &convertError) { _, outStatus in
                if consumed {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return inputBuffer
            }
            guard status != .error, convertError == nil, outputBuffer.frameLength > 0 else {
                return nil
            }
            return outputBuffer
        } catch {
            return nil
        }
    }

    func decodeToPCMBufferAsync(
        _ data: Data,
        targetFormat: AVAudioFormat? = nil,
        fileExtension: String? = nil
    ) async -> AVAudioPCMBuffer? {
        await decodeToPCMBufferAsync(
            data,
            sampleRate: targetFormat?.sampleRate,
            channels: targetFormat?.channelCount,
            fileExtension: fileExtension
        )
    }

    func decodeToPCMBufferAsync(
        _ data: Data,
        sampleRate: Double?,
        channels: AVAudioChannelCount?,
        fileExtension: String? = nil
    ) async -> AVAudioPCMBuffer? {
        guard !data.isEmpty else { return nil }
        return await Task.detached(priority: .userInitiated) { [self] in
            let resolvedFormat: AVAudioFormat?
            if let sampleRate, let channels {
                resolvedFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)
            } else {
                resolvedFormat = nil
            }
            return self.decodeToPCMBuffer(data, targetFormat: resolvedFormat, fileExtension: fileExtension)
        }.value
    }

    static func detectContentType(from data: Data) -> String {
        switch detectExtension(from: data) {
        case "wav": return "audio/wav"
        case "m4a": return "audio/mp4"
        case "aac": return "audio/aac"
        case "ogg": return "audio/ogg"
        case "flac": return "audio/flac"
        default: return "audio/mpeg"
        }
    }

    static func detectExtension(from data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45 {
            return "wav"
        }
        if bytes.count >= 8,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            return "m4a"
        }
        if bytes.count >= 4,
           bytes[0] == 0x4F, bytes[1] == 0x67, bytes[2] == 0x67, bytes[3] == 0x53 {
            return "ogg"
        }
        if bytes.count >= 4,
           bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 {
            return "flac"
        }
        if bytes.count >= 2, bytes[0] == 0xFF, (bytes[1] & 0xF6) == 0xF0 {
            return "aac"
        }
        return "mp3"
    }
}
#endif
