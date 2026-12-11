import Foundation

/// LX Music's quality keys.
enum LXQuality: String, CaseIterable, Comparable, Sendable {
    case k128 = "128k"
    case k320 = "320k"
    case flac
    case flac24bit
    // Extended tiers some LX scripts declare (椰子音源 etc.), ranked above
    // flac24bit so a Hi-Res preference picks the best a script offers.
    case hires
    case atmos
    case atmosPlus = "atmos_plus"
    case master

    /// The LX key for the user's preferred quality. LX has no 192k, so
    /// 较高 asks for 320k rather than drop below what was chosen.
    init(_ quality: AudioQuality) {
        switch quality {
        case .standard: self = .k128
        case .higher, .exhigh: self = .k320
        case .lossless: self = .flac
        case .hires: self = .master
        }
    }

    private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    static func < (lhs: LXQuality, rhs: LXQuality) -> Bool { lhs.rank < rhs.rank }

    /// The best quality the source offers at or below `preferred`, else the
    /// lowest it offers above. A source that lists none gets `preferred`.
    static func pick(preferred: LXQuality, available: [String]) -> String {
        let offered = Set(available.compactMap(LXQuality.init(rawValue:)))
        guard !offered.isEmpty else { return preferred.rawValue }
        if let atOrBelow = offered.filter({ $0 <= preferred }).max() { return atOrBelow.rawValue }
        return offered.min()?.rawValue ?? preferred.rawValue
    }
}

/// Finds a song's id on Kuwo or Kugou, for scripts that serve only those.
protocol CustomSourceSongLookup: Sendable {
    func kuwo(for track: Track) async throws -> KuwoAudioSourceProvider.Song?
    func kugou(for track: Track) async throws -> KugouAudioSourceProvider.Song?
}

/// The built-in providers' searches, title/artist/duration checked.
struct BuiltInSongLookup: CustomSourceSongLookup {
    func kuwo(for track: Track) async throws -> KuwoAudioSourceProvider.Song? {
        try await KuwoAudioSourceProvider().match(for: track)
    }

    func kugou(for track: Track) async throws -> KugouAudioSourceProvider.Song? {
        try await KugouAudioSourceProvider().match(for: track)
    }
}

/// The `musicInfo` an LX source script receives, in LX's "old" shape
/// (`toOldMusicInfo` in lx-music-desktop), built from a NetEase track.
enum LXMusicInfo {
    /// For `wy`: the NetEase track itself, `songmid` its id.
    static func netease(_ track: Track, id: String? = nil) -> [String: Any] {
        base(track, source: "wy", songmid: id ?? track.id, albumID: track.album.id)
    }

    /// For `tx`: QQ song mid as both `songmid` and `strMediaMid`
    /// (LX tx scripts read either; missing strMediaMid was a root cause
    /// of QQ comprehensive-search tracks never resolving).
    static func qq(_ track: Track, mid: String) -> [String: Any] {
        var info = base(track, source: "tx", songmid: mid, albumID: "")
        info["strMediaMid"] = mid
        if var meta = info["meta"] as? [String: Any] {
            meta["strMediaMid"] = mid
            info["meta"] = meta
        }
        return info
    }

    /// For `kg` when the track already carries Kugou's hash.
    static func kugouHash(_ track: Track, hash: String) -> [String: Any] {
        var info = base(track, source: "kg", songmid: hash, albumID: "")
        info["hash"] = hash
        if var meta = info["meta"] as? [String: Any] {
            meta["hash"] = hash
            info["meta"] = meta
        }
        return info
    }

    /// For `kw`: Kuwo's rid as `songmid`.
    static func kuwo(_ track: Track, song: KuwoAudioSourceProvider.Song) -> [String: Any] {
        var info = base(track, source: "kw", songmid: song.rid, albumID: "")
        info["rid"] = song.rid
        if var meta = info["meta"] as? [String: Any] {
            meta["rid"] = song.rid
            info["meta"] = meta
        }
        return info
    }

    /// For `kg`: Kugou's file hash as `hash`, its audio id as `songmid`.
    static func kugou(_ track: Track, song: KugouAudioSourceProvider.Song) -> [String: Any] {
        var info = base(track, source: "kg", songmid: song.audioID ?? song.hash, albumID: song.albumID)
        info["hash"] = song.hash
        if var meta = info["meta"] as? [String: Any] {
            meta["hash"] = song.hash
            info["meta"] = meta
        }
        return info
    }

    static func json(_ info: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: info, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// LX's `interval`: `mm:ss`, minutes not wrapped at an hour.
    static func interval(milliseconds: Int) -> String? {
        guard milliseconds > 0 else { return nil }
        let seconds = milliseconds / 1_000
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private static func base(_ track: Track, source: String, songmid: Any, albumID: Any) -> [String: Any] {
        let singer = track.artists.map(\.name).joined(separator: "、")
        let types = LXQuality.allCases.map { ["type": $0.rawValue, "size": NSNull()] as [String: Any] }
        let typesByKey = Dictionary(uniqueKeysWithValues: LXQuality.allCases.map {
            ($0.rawValue, ["size": NSNull()] as [String: Any])
        })
        let interval: Any = interval(milliseconds: track.durationMS) ?? NSNull()
        let picture = track.album.picUrl ?? ""
        return [
            "name": track.name,
            "singer": singer,
            "source": source,
            "songmid": songmid,
            "interval": interval,
            "albumName": track.album.name,
            "albumId": albumID,
            "img": picture,
            "types": types,
            "_types": typesByKey,
            "typeUrl": [String: Any](),
            // Fields some scripts read unconditionally; null when unknown
            // rather than missing, so destructuring never throws.
            "hash": NSNull(),
            "rid": NSNull(),
            "copyrightId": NSNull(),
            "strMediaMid": NSNull(),
            // The current shape too, for scripts that read `meta`.
            "meta": [
                "songId": songmid,
                "albumName": track.album.name,
                "albumId": albumID,
                "picUrl": picture,
                "hash": NSNull(),
                "rid": NSNull(),
                "copyrightId": NSNull(),
                "strMediaMid": NSNull(),
                "qualitys": types,
                "_qualitys": typesByKey,
            ] as [String: Any],
        ]
    }
}

/// An imported LX source script taking part in unblock like a built-in
/// source.
///
/// The NetEase song goes to the script as LX's `wy` source, by its own id,
/// when the script serves `wy`; otherwise (or if that fails) the song is
/// looked up on Kuwo or Kugou and passed as `kw`/`kg`. `tx` and `mg` need
/// mid from the platform registry; `mg` needs ids we cannot find.
struct CustomAudioSourceProvider: AudioSourceProvider {
    let record: CustomSourceRecord
    let preferredQuality: AudioQuality
    let runtime: CustomSourceRuntime
    let songLookup: any CustomSourceSongLookup

    init(
        record: CustomSourceRecord,
        preferredQuality: AudioQuality,
        runtime: CustomSourceRuntime,
        songLookup: any CustomSourceSongLookup = BuiltInSongLookup()
    ) {
        self.record = record
        self.preferredQuality = preferredQuality
        self.runtime = runtime
        self.songLookup = songLookup
    }

    var id: AudioSourceID { record.sourceID }
    var displayName: String { record.metadata.name }

    /// LX sources tried, origin platform first. `tx` (QQ mid) and a
    /// direct `kg` hash come from the platform registry; `wy` only when
    /// a real NetEase id exists — never the negative synthetic track id
    /// (that was fed as songmid before, so every wy call failed).
    func resolve(track: Track) async throws -> ResolvedAudioSource? {
        let capabilities = try await runtime.capabilities(for: record)
        #if os(iOS)
        let platformSong = await MainActor.run { PlatformTrackRegistry.song(forTrackID: track.id) }
        #else
        let platformSong: PlatformSong? = nil
        #endif
        var ordered: [String] = []
        func add(_ source: String) {
            if capabilities.supportsMusicURL(source), !ordered.contains(source) { ordered.append(source) }
        }
        switch platformSong?.platform {
        case .qq: add("tx")
        case .kugou: add("kg")
        case .netease: add("wy")
        default: break
        }
        if track.id > 0 { add("wy") }
        add("kw"); add("kg")
        if platformSong?.platform == .qq { add("tx") }
        guard !ordered.isEmpty else { throw CustomSourceError.unsupportedSource }

        var lastError: Error?
        for source in ordered {
            try Task.checkCancellation()
            let info: [String: Any]?
            do {
                info = try await musicInfo(for: track, source: source, platformSong: platformSong)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                continue
            }
            guard let info else { continue }
            let quality = LXQuality.pick(
                preferred: LXQuality(preferredQuality),
                available: capabilities.sources[source]?.qualitys ?? []
            )
            let started = Date()
            do {
                let url = try await runtime.musicURL(
                    for: record,
                    source: source,
                    quality: quality,
                    musicInfoJSON: LXMusicInfo.json(info)
                )
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                SourceStats.record(sourceID: record.id, success: true, latencyMS: ms)
                #if os(iOS)
                RunLog.info(.source, "音源取链成功 \(displayName) [\(source)/\(quality)] 《\(track.name)》 \(ms)ms host=\(url.host ?? "?")")
                #endif
                return ResolvedAudioSource(id: id, displayName: displayName, url: url)
            } catch is CancellationError {
                throw CancellationError()
            } catch CustomSourceError.scriptUnresponsive {
                throw CustomSourceError.scriptUnresponsive
            } catch {
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                SourceStats.record(sourceID: record.id, success: false, latencyMS: ms)
                #if os(iOS)
                RunLog.warning(.source, "音源取链失败 \(displayName) [\(source)/\(quality)] 《\(track.name)》 \(ms)ms：\(error.localizedDescription)")
                #endif
                lastError = error
            }
        }
        if let lastError { throw lastError }
        return nil
    }

    private func musicInfo(for track: Track, source: String,
                           platformSong: PlatformSong?) async throws -> [String: Any]? {
        switch source {
        case "tx":
            guard let platformSong, platformSong.platform == .qq else { return nil }
            return LXMusicInfo.qq(track, mid: platformSong.platformID)
        case "wy":
            if let platformSong, platformSong.platform == .netease {
                return LXMusicInfo.netease(track, id: platformSong.platformID)
            }
            guard track.id > 0 else { return nil }
            return LXMusicInfo.netease(track)
        case "kw":
            return try await songLookup.kuwo(for: track).map { LXMusicInfo.kuwo(track, song: $0) }
        case "kg":
            if let platformSong, platformSong.platform == .kugou {
                return LXMusicInfo.kugouHash(track, hash: platformSong.platformID)
            }
            return try await songLookup.kugou(for: track).map { LXMusicInfo.kugou(track, song: $0) }
        default:
            return nil
        }
    }
}
