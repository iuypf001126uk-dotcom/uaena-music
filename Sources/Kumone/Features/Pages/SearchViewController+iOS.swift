#if os(iOS)
import Combine
import UIKit
import UniformTypeIdentifiers

/// The search page (SwiftUI `SearchView`, iOS). The search bar lives in the
/// navigation bar and stays visible (#59); typing shows suggestions (#238)
/// over the page, Return searches. A query's results come a tab at a time:
/// 综合 (six songs and shelves of artists, albums and playlists), or one kind
/// in full. Without a query the page offers a link on the clipboard (#160),
/// the search history, the 热搜 list unless turned off (#101) and the prompt.
final class SearchViewController: UIViewController, UICollectionViewDelegate, UISearchResultsUpdating,
    UISearchBarDelegate, UISearchControllerDelegate {
    private enum Section: Hashable {
        case clipboard, history, hot, prompt
        case platformPicker, picker, status, songs, artists, albums, playlists, radios
        case platformSongs
    }

    private enum Item: Hashable {
        case clipboard
        case history(String)
        case hot(String)
        case prompt
        case picker
        case platformPicker
        case platformSong(String)
        case platformStatus(String)
        case loading, empty
        case song(Int)
        case artist(Int)
        case album(Int)
        case playlist(Int)
        case radio(Int)
    }

    private static let headerKind = UICollectionView.elementKindSectionHeader

    private let model: SearchViewModel
    private let history = SearchHistoryStore.shared
    private let hotSearches = HotSearchStore.shared
    private let settings = SettingsManager.shared
    private let player = PlayerService.shared
    private let account = AccountStore.shared
    private var bag = CancellableBag()

    private let suggestions = SearchSuggestionsViewController()
    private lazy var searchController = UISearchController(searchResultsController: suggestions)
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private var hasClipboardLink = false
    /// Uaena Music platform filter: nil is 综合 (NetEase results, as before);
    /// a platform shows that platform's own results or an honest status.
    private var selectedPlatform: MusicPlatform?
    private var platformSongs: [PlatformSong] = []
    /// 同歌去重后被合并掉的其他来源（song.id -> 平台列表），行内标注。
    private var alternateSources: [String: [MusicPlatform]] = [:]
    /// 由五平台聚合单曲派生的歌手/专辑（负 id，点按改为搜索该名）。
    private var derivedArtists: [ArtistSummary] = []
    private var derivedAlbums: [AlbumSummary] = []
    private var platformStatus: String?
    private var platformLoading = false
    private var platformTask: Task<Void, Never>?
    /// The clipboard change already handled (opened), so its row stays hidden.
    private var handledPasteboardChange = -1

    init(query: String) {
        model = SearchViewModel(query: query.trimmingCharacters(in: .whitespacesAndNewlines))
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        installGlassBackdrop(inNavigationBar: true) // 全面屏背景+右上角定制按钮
        definesPresentationContext = true
        configureSearchController()
        configureCollectionView()
        configureDataSource()
        updateTitle()
        applySnapshot(animated: false)
        observe()
        if !model.trimmedQuery.isEmpty { loadCurrentTab(); loadPlatformSongs() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshClipboard()
        if settings.showHotSearch { Task { await hotSearches.loadIfNeeded() } }
    }

    private func configureSearchController() {
        searchController.searchResultsUpdater = self
        searchController.delegate = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.delegate = self
        searchController.searchBar.placeholder = String(localized: "搜索歌曲、歌手、专辑、歌单")
        searchController.searchBar.text = model.trimmedQuery
        searchController.searchBar.returnKeyType = .search
        searchController.searchBar.searchTextField.accessibilityIdentifier = "searchField"
        // 搜索栏透明玻璃：背景图延伸到搜索栏与状态栏之下透出来。
        searchController.searchBar.backgroundImage = UIImage()
        searchController.searchBar.barTintColor = .clear
        searchController.searchBar.searchTextField.backgroundColor =
            UIColor.white.withAlphaComponent(0.20)
        navigationItem.searchController = searchController
        // Pinned under the title: the empty page has nothing to scroll that
        // would reveal a collapsed field.
        navigationItem.hidesSearchBarWhenScrolling = false
        suggestions.onSelect = { [weak self] selection in self?.pick(selection) }
    }

    private func configureCollectionView() {
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.interSectionSpacing = 20
        let layout = UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            guard let self, let section = self.dataSource.sectionIdentifier(for: index) else { return nil }
            return self.layoutSection(for: section, environment: environment)
        }, configuration: configuration)
        collectionView = ShelfCollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.keyboardDismissMode = .onDrag
        collectionView.accessibilityIdentifier = "searchResults"
        // The last row keeps a breathing margin above the player chrome; the
        // shells inset the safe area for the chrome itself.
        // 列表底部留足双层底栏（播放胶囊+导航胶囊）完整高度，
        // 歌手等分区滚到底不被遮挡。
        collectionView.contentInset.bottom = 16
        view.addSubview(collectionView)
        adoptContentScrollView(collectionView)
    }

    private func observe() {
        model.objectWillChange
            .sinkOnMain { [weak self] _ in
                DispatchQueue.main.async { self?.applySnapshot(animated: false) }
            }
            .store(in: &bag)
        model.$tab
            .dropFirst()
            .removeDuplicates()
            .sinkOnMain { [weak self] _ in DispatchQueue.main.async { self?.loadCurrentTab() } }
            .store(in: &bag)
        history.$queries
            .dropFirst()
            .sinkOnMain { [weak self] _ in DispatchQueue.main.async { self?.applySnapshot(animated: true) } }
            .store(in: &bag)
        hotSearches.$items
            .dropFirst()
            .sinkOnMain { [weak self] _ in DispatchQueue.main.async { self?.applySnapshot(animated: false) } }
            .store(in: &bag)
        // #101: the 热搜 list follows the setting as it changes.
        settings.$showHotSearch
            .dropFirst()
            .removeDuplicates()
            .sinkOnMain { [weak self] show in
                DispatchQueue.main.async {
                    self?.applySnapshot(animated: true)
                    if show { Task { await self?.hotSearches.loadIfNeeded() } }
                }
            }
            .store(in: &bag)
        player.$currentTrack.map { $0?.id }.removeDuplicates().map { _ in () }
            .merge(with: player.$isPlaying.removeDuplicates().map { _ in () })
            .merge(with: account.$likedTrackIDs.map { _ in () })
            .sinkOnMain { [weak self] in DispatchQueue.main.async { self?.reconfigureSongs() } }
            .store(in: &bag)
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didBecomeActiveNotification)
            .merge(with: center.publisher(for: UIPasteboard.changedNotification))
            .sinkOnMain { [weak self] _ in self?.refreshClipboard() }
            .store(in: &bag)
    }

    private func updateTitle() {
        let query = model.trimmedQuery
        navigationItem.title = query.isEmpty ? String(localized: "搜索") : String(localized: "搜索：\(query)")
    }

    private func loadCurrentTab() {
        let tab = model.tab
        Task { await model.load(tab: tab) }
    }

    // MARK: Searching

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        suggestions.update(text: text)
        let editing = searchController.searchBar.searchTextField.isFirstResponder
        searchController.showsSearchResultsController = editing && !text.trimmingCharacters(in: .whitespaces).isEmpty
        // Clearing the field returns to the page without a query.
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !model.trimmedQuery.isEmpty {
            setQuery("")
        }
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        submit(searchBar.text ?? "")
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        setQuery("")
    }

    /// Searches `text`, or opens it when it is a link (#160).
    private func submit(_ text: String) {
        if MusicLinkOpener.containsLink(text) { searchController.searchBar.resignFirstResponder() }
        SearchSubmission.submit(text) { [weak self] trimmed in
            guard let self else { return }
            if !self.searchController.isActive { self.searchController.isActive = true }
            self.searchController.searchBar.text = trimmed
            self.searchController.showsSearchResultsController = false
            self.searchController.searchBar.resignFirstResponder()
            self.setQuery(trimmed)
        }
    }

    private func setQuery(_ query: String) {
        model.setQuery(query)
        updateTitle()
        applySnapshot(animated: false)
        collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: false)
        if !query.isEmpty {
            loadCurrentTab()
            loadPlatformSongs()
        } else {
            platformTask?.cancel()
            platformLoading = false
            platformSongs = []
            platformStatus = nil
        }
    }

    // MARK: Platform filter (Uaena Music)

    private func selectPlatform(_ platform: MusicPlatform?) {
        selectedPlatform = platform
        platformSongs = []
        platformStatus = nil
        if !model.trimmedQuery.isEmpty {
            loadPlatformSongs()
        } else {
            platformTask?.cancel()
            platformLoading = false
            applySnapshot(animated: false)
        }
    }

    /// Single platform: that platform first; empty/error falls back to the
    /// other enabled platforms so the page never dead-ends. 综合 (nil):
    /// aggregate every enabled non-NetEase platform under the NetEase
    /// results. Playback of any result already races the LX sources.
    private func loadPlatformSongs() {
        platformTask?.cancel()
        let query = model.trimmedQuery
        guard !query.isEmpty else { platformLoading = false; return }
        platformLoading = true
        platformStatus = nil
        applySnapshot(animated: false)
        let selected = selectedPlatform
        let enabled = PlatformAccountStore.shared.enabledInOrder
        platformTask = Task { @MainActor [weak self] in
            // 单平台搜索：8 秒超时竞速、错误分型、运行日志记录
            // 平台/耗时/结果数/错误（不记完整搜索词，只记词长）。
            func search(_ platform: MusicPlatform) async -> (songs: [PlatformSong], error: String?) {
                let started = Date()
                do {
                    let songs = try await withThrowingTaskGroup(of: [PlatformSong].self) { group in
                        group.addTask {
                            try await PlatformAdapters.adapter(for: platform)
                                .searchSongs(query, limit: 30)
                        }
                        group.addTask {
                            try await Task.sleep(for: .seconds(8))
                            throw PlatformAdapterError.message(String(localized: "搜索超时"))
                        }
                        let first = try await group.next() ?? []
                        group.cancelAll()
                        return first
                    }
                    let ms = Int(Date().timeIntervalSince(started) * 1000)
                    RunLog.info(.search, "\(platform.displayName) 搜索完成 词长\(query.count) 结果\(songs.count) 耗时\(ms)ms")
                    return (songs, nil)
                } catch {
                    let ms = Int(Date().timeIntervalSince(started) * 1000)
                    RunLog.warning(.search, "\(platform.displayName) 搜索失败 词长\(query.count) 耗时\(ms)ms 错误：\(error.localizedDescription)")
                    return ([], error.localizedDescription)
                }
            }
            guard let self else { return }
            @MainActor func stillCurrent() -> Bool {
                !Task.isCancelled && self.selectedPlatform == selected
                    && self.model.trimmedQuery == query
            }
            @MainActor func publish(_ songs: [PlatformSong], status: String?, loading: Bool) {
                guard stillCurrent() else { return }
                // Diffable item IDs must be unique: a platform (or the
                // fallback aggregation) returning the same song twice
                // crashes snapshot apply. Keep the first copy.
                var seenIDs = Set<String>()
                let uniqueSongs = songs.filter { seenIDs.insert($0.id).inserted }
                if selected == nil {
                    // 综合真聚合：五平台结果合并、按歌名+主歌手去重
                    // （保留平台优先级高的一条，其余来源行内标注）、
                    // 相关度排序。旧逻辑网易云分区在顶部、其他平台排在
                    // 歌手/专辑之后，所以看起来「综合还是网易云搜的」。
                    let ranked = Self.rankAggregated(uniqueSongs, query: query, enabled: enabled)
                    self.platformSongs = ranked.songs
                    self.alternateSources = ranked.alternates
                    self.derivedArtists = Self.deriveArtists(from: ranked.songs, query: query)
                    self.derivedAlbums = Self.deriveAlbums(from: ranked.songs, query: query)
                } else {
                    self.platformSongs = uniqueSongs
                    self.alternateSources = [:]
                    // 单平台的歌手/专辑页由该平台单曲派生，不再切类型还显示单曲。
                    self.derivedArtists = Self.deriveArtists(from: uniqueSongs, query: query)
                    self.derivedAlbums = Self.deriveAlbums(from: uniqueSongs, query: query)
                }
                self.platformStatus = status
                self.platformLoading = loading
                self.applySnapshot(animated: false)
            }
            if let selected, selected != .netease {
                let first = await search(selected)
                if !first.songs.isEmpty {
                    publish(first.songs, status: nil, loading: false)
                    return
                }
                // 所选平台无结果/失败：聚合其他平台兜底，状态写清原因。
                var songs: [PlatformSong] = []
                await withTaskGroup(of: (songs: [PlatformSong], error: String?).self) { group in
                    for platform in enabled where platform != selected {
                        group.addTask { await search(platform) }
                    }
                    for await result in group {
                        songs += result.songs
                        publish(songs, status: nil, loading: true)
                    }
                }
                let reason = first.error.map {
                    String(localized: "\(selected.displayName)搜索失败（\($0)）")
                } ?? String(localized: "\(selected.displayName)没有返回结果")
                publish(songs, status: songs.isEmpty
                    ? String(localized: "\(reason)，其他平台也没有找到。点此重试")
                    : String(localized: "\(reason)，已显示其他平台结果"),
                    loading: false)
            } else {
                // 全部：网易云分区走 SearchViewModel，其余平台增量聚合，
                // 哪个先回先显示，不等最慢者。
                var songs: [PlatformSong] = []
                var failures: [String] = []
                var counts: [MusicPlatform: Int] = [:]
                await withTaskGroup(of: (platform: MusicPlatform, songs: [PlatformSong], error: String?).self) { group in
                    for platform in enabled {
                        group.addTask {
                            let result = await search(platform)
                            return (platform, result.songs, result.error)
                        }
                    }
                    for await result in group {
                        songs += result.songs
                        counts[result.platform] = result.songs.count
                        if let error = result.error {
                            failures.append("\(result.platform.shortName)：\(error)")
                        }
                        publish(songs, status: nil, loading: true)
                    }
                }
                let summary = MusicPlatform.allCases
                    .map { "\($0.shortName)\(counts[$0] ?? 0)" }.joined(separator: "/")
                RunLog.info(.search, "综合聚合 词长\(query.count) 各平台结果 \(summary) 合并去重后 \(self.platformSongs.count) 首条 \(self.platformSongs.first.map { "\($0.title)·\($0.platform.shortName)" } ?? "无")")
                publish(songs, status: songs.isEmpty && !failures.isEmpty
                    ? String(localized: "其他平台搜索失败（\(failures.joined(separator: "；"))）。点此重试")
                    : nil, loading: false)
            }
        }
    }

    // MARK: 综合聚合排序与派生分区

    /// 五平台合并：同歌名+主歌手去重（平台优先级 QQ>酷狗>波点>汽水>
    /// 网易云，代表作在这些平台排序更好），相关度排序——歌手精确匹配
    /// 与平台内名次加分，Live/合唱/翻唱等降权。
    private static func rankAggregated(_ songs: [PlatformSong], query: String,
                                       enabled: [MusicPlatform])
        -> (songs: [PlatformSong], alternates: [String: [MusicPlatform]]) {
        // 代表来源先服从用户在账号管理里的启用顺序，旧固定顺序只作平局兜底。
        var priority: [MusicPlatform: Int] = [.qq: 10, .kugou: 11, .bodian: 12, .qishui: 13, .netease: 14]
        for (index, platform) in enabled.enumerated() { priority[platform] = index }
        var rankInPlatform: [String: Int] = [:]
        var counters: [MusicPlatform: Int] = [:]
        for song in songs {
            rankInPlatform[song.id] = counters[song.platform, default: 0]
            counters[song.platform, default: 0] += 1
        }
        func primaryArtist(_ artist: String) -> String {
            artist.components(separatedBy: "/").first?
                .trimmingCharacters(in: .whitespaces) ?? artist
        }
        func normalize(_ text: String) -> String {
            // 全半角/重音折叠 + 去空白标点；feat. 尾巴不参与同曲判定。
            var folded = text.folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: .current)
            for marker in ["feat.", "feat ", "featuring", "ft."] {
                if let range = folded.range(of: marker) {
                    folded = String(folded[..<range.lowerBound])
                }
            }
            return folded.filter {
                !$0.isWhitespace && !"（）()【】[]·-—_.,'\"".contains($0)
            }
        }
        /// 版本签名：Live/伴奏/Remix 等是不同录音，不与原版合并；
        /// 翻唱/合唱同样分开，避免把别人的版本吞掉。
        func versionSignature(_ title: String) -> String {
            let lowered = title.lowercased()
            let markers = ["live", "现场", "伴奏", "remix", "翻唱", "合唱",
                           "dj", "消音", "片段", "instrumental", "karaoke"]
            return markers.filter { lowered.contains($0) }.joined(separator: "+")
        }
        let q = normalize(query)
        func score(_ song: PlatformSong) -> Int {
            var value = 0
            let artist = normalize(song.artist)
            let primary = normalize(primaryArtist(song.artist))
            let title = normalize(song.title)
            if primary == q { value += 120 }
            else if artist.contains(q) { value += 70 }
            if title == q { value += 80 }
            else if title.contains(q) { value += 45 }
            if !song.artist.contains("/") { value += 25 }
            value += max(0, 30 - (rankInPlatform[song.id] ?? 30)) * 2
            value -= (priority[song.platform] ?? 5) * 3
            let lowered = song.title.lowercased()
            for marker in ["live", "现场", "合唱", "翻唱", "伴奏", "dj", "remix", "消音", "片段"] {
                if lowered.contains(marker) { value -= 55 }
            }
            if song.title.contains("(") || song.title.contains("（") { value -= 12 }
            return value
        }
        var groups: [String: [PlatformSong]] = [:]
        for song in songs {
            // 同名同歌手还要版本签名一致、时长差在 6 秒内才算同曲；
            // 时长未知（0）时不卡时长，归入同组。
            let baseKey = normalize(song.title) + "|"
                + normalize(primaryArtist(song.artist))
                + "|" + versionSignature(song.title)
            var placed = false
            for key in groups.keys where key.hasPrefix(baseKey + "|") {
                if let representative = groups[key]?.first,
                   representative.durationSeconds == 0
                    || song.durationSeconds == 0
                    || abs(representative.durationSeconds - song.durationSeconds) <= 6 {
                    groups[key, default: []].append(song)
                    placed = true
                    break
                }
            }
            if !placed {
                groups[baseKey + "|\(song.durationSeconds)", default: []].append(song)
            }
        }
        var kept: [PlatformSong] = []
        var alternates: [String: [MusicPlatform]] = [:]
        for group in groups.values {
            let sorted = group.sorted {
                (priority[$0.platform] ?? 5) < (priority[$1.platform] ?? 5)
            }
            guard let first = sorted.first else { continue }
            kept.append(first)
            let others = sorted.dropFirst().map(\.platform)
            if !others.isEmpty { alternates[first.id] = others }
        }
        kept.sort {
            let a = score($0), b = score($1)
            if a != b { return a > b }
            return (priority[$0.platform] ?? 5) < (priority[$1.platform] ?? 5)
        }
        return (kept, alternates)
    }

    private static func negativeID(_ key: String) -> Int {
        var hash: UInt64 = 1469598103934665603
        for byte in key.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return -Int(hash % 2_000_000_000) - 1
    }

    private static func deriveArtists(from songs: [PlatformSong], query: String) -> [ArtistSummary] {
        var order: [String] = []
        var covers: [String: String?] = [:]
        var counts: [String: Int] = [:]
        for song in songs {
            let name = song.artist.components(separatedBy: "/").first?
                .trimmingCharacters(in: .whitespaces) ?? song.artist
            guard !name.isEmpty else { continue }
            if counts[name] == nil { order.append(name); covers[name] = song.coverURL?.absoluteString }
            counts[name, default: 0] += 1
        }
        let sorted = order.sorted {
            let a = ($0 == query ? 1000 : 0) + (counts[$0] ?? 0)
            let b = ($1 == query ? 1000 : 0) + (counts[$1] ?? 0)
            return a > b
        }
        return sorted.prefix(12).compactMap { name in
            let object: [String: Any] = ["id": negativeID("artist:" + name), "name": name,
                                         "picUrl": covers[name] ?? "", "musicSize": counts[name] ?? 0]
            guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
            return try? JSONDecoder().decode(ArtistSummary.self, from: data)
        }
    }

    private static func deriveAlbums(from songs: [PlatformSong], query: String) -> [AlbumSummary] {
        var seen = Set<String>()
        var albums: [AlbumSummary] = []
        for song in songs where !song.album.isEmpty {
            let key = song.album + "|" + song.artist
            guard seen.insert(key).inserted else { continue }
            let object: [String: Any] = ["id": negativeID("album:" + key), "name": song.album,
                                         "picUrl": song.coverURL?.absoluteString ?? "",
                                         "artist": ["name": song.artist]]
            if let data = try? JSONSerialization.data(withJSONObject: object),
               let album = try? JSONDecoder().decode(AlbumSummary.self, from: data) {
                albums.append(album)
            }
            if albums.count >= 12 { break }
        }
        return albums
    }

    /// 歌手合并：聚合派生（精确匹配在前）+ 网易云歌手去重补齐，
    /// 不再派生 12 个就截断整页。周杰伦基准：首位必须是周杰伦本人。
    private static func mergedArtists(derived: [ArtistSummary], model: [ArtistSummary],
                                      query: String) -> [ArtistSummary] {
        var seen = Set<String>()
        var merged: [ArtistSummary] = []
        for artist in derived + model where seen.insert(artist.name).inserted {
            merged.append(artist)
        }
        return merged.sorted {
            let a = ($0.name == query ? 2 : $0.name.contains(query) ? 1 : 0)
            let b = ($1.name == query ? 2 : $1.name.contains(query) ? 1 : 0)
            return a > b
        }
    }

    /// 专辑合并：派生专辑（十一月的萧邦等）+ 网易云专辑，歌手精确
    /// 匹配的专辑排前（网易云原始排序首条常是合辑，周杰伦基准已复现）。
    private static func mergedAlbums(derived: [AlbumSummary], model: [AlbumSummary],
                                     query: String) -> [AlbumSummary] {
        var seen = Set<String>()
        var merged: [AlbumSummary] = []
        for album in derived + model where seen.insert(album.name + "|" + album.artistName).inserted {
            merged.append(album)
        }
        return merged.sorted {
            func rank(_ album: AlbumSummary) -> Int {
                if album.artistName == query { return 2 }
                if album.artistName.contains(query) || album.name.contains(query) { return 1 }
                return 0
            }
            return rank($0) > rank($1)
        }
    }

    /// Tapping a platform result plays it: the queue is the result list,
    /// resolution tries the platform's official URL first and falls back
    /// to the enabled LX sources automatically.
    private func resolvePlatformSong(_ song: PlatformSong) {
        // 综合搜索（未选平台）不用官方取链，走 LX 优质/固定音源；
        // 分平台标签页仍走官方优先。
        PlatformTrackRegistry.register(platformSongs, comprehensive: selectedPlatform == nil)
        PlayerService.shared.play(tracks: platformSongs.map(\.asTrack),
                                  source: .none, startAt: song.asTrack)
    }

    private func pick(_ selection: SearchSuggestionsViewController.Selection) {
        switch selection {
        case .link(let text):
            searchController.searchBar.resignFirstResponder()
            MusicLinkOpener.open(text: text)
        case .keyword(let keyword):
            submit(keyword)
        case .song(let track):
            searchController.searchBar.resignFirstResponder()
            MusicLinkOpener.play(track)
        case .artist(let id):
            AppRouter.shared.open(.artist(id))
        case .album(let id):
            AppRouter.shared.open(.album(id))
        case .playlist(let id):
            AppRouter.shared.open(.playlist(id))
        }
    }

    // MARK: Clipboard (#160)

    /// Asks only whether the clipboard holds a web link, which shows no
    /// paste prompt; the paste control reads it when tapped.
    private func refreshClipboard() {
        let pasteboard = UIPasteboard.general
        let change = pasteboard.changeCount
        guard change != handledPasteboardChange, pasteboard.hasStrings || pasteboard.hasURLs else {
            setClipboardLink(false)
            return
        }
        pasteboard.detectPatterns(for: [\UIPasteboard.DetectedValues.probableWebURL]) { [weak self] result in
            let found = (try? result.get())?.contains(\UIPasteboard.DetectedValues.probableWebURL) ?? false
            DispatchQueue.main.async { self?.setClipboardLink(found) }
        }
    }

    private func setClipboardLink(_ found: Bool) {
        guard found != hasClipboardLink else { return }
        hasClipboardLink = found
        applySnapshot(animated: true)
    }

    private func openPasted(_ text: String) {
        handledPasteboardChange = UIPasteboard.general.changeCount
        setClipboardLink(false)
        guard MusicLinkOpener.containsLink(text) else {
            ToastCenter.shared.show(String(localized: "剪贴板中没有可以打开的链接"))
            return
        }
        MusicLinkOpener.open(text: text)
    }

    // MARK: Snapshot

    /// Crash-safe snapshot append: NSDiffableDataSourceSnapshot throws
    /// (闪退) on duplicate section or item identifiers. The 综合 page can
    /// legitimately produce the same `.status` section twice (NetEase
    /// loading/empty from `appendResults` plus the platform-aggregation
    /// status below it), and result lists can repeat IDs, so every append
    /// goes through here: existing sections are reused and items already
    /// present are dropped.
    private func appendUnique(_ section: Section, _ items: [Item],
                              to snapshot: inout NSDiffableDataSourceSnapshot<Section, Item>) {
        let existing = Set(snapshot.itemIdentifiers)
        var seen = Set<Item>()
        let fresh = items.filter { !existing.contains($0) && seen.insert($0).inserted }
        if fresh.count != items.count {
            RunLog.warning(.search, "快照去重分区 \(section) 重复项 \(items.count - fresh.count) 个")
        }
        guard !fresh.isEmpty else { return }
        if snapshot.sectionIdentifiers.contains(section) {
            snapshot.appendItems(fresh, toSection: section)
        } else {
            snapshot.appendSections([section])
            snapshot.appendItems(fresh)
        }
    }

    private func applySnapshot(animated: Bool) {
        guard let dataSource else { return }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        if model.trimmedQuery.isEmpty {
            if hasClipboardLink {
                appendUnique(.clipboard, [.clipboard], to: &snapshot)
            }
            if !history.queries.isEmpty {
                appendUnique(.history, history.queries.map(Item.history), to: &snapshot)
            }
            if settings.showHotSearch, !hotSearches.items.isEmpty {
                appendUnique(.hot, hotSearches.items.map { Item.hot($0.word) }, to: &snapshot)
            }
            appendUnique(.prompt, [.prompt], to: &snapshot)
        } else {
            appendUnique(.picker, [.picker], to: &snapshot)
            appendUnique(.platformPicker, [.platformPicker], to: &snapshot)
            if let selectedPlatform, selectedPlatform != .netease {
                switch model.tab {
                case .all, .songs:
                    if platformLoading {
                        appendUnique(.status, [.loading], to: &snapshot)
                    } else if !platformSongs.isEmpty {
                        if let platformStatus {
                            appendUnique(.status, [.platformStatus(platformStatus)], to: &snapshot)
                        }
                        appendUnique(.platformSongs, platformSongs.map { .platformSong($0.id) }, to: &snapshot)
                    } else {
                        appendUnique(.status, [.platformStatus(platformStatus
                            ?? String(localized: "没有找到相关结果"))], to: &snapshot)
                    }
                case .artists, .albums:
                    // 歌手/专辑：由所选平台单曲派生（点按搜该歌手/专辑名）。
                    if platformLoading, derivedArtists.isEmpty, derivedAlbums.isEmpty {
                        appendUnique(.status, [.loading], to: &snapshot)
                    } else {
                        appendResults(to: &snapshot)
                    }
                case .playlists, .radios:
                    // 其他平台无歌单/播客搜索接口：如实标注并显示网易云结果。
                    appendUnique(.status, [.platformStatus(String(localized: "\(selectedPlatform.shortName)暂无歌单搜索，以下为网易云结果"))], to: &snapshot)
                    appendResults(to: &snapshot)
                }
            } else if selectedPlatform == nil, model.tab == .all || model.tab == .songs {
                // 综合/单曲（全部平台）：五平台合并排序的统一单曲列表
                // 在最顶部，每行标注来源；歌手/专辑为聚合派生分区。
                if platformSongs.isEmpty {
                    if platformLoading {
                        appendUnique(.status, [.loading], to: &snapshot)
                    } else if let platformStatus {
                        appendUnique(.status, [.platformStatus(platformStatus)], to: &snapshot)
                    }
                } else {
                    let limit = model.tab == .all ? 12 : platformSongs.count
                    appendUnique(.platformSongs,
                                 platformSongs.prefix(limit).map { .platformSong($0.id) },
                                 to: &snapshot)
                }
                if model.tab == .all {
                    appendResults(to: &snapshot, includeSongs: false)
                }
            } else {
                appendResults(to: &snapshot)
            }
        }
        snapshot.reconfigureItems(snapshot.itemIdentifiers.filter { item in
            switch item {
            case .picker, .platformPicker, .hot: return true
            default: return false
            }
        })
        dataSource.apply(snapshot, animatingDifferences: animated && view.window != nil)
    }

    private func appendResults(to snapshot: inout NSDiffableDataSourceSnapshot<Section, Item>, includeSongs: Bool = true) {
        let tab = model.tab
        if model.isLoading && model.isEmpty(tab == .all ? .all : tab) {
            appendUnique(.status, [.loading], to: &snapshot)
            return
        }
        func unique<T>(_ values: [T], id: (T) -> Int) -> [Int] {
            var seen: Set<Int> = []
            return values.map(id).filter { seen.insert($0).inserted }
        }
        switch tab {
        case .all:
            if includeSongs {
                let songs = unique(Array(model.songs.prefix(6)), id: \.id)
                if !songs.isEmpty {
                    appendUnique(.songs, songs.map(Item.song), to: &snapshot)
                }
            }
            let artistSource = Self.mergedArtists(derived: derivedArtists, model: model.artists, query: model.trimmedQuery)
            let artists = unique(Array(artistSource.prefix(8)), id: \.id)
            if !artists.isEmpty {
                appendUnique(.artists, artists.map(Item.artist), to: &snapshot)
            }
            let albumSource = Self.mergedAlbums(derived: derivedAlbums, model: model.albums, query: model.trimmedQuery)
            let albums = unique(Array(albumSource.prefix(8)), id: \.id)
            if !albums.isEmpty {
                appendUnique(.albums, albums.map(Item.album), to: &snapshot)
            }
            let playlists = unique(Array(model.playlists.prefix(8)), id: \.id)
            if !playlists.isEmpty {
                appendUnique(.playlists, playlists.map(Item.playlist), to: &snapshot)
            }
            let radios = unique(Array(model.radios.prefix(8)), id: \.id)
            if !radios.isEmpty {
                appendUnique(.radios, radios.map(Item.radio), to: &snapshot)
            }
        case .songs:
            appendSection(.songs, unique(model.songs, id: \.id).map(Item.song), to: &snapshot)
        case .artists:
            let source = Self.mergedArtists(derived: derivedArtists, model: model.artists, query: model.trimmedQuery)
            appendSection(.artists, unique(source, id: \.id).map(Item.artist), to: &snapshot)
        case .albums:
            let source = Self.mergedAlbums(derived: derivedAlbums, model: model.albums, query: model.trimmedQuery)
            appendSection(.albums, unique(source, id: \.id).map(Item.album), to: &snapshot)
        case .playlists:
            appendSection(.playlists, unique(model.playlists, id: \.id).map(Item.playlist), to: &snapshot)
        case .radios:
            appendSection(.radios, unique(model.radios, id: \.id).map(Item.radio), to: &snapshot)
        }
        if model.isEmpty(tab), !model.isLoading, model.loadedTabs.contains(tab),
           platformSongs.isEmpty {
            appendUnique(.status, [.empty], to: &snapshot)
        }
    }

    private func appendSection(_ section: Section, _ items: [Item],
                               to snapshot: inout NSDiffableDataSourceSnapshot<Section, Item>) {
        guard !items.isEmpty else { return }
        appendUnique(section, items, to: &snapshot)
    }

    /// Playing song and likes changed: redraw the song rows on screen only.
    private func reconfigureSongs() {
        guard let dataSource, dataSource.snapshot().sectionIdentifiers.contains(.songs) else { return }
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers(inSection: .songs))
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    // MARK: Layout

    private func layoutSection(for section: Section,
                               environment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
        let inset = Theme.Layout.contentInset
        let isCompact = environment.traitCollection.horizontalSizeClass == .compact
        let width = environment.container.effectiveContentSize.width
        switch section {
        case .platformPicker:
            let layout = Self.fullWidth(estimatedHeight: 32)
            layout.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: inset, bottom: 0, trailing: inset)
            return layout
        case .platformSongs:
            // Self-sizing rows: title + subtitle (歌手·专辑·平台) must
            // never clip; 56pt fixed height cut the subtitle in half.
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                              heightDimension: .estimated(72))
            let layout = NSCollectionLayoutSection(group: .vertical(
                layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)]))
            layout.interGroupSpacing = 1
            layout.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset)
            if model.tab == .all {
                layout.boundarySupplementaryItems = [Self.header(spacing: Theme.Layout.sectionHeaderSpacing)]
            }
            return layout
        case .picker:
            let layout = Self.fullWidth(estimatedHeight: 32)
            layout.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: inset, bottom: 0, trailing: inset)
            return layout
        case .status, .prompt:
            return Self.fullWidth(estimatedHeight: 300)
        case .clipboard:
            let layout = Self.fullWidth(estimatedHeight: 64)
            layout.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: inset - 8, bottom: 0, trailing: inset - 8)
            return layout
        case .history:
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .estimated(60),
                                                                heightDimension: .absolute(30)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1),
                                                                             heightDimension: .absolute(30)),
                                                           subitems: [item])
            group.interItemSpacing = .fixed(8)
            let layout = NSCollectionLayoutSection(group: group)
            layout.interGroupSpacing = 8
            layout.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset)
            layout.boundarySupplementaryItems = [Self.header(spacing: Theme.Layout.sectionHeaderSpacing)]
            return layout
        case .hot:
            let columns = isCompact ? 1 : 2
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)),
                                                                heightDimension: .estimated(44)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1),
                                                                             heightDimension: .estimated(44)),
                                                           subitem: item, count: columns)
            group.interItemSpacing = .fixed(16)
            let layout = NSCollectionLayoutSection(group: group)
            layout.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset)
            layout.boundarySupplementaryItems = [Self.header(spacing: 4)]
            return layout
        case .songs:
            // The track list's rows have a fixed height (#3).
            let compactRows = BrowseLayout.isCompact(environment.traitCollection)
            let rowHeight = compactRows ? UIFontMetrics(forTextStyle: .body).scaledValue(for: 64)
                : TrackRowStyle.full.desktopRowHeight
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(rowHeight))
            let layout = NSCollectionLayoutSection(group: .vertical(layoutSize: size,
                                                                    subitems: [NSCollectionLayoutItem(layoutSize: size)]))
            layout.interGroupSpacing = 1
            layout.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: inset - 10, bottom: 0, trailing: inset - 10)
            if model.tab == .all {
                let header = Self.header(spacing: Theme.Layout.sectionHeaderSpacing)
                header.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
                layout.boundarySupplementaryItems = [header]
            }
            return layout
        case .artists, .albums, .playlists, .radios:
            let isArtist = section == .artists
            // Playlists carry no subtitle (`CoverCardBody` with a play count).
            let hasSubtitle = section != .playlists
            if model.tab == .all {
                // A shelf: cards scroll sideways, edge to edge.
                let cardWidth: CGFloat = isArtist ? 140 : Theme.Layout.cardSize
                let height = isArtist ? ArtistCardView.Metrics.collection.height
                    : CoverCardView.rowHeight(for: shelfCovers(section), width: cardWidth)
                        ?? CoverCardView.height(width: cardWidth, titleLines: 2, hasSubtitle: hasSubtitle)
                let size = NSCollectionLayoutSize(widthDimension: .absolute(cardWidth), heightDimension: .absolute(height))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
                let layout = NSCollectionLayoutSection(group: group)
                layout.orthogonalScrollingBehavior = .continuous
                layout.interGroupSpacing = 16
                layout.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: inset, bottom: 6, trailing: inset)
                layout.boundarySupplementaryItems = [Self.header(spacing: Theme.Layout.sectionHeaderSpacing - 6)]
                return layout
            }
            // A grid: two even columns on a phone, adaptive columns otherwise.
            let minWidth: CGFloat = isArtist ? 140 : Theme.Layout.cardSize
            let spacing: CGFloat = isCompact ? 16 : 20
            let available = width - inset * 2
            let columns = isCompact ? 2 : max(1, Int((available + spacing) / (minWidth + spacing)))
            let cellWidth = (available - CGFloat(columns - 1) * spacing) / CGFloat(columns)
            let height = isArtist ? ArtistCardView.Metrics.collection.height
                : CoverCardView.height(width: isCompact ? cellWidth : Theme.Layout.cardSize, titleLines: 2,
                                       hasSubtitle: hasSubtitle)
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)),
                                                                heightDimension: .absolute(height)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1),
                                                                             heightDimension: .absolute(height)),
                                                           subitem: item, count: columns)
            group.interItemSpacing = .fixed(spacing)
            let layout = NSCollectionLayoutSection(group: group)
            layout.interGroupSpacing = isCompact ? 20 : 24
            layout.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset)
            return layout
        }
    }

    /// The 综合 shelf's cards as models, to size the shelf to their text.
    private func shelfCovers(_ section: Section) -> [CoverCardModel] {
        switch section {
        case .albums: return model.albums.prefix(8).map { .album($0, subtitle: $0.artistName) }
        case .playlists: return model.playlists.prefix(8).map { .playlist($0) }
        case .radios: return model.radios.prefix(8).map { .radio($0) }
        default: return []
        }
    }

    private static func fullWidth(estimatedHeight: CGFloat) -> NSCollectionLayoutSection {
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(estimatedHeight))
        let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
        return NSCollectionLayoutSection(group: group)
    }

    private static func header(spacing: CGFloat) -> NSCollectionLayoutBoundarySupplementaryItem {
        let header = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(30 + spacing)),
            elementKind: headerKind, alignment: .top)
        return header
    }

    // MARK: Cells

    private func configureDataSource() {
        let songCell = UICollectionView.CellRegistration<TrackRowCell, Int> { [weak self] cell, indexPath, id in
            guard let self, let index = self.model.songs.firstIndex(where: { $0.id == id }) else { return }
            let track = self.model.songs[index]
            let compact = self.isCompactLayout
            cell.configure(TrackRowContent(track: track, index: index + 1, playability: self.playability(of: track),
                                           trailingText: nil, isCurrent: self.player.currentTrack?.id == id,
                                           isAnimating: self.player.isPlaying && !self.player.showNowPlaying,
                                           isLiked: self.account.isLiked(id), selection: nil, isCompact: compact),
                           style: .full)
        }
        // The browse cards, as the SwiftUI search showed `CoverCardBody`: no
        // play button; a fixed 160pt card in the regular grid's columns,
        // filling the column on a phone and in the 综合 shelves.
        let coverCell = UICollectionView.CellRegistration<CoverCardCell, Item> { [weak self] cell, _, item in
            guard let self else { return }
            var card: CoverCardModel?
            switch item {
            case .album(let id):
                guard let album = self.derivedAlbums.first(where: { $0.id == id })
                    ?? self.model.albums.first(where: { $0.id == id }) else { return }
                card = .album(album, subtitle: album.artistName, idPrefix: "search-album")
            case .playlist(let id):
                guard let playlist = self.model.playlists.first(where: { $0.id == id }) else { return }
                card = .playlist(playlist, idPrefix: "search-playlist")
            case .radio(let id):
                guard let radio = self.model.radios.first(where: { $0.id == id }) else { return }
                card = .radio(radio, idPrefix: "search-radio")
            default: break
            }
            guard var card else { return }
            card.play = nil
            // `CardGrid`'s rule: two flexible columns in a compact width.
            let regularGrid = self.model.tab != .all && self.traitCollection.horizontalSizeClass != .compact
            let fixedWidth = regularGrid ? Theme.Layout.cardSize : nil
            cell.configure(with: card, cardWidth: fixedWidth)
        }
        let artistCell = UICollectionView.CellRegistration<ArtistCardCell, Int> { [weak self] cell, _, id in
            guard let artist = self?.derivedArtists.first(where: { $0.id == id })
                ?? self?.model.artists.first(where: { $0.id == id }) else { return }
            cell.configure(with: ArtistCardModel(artist), metrics: .collection)
        }
        let pickerCell = UICollectionView.CellRegistration<SearchTabPickerCell, Item> { [weak self] cell, _, _ in
            guard let self else { return }
            cell.configure(selected: self.model.tab) { [weak self] tab in self?.model.tab = tab }
        }
        let platformPickerCell = UICollectionView.CellRegistration<PlatformPickerCell, Item> { [weak self] cell, _, _ in
            guard let self else { return }
            cell.configure(selected: self.selectedPlatform) { [weak self] platform in
                self?.selectPlatform(platform)
            }
        }
        let platformSongCell = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { [weak self] cell, _, item in
            guard case .platformSong(let id) = item,
                  let song = self?.platformSongs.first(where: { $0.id == id }) else { return }
            var content = cell.defaultContentConfiguration()
            content.text = song.title
            let totalSeconds = max(0, song.durationSeconds)
            let minutes = totalSeconds / 60, seconds = totalSeconds % 60
            var secondary = "【\(song.platform.shortName)】\(song.artist) · \(song.album) · \(minutes):\(String(format: "%02d", seconds))"
            if let alternates = self?.alternateSources[song.id], !alternates.isEmpty {
                secondary += " · 另有" + alternates.map(\.shortName).joined(separator: "/")
            }
            content.secondaryText = secondary
            content.textProperties.numberOfLines = 1
            content.secondaryTextProperties.numberOfLines = 2
            content.imageProperties.maximumSize = CGSize(width: 44, height: 44)
            content.imageProperties.cornerRadius = 8
            content.image = UIImage(systemName: "music.note")
            cell.contentConfiguration = content
            cell.accessories = [.disclosureIndicator()]
            GlassStyle.applyCardBackground(to: cell)
            if let coverURL = song.coverURL {
                let songID = song.id
                Task { @MainActor in
                    guard let (data, _) = try? await URLSession.shared.data(from: coverURL),
                          let image = UIImage(data: data),
                          self?.platformSongs.contains(where: { $0.id == songID }) == true else { return }
                    var updated = cell.contentConfiguration as? UIListContentConfiguration ?? content
                    updated.image = image
                    cell.contentConfiguration = updated
                }
            }
        }
        let platformStatusCell = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { cell, _, item in
            guard case .platformStatus(let message) = item else { return }
            var content = cell.defaultContentConfiguration()
            content.text = message
            content.textProperties.alignment = .center
            content.textProperties.color = .secondaryLabel
            cell.contentConfiguration = content
            cell.accessories = [.disclosureIndicator()]
            GlassStyle.applyCardBackground(to: cell)
        }
        let statusCell = UICollectionView.CellRegistration<SearchStatusCell, Item> { cell, _, item in
            cell.configure(loading: item == .loading)
        }
        let promptCell = UICollectionView.CellRegistration<SearchPromptCell, Item> { _, _, _ in }
        let historyCell = UICollectionView.CellRegistration<SearchChipCell, String> { cell, _, query in
            cell.configure(query)
        }
        let hotCell = UICollectionView.CellRegistration<HotSearchCell, String> { [weak self] cell, _, word in
            guard let self, let index = self.hotSearches.items.firstIndex(where: { $0.word == word }) else { return }
            cell.configure(rank: index + 1, item: self.hotSearches.items[index])
        }
        let clipboardCell = UICollectionView.CellRegistration<ClipboardLinkCell, Item> { [weak self] cell, _, _ in
            cell.onPaste = { text in self?.openPasted(text) }
        }

        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { view, indexPath, item in
            switch item {
            case .song(let id): return view.dequeueConfiguredReusableCell(using: songCell, for: indexPath, item: id)
            case .album, .playlist, .radio: return view.dequeueConfiguredReusableCell(using: coverCell, for: indexPath, item: item)
            case .artist(let id): return view.dequeueConfiguredReusableCell(using: artistCell, for: indexPath, item: id)
            case .picker: return view.dequeueConfiguredReusableCell(using: pickerCell, for: indexPath, item: item)
            case .platformPicker:
                return view.dequeueConfiguredReusableCell(using: platformPickerCell, for: indexPath, item: item)
            case .platformSong:
                return view.dequeueConfiguredReusableCell(using: platformSongCell, for: indexPath, item: item)
            case .platformStatus:
                return view.dequeueConfiguredReusableCell(using: platformStatusCell, for: indexPath, item: item)
            case .loading, .empty: return view.dequeueConfiguredReusableCell(using: statusCell, for: indexPath, item: item)
            case .prompt: return view.dequeueConfiguredReusableCell(using: promptCell, for: indexPath, item: item)
            case .history(let query):
                return view.dequeueConfiguredReusableCell(using: historyCell, for: indexPath, item: query)
            case .hot(let word): return view.dequeueConfiguredReusableCell(using: hotCell, for: indexPath, item: word)
            case .clipboard: return view.dequeueConfiguredReusableCell(using: clipboardCell, for: indexPath, item: item)
            }
        }

        let header = UICollectionView.SupplementaryRegistration<SearchSectionHeaderView>(
            elementKind: Self.headerKind
        ) { [weak self] header, _, indexPath in
            guard let self, let section = self.dataSource.sectionIdentifier(for: indexPath.section) else { return }
            switch section {
            case .platformSongs:
                header.configure(title: String(localized: "单曲"), style: .shelf) { [weak self] in self?.model.tab = .songs }
            case .songs:
                header.configure(title: String(localized: "单曲"), style: .shelf) { [weak self] in self?.model.tab = .songs }
            case .artists:
                header.configure(title: String(localized: "歌手"), style: .shelf) { [weak self] in self?.model.tab = .artists }
            case .albums:
                header.configure(title: String(localized: "专辑"), style: .shelf) { [weak self] in self?.model.tab = .albums }
            case .playlists:
                header.configure(title: String(localized: "歌单"), style: .shelf) { [weak self] in
                    self?.model.tab = .playlists
                }
            case .radios:
                header.configure(title: String(localized: "播客"), style: .shelf) { [weak self] in
                    self?.model.tab = .radios
                }
            case .history:
                header.configure(title: String(localized: "搜索历史"), style: .list,
                                 trailing: (String(localized: "清空"), { [weak self] in self?.history.clear() }))
            case .hot:
                header.configure(title: String(localized: "热搜榜"), style: .list)
            default:
                header.configure(title: "", style: .list)
            }
        }
        dataSource.supplementaryViewProvider = { view, _, indexPath in
            view.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
        }
    }

    private func playability(of track: Track) -> TrackPlayability { model.playability(of: track) }

    // MARK: Selection

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        switch dataSource.itemIdentifier(for: indexPath) {
        case .song, .artist, .album, .playlist, .radio, .history, .hot, .platformSong, .platformStatus: return true
        default: return false
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        switch dataSource.itemIdentifier(for: indexPath) {
        case .song(let id):
            guard let track = model.songs.first(where: { $0.id == id }) else { return }
            if selectedPlatform == nil {
                PlatformTrackRegistry.markComprehensive(trackID: track.id)
            }
            if playability(of: track) == .playable { model.play(track) }
        case .artist(let id):
            if id < 0, let artist = derivedArtists.first(where: { $0.id == id }) {
                submit(artist.name)
            } else {
                AppRouter.shared.open(.artist(id))
            }
        case .album(let id):
            if id < 0, let album = derivedAlbums.first(where: { $0.id == id }) {
                submit(album.name)
            } else {
                AppRouter.shared.open(.album(id))
            }
        case .playlist(let id): AppRouter.shared.open(.playlist(id))
        case .radio(let id): AppRouter.shared.open(.radio(id))
        case .history(let query), .hot(let query): submit(query)
        case .platformSong(let id):
            guard let song = platformSongs.first(where: { $0.id == id }) else { return }
            resolvePlatformSong(song)
        case .platformStatus:
            // 失败/无结果状态行点按重试。
            loadPlatformSongs()
            loadCurrentTab()
        default: break
        }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let item = dataSource.itemIdentifier(for: indexPaths[0]) else { return nil }
        switch item {
        case .song(let id):
            guard let track = model.songs.first(where: { $0.id == id }) else { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                self?.songMenu(for: track)
            }
        case .history(let query):
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                UIMenu(children: [
                    UIAction(title: String(localized: "删除"), image: UIImage(systemName: "trash"),
                             attributes: .destructive) { _ in self?.history.remove(query) },
                ])
            }
        default:
            return nil
        }
    }

    private func songMenu(for track: Track) -> UIMenu {
        let context = TrackMenuContext(
            play: { [weak self] track in self?.model.play(track) },
            presentAddToPlaylist: { [weak self] tracks in
                guard let self else { return }
                AddToPlaylistController.present(tracks: tracks, from: self)
            },
            presentComments: { [weak self] track in SongCommentsPresenter.present(track: track, from: self) },
            share: { [weak self] track in
                guard let self else { return }
                let cell = self.dataSource.indexPath(for: .song(track.id)).flatMap { self.collectionView.cellForItem(at: $0) }
                self.presentShare(ShareLinks.url(for: track), from: cell)
            })
        return UIMenu(trackEntries: TrackMenuBuilder.entries(for: [track], context: context))
    }

    /// Phone-shaped rows (the track list's rule): compact width or height.
    private var isCompactLayout: Bool { BrowseLayout.isCompact(traitCollection) }
}

// MARK: - Cells

/// 综合 / 单曲 / 歌手 / 专辑 / 歌单.
private final class SearchTabPickerCell: UICollectionViewCell {
    private let control = UISegmentedControl(items: SearchViewModel.Tab.allCases.map(\.title))
    private var onChange: ((SearchViewModel.Tab) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        GlassStyle.styleSegmented(control)
        control.accessibilityIdentifier = "searchTabPicker"
        // Six tabs (播客, #133): longer English titles keep their width.
        control.apportionsSegmentWidthsByContent = true
        control.addTarget(self, action: #selector(changed), for: .valueChanged)
        contentView.addPinnedSubview(control)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(selected: SearchViewModel.Tab, onChange: @escaping (SearchViewModel.Tab) -> Void) {
        control.selectedSegmentIndex = selected.rawValue
        self.onChange = onChange
    }

    @objc private func changed() {
        guard let tab = SearchViewModel.Tab(rawValue: control.selectedSegmentIndex) else { return }
        onChange?(tab)
    }
}

/// The spinner while a tab loads, or "没有找到相关结果".
private final class SearchStatusCell: UICollectionViewCell {
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let empty = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let icon = UIImageView(image: UIImage(systemName: "magnifyingglass",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 40)))
        icon.tintColor = .tertiaryLabel
        let title = UILabel()
        title.text = String(localized: "没有找到相关结果")
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        empty.axis = .vertical
        empty.alignment = .center
        empty.spacing = 12
        empty.addArrangedSubview(icon)
        empty.addArrangedSubview(title)
        for view in [spinner, empty] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
            NSLayoutConstraint.activate([
                view.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
                view.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            ])
        }
        contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(loading: Bool) {
        empty.isHidden = loading
        spinner.isHidden = !loading
        if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
    }
}

/// The page without a query: an invitation to search.
private final class SearchPromptCell: UICollectionViewCell {
    override init(frame: CGRect) {
        super.init(frame: frame)
        let icon = UIImageView(image: UIImage(systemName: "magnifyingglass",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 48, weight: .light)))
        icon.tintColor = .tertiaryLabel
        let title = UILabel()
        title.text = String(localized: "探索海量华语流行与经典音乐")
        title.font = .preferredFont(forTextStyle: .headline)
        title.textColor = .secondaryLabel
        let subtitle = UILabel()
        subtitle.text = String(localized: "输入歌曲名称、歌手名或歌单关键字开始搜索")
        subtitle.font = .preferredFont(forTextStyle: .subheadline)
        subtitle.textColor = .tertiaryLabel
        for label in [title, subtitle] {
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            label.textAlignment = .center
        }
        let stack = UIStackView(arrangedSubviews: [icon, title, subtitle])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        contentView.addPinnedSubview(stack, insets: UIEdgeInsets(top: 60, left: 32, bottom: 20, right: 32))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// A past query as a chip (`ChipButtonStyle`, unselected).
private final class SearchChipCell: UICollectionViewCell {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor.label.withAlphaComponent(0.06)
        contentView.layer.cornerRadius = 15
        contentView.layer.cornerCurve = .continuous
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        contentView.addPinnedSubview(label, insets: UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12))
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 220).isActive = true
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet { contentView.transform = isHighlighted ? CGAffineTransform(scaleX: 0.95, y: 0.95) : .identity }
    }

    func configure(_ query: String) {
        label.text = query
        accessibilityLabel = query
        accessibilityHint = String(localized: "搜索")
    }
}

/// One 热搜 entry: its rank (the top three in the accent), the term and the
/// line about it when there is one.
private final class HotSearchCell: UICollectionViewCell {
    private let rankLabel = UILabel()
    private let wordLabel = UILabel()
    private let detailLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        rankLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        rankLabel.textAlignment = .center
        wordLabel.font = .preferredFont(forTextStyle: .body)
        wordLabel.adjustsFontForContentSizeCategory = true
        detailLabel.font = .preferredFont(forTextStyle: .caption1)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        let texts = UIStackView(arrangedSubviews: [wordLabel, detailLabel])
        texts.axis = .vertical
        texts.spacing = 2
        let row = UIStackView(arrangedSubviews: [rankLabel, texts])
        row.spacing = 12
        row.alignment = .center
        contentView.addPinnedSubview(row, insets: UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0))
        rankLabel.widthAnchor.constraint(equalToConstant: 24).isActive = true
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet { contentView.alpha = isHighlighted ? 0.6 : 1 }
    }

    func configure(rank: Int, item: MusicAPI.HotSearch) {
        rankLabel.text = String(rank)
        rankLabel.textColor = rank <= 3 ? NativeTheme.accent : .tertiaryLabel
        wordLabel.text = item.word
        wordLabel.font = UIFont.preferredFont(forTextStyle: .body).withWeight(rank <= 3 ? .semibold : .regular)
        detailLabel.text = item.detail
        detailLabel.isHidden = item.detail == nil
        accessibilityLabel = "\(rank). \(item.word)"
    }
}

/// "打开剪贴板中的链接": shown when the clipboard looks like it holds a link;
/// the system paste control reads it without a paste prompt.
private final class ClipboardLinkCell: UICollectionViewCell {
    var onPaste: ((String) -> Void)?
    private var pasteControl: UIPasteControl!

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = GlassStyle.cardFill()
        contentView.layer.borderWidth = 0.5
        contentView.layer.borderColor = GlassStyle.cardStroke().cgColor
        contentView.layer.cornerRadius = Theme.Radius.large
        contentView.layer.cornerCurve = .continuous

        let icon = UIImageView(image: UIImage(systemName: "link",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)))
        icon.tintColor = NativeTheme.accent
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let title = UILabel()
        title.text = String(localized: "打开剪贴板中的链接")
        title.font = UIFont.preferredFont(forTextStyle: .subheadline).withWeight(.semibold)
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        let subtitle = UILabel()
        subtitle.text = String(localized: "歌单、专辑、歌手或歌曲的分享链接")
        subtitle.font = .preferredFont(forTextStyle: .caption1)
        subtitle.adjustsFontForContentSizeCategory = true
        subtitle.textColor = .secondaryLabel
        subtitle.numberOfLines = 0
        let texts = UIStackView(arrangedSubviews: [title, subtitle])
        texts.axis = .vertical
        texts.spacing = 2

        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .iconAndLabel
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = NativeTheme.accent
        configuration.baseForegroundColor = .white
        pasteControl = UIPasteControl(configuration: configuration)
        pasteControl.target = self
        pasteControl.translatesAutoresizingMaskIntoConstraints = false
        pasteControl.accessibilityIdentifier = "clipboardLinkPaste"
        pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.url.identifier,
                                                                              UTType.plainText.identifier])

        let row = UIStackView(arrangedSubviews: [icon, texts, pasteControl])
        row.spacing = 12
        row.alignment = .center
        contentView.addPinnedSubview(row, insets: UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 12))
        NSLayoutConstraint.activate([
            pasteControl.heightAnchor.constraint(equalToConstant: 34),
            pasteControl.widthAnchor.constraint(equalToConstant: 92),
        ])
        accessibilityIdentifier = "clipboardLinkRow"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool { true }

    override func paste(itemProviders: [NSItemProvider]) {
        guard let provider = itemProviders.first else { return }
        let deliver: (String?) -> Void = { [weak self] text in
            DispatchQueue.main.async {
                guard let text, !text.isEmpty else { return }
                self?.onPaste?(text)
            }
        }
        if provider.canLoadObject(ofClass: URL.self) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in deliver(url?.absoluteString) }
        } else if provider.canLoadObject(ofClass: NSString.self) {
            _ = provider.loadObject(ofClass: NSString.self) { string, _ in deliver(string as? String) }
        }
    }
}

/// A section title: the results' shelves (title2, "see all" chevron) or the
/// empty page's lists (title3, optional trailing button).
private final class SearchSectionHeaderView: UICollectionReusableView {
    enum Style { case shelf, list }

    private let button = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let chevron = UIImageView()
    private let trailingButton = UIButton(type: .system)
    private var action: (() -> Void)?
    private var trailingAction: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        chevron.image = UIImage(systemName: "chevron.right",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        chevron.tintColor = .tertiaryLabel
        titleLabel.adjustsFontForContentSizeCategory = true
        let titleRow = UIStackView(arrangedSubviews: [titleLabel, chevron])
        titleRow.spacing = 4
        titleRow.alignment = .center
        titleRow.isUserInteractionEnabled = false
        button.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        trailingButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        trailingButton.tintColor = .secondaryLabel
        trailingButton.addTarget(self, action: #selector(trailingTapped), for: .touchUpInside)
        let spacer = UIView()
        let row = UIStackView(arrangedSubviews: [titleRow, spacer, trailingButton])
        row.alignment = .lastBaseline
        addPinnedSubview(row, insets: UIEdgeInsets(top: 0, left: 0, bottom: 10, right: 0))
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: titleRow.trailingAnchor),
            button.topAnchor.constraint(equalTo: titleRow.topAnchor),
            button.bottomAnchor.constraint(equalTo: titleRow.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, style: Style, action: (() -> Void)? = nil,
                   trailing: (String, () -> Void)? = nil) {
        titleLabel.text = title
        let textStyle: UIFont.TextStyle = style == .shelf ? .title2 : .title3
        titleLabel.font = UIFont.preferredFont(forTextStyle: textStyle).withWeight(.semibold)
        chevron.isHidden = action == nil
        button.isHidden = action == nil
        self.action = action
        trailingButton.isHidden = trailing == nil
        trailingButton.setTitle(trailing?.0, for: .normal)
        trailingAction = trailing?.1
        button.accessibilityLabel = title
        isAccessibilityElement = false
        titleLabel.accessibilityTraits = .header
    }

    @objc private func tapped() { action?() }
    @objc private func trailingTapped() { trailingAction?() }
}

/// 综合 / 汽水 / QQ / 网易云 / 酷狗 / 波点 platform filter.
private final class PlatformPickerCell: UICollectionViewCell {
    private let platforms: [MusicPlatform?] = [nil, .netease, .qq, .kugou, .qishui, .bodian]
    private let control: UISegmentedControl
    private var onChange: ((MusicPlatform?) -> Void)?

    override init(frame: CGRect) {
        control = UISegmentedControl(items: [String(localized: "全部"),
                                            MusicPlatform.netease.shortName,
                                            MusicPlatform.qq.shortName,
                                            MusicPlatform.kugou.shortName,
                                            MusicPlatform.qishui.shortName,
                                            MusicPlatform.bodian.shortName])
        super.init(frame: frame)
        GlassStyle.styleSegmented(control)
        control.accessibilityIdentifier = "platformPicker"
        control.addTarget(self, action: #selector(changed), for: .valueChanged)
        contentView.addPinnedSubview(control)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(selected: MusicPlatform?, onChange: @escaping (MusicPlatform?) -> Void) {
        control.selectedSegmentIndex = platforms.firstIndex(where: { $0 == selected }) ?? 0
        self.onChange = onChange
    }

    @objc private func changed() {
        onChange?(platforms[control.selectedSegmentIndex])
    }
}

#endif
