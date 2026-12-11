import Combine
import CryptoKit
import Foundation

/// Uaena Music multi-platform layer (second milestone).
///
/// Five platforms are presented as account cards, in the user's own order.
/// Only NetEase (the kumone base) and KuGou search are actually wired up;
/// the rest are honest framework stubs that report 待接入 instead of
/// fabricating data. Playback of non-NetEase songs goes through the user's
/// imported LX sources, exactly like gray NetEase tracks.

enum MusicPlatform: String, CaseIterable, Codable, Hashable, Sendable {
    case qishui
    case qq
    case netease
    case kugou
    case bodian

    var displayName: String {
        switch self {
        case .qishui: return String(localized: "汽水音乐")
        case .qq: return String(localized: "QQ音乐")
        case .netease: return String(localized: "网易云音乐")
        case .kugou: return String(localized: "酷狗音乐")
        case .bodian: return String(localized: "波点音乐")
        }
    }

    var shortName: String {
        switch self {
        case .qishui: return String(localized: "汽水")
        case .qq: return "QQ"
        case .netease: return String(localized: "网易云")
        case .kugou: return String(localized: "酷狗")
        case .bodian: return String(localized: "波点")
        }
    }

    /// Whether search is actually connected for this platform.
    var searchConnected: Bool { self == .netease || self == .kugou }

    /// Whether account login is actually connected for this platform.
    var loginConnected: Bool { self == .netease }
}

/// One song as a platform adapter returns it, before it becomes a `Track`.
struct PlatformSong: Hashable, Sendable, Identifiable {
    let platform: MusicPlatform
    /// The platform's own song identifier (NetEase id, KuGou hash, …).
    let platformID: String
    let title: String
    let artist: String
    let album: String
    let durationSeconds: Int
    let coverURL: URL?

    var id: String { "\(platform.rawValue):\(platformID)" }

    /// Stable negative track id (never collides with NetEase ids).
    var trackID: Int {
        var hash: UInt64 = 1469598103934665603
        for byte in id.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return -Int(hash % 2_000_000_000) - 1
    }

    var asTrack: Track {
        Track(id: trackID, name: title,
              artists: [ArtistRef(id: 0, name: artist)],
              album: AlbumRef(id: 0, name: album, picUrl: coverURL?.absoluteString),
              durationMS: durationSeconds * 1000)
    }
}

/// Platform songs currently in the play queue, by their negative track id,
/// so the player can resolve them through the platform adapter first and
/// the enabled LX sources as fallback.
@MainActor
enum PlatformTrackRegistry {
    private(set) static var songs: [Int: PlatformSong] = [:]
    static func register(_ list: [PlatformSong]) {
        for song in list { songs[song.trackID] = song }
    }
    static func song(forTrackID id: Int) -> PlatformSong? { songs[id] }
}

enum PlatformAdapterError: LocalizedError {
    case notIntegrated(MusicPlatform)
    case notLoggedIn(MusicPlatform)
    case noPlayableURL(MusicPlatform)
    case badResponse(MusicPlatform)

    var errorDescription: String? {
        switch self {
        case .notIntegrated(let platform):
            return String(localized: "\(platform.displayName)尚未接入，敬请期待")
        case .notLoggedIn(let platform):
            return String(localized: "\(platform.displayName)未登录")
        case .noPlayableURL(let platform):
            return String(localized: "\(platform.displayName)未返回可播放地址（可能需要会员或登录）")
        case .badResponse(let platform):
            return String(localized: "\(platform.displayName)返回数据异常")
        }
    }
}

/// What every platform must provide. Implementations that are not wired up
/// yet throw `PlatformAdapterError.notIntegrated`.
protocol PlatformAdapter: Sendable {
    var platform: MusicPlatform { get }
    func searchSongs(_ keywords: String, limit: Int) async throws -> [PlatformSong]
    func songURL(for song: PlatformSong) async throws -> URL
    func lyrics(for song: PlatformSong) async throws -> String?
    func userPlaylists() async throws -> [String]
}

struct NeteasePlatformAdapter: PlatformAdapter {
    let platform: MusicPlatform = .netease

    func searchSongs(_ keywords: String, limit: Int) async throws -> [PlatformSong] {
        let result = try await MusicAPI.search(keywords, type: .songs, limit: limit)
        return (result.songs ?? []).map { track in
            PlatformSong(platform: .netease, platformID: String(track.id),
                         title: track.name, artist: track.artistNames,
                         album: track.album.name, durationSeconds: Int(track.duration),
                         coverURL: track.album.picUrl.flatMap(URL.init(string:)))
        }
    }

    func songURL(for song: PlatformSong) async throws -> URL {
        guard let id = Int(song.platformID) else { throw PlatformAdapterError.badResponse(.netease) }
        let data = try await MusicAPI.songURL(ids: [id], level: "standard")
        guard let raw = data.first?.url, let url = URL(string: raw) else {
            throw PlatformAdapterError.noPlayableURL(.netease)
        }
        return url
    }

    func lyrics(for song: PlatformSong) async throws -> String? {
        guard let id = Int(song.platformID) else { return nil }
        return try await MusicAPI.lyric(id: id).lrc?.lyric
    }

    func userPlaylists() async throws -> [String] {
        try await MainActor.run {
            guard AccountStore.shared.isLoggedIn else {
                throw PlatformAdapterError.notLoggedIn(.netease)
            }
            return AccountStore.shared.userPlaylists.map(\.name)
        }
    }
}

/// KuGou search over its official mobile endpoint (the same one the
/// built-in gray-track lookup uses). Protocol reference: the open-source
/// MakcRe/KuGouMusicApi project (MIT) documents `/search` and `/song/url`
/// as needing account authentication (`error_code: 152`) and a registered
/// `dfid`; anonymous search through `mobilecdn.kugou.com` works, anonymous
/// play-URL requests are refused for paid songs (verified 2026-12-11), so
/// `songURL` is best-effort and reports honestly when refused.
struct KugouPlatformAdapter: PlatformAdapter {
    let platform: MusicPlatform = .kugou

    func searchSongs(_ keywords: String, limit: Int) async throws -> [PlatformSong] {
        var components = URLComponents(string: "https://mobilecdn.kugou.com/api/v3/search/song")!
        components.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "keyword", value: keywords),
            URLQueryItem(name: "page", value: "1"),
            URLQueryItem(name: "pagesize", value: String(max(1, min(limit, 50)))),
        ]
        guard let url = components.url else { throw PlatformAdapterError.badResponse(.kugou) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("UaenaMusic", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObject = object["data"] as? [String: Any],
              let info = dataObject["info"] as? [[String: Any]] else {
            throw PlatformAdapterError.badResponse(.kugou)
        }
        var seen = Set<String>()
        return info.compactMap { item in
            guard let hash = item["hash"] as? String, !hash.isEmpty,
                  seen.insert(hash).inserted,
                  let title = item["songname"] as? String else { return nil }
            let cover = ((item["trans_param"] as? [String: Any])?["union_cover"] as? String)?
                .replacingOccurrences(of: "{size}", with: "240")
            return PlatformSong(
                platform: .kugou, platformID: hash, title: title,
                artist: item["singername"] as? String ?? "",
                album: item["album_name"] as? String ?? "",
                durationSeconds: item["duration"] as? Int ?? 0,
                coverURL: cover.flatMap(URL.init(string:)))
        }
    }

    func songURL(for song: PlatformSong) async throws -> URL {
        let hash = song.platformID
        let key = Insecure.MD5.hash(data: Data("\(hash)kgcloudv2".utf8))
            .map { String(format: "%02x", $0) }.joined()
        var components = URLComponents(string: "https://trackercdn.kugou.com/i/v2/")!
        components.queryItems = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "hash", value: hash),
            URLQueryItem(name: "appid", value: "1005"),
            URLQueryItem(name: "pid", value: "2"),
            URLQueryItem(name: "cmd", value: "25"),
            URLQueryItem(name: "behavior", value: "play"),
        ]
        guard let url = components.url else { throw PlatformAdapterError.badResponse(.kugou) }
        let (data, _) = try await URLSession.shared.data(from: url)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = (object["url"] as? [String])?.first,
              let stream = URL(string: raw) else {
            throw PlatformAdapterError.noPlayableURL(.kugou)
        }
        return stream
    }

    func lyrics(for song: PlatformSong) async throws -> String? {
        // KuGou lyrics need the krc search/download pair plus decoding;
        // not wired up yet.
        throw PlatformAdapterError.notIntegrated(.kugou)
    }

    func userPlaylists() async throws -> [String] {
        throw PlatformAdapterError.notLoggedIn(.kugou)
    }
}

/// Framework stub for platforms that are not connected yet (QQ / 汽水 / 波点).
/// QQ's open protocol references (e.g. Rain120/qq-music-api, MIT) need
/// account credentials that expire quickly and carry the highest rights
/// risk; 汽水 and 波点 have no mature open API base. All three stay stubs
/// until evaluated properly.
struct StubPlatformAdapter: PlatformAdapter {
    let platform: MusicPlatform

    func searchSongs(_ keywords: String, limit: Int) async throws -> [PlatformSong] {
        throw PlatformAdapterError.notIntegrated(platform)
    }
    func songURL(for song: PlatformSong) async throws -> URL {
        throw PlatformAdapterError.notIntegrated(platform)
    }
    func lyrics(for song: PlatformSong) async throws -> String? {
        throw PlatformAdapterError.notIntegrated(platform)
    }
    func userPlaylists() async throws -> [String] {
        throw PlatformAdapterError.notIntegrated(platform)
    }
}

enum PlatformAdapters {
    static func adapter(for platform: MusicPlatform) -> any PlatformAdapter {
        switch platform {
        case .netease: return NeteasePlatformAdapter()
        case .kugou: return KugouPlatformAdapter()
        case .qishui, .qq, .bodian: return StubPlatformAdapter(platform: platform)
        }
    }
}

/// The user's platform cards: order (priority) and enabled switches,
/// persisted locally. Login state itself lives with each platform
/// (NetEase in `AccountStore`); the rest report 未登录 until connected.
@MainActor
final class PlatformAccountStore: ObservableObject {
    static let shared = PlatformAccountStore()

    @Published private(set) var order: [MusicPlatform]
    @Published private(set) var enabled: Set<MusicPlatform>

    private static let orderKey = "uaena.platformOrder"
    private static let enabledKey = "uaena.platformEnabled"

    private init() {
        let defaults = UserDefaults.standard
        let storedOrder = (defaults.stringArray(forKey: Self.orderKey) ?? [])
            .compactMap(MusicPlatform.init(rawValue:))
        var seen = Set<MusicPlatform>()
        var order = storedOrder.filter { seen.insert($0).inserted }
        order += MusicPlatform.allCases.filter { seen.insert($0).inserted }
        self.order = order
        if let storedEnabled = defaults.stringArray(forKey: Self.enabledKey) {
            enabled = Set(storedEnabled.compactMap(MusicPlatform.init(rawValue:)))
        } else {
            enabled = Set(MusicPlatform.allCases)
        }
    }

    var enabledInOrder: [MusicPlatform] { order.filter { enabled.contains($0) } }

    func isEnabled(_ platform: MusicPlatform) -> Bool { enabled.contains(platform) }

    func setEnabled(_ isOn: Bool, for platform: MusicPlatform) {
        if isOn { enabled.insert(platform) } else { enabled.remove(platform) }
        UserDefaults.standard.set(enabled.map(\.rawValue).sorted(), forKey: Self.enabledKey)
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        order.move(fromOffsets: fromOffsets, toOffset: toOffset)
        UserDefaults.standard.set(order.map(\.rawValue), forKey: Self.orderKey)
    }

    /// Login state shown on the card. Only NetEase is connected; the rest
    /// are honestly 未登录 (their login is not wired up yet).
    func loginStateText(for platform: MusicPlatform) -> String {
        switch platform {
        case .netease:
            if let profile = AccountStore.shared.profile {
                return profile.nickname
            }
            return String(localized: "未登录")
        case .kugou:
            return String(localized: "未登录 · 搜索已接入")
        case .qishui, .qq, .bodian:
            return String(localized: "未登录 · 待接入")
        }
    }

    var isLoggedIn: (MusicPlatform) -> Bool {
        { platform in platform == .netease && AccountStore.shared.isLoggedIn }
    }
}
