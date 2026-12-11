import AudioToolbox
import AVFoundation
import Foundation
import KumoneAudioDSP

enum SoundEffectPreset: String, CaseIterable, Identifiable, Sendable {
    case original
    case pop
    case rock
    case electronic
    case classical
    case jazz
    case deepBass
    case clearVocal
    case hiphop
    case rnb
    case folk
    case metal
    case dance
    case acoustic
    case piano
    case violin
    case night
    case car
    case headphone
    case speaker
    case live
    case podcast
    case bright
    // 专业音效预设（自研曲线近似风格参考，非品牌官方调音）
    case appleMaster
    case harmanFlagship
    case poundingBass
    case spatial3D
    case vinylTube
    case cinemaAtmos
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .original: return String(localized: "原声")
        case .pop: return String(localized: "流行")
        case .rock: return String(localized: "摇滚")
        case .electronic: return String(localized: "电子")
        case .classical: return String(localized: "古典")
        case .jazz: return String(localized: "爵士")
        case .deepBass: return String(localized: "超重低音")
        case .clearVocal: return String(localized: "清澈人声")
        case .hiphop: return String(localized: "嘻哈")
        case .rnb: return String(localized: "R&B")
        case .folk: return String(localized: "民谣")
        case .metal: return String(localized: "金属")
        case .dance: return String(localized: "舞曲")
        case .acoustic: return String(localized: "原声现场")
        case .piano: return String(localized: "钢琴")
        case .violin: return String(localized: "弦乐")
        case .night: return String(localized: "深夜")
        case .car: return String(localized: "车载")
        case .headphone: return String(localized: "耳机")
        case .speaker: return String(localized: "音箱")
        case .live: return String(localized: "演唱会")
        case .podcast: return String(localized: "播客有声")
        case .bright: return String(localized: "明亮通透")
        case .appleMaster: return String(localized: "苹果母带 Hi-Fi")
        case .harmanFlagship: return String(localized: "哈曼 2019 旗舰参考")
        case .poundingBass: return String(localized: "澎湃重低音")
        case .spatial3D: return String(localized: "3D 空间环绕")
        case .vinylTube: return String(localized: "纯正黑胶胆机母带")
        case .cinemaAtmos: return String(localized: "影院全景声")
        case .custom: return String(localized: "自定义")
        }
    }

    var systemImage: String {
        switch self {
        case .original: return "waveform"
        case .pop: return "sparkles"
        case .rock: return "guitars.fill"
        case .electronic: return "bolt.fill"
        case .classical: return "music.quarternote.3"
        case .jazz: return "pianokeys"
        case .deepBass: return "speaker.wave.3.fill"
        case .clearVocal: return "mic.fill"
        case .hiphop: return "music.mic"
        case .rnb: return "heart.fill"
        case .folk: return "guitars"
        case .metal: return "bolt.fill"
        case .dance: return "speaker.wave.3.fill"
        case .acoustic: return "music.note.house.fill"
        case .piano: return "pianokeys.inverse"
        case .violin: return "music.quarternote.3"
        case .night: return "moon.stars.fill"
        case .car: return "car.fill"
        case .headphone: return "headphones"
        case .speaker: return "hifispeaker.fill"
        case .live: return "person.3.fill"
        case .podcast: return "mic.badge.plus"
        case .bright: return "sun.max.fill"
        case .appleMaster: return "apple.logo"
        case .harmanFlagship: return "hifispeaker.2.fill"
        case .poundingBass: return "speaker.wave.3.fill"
        case .spatial3D: return "person.wave.2.fill"
        case .vinylTube: return "opticaldisc.fill"
        case .cinemaAtmos: return "film.fill"
        case .custom: return "slider.vertical.3"
        }
    }

    var effectDescription: String {
        switch self {
        case .original:
            return String(localized: "保留音乐原本的频率与动态")
        case .pop:
            return String(localized: "提亮节奏与旋律，让整体听感更鲜明")
        case .rock:
            return String(localized: "增强低频冲击与高频亮度，突出吉他和鼓点")
        case .electronic:
            return String(localized: "强化低频下潜与空气感，营造更强电子氛围")
        case .classical:
            return String(localized: "保持中频自然，提升乐器层次与空间细节")
        case .jazz:
            return String(localized: "温暖低频并柔和提升高频，突出器乐质感")
        case .deepBass:
            return String(localized: "显著增强低频下潜与弹性，适合强节奏音乐")
        case .clearVocal:
            return String(localized: "收紧低频并抬升中高频，让歌声更靠前")
        case .hiphop:
            return String(localized: "低频厚重、人声靠前，适合说唱与律动")
        case .rnb:
            return String(localized: "温暖低频与顺滑中高频，适合抒情节奏蓝调")
        case .folk:
            return String(localized: "突出木吉他与人声的自然质感")
        case .metal:
            return String(localized: "双踩低频与失真吉他亮度拉满")
        case .dance:
            return String(localized: "四四拍低频冲击与高频空气感")
        case .acoustic:
            return String(localized: "保留现场空间与乐器原味")
        case .piano:
            return String(localized: "突出钢琴中频颗粒与高频泛音")
        case .violin:
            return String(localized: "弦乐丝滑感，中高频柔和提升")
        case .night:
            return String(localized: "压低高频刺激，适合夜晚小音量")
        case .car:
            return String(localized: "补偿路噪，低频与人声一起抬升")
        case .headphone:
            return String(localized: "耳机听感优化，声场更开阔")
        case .speaker:
            return String(localized: "小音箱补低频与清晰度")
        case .live:
            return String(localized: "现场氛围，低频包围与欢呼高频")
        case .podcast:
            return String(localized: "人声清晰优先，压低频轰鸣")
        case .bright:
            return String(localized: "整体提亮，细节与空气感增强")
        case .appleMaster:
            return String(localized: "母带级平直响应微提空气感，自研曲线近似")
        case .harmanFlagship:
            return String(localized: "参考哈曼目标曲线：低频抬升与中高频顺滑，自研近似")
        case .poundingBass:
            return String(localized: "低频大幅抬升加动态压缩，冲击感拉满")
        case .spatial3D:
            return String(localized: "中边拓宽声场加早期反射混响，近似空间环绕")
        case .vinylTube:
            return String(localized: "温暖中频、柔和高频与轻微空间感，模拟胆机听感")
        case .cinemaAtmos:
            return String(localized: "低频包围、声场拓宽与影院混响，近似全景声")
        case .custom:
            return String(localized: "按照均衡器设置调整各个频段")
        }
    }

    func configuration(custom: EqualizerConfiguration) -> EqualizerConfiguration {
        switch self {
        case .original:
            return .flat
        case .pop:
            return EqualizerConfiguration(gains: [0, 1, 2, 1, -1, -1, 1, 2, 2, 1])
        case .rock:
            return EqualizerConfiguration(gains: [3, 2, 1, -1, -2, -1, 1, 3, 3, 2])
        case .electronic:
            return EqualizerConfiguration(gains: [4, 3, 1, 0, -1, 0, 1, 3, 4, 3])
        case .classical:
            return EqualizerConfiguration(gains: [-1, 0, 0, -1, -1, 0, 1, 2, 3, 3])
        case .jazz:
            return EqualizerConfiguration(gains: [2, 1, 0, 1, -1, -1, 0, 1, 2, 2])
        case .deepBass:
            return EqualizerConfiguration(gains: [6, 5, 4, 2, 0, -1, -2, -2, -1, 0])
        case .clearVocal:
            return EqualizerConfiguration(gains: [-2, -2, -1, 0, 1, 3, 4, 3, 1, 0])
        case .hiphop:
            return EqualizerConfiguration(gains: [5, 4, 2, 1, -1, 0, 1, 2, 2, 1])
        case .rnb:
            return EqualizerConfiguration(gains: [3, 3, 2, 1, 0, 1, 2, 2, 1, 0])
        case .folk:
            return EqualizerConfiguration(gains: [-1, 0, 1, 2, 2, 2, 1, 1, 0, -1])
        case .metal:
            return EqualizerConfiguration(gains: [4, 3, 1, -2, -1, 1, 2, 4, 4, 3])
        case .dance:
            return EqualizerConfiguration(gains: [5, 4, 2, 0, -1, 0, 1, 3, 4, 3])
        case .acoustic:
            return EqualizerConfiguration(gains: [0, 1, 1, 1, 1, 1, 1, 1, 1, 0])
        case .piano:
            return EqualizerConfiguration(gains: [-1, 0, 0, 1, 2, 2, 2, 2, 1, 0])
        case .violin:
            return EqualizerConfiguration(gains: [-2, -1, 0, 0, 1, 2, 3, 3, 2, 1])
        case .night:
            return EqualizerConfiguration(gains: [2, 2, 1, 0, 0, 0, -1, -2, -3, -4])
        case .car:
            return EqualizerConfiguration(gains: [4, 3, 2, 1, 1, 2, 2, 1, 0, 0])
        case .headphone:
            return EqualizerConfiguration(gains: [2, 1, 0, 0, -1, 0, 1, 2, 3, 2])
        case .speaker:
            return EqualizerConfiguration(gains: [4, 3, 1, 0, 0, 1, 2, 2, 1, 0])
        case .live:
            return EqualizerConfiguration(gains: [3, 2, 1, 0, 0, 1, 2, 3, 3, 2])
        case .podcast:
            return EqualizerConfiguration(gains: [-4, -3, -1, 1, 3, 4, 3, 2, 0, -2])
        case .bright:
            return EqualizerConfiguration(gains: [0, 0, -1, -1, 0, 1, 3, 4, 5, 4])
        case .appleMaster:
            return EqualizerConfiguration(gains: [1, 1, 0, 0, 0, 0, 1, 1, 2, 2])
        case .harmanFlagship:
            return EqualizerConfiguration(gains: [5, 4, 3, 1, 0, 0, 1, 2, 1, 0])
        case .poundingBass:
            return EqualizerConfiguration(gains: [8, 7, 5, 3, 0, -1, -2, -1, 0, 1])
        case .spatial3D:
            return EqualizerConfiguration(gains: [2, 1, 0, -1, -1, 0, 1, 2, 3, 3])
        case .vinylTube:
            return EqualizerConfiguration(gains: [2, 2, 1, 1, 2, 2, 1, 0, -1, -3])
        case .cinemaAtmos:
            return EqualizerConfiguration(gains: [6, 5, 3, 1, 0, 1, 2, 2, 2, 1])
        case .custom:
            return custom
        }
    }

    /// 专业处理参数：声场拓宽 / 混响 / 动态压缩（0...1），与 EQ 曲线
    /// 一起构成预设的真实听感；普通预设只给轻微空间感或纯 EQ。
    var proParameters: (stereoWidth: Float, reverbMix: Float, compression: Float) {
        switch self {
        case .appleMaster: return (0.15, 0.05, 0.1)
        case .harmanFlagship: return (0.2, 0.05, 0.15)
        case .poundingBass: return (0.1, 0.03, 0.45)
        case .spatial3D: return (0.85, 0.32, 0.1)
        case .vinylTube: return (0.25, 0.14, 0.2)
        case .cinemaAtmos: return (0.7, 0.42, 0.3)
        case .live: return (0.45, 0.38, 0.15)
        case .headphone: return (0.4, 0.08, 0.05)
        case .car: return (0.1, 0.02, 0.5)
        default: return (0, 0, 0)
        }
    }
}

struct EqualizerConfiguration: Equatable, Sendable {
    static let frequencies: [Float] = [31, 62, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    static let gainRange: ClosedRange<Float> = -12...12
    static let bandCount = 10
    static let flat = EqualizerConfiguration(gains: [Float](repeating: 0, count: bandCount))

    let gains: [Float]

    init(gains: [Float]) {
        guard gains.count == Self.bandCount, gains.allSatisfy(\.isFinite) else {
            self.gains = [Float](repeating: 0, count: Self.bandCount)
            return
        }
        self.gains = gains.map { min(max($0, Self.gainRange.lowerBound), Self.gainRange.upperBound) }
    }

    init(storedValues: [Any]?) {
        let values = storedValues?.compactMap { value -> Float? in
            if let number = value as? NSNumber { return number.floatValue }
            return nil
        } ?? []
        self.init(gains: values)
    }

    var storedValues: [Double] { gains.map(Double.init) }

    static func frequencyLabel(at index: Int) -> String {
        guard frequencies.indices.contains(index) else { return "" }
        let frequency = frequencies[index]
        if frequency >= 1_000 {
            let value = frequency / 1_000
            return value.rounded() == value
                ? "\(Int(value))k"
                : String(format: "%.1fk", value)
        }
        return "\(Int(frequency))"
    }
}

struct SoundEffectParameters: Equatable, Sendable {
    let gains: [Float]
    let preampDB: Float
    let isBypassed: Bool
    var stereoWidth: Float = 0
    var reverbMix: Float = 0
    var compression: Float = 0

    init(preset: SoundEffectPreset, custom: EqualizerConfiguration,
         enabled: Bool = true, carOptimize: Bool = false) {
        guard enabled else {
            // 总开关关 = 直通原声（EQ 与专业处理全部旁通）。
            gains = EqualizerConfiguration.flat.gains
            isBypassed = true
            preampDB = 0
            return
        }
        var merged = preset.configuration(custom: custom).gains
        let pro = preset.proParameters
        stereoWidth = pro.stereoWidth
        reverbMix = pro.reverbMix
        compression = pro.compression
        if carOptimize {
            // 车载优化：低频/人声补偿曲线叠加 + 更强动态压缩压路噪起伏。
            let carBoost: [Float] = [3, 2, 1, 0, 0, 1, 1, 0, 0, 0]
            merged = zip(merged, carBoost).map { min(max($0 + $1, -12), 12) }
            compression = max(compression, 0.55)
        }
        gains = merged
        isBypassed = merged.allSatisfy { abs($0) < 0.0001 }
            && stereoWidth == 0 && reverbMix == 0 && compression == 0
        preampDB = merged.allSatisfy { abs($0) < 0.0001 }
            ? 0
            : EqualizerMath.automaticPreampDB(gains: merged, sampleRate: 48_000)
    }
}

enum SoundEffectPreferences {
    static func preset(from defaults: UserDefaults, key: String) -> SoundEffectPreset {
        defaults.string(forKey: key).flatMap(SoundEffectPreset.init(rawValue:)) ?? .original
    }

    static func customConfiguration(from defaults: UserDefaults, key: String) -> EqualizerConfiguration {
        EqualizerConfiguration(storedValues: defaults.array(forKey: key))
    }

    static func save(preset: SoundEffectPreset, custom: EqualizerConfiguration,
                     to defaults: UserDefaults, presetKey: String, customKey: String) {
        defaults.set(preset.rawValue, forKey: presetKey)
        defaults.set(custom.storedValues, forKey: customKey)
    }
}

enum SoundEffectParameterStore {
    @discardableResult
    static func publish(_ parameters: SoundEffectParameters, pitchSemitones: Float = 0) -> UInt32 {
        KumoneProEffectPublish(pitchSemitones, parameters.stereoWidth,
                               parameters.reverbMix, parameters.compression)
        return parameters.gains.withUnsafeBufferPointer { gains in
            KumoneEqualizerPublish(gains.baseAddress, parameters.preampDB, parameters.isBypassed)
        }
    }

    static func publishPitch(_ semitones: Float, parameters: SoundEffectParameters) {
        KumoneProEffectPublish(semitones, parameters.stereoWidth,
                               parameters.reverbMix, parameters.compression)
    }

    static func reset() {
        KumoneEqualizerReset()
    }
}

// MARK: - Real-time equalizer

/// Fixed-storage 10-band equalizer used by the iOS MTAudioProcessingTap.
/// Configuration and allocation happen in `configure`; `process` only reads
/// atomics and mutates preallocated arrays.
final class GraphicEqualizerDSP: @unchecked Sendable {
    private static let smoothingSeconds = 0.08
    private static let epsilon: Float = 0.0001

    private var sampleRate: Double = 44_100
    private var channelCount = 2
    private var isInterleaved = true
    private var currentGains = [Float](repeating: 0, count: EqualizerConfiguration.bandCount)
    private var targetGains = [Float](repeating: 0, count: EqualizerConfiguration.bandCount)
    private var coefficients = [BiquadCoefficients](
        repeating: .identity, count: EqualizerConfiguration.bandCount)
    private var states = [BiquadState](
        repeating: .zero, count: EqualizerConfiguration.bandCount * 2)
    private var currentPreampDB: Float = 0
    private var targetPreampDB: Float = 0
    private var smoothingFramesRemaining = 0
    private var lastRevision = UInt32.max
    private var hasFilterHistory = false

    func configure(format: AudioStreamBasicDescription) {
        let nextSampleRate = format.mSampleRate > 0 ? format.mSampleRate : 44_100
        let nextChannelCount = max(1, Int(format.mChannelsPerFrame))
        sampleRate = nextSampleRate
        channelCount = nextChannelCount
        isInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
        states = [BiquadState](
            repeating: .zero, count: EqualizerConfiguration.bandCount * nextChannelCount)
        hasFilterHistory = false
        lastRevision = UInt32.max
        adoptPublishedTarget(force: true)
        for index in currentGains.indices {
            currentGains[index] = targetGains[index]
        }
        currentPreampDB = targetPreampDB
        smoothingFramesRemaining = 0
        rebuildCoefficients()
    }

    func reset() {
        for index in states.indices { states[index] = .zero }
        hasFilterHistory = false
    }

    func process(_ bufferList: UnsafeMutablePointer<AudioBufferList>, frames requestedFrames: Int) {
        guard requestedFrames > 0 else { return }
        adoptPublishedTarget(force: false)
        advanceSmoothing(frames: requestedFrames)

        let transparent = currentGains.allSatisfy { abs($0) < Self.epsilon }
            && abs(currentPreampDB) < Self.epsilon
            && smoothingFramesRemaining == 0
        if transparent {
            if hasFilterHistory { reset() }
            return
        }

        rebuildCoefficients()
        let preamp = powf(10, currentPreampDB / 20)
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        if isInterleaved {
            guard let first = buffers.first, let raw = first.mData else { return }
            let availableFloats = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let channels = min(channelCount, max(1, Int(first.mNumberChannels)))
            let frames = min(requestedFrames, availableFloats / channels)
            let samples = raw.bindMemory(to: Float.self, capacity: availableFloats)
            for channel in 0..<channels {
                processChannel(samples.advanced(by: channel), frames: frames,
                               stride: channels, channel: channel, preamp: preamp)
            }
        } else {
            let channels = min(channelCount, buffers.count)
            for channel in 0..<channels {
                let buffer = buffers[channel]
                guard let raw = buffer.mData else { continue }
                let available = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                let frames = min(requestedFrames, available)
                let samples = raw.bindMemory(to: Float.self, capacity: available)
                processChannel(samples, frames: frames, stride: 1,
                               channel: channel, preamp: preamp)
            }
        }
        hasFilterHistory = true
    }

    private func adoptPublishedTarget(force: Bool) {
        var preamp: Float = 0
        var bypassed = true
        let revision = targetGains.withUnsafeMutableBufferPointer { gains in
            KumoneEqualizerLoad(gains.baseAddress, &preamp, &bypassed)
        }
        guard force || revision != lastRevision else { return }
        lastRevision = revision
        if bypassed {
            for index in targetGains.indices { targetGains[index] = 0 }
            targetPreampDB = 0
        } else {
            targetPreampDB = preamp.isFinite ? min(preamp, 0) : 0
        }
        smoothingFramesRemaining = max(1, Int(sampleRate * Self.smoothingSeconds))
    }

    private func advanceSmoothing(frames: Int) {
        guard smoothingFramesRemaining > 0 else { return }
        let step = min(frames, smoothingFramesRemaining)
        let fraction = Float(step) / Float(smoothingFramesRemaining)
        for index in currentGains.indices {
            currentGains[index] += (targetGains[index] - currentGains[index]) * fraction
        }
        currentPreampDB += (targetPreampDB - currentPreampDB) * fraction
        smoothingFramesRemaining -= step
        if smoothingFramesRemaining == 0 {
            for index in currentGains.indices {
                currentGains[index] = targetGains[index]
            }
            currentPreampDB = targetPreampDB
        }
    }

    private func rebuildCoefficients() {
        for index in coefficients.indices {
            let frequency = Double(EqualizerConfiguration.frequencies[index])
            coefficients[index] = frequency < sampleRate * 0.45
                ? EqualizerMath.peakingCoefficients(
                    frequency: frequency, gainDB: Double(currentGains[index]),
                    sampleRate: sampleRate)
                : .identity
        }
    }

    private func processChannel(_ samples: UnsafeMutablePointer<Float>, frames: Int,
                                stride: Int, channel: Int, preamp: Float) {
        guard frames > 0 else { return }
        let stateOffset = channel * EqualizerConfiguration.bandCount
        // Take the arrays' storage once per buffer: indexing the class's array
        // properties inside the per-sample loop would run an exclusivity check
        // and a uniqueness check for every band of every sample.
        coefficients.withUnsafeBufferPointer { coefficients in
            states.withUnsafeMutableBufferPointer { states in
                for frame in 0..<frames {
                    let sampleIndex = frame * stride
                    var value = samples[sampleIndex] * preamp
                    for band in 0..<EqualizerConfiguration.bandCount {
                        let coefficient = coefficients[band]
                        let stateIndex = stateOffset + band
                        var state = states[stateIndex]
                        let output = coefficient.b0 * value + state.z1
                        state.z1 = coefficient.b1 * value - coefficient.a1 * output + state.z2
                        state.z2 = coefficient.b2 * value - coefficient.a2 * output
                        states[stateIndex] = state
                        value = output
                    }
                    samples[sampleIndex] = value
                }
            }
        }
    }
}

struct BiquadCoefficients: Equatable, Sendable {
    let b0: Float
    let b1: Float
    let b2: Float
    let a1: Float
    let a2: Float

    static let identity = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)
}

private struct BiquadState {
    var z1: Float
    var z2: Float

    static let zero = BiquadState(z1: 0, z2: 0)
}

enum EqualizerMath {
    static let q = 1.4

    static func peakingCoefficients(frequency: Double, gainDB: Double,
                                    sampleRate: Double) -> BiquadCoefficients {
        guard gainDB.isFinite, abs(gainDB) > 0.000_001,
              frequency > 0, frequency < sampleRate * 0.5 else { return .identity }
        let amplitude = pow(10, gainDB / 40)
        let omega = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(omega) / (2 * q)
        let a0 = 1 + alpha / amplitude
        return BiquadCoefficients(
            b0: Float((1 + alpha * amplitude) / a0),
            b1: Float((-2 * cos(omega)) / a0),
            b2: Float((1 - alpha * amplitude) / a0),
            a1: Float((-2 * cos(omega)) / a0),
            a2: Float((1 - alpha / amplitude) / a0)
        )
    }

    static func automaticPreampDB(gains: [Float], sampleRate: Double) -> Float {
        guard gains.count == EqualizerConfiguration.bandCount,
              gains.contains(where: { $0 > 0 }) else { return 0 }
        let minimumFrequency = 20.0
        let maximumFrequency = min(20_000, sampleRate * 0.45)
        let ratio = maximumFrequency / minimumFrequency
        var peakDB = 0.0
        for point in 0..<256 {
            let fraction = Double(point) / 255
            let frequency = minimumFrequency * pow(ratio, fraction)
            peakDB = max(
                peakDB,
                responseDB(gains: gains, frequency: frequency, sampleRate: sampleRate)
            )
        }
        return peakDB > 0 ? Float(-(peakDB + 0.5)) : 0
    }

    static func responseDB(gains: [Float], frequency: Double, sampleRate: Double) -> Double {
        guard gains.count == EqualizerConfiguration.bandCount,
              frequency > 0, frequency < sampleRate * 0.5 else { return 0 }
        let omega = 2 * Double.pi * frequency / sampleRate
        var response = 0.0
        for index in gains.indices {
            let center = Double(EqualizerConfiguration.frequencies[index])
            guard center < sampleRate * 0.45 else { continue }
            let coefficients = peakingCoefficients(
                frequency: center, gainDB: Double(gains[index]), sampleRate: sampleRate)
            response += magnitudeDB(coefficients, omega: omega)
        }
        return response
    }

    private static func magnitudeDB(_ coefficients: BiquadCoefficients, omega: Double) -> Double {
        let cos1 = cos(omega)
        let sin1 = sin(omega)
        let cos2 = cos(2 * omega)
        let sin2 = sin(2 * omega)
        let numeratorReal = Double(coefficients.b0)
            + Double(coefficients.b1) * cos1 + Double(coefficients.b2) * cos2
        let numeratorImaginary = -Double(coefficients.b1) * sin1
            - Double(coefficients.b2) * sin2
        let denominatorReal = 1 + Double(coefficients.a1) * cos1
            + Double(coefficients.a2) * cos2
        let denominatorImaginary = -Double(coefficients.a1) * sin1
            - Double(coefficients.a2) * sin2
        let numerator = hypot(numeratorReal, numeratorImaginary)
        let denominator = max(hypot(denominatorReal, denominatorImaginary), 1e-12)
        return 20 * log10(max(numerator / denominator, 1e-12))
    }
}

// MARK: - Professional effects DSP （专业音效）

/// Real-time professional chain for the iOS audio tap, after the graphic EQ:
/// pitch shift （变调不变速， dual-head crossfade delay-line), stereo width
/// （中边拓宽）, Schroeder reverb （梳状+全通）, and a feed-forward compressor
/// （动态压缩， 车载/澎湃低音用）. All storage is preallocated; `process`
/// allocates nothing and takes no locks. Parameters arrive lock-free through
/// `KumoneProEffectLoad` and are smoothed per buffer to avoid clicks.
final class ProEffectDSP: @unchecked Sendable {
    // Pitch delay line (stereo interleaved ring).
    private static let delayCapacity = 16_384
    private static let pitchWindow: Float = 4_096
    private var delay = [Float](repeating: 0, count: delayCapacity * 2)
    private var writeIndex = 0
    private var pitchPhase: Float = 0

    // Schroeder reverb: 4 parallel feedback combs + 2 series allpasses
    // per channel (right side detuned for decorrelation).
    private static let combLengthsL = [1_557, 1_617, 1_491, 1_422]
    private static let combLengthsR = [1_580, 1_640, 1_514, 1_445]
    private static let allpassLengths = [225, 556]
    private var combBuffersL = combLengthsL.map { [Float](repeating: 0, count: $0) }
    private var combBuffersR = combLengthsR.map { [Float](repeating: 0, count: $0) }
    private var combIndexL = [Int](repeating: 0, count: 4)
    private var combIndexR = [Int](repeating: 0, count: 4)
    private var combDampL = [Float](repeating: 0, count: 4)
    private var combDampR = [Float](repeating: 0, count: 4)
    private var allpassBuffersL = allpassLengths.map { [Float](repeating: 0, count: $0) }
    private var allpassBuffersR = allpassLengths.map { [Float](repeating: 0, count: $0) }
    private var allpassIndexL = [Int](repeating: 0, count: 2)
    private var allpassIndexR = [Int](repeating: 0, count: 2)

    // Compressor envelope.
    private var envelope: Float = 0

    // Smoothed parameters.
    private var pitchRatio: Float = 1
    private var width: Float = 0
    private var reverbMix: Float = 0
    private var compression: Float = 0
    private var wasActive = false

    func reset() {
        for index in delay.indices { delay[index] = 0 }
        for buffer in combBuffersL.indices { for i in combBuffersL[buffer].indices { combBuffersL[buffer][i] = 0 } }
        for buffer in combBuffersR.indices { for i in combBuffersR[buffer].indices { combBuffersR[buffer][i] = 0 } }
        envelope = 0
    }

    func process(_ bufferList: UnsafeMutablePointer<AudioBufferList>, frames: Int,
                 channelCount: Int, isInterleaved: Bool, sampleRate: Double) {
        guard frames > 0 else { return }
        var semitones: Float = 0, targetWidth: Float = 0
        var targetReverb: Float = 0, targetCompression: Float = 0
        KumoneProEffectLoad(&semitones, &targetWidth, &targetReverb, &targetCompression)
        let targetRatio = powf(2, min(max(semitones, -12), 12) / 12)
        // Per-buffer smoothing (~tens of ms) so preset switches don't click.
        pitchRatio += (targetRatio - pitchRatio) * 0.25
        width += (targetWidth - width) * 0.2
        reverbMix += (targetReverb - reverbMix) * 0.2
        compression += (targetCompression - compression) * 0.2
        let active = abs(pitchRatio - 1) > 0.0005 || width > 0.005
            || reverbMix > 0.005 || compression > 0.005
        if !active {
            if wasActive { reset() }
            wasActive = false
            return
        }
        wasActive = true

        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        if isInterleaved {
            guard let first = buffers.first, let raw = first.mData else { return }
            let floatCount = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let channels = min(max(channelCount, 1), max(1, Int(first.mNumberChannels)))
            let count = min(frames, floatCount / channels)
            let samples = raw.bindMemory(to: Float.self, capacity: floatCount)
            for frame in 0..<count {
                let base = frame * channels
                let left = samples[base]
                let right = channels > 1 ? samples[base + 1] : left
                let out = processFrame(left: left, right: right, sampleRate: sampleRate)
                samples[base] = out.left
                if channels > 1 { samples[base + 1] = out.right }
            }
        } else {
            guard let first = buffers.first, let rawL = first.mData else { return }
            let countL = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let left = rawL.bindMemory(to: Float.self, capacity: countL)
            var right: UnsafeMutablePointer<Float>?
            var count = min(frames, countL)
            if buffers.count > 1, let rawR = buffers[1].mData {
                let countR = Int(buffers[1].mDataByteSize) / MemoryLayout<Float>.size
                right = rawR.bindMemory(to: Float.self, capacity: countR)
                count = min(count, countR)
            }
            for frame in 0..<count {
                let out = processFrame(left: left[frame], right: right?[frame] ?? left[frame],
                                       sampleRate: sampleRate)
                left[frame] = out.left
                right?[frame] = out.right
            }
        }
    }

    private func processFrame(left inputL: Float, right inputR: Float,
                              sampleRate: Double) -> (left: Float, right: Float) {
        var left = inputL
        var right = inputR

        // 1) Pitch shift: dual read heads over a delay line, triangular
        // crossfade. Ratio > 1 raises pitch without changing duration.
        delay[writeIndex * 2] = left
        delay[writeIndex * 2 + 1] = right
        if abs(pitchRatio - 1) > 0.0005 {
            pitchPhase += (1 - pitchRatio) / Self.pitchWindow
            if pitchPhase >= 1 { pitchPhase -= 1 }
            if pitchPhase < 0 { pitchPhase += 1 }
            var outL: Float = 0
            var outR: Float = 0
            for head in 0..<2 {
                var phase = pitchPhase + Float(head) * 0.5
                if phase >= 1 { phase -= 1 }
                let weight = sinf(phase * .pi)
                let gain = weight * weight
                let delaySamples = phase * Self.pitchWindow + 64
                let read = Float(writeIndex) - delaySamples
                let index0 = Int(floorf(read))
                let fraction = read - Float(index0)
                let capacity = Self.delayCapacity
                let i0 = ((index0 % capacity) + capacity) % capacity
                let i1 = (i0 + 1) % capacity
                outL += gain * (delay[i0 * 2] * (1 - fraction) + delay[i1 * 2] * fraction)
                outR += gain * (delay[i0 * 2 + 1] * (1 - fraction) + delay[i1 * 2 + 1] * fraction)
            }
            left = outL
            right = outR
        }
        writeIndex = (writeIndex + 1) % Self.delayCapacity

        // 2) Stereo width: boost the side signal (mid/side).
        if width > 0.005 {
            let mid = (left + right) * 0.5
            let side = (left - right) * 0.5 * (1 + width * 1.1)
            let normalize = 1 / (1 + width * 0.35)
            left = (mid + side) * normalize
            right = (mid - side) * normalize
        }

        // 3) Schroeder reverb, wet mixed under the dry signal.
        if reverbMix > 0.005 {
            let wetL = reverbChannel(input: left, buffers: &combBuffersL, indices: &combIndexL,
                                     damp: &combDampL, allpass: &allpassBuffersL,
                                     allpassIndices: &allpassIndexL)
            let wetR = reverbChannel(input: right, buffers: &combBuffersR, indices: &combIndexR,
                                     damp: &combDampR, allpass: &allpassBuffersR,
                                     allpassIndices: &allpassIndexR)
            let wet = reverbMix * 0.55
            left += wetL * wet
            right += wetR * wet
        }

        // 4) Feed-forward compressor: threshold -18 dB, ratio up to 4:1,
        // makeup gain restores loudness (car / pounding-bass presets).
        if compression > 0.005 {
            let level = max(abs(left), abs(right))
            let attack = Float(1 - exp(-1 / (0.003 * max(sampleRate, 8_000))))
            let release = Float(1 - exp(-1 / (0.12 * max(sampleRate, 8_000))))
            envelope += (level - envelope) * (level > envelope ? attack : release)
            let threshold: Float = 0.126 // -18 dBFS
            if envelope > threshold {
                let ratio = 1 + compression * 3
                let overDB = 20 * log10f(envelope / threshold)
                let reductionDB = overDB * (1 - 1 / ratio)
                let gain = powf(10, (-reductionDB + compression * 3) / 20)
                left *= gain
                right *= gain
            } else {
                let makeup = powf(10, compression * 3 / 20)
                left *= makeup
                right *= makeup
            }
        }

        // Soft ceiling so stacked boosts don't hard-clip.
        return (softClip(left), softClip(right))
    }

    private func softClip(_ value: Float) -> Float {
        if value > 0.95 { return 0.95 + (value - 0.95) * 0.2 }
        if value < -0.95 { return -0.95 + (value + 0.95) * 0.2 }
        return value
    }

    private func reverbChannel(input: Float, buffers: inout [[Float]], indices: inout [Int],
                               damp: inout [Float], allpass: inout [[Float]],
                               allpassIndices: inout [Int]) -> Float {
        var sum: Float = 0
        let feedback: Float = 0.72
        let damping: Float = 0.28
        for comb in buffers.indices {
            let index = indices[comb]
            let delayed = buffers[comb][index]
            damp[comb] = delayed * (1 - damping) + damp[comb] * damping
            buffers[comb][index] = input + damp[comb] * feedback
            indices[comb] = (index + 1) % buffers[comb].count
            sum += delayed
        }
        var output = sum * 0.25
        for stage in allpass.indices {
            let index = allpassIndices[stage]
            let delayed = allpass[stage][index]
            let value = output + delayed * 0.5
            allpass[stage][index] = value
            allpassIndices[stage] = (index + 1) % allpass[stage].count
            output = delayed - value * 0.5
        }
        return output
    }
}
