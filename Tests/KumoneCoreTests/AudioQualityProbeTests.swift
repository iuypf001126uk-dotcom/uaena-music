import XCTest
@testable import KumoneCore

final class AudioQualityProbeTests: XCTestCase {
    func testFLACHiResHeader() {
        var bytes: [UInt8] = Array("fLaC".utf8)
        bytes += [0x00, 0x00, 0x00, 0x22] // STREAMINFO, 34 bytes
        bytes += [UInt8](repeating: 0, count: 10)
        // 96000 Hz, 2 channels, 24 bit
        let sampleRate = 96_000
        bytes.append(UInt8((sampleRate >> 12) & 0xFF))
        bytes.append(UInt8((sampleRate >> 4) & 0xFF))
        bytes.append(UInt8(((sampleRate & 0x0F) << 4) | (1 << 1) | 1))
        bytes.append(UInt8((23 & 0x0F) << 4))
        bytes += [UInt8](repeating: 0, count: 16)
        let probe = AudioHeaderProbe.parse(Data(bytes))
        XCTAssertEqual(probe.format, "FLAC")
        XCTAssertEqual(probe.sampleRate, 96_000)
        XCTAssertEqual(probe.bitDepth, 24)
        XCTAssertEqual(probe.channels, 2)
        XCTAssertEqual(probe.estimatedQuality, .hires)
    }

    func testMP3HeaderBitrate() {
        // MPEG-1 Layer III, 320 kbps, 44100 Hz
        let bytes: [UInt8] = [0xFF, 0xFB, 0xE0, 0x00] + [UInt8](repeating: 0, count: 64)
        let probe = AudioHeaderProbe.parse(Data(bytes))
        XCTAssertEqual(probe.format, "MP3")
        XCTAssertEqual(probe.bitrateKbps, 320)
        XCTAssertEqual(probe.sampleRate, 44_100)
        XCTAssertEqual(probe.estimatedQuality, .exhigh)
    }

    func testUnknownHeaderIsHonest() {
        let probe = AudioHeaderProbe.parse(Data([1, 2, 3, 4, 5, 6, 7, 8]))
        XCTAssertNil(probe.format)
        XCTAssertNil(probe.estimatedQuality)
    }

    func testBestOfferMemoryTTLAndInvalidate() {
        let memory = BestOfferMemory(ttl: 60, capacity: 2)
        let now = Date()
        memory.recordSuccess(trackID: 1, quality: .lossless,
                             sourceID: .pyncmd, now: now)
        XCTAssertEqual(
            memory.rememberedSourceID(trackID: 1, quality: .lossless, now: now),
            .pyncmd)
        XCTAssertNil(memory.rememberedSourceID(
            trackID: 1, quality: .lossless,
            now: now.addingTimeInterval(61)))
        memory.recordSuccess(trackID: 2, quality: .exhigh,
                             sourceID: .kugou, now: now)
        memory.invalidate(trackID: 2, quality: .exhigh, sourceID: .kugou)
        XCTAssertNil(memory.rememberedSourceID(
            trackID: 2, quality: .exhigh, now: now))
    }
}
