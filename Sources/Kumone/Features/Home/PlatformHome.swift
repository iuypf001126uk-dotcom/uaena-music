import Foundation

/// 首页大封面卡（当前账号所属平台自身的推荐图，2026-12-12 用户定版：
/// QQ 用 QQ 推荐、网易云用网易云推荐、汽水/酷狗/波点各用各的，
/// 不混排、不用别平台数据冒充；接口拿不到如实降级该平台歌单/榜单）。
struct PlatformCover: Hashable, Identifiable, Sendable {
    let platform: MusicPlatform
    /// 平台内引用：QQ dissid / 酷狗 rankid / 波点歌单 id / 汽水 playlist id。
    let refID: String
    let title: String
    let subtitle: String?
    let coverURL: URL?
    var id: String { "\(platform.rawValue):\(refID)" }
}

/// 各平台原生推荐取数（匿名公开接口，2026-12-12 逐个实测通）：
/// - QQ：歌单广场 fcg_get_diss_by_tag + 榜单 fcg_v8_toplist_cp
/// - 酷狗：排行榜 rank/list + rank/song
/// - 波点：发现页歌单 service/finds/playlist + 首页榜单 service/home/bangNew
/// - 汽水：luna/pc/discover（歌单推荐 + 热歌榜区块）
/// 网易云走 MusicAPI 推荐（HomeModel 原有路线），不在此文件。
enum PlatformHomeFetcher {
    struct Result: Sendable {
        var covers: [PlatformCover] = []
        var shelves: [(title: String, songs: [PlatformSong])] = []
    }

    static func fetch(_ platform: MusicPlatform) async -> Result {
        switch platform {
        case .qq: return await qq()
        case .kugou: return await kugou()
        case .bodian: return await bodian()
        case .qishui: return await qishui()
        case .netease: return Result()
        }
    }

    /// 大封面卡点开取歌（该平台歌单/榜单详情），失败返回空由调用方提示。
    static func songs(for cover: PlatformCover) async -> [PlatformSong] {
        switch cover.platform {
        case .qq: return await qqPlaylistSongs(dissid: cover.refID)
        case .kugou: return await kugouRankSongs(rankID: cover.refID)
        case .bodian: return await bodianPlaylistSongs(id: cover.refID)
        case .qishui: return await qishuiPlaylistSongs(id: cover.refID)
        case .netease: return []
        }
    }

    // MARK: JSON helpers

    private static func json(_ request: URLRequest) async -> [String: Any]? {
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        // 酷狗 rank/song 带 <!--KG_TAG_RES_START--> 前缀，剥到第一个 {。
        let slice = data.firstIndex(of: UInt8(ascii: "{")).map { data[$0...] } ?? data[...]
        return (try? JSONSerialization.jsonObject(with: Data(slice))) as? [String: Any]
    }

    private static func get(_ url: String, headers: [String: String] = [:]) async -> [String: Any]? {
        guard let url = URL(string: url) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        return await json(request)
    }

    private static func dicts(_ value: Any?) -> [[String: Any]] { value as? [[String: Any]] ?? [] }
    private static func dict(_ value: Any?) -> [String: Any] { value as? [String: Any] ?? [:] }
    private static func str(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }
    private static func httpsURL(_ raw: String) -> URL? {
        raw.isEmpty ? nil : URL(string: raw.replacingOccurrences(of: "http://", with: "https://"))
    }

    // MARK: QQ

    private static func qq() async -> Result {
        var result = Result()
        let plaza = "https://c.y.qq.com/splcloud/fcgi-bin/fcg_get_diss_by_tag.fcg?picmid=1&rnd=0.1&g_tk=5381&loginUin=0&hostUin=0&format=json&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0&categoryId=10000000&sortId=5&sin=0&ein=19"
        if let object = await get(plaza, headers: ["Referer": "https://y.qq.com/"]) {
            result.covers = dicts(dict(object["data"])["list"]).prefix(10).compactMap { item in
                let id = str(item["dissid"])
                guard !id.isEmpty else { return nil }
                return PlatformCover(platform: .qq, refID: id, title: str(item["dissname"]),
                                     subtitle: str(dict(item["creator"])["name"]).isEmpty
                                         ? str(item["introduction"]) : str(dict(item["creator"])["name"]),
                                     coverURL: httpsURL(str(item["imgurl"])))
            }
        }
        for (topID, title) in [(27, "QQ新歌榜"), (26, "QQ热歌榜")] {
            let songs = await qqToplistSongs(topID: topID)
            if !songs.isEmpty { result.shelves.append((title, songs)) }
        }
        return result
    }

    private static func qqSong(_ data: [String: Any]) -> PlatformSong? {
        let mid = str(data["songmid"])
        guard !mid.isEmpty else { return nil }
        let albumMid = str(data["albummid"])
        return PlatformSong(
            platform: .qq, platformID: mid, title: str(data["songname"]),
            artist: dicts(data["singer"]).map { str($0["name"]) }.joined(separator: " / "),
            album: str(data["albumname"]),
            durationSeconds: (data["interval"] as? NSNumber)?.intValue ?? 0,
            coverURL: albumMid.isEmpty ? nil
                : URL(string: "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(albumMid).jpg"))
    }

    private static func qqToplistSongs(topID: Int) async -> [PlatformSong] {
        let url = "https://c.y.qq.com/v8/fcg-bin/fcg_v8_toplist_cp.fcg?g_tk=5381&uin=0&format=json&inCharset=utf-8&outCharset=utf-8&notice=0&platform=h5&needNewCode=1&tpl=3&page=detail&type=top&topid=\(topID)"
        guard let object = await get(url, headers: ["Referer": "https://y.qq.com/"]) else { return [] }
        var seen = Set<String>()
        return dicts(object["songlist"]).compactMap { qqSong(dict($0["data"])) }
            .filter { seen.insert($0.id).inserted }
    }

    private static func qqPlaylistSongs(dissid: String) async -> [PlatformSong] {
        let url = "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&disstid=\(dissid)&format=json&g_tk=5381&loginUin=0&hostUin=0&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
        guard let object = await get(url, headers: ["Referer": "https://y.qq.com/"]),
              let cd = dicts(object["cdlist"]).first else { return [] }
        var seen = Set<String>()
        return dicts(cd["songlist"]).compactMap { qqSong($0) }
            .filter { seen.insert($0.id).inserted }
    }

    // MARK: 酷狗

    private static func kugou() async -> Result {
        var result = Result()
        let list = "http://mobilecdn.kugou.com/api/v3/rank/list?version=9108&plat=0&showtype=2&parentid=0&apiver=6&area_code=1&withsong=0"
        if let object = await get(list) {
            result.covers = dicts(dict(object["data"])["info"]).prefix(10).compactMap { item in
                let id = str(item["rankid"])
                guard !id.isEmpty else { return nil }
                let cover = str(item["album_img_9"]).replacingOccurrences(of: "{size}", with: "400")
                return PlatformCover(platform: .kugou, refID: id, title: str(item["rankname"]),
                                     subtitle: "酷狗排行榜", coverURL: httpsURL(cover))
            }
        }
        for (rankID, title) in [("8888", "酷狗TOP500"), ("6666", "酷狗飙升榜")] {
            let songs = await kugouRankSongs(rankID: rankID)
            if !songs.isEmpty { result.shelves.append((title, songs)) }
        }
        return result
    }

    private static func kugouRankSongs(rankID: String) async -> [PlatformSong] {
        let url = "http://mobilecdn.kugou.com/api/v3/rank/song?version=9108&ranktype=1&plat=0&pagesize=30&area_code=1&page=1&volid=0&rankid=\(rankID)&with_res_tag=1"
        guard let object = await get(url) else { return [] }
        var seen = Set<String>()
        return dicts(dict(object["data"])["info"]).compactMap { item -> PlatformSong? in
            let hash = str(item["hash"])
            guard !hash.isEmpty, seen.insert(hash).inserted else { return nil }
            let cover = str(dict(item["trans_param"])["union_cover"])
                .replacingOccurrences(of: "{size}", with: "240")
            return PlatformSong(
                platform: .kugou, platformID: hash, title: str(item["songname"]),
                artist: dicts(item["authors"]).map { str($0["author_name"]) }.joined(separator: " / "),
                album: str(item["album_name"]),
                durationSeconds: (item["duration"] as? NSNumber)?.intValue ?? 0,
                coverURL: httpsURL(cover))
        }
    }

    // MARK: 波点

    private static var bodianHeaders: [String: String] {
        ["User-Agent": "Dart/3.3 (dart:io)", "plat": "win", "api-ver": "application/json",
         "channel": "W1", "net": "wifi", "ver": "1.1.5", "svrver": "13",
         "devid": "abcdef0123456789abcdef0123456789",
         "qimei36": "abcdef0123456789abcdef0123456789"]
    }

    private static func bodianSong(_ item: [String: Any]) -> PlatformSong? {
        let id = str(item["id"])
        guard !id.isEmpty else { return nil }
        return PlatformSong(
            platform: .bodian, platformID: id,
            title: str(item["name"]).isEmpty ? str(item["songName"]) : str(item["name"]),
            artist: str(item["artist"]), album: str(item["album"]),
            durationSeconds: (item["duration"] as? NSNumber)?.intValue ?? 0,
            coverURL: httpsURL(str(item["albumPic"])))
    }

    private static func bodian() async -> Result {
        var result = Result()
        if let object = await get("https://bd-api.kuwo.cn/api/service/finds/playlist",
                                  headers: bodianHeaders) {
            var seen = Set<String>()
            for group in dicts(dict(object["data"])["lists"]) {
                for row in dicts(group["playLists"]) {
                    let id = str(row["id"])
                    guard !id.isEmpty, seen.insert(id).inserted else { continue }
                    result.covers.append(PlatformCover(
                        platform: .bodian, refID: id, title: str(row["name"]),
                        subtitle: str(row["creatorName"]), coverURL: httpsURL(str(row["pic"]))))
                }
            }
            result.covers = Array(result.covers.prefix(10))
        }
        if let object = await get("https://bd-api.kuwo.cn/api/service/home/bangNew",
                                  headers: bodianHeaders) {
            for module in dicts(object["data"]) {
                for bang in dicts(module["bangList"]).prefix(2) {
                    var seen = Set<String>()
                    let songs = dicts(bang["musics"]).compactMap { bodianSong($0) }
                        .filter { seen.insert($0.id).inserted }
                    if !songs.isEmpty {
                        result.shelves.append(("波点\(str(bang["name"]))", songs))
                    }
                }
                if result.shelves.count >= 2 { break }
            }
        }
        return result
    }

    private static func bodianPlaylistSongs(id: String) async -> [PlatformSong] {
        let url = "https://bd-api.kuwo.cn/api/service/playlist/\(id)/musicList?source=5&pn=1&rn=50"
        guard let object = await get(url, headers: bodianHeaders) else { return [] }
        var seen = Set<String>()
        return dicts(dict(object["data"])["list"]).compactMap { bodianSong($0) }
            .filter { seen.insert($0.id).inserted }
    }

    // MARK: 汽水

    private static func qishuiCoverURL(_ cover: [String: Any]) -> URL? {
        guard let base = (cover["urls"] as? [String])?.first, !base.isEmpty else { return nil }
        let uri = str(cover["uri"])
        return URL(string: base + uri + "~tplv-b829550vbb-crop-center:400:400.jpeg")
    }

    private static func qishuiSong(_ track: [String: Any]) -> PlatformSong? {
        let id = str(track["id"])
        guard !id.isEmpty else { return nil }
        let album = dict(track["album"])
        return PlatformSong(
            platform: .qishui, platformID: id, title: str(track["name"]),
            artist: dicts(track["artists"]).map { str($0["name"]) }.joined(separator: " / "),
            album: str(album["name"]),
            durationSeconds: ((track["duration"] as? NSNumber)?.intValue ?? 0) / 1000,
            coverURL: qishuiCoverURL(dict(album["url_cover"])))
    }

    private static func qishui() async -> Result {
        var result = Result()
        guard let url = URL(string: "https://api.qishui.com/luna/pc/discover?aid=386088&app_name=luna_pc&device_platform=windows&version_code=30030000") else {
            return result
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        guard let object = await json(request) else { return result }
        for block in dicts(object["blocks"]) {
            switch str(block["type"]) {
            case "discover_feed_playlist":
                for inner in dicts(block["inner_block"]) {
                    let playlist = dict(dict(dicts(inner["resources"]).first?["entity"])["playlist"])
                    let id = str(playlist["id"]).isEmpty ? str(inner["inner_block_id"]) : str(playlist["id"])
                    guard !id.isEmpty else { continue }
                    result.covers.append(PlatformCover(
                        platform: .qishui, refID: id,
                        title: str(playlist["title"]).isEmpty ? str(inner["title"]) : str(playlist["title"]),
                        subtitle: "汽水歌单推荐",
                        coverURL: qishuiCoverURL(dict(playlist["url_cover"]))))
                }
            case "discover_top_song_list":
                for inner in dicts(block["inner_block"]).prefix(2) {
                    var seen = Set<String>()
                    let songs = dicts(inner["resources"]).compactMap {
                        qishuiSong(dict(dict($0["entity"])["ranked_track"])["track"] as? [String: Any] ?? [:])
                    }.filter { seen.insert($0.id).inserted }
                    if !songs.isEmpty {
                        result.shelves.append(("汽水\(str(inner["title"]))", songs))
                    }
                }
            default:
                break
            }
        }
        result.covers = Array(result.covers.prefix(10))
        return result
    }

    private static func qishuiPlaylistSongs(id: String) async -> [PlatformSong] {
        let url = "https://api.qishui.com/luna/pc/playlist/detail?aid=386088&playlist_id=\(id)&cursor=&count=50&app_name=luna_pc&device_platform=windows&version_code=30030000"
        guard let object = await get(url) else { return [] }
        var seen = Set<String>()
        // 详情结构：media_resources[].entity.track 或 playlist.tracks，两种都试。
        let rows = dicts(object["media_resources"]) + dicts(dict(object["playlist"])["tracks"])
        return rows.compactMap { row -> PlatformSong? in
            let track = dict(dict(row["entity"])["track"])
            return qishuiSong(track.isEmpty ? row : track)
        }.filter { seen.insert($0.id).inserted }
    }
}
