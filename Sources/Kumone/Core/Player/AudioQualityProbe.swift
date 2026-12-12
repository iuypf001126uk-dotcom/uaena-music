import Foundation

/// 实际音质文件头探针（0.5.25，思路借鉴 Coda 恢复版审计结论，
/// 独立实现）：只看音频文件最前面的少量字节，判断格式、采样率、
/// 位深、声道与标称码率，估算实际档位。远程探测由调用方用 Range
/// 请求取前几 KB 喂进来，不下载整首歌。探不出就返回未知，不假标。
struct AudioHeaderProbe: Equatable {
    var format: String?
    var sampleRate: Int?
    var bitDepth: Int?
    var channels: Int?
    var bitrateKbps: Int?
    var isLossless: Bool = false

    /// 按文件头估算的实际档位；信息不足时 nil。
    var estimatedQuality: AudioQuality? {
        if isLossless {
            if let sampleRate, sampleRate > 48_000 { return .hires }
            if let bitDepth, bitDepth > 16 { return .hires }
            return .lossless
        }
        guard let bitrateKbps else { return nil }
        switch bitrateKbps {
        case 256...: return .exhigh
        case 160...: return .higher
        default: return .standard
        }
    }

    /// 给音源优选详情用的实测说明，如「实测 FLAC · 96kHz/24bit」。
    var detailText: String? {
        guard let format else { return nil }
        var parts = [format]
        if let sampleRate, sampleRate > 0 {
            let khz = Double(sampleRate) / 1_000
            parts.append(khz == khz.rounded()
                ? "\(Int(khz))kHz" : String(format: "%.1fkHz", khz))
        }
        if let bitDepth, bitDepth > 0 { parts.append("\(bitDepth)bit") }
        if !isLossless, let bitrateKbps { parts.append("\(bitrateKbps) kbps") }
        return parts.joined(separator: " · ")
    }

    static func parse(_ data: Data) -> AudioHeaderProbe {
        let bytes = [UInt8](data.prefix(16_384))
        guard bytes.count >= 4 else { return AudioHeaderProbe() }
        if let flac = parseFLAC(bytes) { return flac }
        if let wav = parseWAV(bytes) { return wav }
        if let mp3 = parseMP3(bytes) { return mp3 }
        if let adts = parseADTS(bytes) { return adts }
        if let ogg = parseOGG(bytes) { return ogg }
        if let m4a = parseM4A(bytes) { return m4a }
        if bytes.starts(with: Array("MAC ".utf8)) {
            return AudioHeaderProbe(format: "APE", isLossless: true)
        }
        return AudioHeaderProbe()
    }

    // MARK: FLAC

    /// fLaC + 首个 metadata block（STREAMINFO，34 字节）：
    /// 采样率 20bit、声道 3bit、位深 5bit 紧排在 block 内容第 10 字节起。
    private static func parseFLAC(_ bytes: [UInt8]) -> AudioHeaderProbe? {
        guard bytes.starts(with: Array("fLaC".utf8)), bytes.count >= 26 else { return nil }
        // block 头 4 字节（类型+长度），STREAMINFO 内容从 8 开始。
        let base = 8
        guard base + 18 <= bytes.count else {
            return AudioHeaderProbe(format: "FLAC", isLossless: true)
        }
        let sampleRate = (Int(bytes[base + 10]) << 12)
            | (Int(bytes[base + 11]) << 4)
            | (Int(bytes[base + 12]) >> 4)
        let channels = Int((bytes[base + 12] >> 1) & 0x07) + 1
        let bitDepth = (Int(bytes[base + 12] & 0x01) << 4)
            | Int(bytes[base + 13] >> 4) + 1
        return AudioHeaderProbe(
            format: "FLAC",
            sampleRate: sampleRate > 0 ? sampleRate : nil,
            bitDepth: bitDepth > 0 ? bitDepth : nil,
            channels: channels,
            isLossless: true)
    }

    // MARK: WAV

    private static func parseWAV(_ bytes: [UInt8]) -> AudioHeaderProbe? {
        guard bytes.starts(with: Array("RIFF".utf8)),
              bytes.count >= 44,
              Array(bytes[8..<12]) == Array("WAVE".utf8) else { return nil }
        var offset = 12
        while offset + 8 <= bytes.count {
            let chunkID = Array(bytes[offset..<(offset + 4)])
            let chunkSize = Int(bytes[offset + 4])
                | Int(bytes[offset + 5]) << 8
                | Int(bytes[offset + 6]) << 16
                | Int(bytes[offset + 7]) << 24
            if chunkID == Array("fmt ".utf8), offset + 24 <= bytes.count {
                let channels = Int(bytes[offset + 10]) | Int(bytes[offset + 11]) << 8
                let sampleRate = Int(bytes[offset + 12])
                    | Int(bytes[offset + 13]) << 8
                    | Int(bytes[offset + 14]) << 16
                    | Int(bytes[offset + 15]) << 24
                let bits = Int(bytes[offset + 22]) | Int(bytes[offset + 23]) << 8
                return AudioHeaderProbe(
                    format: "WAV", sampleRate: sampleRate > 0 ? sampleRate : nil,
                    bitDepth: bits > 0 ? bits : nil,
                    channels: channels > 0 ? channels : nil,
                    isLossless: true)
            }
            guard chunkSize >= 0 else { break }
            offset += 8 + chunkSize + (chunkSize % 2)
        }
        return AudioHeaderProbe(format: "WAV", isLossless: true)
    }

    // MARK: MP3

    /// 跳过 ID3v2 标签后找 MPEG 音频帧同步头，读版本/层/码率/采样率。
    private static func parseMP3(_ bytes: [UInt8]) -> AudioHeaderProbe? {
        var start = 0
        if bytes.starts(with: Array("ID3".utf8)), bytes.count >= 10 {
            let size = (Int(bytes[6] & 0x7F) << 21) | (Int(bytes[7] & 0x7F) << 14)
                | (Int(bytes[8] & 0x7F) << 7) | Int(bytes[9] & 0x7F)
            start = 10 + size
        }
        let bitratesV1L3 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
        let bitratesV2L3 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
        let sampleRates: [Int: [Int]] = [
            3: [44_100, 48_000, 32_000],   // MPEG-1
            2: [22_050, 24_000, 16_000],   // MPEG-2
            0: [11_025, 12_000, 8_000],    // MPEG-2.5
        ]
        var index = start
        while index + 4 <= bytes.count, index < start + 8_192 {
            defer { index += 1 }
            guard bytes[index] == 0xFF, bytes[index + 1] & 0xE0 == 0xE0 else { continue }
            let version = Int((bytes[index + 1] >> 3) & 0x03)
            let layer = Int((bytes[index + 1] >> 1) & 0x03)
            guard version != 1, layer == 1 else { continue } // 只认 Layer III
            let bitrateIndex = Int(bytes[index + 2] >> 4)
            let sampleIndex = Int((bytes[index + 2] >> 2) & 0x03)
            guard bitrateIndex > 0, bitrateIndex < 15, sampleIndex < 3,
                  let rates = sampleRates[version] else { continue }
            let bitrate = version == 3 ? bitratesV1L3[bitrateIndex] : bitratesV2L3[bitrateIndex]
            let channels = (bytes[index + 3] >> 6) == 3 ? 1 : 2
            return AudioHeaderProbe(
                format: "MP3", sampleRate: rates[sampleIndex],
                channels: channels, bitrateKbps: bitrate)
        }
        return nil
    }

    // MARK: AAC (ADTS)

    private static func parseADTS(_ bytes: [UInt8]) -> AudioHeaderProbe? {
        guard bytes.count >= 7, bytes[0] == 0xFF, bytes[1] & 0xF6 == 0xF0 else { return nil }
        let sampleRates = [96_000, 88_200, 64_000, 48_000, 44_100, 32_000,
                           24_000, 22_050, 16_000, 12_000, 11_025, 8_000, 7_350]
        let sampleIndex = Int((bytes[2] >> 2) & 0x0F)
        guard sampleIndex < sampleRates.count else { return nil }
        let channels = (Int(bytes[2] & 0x01) << 2) | Int(bytes[3] >> 6)
        let frameLength = (Int(bytes[3] & 0x03) << 11)
            | (Int(bytes[4]) << 3) | Int(bytes[5] >> 5)
        var bitrate: Int?
        if frameLength > 0 {
            // ADTS 每帧 1024 个采样点。
            bitrate = frameLength * 8 * sampleRates[sampleIndex] / 1024 / 1_000
        }
        return AudioHeaderProbe(
            format: "AAC", sampleRate: sampleRates[sampleIndex],
            channels: channels > 0 ? channels : nil, bitrateKbps: bitrate)
    }

    // MARK: OGG / M4A

    private static func parseOGG(_ bytes: [UInt8]) -> AudioHeaderProbe? {
        guard bytes.starts(with: Array("OggS".utf8)) else { return nil }
        let text = String(decoding: bytes.prefix(256), as: UTF8.self)
        if text.contains("OpusHead") {
            return AudioHeaderProbe(format: "Opus", sampleRate: 48_000)
        }
        if text.contains("vorbis") {
            return AudioHeaderProbe(format: "OGG")
        }
        if text.contains("fLaC") {
            return AudioHeaderProbe(format: "FLAC", isLossless: true)
        }
        return AudioHeaderProbe(format: "OGG")
    }

    private static func parseM4A(_ bytes: [UInt8]) -> AudioHeaderProbe? {
        guard bytes.count >= 12,
              Array(bytes[4..<8]) == Array("ftyp".utf8) else { return nil }
        let brand = String(decoding: bytes[8..<12], as: UTF8.self)
        switch brand {
        case "M4A ", "M4B ", "mp42", "isom", "iso2":
            // ALAC 与 AAC 同容器，文件头区分不了，不假标无损。
            return AudioHeaderProbe(format: "M4A")
        default:
            return nil
        }
    }
}
