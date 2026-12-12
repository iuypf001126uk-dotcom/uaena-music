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
    var searchConnected: Bool { true } // 五平台匿名搜索全部接入，免登录

    /// Whether account login is actually connected for this platform.
    var loginConnected: Bool { true }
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
    /// 综合搜索点播的曲目：不用官方取链，统一走 LX 音源
    /// （固定音源优先，未固定用筛选出的优质音源竞速）。
    private(set) static var comprehensiveTrackIDs: Set<Int> = []
    static func register(_ list: [PlatformSong], comprehensive: Bool = false) {
        for song in list {
            songs[song.trackID] = song
            if comprehensive { comprehensiveTrackIDs.insert(song.trackID) }
        }
    }
    static func markComprehensive(trackID: Int) {
        comprehensiveTrackIDs.insert(trackID)
    }
    static func isComprehensive(trackID: Int) -> Bool {
        comprehensiveTrackIDs.contains(trackID)
    }
    static func song(forTrackID id: Int) -> PlatformSong? { songs[id] }
}

/// 直链曲目注册表：相声等已有免费直链的内容进统一播放队列时，
/// 按负 track id 登记直链，播放器解析时优先直链，与音乐共用
/// 同一播放器/迷你条/播放页（2026-12-11 用户要求不要分开）。
@MainActor
enum DirectStreamRegistry {
    private(set) static var urls: [Int: URL] = [:]
    static func register(trackID: Int, url: URL) { urls[trackID] = url }
    static func url(forTrackID id: Int) -> URL? { urls[id] }
}

enum PlatformAdapterError: LocalizedError {
    case notIntegrated(MusicPlatform)
    case notLoggedIn(MusicPlatform)
    case noPlayableURL(MusicPlatform)
    case badResponse(MusicPlatform)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        case .notIntegrated(let platform):
            return String(localized: "\(platform.displayName)接口暂时不可用，请稍后重试或切换其他平台")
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
        var seen = Set<Int>()
        return (result.songs ?? []).filter { seen.insert($0.id).inserted }.map { track in
            PlatformSong(platform: .netease, platformID: String(track.id),
                         title: track.name, artist: track.artistNames,
                         album: track.album.name, durationSeconds: max(0, track.durationMS / 1000),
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
        var components = URLComponents(string: "http://mobilecdn.kugou.com/api/v3/search/song")!
        components.queryItems = [
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "keyword", value: keywords),
            URLQueryItem(name: "page", value: "1"),
            URLQueryItem(name: "pagesize", value: String(max(1, min(limit, 50)))),
        ]
        guard let url = components.url else { throw PlatformAdapterError.badResponse(.kugou) }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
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
            // 酷狗封面是 http，ATS 会拦：升级 https（周杰伦基准复现）。
            let cover = ((item["trans_param"] as? [String: Any])?["union_cover"] as? String)?
                .replacingOccurrences(of: "{size}", with: "240")
                .replacingOccurrences(of: "http://", with: "https://")
            return PlatformSong(
                platform: .kugou, platformID: hash, title: title,
                artist: item["singername"] as? String ?? "",
                album: item["album_name"] as? String ?? "",
                durationSeconds: (item["duration"] as? NSNumber)?.intValue ?? 0,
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
        // KuGou krc decoding not wired; return nil so the multi-source
        // lyrics fallback (same-song cross-platform + LRCLIB) runs.
        nil
    }

    func userPlaylists() async throws -> [String] {
        throw PlatformAdapterError.notLoggedIn(.kugou)
    }
}

/// QQ 音乐匿名搜索（c.y.qq.com 公开搜索接口）+ vkey 取链。
/// 协议参考开源项目 Rain120/qq-music-api（MIT）登记的公开端点，自行实现；
/// 付费曲匿名 vkey 会被拒，此时由已启用 LX 音源竞速兜底。
struct QQPlatformAdapter: PlatformAdapter {
    let platform: MusicPlatform = .qq

    func searchSongs(_ keywords: String, limit: Int) async throws -> [PlatformSong] {
        // DoSearchForQQMusicLite 匿名搜索（与内置 QQ 插件同一接口，
        // 实测「周杰伦」出 20 条发如雪/晴天/枫…）；老 client_search_cp
        // 已返回 HTTP 500，不要再用。
        let body: [String: Any] = [
            "comm": ["ct": 11, "cv": "1003006", "v": "1003006",
                     "tmeAppID": "qqmusiclight", "nettype": "NETWORK_WIFI",
                     "udid": "0", "uid": "0"],
            "req_0": ["module": "music.search.SearchCgiService",
                      "method": "DoSearchForQQMusicLite",
                      "param": ["search_id": String(Int64.random(in: 10_000_000_000_000_000...99_999_999_999_999_999)),
                                "remoteplace": "search.android.keyboard",
                                "query": keywords, "search_type": 7,
                                "num_per_page": max(1, min(limit, 30)), "page_num": 1,
                                "highlight": 0, "nqc_flag": 0, "page_id": 1, "grp": 1]],
        ]
        var request = URLRequest(url: URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!,
                                 timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("okhttp/3.14.9", forHTTPHeaderField: "User-Agent")
        request.setValue("tmeLoginType=-1", forHTTPHeaderField: "Cookie")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let block = object["req_0"] as? [String: Any],
              let list = ((block["data"] as? [String: Any])?["body"] as? [String: Any])?["item_song"] as? [[String: Any]] else {
            throw PlatformAdapterError.badResponse(.qq)
        }
        var seen = Set<String>()
        return list.compactMap { item in
            guard let mid = (item["songmid"] as? String) ?? (item["mid"] as? String),
                  !mid.isEmpty, seen.insert(mid).inserted,
                  let title = (item["songname"] as? String) ?? (item["name"] as? String) else { return nil }
            let singers = ((item["singer"] as? [[String: Any]]) ?? (item["songer"] as? [[String: Any]]) ?? [])
                .compactMap { $0["name"] as? String }.joined(separator: " / ")
            let album = item["album"] as? [String: Any]
            let albumMid = (album?["mid"] as? String) ?? (item["albummid"] as? String) ?? ""
            let cover = albumMid.isEmpty ? nil
                : URL(string: "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(albumMid).jpg")
            return PlatformSong(platform: .qq, platformID: mid, title: title,
                                artist: singers,
                                album: (album?["name"] as? String) ?? (item["albumname"] as? String) ?? "",
                                durationSeconds: (item["interval"] as? NSNumber)?.intValue ?? 0, coverURL: cover)
        }
    }

    func songURL(for song: PlatformSong) async throws -> URL {
        // 已登录带上账号凭据取链：此前恒 uin=0 匿名，周杰伦等
        // 会员曲 purl 恒空（录屏连续无法播放根因之一）。
        let credential = await MainActor.run { PlatformCredentialStore.load(.qq) }
        let uin = credential?.userID
            ?? credential?.cookies["uin"]?.replacingOccurrences(of: "o", with: "")
            ?? "0"
        let body: [String: Any] = [
            "comm": ["uin": Int(uin) ?? 0, "format": "json", "ct": 24, "cv": 0],
            "req_0": ["module": "vkey.GetVkeyServer", "method": "CgiGetVkey",
                      "param": ["guid": "1234567890", "songmid": [song.platformID],
                                "songtype": [0], "uin": uin, "loginflag": 1, "platform": "20"]],
        ]
        var request = URLRequest(url: URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!,
                                 timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        if let credential, !credential.cookies.isEmpty {
            request.setValue(credential.cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; "),
                             forHTTPHeaderField: "Cookie")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reqData = (object["req_0"] as? [String: Any])?["data"] as? [String: Any],
              let info = (reqData["midurlinfo"] as? [[String: Any]])?.first,
              let purl = info["purl"] as? String, !purl.isEmpty,
              let sip = (reqData["sip"] as? [String])?.first,
              let url = URL(string: sip + purl) else {
            throw PlatformAdapterError.noPlayableURL(.qq)
        }
        return url
    }

    func lyrics(for song: PlatformSong) async throws -> String? { nil }
    func userPlaylists() async throws -> [String] { throw PlatformAdapterError.notLoggedIn(.qq) }
}

/// 波点音乐（酷我系）匿名搜索 bd-api.kuwo.cn + mobi.kuwo.cn 取链。
/// 协议参考开源 CharlesPikachu/musicdl（bodian.py）登记的公开端点，自行实现；
/// 搜索免登录已实测可用，取链受地区版权限制时由 LX 音源兜底。
struct BodianPlatformAdapter: PlatformAdapter {
    let platform: MusicPlatform = .bodian

    private var deviceID: String {
        let key = "uaena.bodianDevID"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let value = Insecure.MD5.hash(data: Data(UUID().uuidString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(value, forKey: key)
        return value
    }

    func searchSongs(_ keywords: String, limit: Int) async throws -> [PlatformSong] {
        var components = URLComponents(string: "https://bd-api.kuwo.cn/api/search/music/list")!
        components.queryItems = [
            URLQueryItem(name: "pn", value: "0"),
            URLQueryItem(name: "rn", value: String(max(1, min(limit, 50)))),
            URLQueryItem(name: "keyword", value: keywords),
            URLQueryItem(name: "correct", value: "1"),
            URLQueryItem(name: "uid", value: "-1"),
            URLQueryItem(name: "token", value: ""),
        ]
        guard let url = components.url else { throw PlatformAdapterError.badResponse(.bodian) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        for (field, value) in [("User-Agent", "Dart/3.3 (dart:io)"), ("plat", "win"),
                               ("api-ver", "application/json"), ("channel", "W1"),
                               ("net", "wifi"), ("ver", "1.1.5"), ("svrver", "13"),
                               ("devid", deviceID), ("qimei36", deviceID)] {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = (object["data"] as? [String: Any])?["resultList"] as? [[String: Any]] else {
            throw PlatformAdapterError.badResponse(.bodian)
        }
        var seen = Set<String>()
        return list.compactMap { item in
            let rawID = (item["id"] as? NSNumber)?.stringValue ?? item["id"] as? String ?? ""
            guard !rawID.isEmpty, seen.insert(rawID).inserted,
                  let title = item["name"] as? String ?? item["songName"] as? String else { return nil }
            return PlatformSong(platform: .bodian, platformID: rawID, title: title,
                                artist: item["artist"] as? String ?? "",
                                album: item["album"] as? String ?? "",
                                durationSeconds: (item["duration"] as? NSNumber)?.intValue ?? 0,
                                coverURL: ((item["albumPic"] as? String)?
                                    .replacingOccurrences(of: "http://", with: "https://"))
                                    .flatMap { URL(string: $0) })
        }
    }

    func songURL(for song: PlatformSong) async throws -> URL {
        var components = URLComponents(string: "https://mobi.kuwo.cn/mobi.s")!
        components.queryItems = [
            URLQueryItem(name: "f", value: "web"),
            URLQueryItem(name: "user", value: String(Int.random(in: 1_000_000...10_000_000))),
            URLQueryItem(name: "source", value: "kwplayerhd_ar_4.3.0.8_tianbao_T1A_qirui.apk"),
            URLQueryItem(name: "type", value: "convert_url_with_sign"),
            URLQueryItem(name: "br", value: "320kmp3"),
            URLQueryItem(name: "rid", value: song.platformID),
        ]
        guard let url = components.url else { throw PlatformAdapterError.badResponse(.bodian) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Dart/2.19 (dart:io)", forHTTPHeaderField: "User-Agent")
        request.setValue("ar", forHTTPHeaderField: "plat")
        request.setValue("aliopen", forHTTPHeaderField: "channel")
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = (object["data"] as? [String: Any])?["url"] as? String,
              raw.hasPrefix("http"), let stream = URL(string: raw) else {
            throw PlatformAdapterError.noPlayableURL(.bodian)
        }
        return stream
    }

    func lyrics(for song: PlatformSong) async throws -> String? { nil }
    func userPlaylists() async throws -> [String] { throw PlatformAdapterError.notLoggedIn(.bodian) }
}

/// 汽水音乐（Luna）匿名搜索 api.qishui.com/luna/search/track +
/// PC track_v2 两段取链。协议参考开源 guowenye/qishui-api 与
/// CharlesPikachu/musicdl（soda.py）登记的公开端点，自行实现；
/// 官方流可能带加密（PlayAuth），拿不到明文流时由 LX 音源兜底。
struct QishuiPlatformAdapter: PlatformAdapter {
    let platform: MusicPlatform = .qishui

    /// 每安装生成并持久化的设备标识（此前全安装共用硬编码 ID，
    /// 正是会被风控拒绝的模式）。
    private static var deviceID: String { persistentID(key: "uaena.qishuiDeviceID") }
    private static var installID: String { persistentID(key: "uaena.qishuiInstallID") }
    private static func persistentID(key: String) -> String {
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let value = String(Int64.random(in: 2_000_000_000_000_000...2_999_999_999_999_999))
        UserDefaults.standard.set(value, forKey: key)
        return value
    }

    func searchSongs(_ keywords: String, limit: Int) async throws -> [PlatformSong] {
        // 签名 PC 搜索为主（与内置汽水插件同一接口/签名服务，用户
        // 已知情放行该签名地址）：未签名安卓接口真机常回空体，
        // 推荐货架全空回退网易云（2026-12-12 截图）。签名失败
        // 再退安卓接口，两条都空才抛错。
        if let songs = try? await searchSignedPC(keywords, limit: limit), !songs.isEmpty {
            return songs
        }
        return try await searchAndroid(keywords, limit: limit)
    }

    /// 签名令牌运行时从内置汽水插件文件读取，不在 Swift 再抄一份。
    private static var signerToken: String? {
        guard let root = Bundle.module.url(forResource: "CodaPlugins", withExtension: nil),
              let text = try? String(contentsOf: root.appendingPathComponent("qishui/index.js"),
                                     encoding: .utf8),
              let range = text.range(of: "SIGNER_TOKEN = '") else { return nil }
        let rest = text[range.upperBound...]
        guard let end = rest.firstIndex(of: "'") else { return nil }
        return String(rest[..<end])
    }

    private func searchSignedPC(_ keywords: String, limit: Int) async throws -> [PlatformSong] {
        guard let token = Self.signerToken else { throw PlatformAdapterError.badResponse(.qishui) }
        let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
        let device = String(timestamp)
        var components = URLComponents(string: "https://api.qishui.com/luna/pc/search/track")!
        components.queryItems = [
            ("aid", "386088"), ("app_name", "luna_pc"), ("region", "cn"),
            ("geo_region", "cn"), ("os_region", "cn"), ("sim_region", ""),
            ("device_id", device), ("cdid", ""), ("iid", String(timestamp + 1)),
            ("version_name", "3.3.0"), ("version_code", "30030000"),
            ("channel", "official"), ("build_mode", "master"),
            ("network_carrier", ""), ("ac", "wifi"), ("tz_name", "Asia/Shanghai"),
            ("resolution", ""), ("device_platform", "windows"),
            ("device_type", "Windows"), ("os_version", "Windows 11"), ("fp", device),
            ("q", keywords), ("cursor", "0"), ("count", "20"),
        ].map { URLQueryItem(name: $0.0, value: $0.1) }
        guard var url = components.url else { throw PlatformAdapterError.badResponse(.qishui) }
        let agent = "LunaPC/3.3.0(359450208)"
        var headers = ["User-Agent": agent, "x-luna-background-type": "foreground",
                       "x-luna-is-background-req": "0", "x-luna-is-local-user": "1"]
        // 已登录带账号 Cookie（签名服务会收到含 Cookie 的请求头，
        // 与汽水插件同一放行范围）；未登录不带空 Cookie。
        if let credential = await MainActor.run(body: { PlatformCredentialStore.load(.qishui) }),
           !credential.cookies.isEmpty {
            headers["Cookie"] = credential.cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
        }
        var signRequest = URLRequest(url: URL(string: "http://103.236.75.83:8899/sign")!,
                                     timeoutInterval: 10)
        signRequest.httpMethod = "POST"
        signRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        signRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        signRequest.httpBody = try JSONSerialization.data(withJSONObject: [
            "url": url.absoluteString, "method": "GET", "body": "",
            "headers": headers, "ts_ms": timestamp,
        ])
        let (signData, signResponse) = try await URLSession.shared.data(for: signRequest)
        guard (signResponse as? HTTPURLResponse)?.statusCode == 200,
              let signature = try? JSONSerialization.jsonObject(with: signData) as? [String: Any],
              signature["ok"] as? Bool != false else {
            throw PlatformAdapterError.badResponse(.qishui)
        }
        let returned = (signature["headers"] as? [String: Any]) ?? [:]
        for key in ["x-helios", "x-medusa"] {
            let value = (returned.first { $0.key.lowercased() == key }?.value as? String)
                ?? (signature.first { $0.key.lowercased() == key }?.value as? String)
            guard let value, !value.isEmpty else { throw PlatformAdapterError.badResponse(.qishui) }
            headers[key] = value
        }
        for (field, name) in [("ms_token", "msToken"), ("a_bogus", "a_bogus")] {
            if let value = signature[field] as? String, !value.isEmpty {
                components.queryItems?.append(URLQueryItem(name: name, value: value))
            }
        }
        if let signedURL = components.url { url = signedURL }
        var request = URLRequest(url: url, timeoutInterval: 15)
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlatformAdapterError.badResponse(.qishui)
        }
        return Array(Self.parseTracks(object).prefix(max(1, limit)))
    }

    private func searchAndroid(_ keywords: String, limit: Int) async throws -> [PlatformSong] {
        var components = URLComponents(string: "https://api.qishui.com/luna/search/track")!
        components.queryItems = [
            ("device_platform", "android"), ("os", "android"), ("ssmix", "a"),
            ("channel", "xiaomi_8478_64"), ("aid", "386088"), ("app_name", "luna"),
            ("version_code", "100198030"), ("version_name", "19.8.0"),
            ("manifest_version_code", "100198030"), ("update_version_code", "100198030"),
            ("resolution", "1080*1920"), ("dpi", "480"), ("device_type", "ABR-AL80"),
            ("device_brand", "HUAWEI"), ("language", "zh"), ("os_api", "35"),
            ("os_version", "15"), ("ac", "wifi"), ("device_model", "ABR-AL80"),
            ("package", "com.luna.music"),
            ("device_id", Self.deviceID), ("iid", Self.installID),
            ("q", keywords), ("cursor", "0"),
            ("count", String(max(1, min(limit, 20)))),
        ].map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = components.url else { throw PlatformAdapterError.badResponse(.qishui) }
        // Empty-body 200s happen on some networks/regions: retry once with
        // fresh device ids before giving up (caller then falls back to the
        // other platforms' search, never a placeholder page).
        var object: [String: Any]?
        for attempt in 0..<2 {
            var request = URLRequest(url: url, timeoutInterval: 8)
            request.setValue("com.luna.music/19.8.0 (Linux; Android 15; ABR-AL80)", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if attempt == 1 {
                var retry = URLComponents(url: url, resolvingAgainstBaseURL: false)!
                retry.queryItems = (retry.queryItems ?? []).map { item in
                    switch item.name {
                    case "device_id": return URLQueryItem(name: item.name, value: String(Int64.random(in: 2_000_000_000_000_000...2_999_999_999_999_999)))
                    case "iid": return URLQueryItem(name: item.name, value: String(Int64.random(in: 2_000_000_000_000_000...2_999_999_999_999_999)))
                    default: return item
                    }
                }
                if let retryURL = retry.url { request.url = retryURL }
            }
            if let (data, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty,
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                object = parsed
                break
            }
        }
        guard let object else { throw PlatformAdapterError.badResponse(.qishui) }
        return Self.parseTracks(object)
    }

    /// 结果结构：result_groups[].data[].entity.track（宽容解析）。
    private static func parseTracks(_ object: [String: Any]) -> [PlatformSong] {
        var tracks: [[String: Any]] = []
        func collect(_ value: Any) {
            if let dict = value as? [String: Any] {
                if let entity = dict["entity"] as? [String: Any],
                   let track = entity["track"] as? [String: Any] { tracks.append(track) }
                if let track = dict["track"] as? [String: Any], track["artists"] != nil {
                    tracks.append(track)
                }
                for child in dict.values { collect(child) }
            } else if let array = value as? [Any] {
                for child in array { collect(child) }
            }
        }
        collect(object)
        var seen = Set<String>()
        return tracks.compactMap { track in
            let rawID = (track["id"] as? NSNumber)?.stringValue ?? track["id"] as? String ?? ""
            guard !rawID.isEmpty, seen.insert(rawID).inserted,
                  let title = track["name"] as? String else { return nil }
            let artists = (track["artists"] as? [[String: Any]] ?? [])
                .compactMap { $0["name"] as? String }.joined(separator: " / ")
            let album = track["album"] as? [String: Any]
            var cover: URL?
            if let coverDict = album?["url_cover"] as? [String: Any],
               let base = (coverDict["urls"] as? [String])?.first,
               let uri = coverDict["uri"] as? String {
                cover = URL(string: base + uri + "~c5_500x500.jpg")
            }
            let durationMS = (track["duration"] as? NSNumber)?.intValue ?? 0
            return PlatformSong(platform: .qishui, platformID: rawID, title: title,
                                artist: artists, album: album?["name"] as? String ?? "",
                                durationSeconds: durationMS > 10000 ? durationMS / 1000 : durationMS,
                                coverURL: cover)
        }
    }

    func songURL(for song: PlatformSong) async throws -> URL {
        var components = URLComponents(string: "https://api.qishui.com/luna/pc/track_v2")!
        components.queryItems = [
            ("aid", "386088"), ("app_name", "luna_pc"), ("region", "cn"),
            ("geo_region", "cn"), ("os_region", "cn"), ("device_id", "3753066532709850"),
            ("iid", "850377327519292"), ("version_name", "3.7.0"),
            ("version_code", "30070000"), ("channel", "official"),
            ("device_platform", "windows"), ("device_type", "Windows"),
            ("os_version", "Windows 10"),
        ].map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = components.url else { throw PlatformAdapterError.badResponse(.qishui) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("LunaPC/3.7.0(408871041)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "track_id": song.platformID, "media_type": "track",
            "queue_type": "search_one_track", "scene_name": "search",
        ])
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let playerInfo = (object["track_player"] as? [String: Any])?["url_player_info"] as? String,
              let infoURL = URL(string: playerInfo) else {
            throw PlatformAdapterError.noPlayableURL(.qishui)
        }
        let (infoData, _) = try await URLSession.shared.data(from: infoURL)
        guard let info = try? JSONSerialization.jsonObject(with: infoData) as? [String: Any],
              let list = ((info["Result"] as? [String: Any])?["Data"] as? [String: Any])?["PlayInfoList"] as? [[String: Any]] else {
            throw PlatformAdapterError.noPlayableURL(.qishui)
        }
        // 只用无加密的明文流；带 PlayAuth 的加密流不硬解，交给 LX 音源兜底。
        for item in list where (item["PlayAuth"] as? String ?? "").isEmpty {
            if let raw = item["MainPlayUrl"] as? String ?? item["BackupPlayUrl"] as? String,
               let stream = URL(string: raw) { return stream }
        }
        throw PlatformAdapterError.noPlayableURL(.qishui)
    }

    func lyrics(for song: PlatformSong) async throws -> String? { nil }
    func userPlaylists() async throws -> [String] { throw PlatformAdapterError.notLoggedIn(.qishui) }
}

enum PlatformAdapters {
    static func adapter(for platform: MusicPlatform) -> any PlatformAdapter {
        switch platform {
        case .netease: return NeteasePlatformAdapter()
        case .kugou: return KugouPlatformAdapter()
        case .qq: return QQPlatformAdapter()
        case .bodian: return BodianPlatformAdapter()
        case .qishui: return QishuiPlatformAdapter()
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

    /// 点选推荐页平台大卡：把该平台移到第一位并启用，
    /// 推荐随即跟随它（与账号管理排序同一规则）。
    func moveToFront(_ platform: MusicPlatform) {
        order.removeAll { $0 == platform }
        order.insert(platform, at: 0)
        enabled.insert(platform)
        UserDefaults.standard.set(order.map(\.rawValue), forKey: Self.orderKey)
        UserDefaults.standard.set(enabled.map(\.rawValue).sorted(), forKey: Self.enabledKey)
        objectWillChange.send()
        refreshCurrentProfile()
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
                return PlatformLoginService.cleanProfileText(profile.nickname, maxLength: 60)
                    ?? String(localized: "网易云用户")
            }
            return String(localized: "未登录 · 点按登录")
        case .kugou, .qishui, .qq, .bodian:
            if let credential = PlatformCredentialStore.load(platform) {
                return PlatformLoginService.cleanProfileText(credential.nickname, maxLength: 60)
                    ?? String(localized: "\(platform.displayName)用户")
            }
            return platform == .qq
                ? String(localized: "未登录 · 点按扫码登录")
                : String(localized: "未登录 · 点按手机号登录")
        }
    }

    var isLoggedIn: (MusicPlatform) -> Bool {
        { platform in
            platform == .netease
                ? AccountStore.shared.isLoggedIn
                : PlatformCredentialStore.load(platform) != nil
        }
    }

    /// Login/logout happened outside the store: republish so cards update.
    func refreshLoginState() { objectWillChange.send() }

    /// 当前第一位启用账号（切换目标）。
    var currentPlatform: MusicPlatform { enabledInOrder.first ?? order.first ?? .netease }

    /// 「我的」页头部真实资料：跟随当前账号平台，不再写死网易云
    /// （2026-12-12 用户反馈切换 QQ 后头像昵称没变）。
    var headerProfile: PlatformHeaderProfile {
        let platform = currentPlatform
        if platform == .netease {
            if let profile = AccountStore.shared.profile {
                return PlatformHeaderProfile(platform: platform,
                                             nickname: PlatformLoginService.cleanProfileText(profile.nickname, maxLength: 60),
                                             avatarURL: profile.avatarUrl.flatMap(URL.init(string:)),
                                             signature: PlatformLoginService.cleanProfileText(profile.signature, maxLength: 200),
                                             isVIP: profile.vipType > 0, isLoggedIn: true)
            }
            return PlatformHeaderProfile(platform: platform, nickname: nil, avatarURL: nil,
                                         signature: nil, isVIP: false, isLoggedIn: false)
        }
        if let credential = PlatformCredentialStore.load(platform) {
            var avatar = credential.avatarURL.flatMap(URL.init(string:))
            if avatar == nil, platform == .qq, let uin = credential.userID, !uin.isEmpty {
                avatar = URL(string: "https://q1.qlogo.cn/g?b=qq&nk=\(uin)&s=140")
            }
            return PlatformHeaderProfile(platform: platform,
                                         nickname: PlatformLoginService.cleanProfileText(credential.nickname, maxLength: 60),
                                         avatarURL: avatar,
                                         signature: PlatformLoginService.cleanProfileText(credential.signature, maxLength: 200),
                                         isVIP: credential.isVIP ?? false, isLoggedIn: true)
        }
        return PlatformHeaderProfile(platform: platform, nickname: nil, avatarURL: nil,
                                     signature: nil, isVIP: false, isLoggedIn: false)
    }

    /// 资料未缓存/过期时拉取当前账号真实资料并缓存，完成后刷新头部。
    func refreshCurrentProfile() {
        let platform = currentPlatform
        guard platform != .netease,
              let credential = PlatformCredentialStore.load(platform) else { return }
        Task { @MainActor in
            let refreshed = await PlatformLoginService.refreshedCredential(credential, platform: platform)
            PlatformCredentialStore.save(refreshed, for: platform)
            objectWillChange.send()
        }
    }
}

/// 「我的」页头部展示的当前账号真实资料。
struct PlatformHeaderProfile {
    let platform: MusicPlatform
    let nickname: String?
    let avatarURL: URL?
    let signature: String?
    let isVIP: Bool
    let isLoggedIn: Bool
}
