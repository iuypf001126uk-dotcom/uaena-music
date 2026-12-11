import Foundation

/// 推荐 — the home page's content, shared by the AppKit and UIKit pages.
@MainActor
final class HomeViewModel: ObservableObject {
    /// Shared so the loaded page survives sidebar switches (no skeleton flash).
    static let shared = HomeViewModel()

    enum State {
        case idle, loading, loaded
        case error(String)
    }

    /// The personalized radar family — global playlist IDs whose content is
    /// generated per logged-in account (same list YesPlayMusic special-cases).
    static let radarPlaylistIDs = [
        3_136_952_023, // 私人雷达
        2_829_883_282, // 华语私人雷达
        2_829_816_518, // 欧美私人雷达
        2_829_896_389, // 日系私人雷达
    ]

    struct RadarPlaylist: Identifiable, Hashable {
        let id: Int
        let title: String
        let subtitle: String?
        let coverURL: String?
    }

    @Published var state: State = .idle
    @Published var recommendPlaylists: [PlaylistSummary] = []
    @Published var radarPlaylists: [RadarPlaylist] = []
    @Published var toplists: [ToplistItem] = []
    @Published var newAlbums: [AlbumSummary] = []
    @Published var topArtists: [ArtistSummary] = []
    @Published var dailyFirstCover: String?
    /// 推荐来源平台：账号管理排最上面的启用账号决定（2026-12-12
    /// 用户定版）。非网易云时内容为该平台热门/新歌货架。
    @Published var sourcePlatform: MusicPlatform = .netease
    /// 来源说明/回退提示，推荐页明示。
    @Published var sourceNote: String?
    struct PlatformShelf: Identifiable, Hashable {
        let title: String
        let songs: [PlatformSong]
        var id: String { title }
    }
    @Published var platformShelves: [PlatformShelf] = []
    private(set) var loadedPlatform: MusicPlatform?
    /// 缓存按账号隔离：平台+账号 ID 变化即重取，防串号。
    private(set) var loadedScope: String?
    static func scope(for platform: MusicPlatform) -> String {
        if platform == .netease {
            return "netease:\(AccountStore.shared.profile?.userId ?? 0)"
        }
        return "\(platform.rawValue):\(PlatformCredentialStore.load(platform)?.userID ?? "anon")"
    }
    /// 凭证过期判定（musickeyCreateTime + keyExpiresIn）：过期不冒充登录态。
    static func credentialExpired(_ platform: MusicPlatform) -> Bool {
        guard let credential = PlatformCredentialStore.load(platform),
              let created = Double(credential.cookies["musickeyCreateTime"] ?? ""),
              let expires = Double(credential.cookies["keyExpiresIn"] ?? ""),
              created > 0, expires > 0 else { return false }
        return Date().timeIntervalSince1970 > created + expires
    }
    /// The login state the loaded page was built for: a login or logout
    /// rebuilds the page (feature cards, radar playlists, personal picks).
    private(set) var loadedLoggedIn: Bool?
    private var loadGeneration = 0

    /// Loads the page unless already loaded for this login state + platform.
    /// platform = 账号管理第一位启用账号；排序/开关变化即切换来源。
    func load(loggedIn: Bool, platform: MusicPlatform = .netease) async {
        let scope = Self.scope(for: platform)
        if case .loaded = state, loadedLoggedIn == loggedIn, loadedPlatform == platform, loadedScope == scope { return }
        if case .loading = state, loadedLoggedIn == loggedIn, loadedPlatform == platform, loadedScope == scope { return }
        loadedScope = scope
        loadGeneration += 1
        let generation = loadGeneration
        loadedLoggedIn = loggedIn
        loadedPlatform = platform
        if platform != .netease {
            await loadPlatform(platform, generation: generation)
            return
        }
        sourcePlatform = .netease
        sourceNote = nil
        platformShelves = []
        // A login or logout refreshes a loaded page in place, without the skeleton.
        if case .loaded = state {} else { state = .loading }

        async let playlistsTask = fetchRecommendPlaylists(loggedIn: loggedIn)
        async let toplistsTask = try? MusicAPI.toplists()
        async let albumsTask = try? MusicAPI.newAlbums(limit: 20)
        async let artistsTask = try? MusicAPI.topArtists()

        let playlists = await playlistsTask
        let lists = (await toplistsTask ?? []).filter {
            [19_723_756, 3_779_629, 2_884_035, 3_778_678, 60198].contains($0.id)
        }
        let albums = await albumsTask ?? []
        let artists = await artistsTask ?? []
        var dailyCover: String?
        var radars: [RadarPlaylist] = []
        if loggedIn {
            if let daily = try? await MusicAPI.dailyRecommendSongs() {
                dailyCover = daily.first?.album.picUrl
            }
            radars = await loadRadarPlaylists()
        }
        // A newer load (login state changed meanwhile) owns the page.
        guard generation == loadGeneration else { return }

        recommendPlaylists = playlists
        toplists = lists
        newAlbums = albums
        topArtists = Array(artists.shuffled().prefix(6))
        dailyFirstCover = loggedIn ? dailyCover : nil
        radarPlaylists = radars
        state = playlists.isEmpty && albums.isEmpty ? .error(String(localized: "网络连接失败")) : .loaded
    }

    func reload(loggedIn: Bool, platform: MusicPlatform = .netease) async {
        state = .idle
        loadedLoggedIn = nil
        loadedPlatform = nil
        loadedScope = nil
        await load(loggedIn: loggedIn, platform: platform)
    }

    /// 非网易云平台推荐：该平台官方搜索接口按热门/新歌等关键词
    /// 组货架（免登录公开数据）；接口全空时回退网易云并明示。
    private func loadPlatform(_ platform: MusicPlatform, generation: Int) async {
        if case .loaded = state {} else { state = .loading }
        let adapter = PlatformAdapters.adapter(for: platform)
        let queries = [(String(localized: "热门歌曲"), "热门歌曲"),
                       (String(localized: "新歌推荐"), "新歌"),
                       (String(localized: "华语流行"), "华语流行"),
                       (String(localized: "经典老歌"), "经典老歌")]
        // 四个货架并行取数（此前串行，汽水空响应重试叠加要等
        // 一分钟才回退）；失败记运行日志便于真机定位。
        let fetched = await withTaskGroup(of: (Int, [PlatformSong]).self) { group in
            for (index, query) in queries.enumerated() {
                group.addTask {
                    do {
                        return (index, try await adapter.searchSongs(query.1, limit: 12))
                    } catch {
                        #if os(iOS)
                        RunLog.warning(.search, "\(platform.displayName) 推荐货架「\(query.0)」取数失败：\(error.localizedDescription)")
                        #endif
                        return (index, [])
                    }
                }
            }
            var byIndex: [Int: [PlatformSong]] = [:]
            for await (index, songs) in group { byIndex[index] = songs }
            return byIndex
        }
        var shelves: [PlatformShelf] = []
        for (index, query) in queries.enumerated() {
            var seen = Set<String>()
            let unique = (fetched[index] ?? []).filter { seen.insert($0.id).inserted }
            if !unique.isEmpty { shelves.append(PlatformShelf(title: query.0, songs: unique)) }
        }
        guard generation == loadGeneration else { return }
        if shelves.isEmpty {
            // 回退：明示来源，不拿网易云内容冒充该平台。
            loadedPlatform = nil
            await load(loggedIn: loadedLoggedIn ?? false, platform: .netease)
            sourceNote = String(localized: "\(platform.displayName)推荐接口暂无数据，已回退网易云推荐")
            return
        }
        sourcePlatform = platform
        platformShelves = shelves
        recommendPlaylists = []
        radarPlaylists = []
        toplists = []
        newAlbums = []
        topArtists = []
        dailyFirstCover = nil
        let expired = Self.credentialExpired(platform)
        let loggedIn = PlatformAccountStore.shared.isLoggedIn(platform) && !expired
        sourceNote = expired
            ? String(localized: "\(platform.displayName)账号已过期，显示公开热门，请重新登录")
            : loggedIn
            ? String(localized: "推荐来源：\(platform.displayName)（账号管理第一位）")
            : String(localized: "推荐来源：\(platform.displayName)公开热门（未登录，登录后更贴合账号）")
        state = .loaded
    }

    private func loadRadarPlaylists() async -> [RadarPlaylist] {
        let briefs = await withTaskGroup(of: (Int, MusicAPI.PlaylistBrief.Body?).self) { group in
            for id in Self.radarPlaylistIDs {
                group.addTask {
                    (id, try? await MusicAPI.playlistBrief(id: id))
                }
            }
            var byID: [Int: MusicAPI.PlaylistBrief.Body] = [:]
            for await (id, brief) in group {
                if let brief { byID[id] = brief }
            }
            return byID
        }
        return Self.radarPlaylistIDs.compactMap { id in
            guard let brief = briefs[id] else { return nil }
            // Names arrive as "今天从《…》听起|私人雷达" — split into title/subtitle.
            let parts = (brief.name ?? "").components(separatedBy: "|")
            let title = parts.count > 1 ? parts.last! : (brief.name ?? String(localized: "雷达歌单"))
            let subtitle = parts.count > 1 ? parts.dropLast().joined(separator: "|") : nil
            return RadarPlaylist(id: id, title: title, subtitle: subtitle, coverURL: brief.coverImgUrl)
        }
    }

    private func fetchRecommendPlaylists(loggedIn: Bool) async -> [PlaylistSummary] {
        if loggedIn {
            async let recommend = try? MusicAPI.recommendResource()
            async let personalized = try? MusicAPI.personalizedPlaylists(limit: 30)
            let head = await recommend ?? []
            let tail = await personalized ?? []
            var seen = Set<Int>()
            return (head + tail).filter { seen.insert($0.id).inserted }
        }
        return (try? await MusicAPI.personalizedPlaylists(limit: 30)) ?? []
    }
}
