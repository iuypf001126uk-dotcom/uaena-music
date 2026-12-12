#if os(iOS)
// 推荐 — the native iOS home page: feature cards (signed in), then shelves of
// recommended and radar playlists, toplists, new albums and artists, as one
// compositional collection view with orthogonal shelves. Content comes from
// the shared `HomeViewModel`; a login or logout reloads it in place, and a
// pull refreshes it.
import Combine
import UIKit

@MainActor
final class HomeViewController: UIViewController, UICollectionViewDelegate {
    private enum Section: Hashable { case features, modes, hero, playlists, radar, toplists, albums, artists, platformShelf(Int) }

    /// 听歌模式入口：单色玻璃胶囊横滑行（2026-12-12 用户嫌彩色大色块太丑）。
    enum Mode: Hashable, CaseIterable {
        case shazam, stats, daily, fm, heartbeat, toplists, recents, collections
        var title: String {
            switch self {
            case .shazam: return String(localized: "听歌识曲")
            case .stats: return String(localized: "听歌统计")
            case .daily: return String(localized: "每日推荐")
            case .fm: return String(localized: "私人漫游")
            case .heartbeat: return String(localized: "心动模式")
            case .toplists: return String(localized: "排行榜")
            case .recents: return String(localized: "最近播放")
            case .collections: return String(localized: "我的收藏")
            }
        }
        var symbol: String {
            switch self {
            case .shazam: return "waveform.badge.magnifyingglass"
            case .stats: return "chart.bar"
            case .daily: return "calendar"
            case .fm: return "wave.3.right"
            case .heartbeat: return "heart"
            case .toplists: return "chart.bar"
            case .recents: return "clock.arrow.circlepath"
            case .collections: return "star"
            }
        }
    }

    private enum Item: Hashable {
        case feature(FeatureCardModel)
        case mode(Mode)
        case hero(PlatformCover)
        case cover(CoverCardModel)
        case artist(ArtistCardModel)
        case platformSong(PlatformSong)
    }

    private let model = HomeViewModel.shared
    private let account = AccountStore.shared
    private var bag = CancellableBag()
    private var loadTask: Task<Void, Never>?
    private var lastLoggedIn: Bool?
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private var overlay: UIView?
    private var lastShownSourceNote: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = String(localized: "推荐")
        navigationItem.largeTitleDisplayMode = .always
        installGlassBackdrop(inNavigationBar: true) // 自定义背景+透明度入口（右上角）

        collectionView = ShelfCollectionView(frame: .zero, collectionViewLayout: makeLayout())
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        // 底部留足播放胶囊+导航胶囊完整高度，末行不被底栏遮挡。
        collectionView.contentInset.bottom = 16
        collectionView.verticalScrollIndicatorInsets.bottom = collectionView.contentInset.bottom
        collectionView.register(FeatureCardCell.self, forCellWithReuseIdentifier: FeatureCardCell.reuseIdentifier)
        collectionView.register(ModeTileCell.self, forCellWithReuseIdentifier: ModeTileCell.reuseIdentifier)
        collectionView.register(HeroCoverCell.self, forCellWithReuseIdentifier: HeroCoverCell.reuseIdentifier)
        collectionView.register(CoverCardCell.self, forCellWithReuseIdentifier: CoverCardCell.reuseIdentifier)
        collectionView.register(ArtistCardCell.self, forCellWithReuseIdentifier: ArtistCardCell.reuseIdentifier)
        collectionView.register(HomeSongRowCell.self, forCellWithReuseIdentifier: HomeSongRowCell.reuseIdentifier)
        collectionView.register(SectionHeaderView.self, forSupplementaryViewOfKind: BrowseLayout.headerKind,
                                withReuseIdentifier: SectionHeaderView.reuseIdentifier)
        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self] _ in self?.refresh() }, for: .valueChanged)
        collectionView.refreshControl = refresh
        IOSPageMetrics.pinHorizontallyToSafeArea(collectionView, in: view)
        adoptContentScrollView(collectionView)
        configureDataSource()

        coalescedChanges(of: model) { [weak self] in self?.render() }.store(in: &bag)
        coalescedChanges(of: account) { [weak self] in self?.accountChanged() }.store(in: &bag)
        // 账号排序/启用开关变化：推荐来源随第一位启用账号切换。
        coalescedChanges(of: PlatformAccountStore.shared) { [weak self] in
            self?.accountChanged(force: true)
        }.store(in: &bag)
        SettingsManager.shared.$showHomeShazam.sinkDistinctOnMain { [weak self] _ in self?.applySnapshot() }.store(in: &bag)
        SettingsManager.shared.$showHomeStats.sinkDistinctOnMain { [weak self] _ in self?.applySnapshot() }.store(in: &bag)
        render()
        accountChanged()
    }

    deinit { loadTask?.cancel() }

    /// 推荐来源 = 账号管理排最上面的启用账号（无启用时网易云）。
    private var primaryPlatform: MusicPlatform {
        PlatformAccountStore.shared.enabledInOrder.first ?? .netease
    }

    private func accountChanged(force: Bool = false) {
        let loggedIn = account.isLoggedIn
        let platform = primaryPlatform
        if case .loaded = model.state { applySnapshot() }
        guard force || loggedIn != lastLoggedIn || model.loadedPlatform != platform else { return }
        lastLoggedIn = loggedIn
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            await self?.model.load(loggedIn: loggedIn, platform: platform)
        }
    }

    private func refresh() {
        let loggedIn = account.isLoggedIn
        let platform = primaryPlatform
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            await self?.model.reload(loggedIn: loggedIn, platform: platform)
            self?.collectionView.refreshControl?.endRefreshing()
        }
    }

    // MARK: Layout

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        // A shelf is as tall as its cards' text, and the gap to the next
        // header is the section spacing to the eye (`textShelfSectionSpacing`).
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.interSectionSpacing = BrowseLayout.textShelfSectionSpacing
        return UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            guard let self, let snapshot = self.dataSource?.snapshot(),
                  let section = snapshot.sectionIdentifiers[safe: index] else { return nil }
            let shelf: NSCollectionLayoutSection
            let lines = Theme.Layout.shelfTitleLineLimit
            let covers = snapshot.itemIdentifiers(inSection: section).compactMap { item -> CoverCardModel? in
                if case .cover(let model) = item { return model }
                return nil
            }
            switch section {
            case .features:
                shelf = BrowseLayout.shelf(itemWidth: FeatureCardModel.size.width, height: FeatureCardModel.size.height,
                                           hasHeader: true)
            case .modes:
                // 小尺寸玻璃胶囊横滑行：无分区标题、不占屏，封面货架做主角。
                shelf = BrowseLayout.shelf(itemWidth: 118, height: 44, spacing: 10,
                                           inset: 20, verticalPadding: 2, hasHeader: false)
            case .hero:
                // 大封面横滑宣传卡（Spotify 参考图结构）：封面占满卡。
                shelf = BrowseLayout.shelf(itemWidth: 232, height: 308, spacing: 14,
                                           inset: 20, verticalPadding: 4)
            case .radar, .toplists:
                shelf = BrowseLayout.shelf(itemWidth: Theme.Layout.cardSize,
                                           height: CoverCardView.rowHeight(for: covers)
                                               ?? CoverCardView.height(titleLines: lines, hasSubtitle: true))
            case .platformShelf:
                // 参考视频分区货架：歌曲行（封面+歌名+歌手+时长）纵列。
                let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1)))
                let group = NSCollectionLayoutGroup.vertical(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                                       heightDimension: .absolute(64)),
                    subitems: [item])
                let list = NSCollectionLayoutSection(group: group)
                list.interGroupSpacing = 8
                list.contentInsets = NSDirectionalEdgeInsets(
                    top: Theme.Layout.sectionHeaderSpacing, leading: 20,
                    bottom: 0, trailing: 20)
                list.boundarySupplementaryItems = [BrowseLayout.header()]
                shelf = list
            case .playlists:
                shelf = BrowseLayout.shelf(itemWidth: 168,
                                           height: CoverCardView.rowHeight(for: covers, width: 168)
                                               ?? CoverCardView.height(width: 168, titleLines: lines, hasSubtitle: true))
            case .albums:
                // 新碟上架大封面双列网格（参考截图格局）。
                let inset = Theme.Layout.contentInset
                let width = environment.container.effectiveContentSize.width
                let column = (width - inset * 2 - 16) / 2
                let height = CoverCardView.rowHeight(for: covers, width: column)
                    ?? CoverCardView.height(width: column, titleLines: 2, hasSubtitle: true)
                let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(0.5), heightDimension: .fractionalHeight(1)))
                item.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1),
                                                       heightDimension: .absolute(height)),
                    subitems: [item])
                let grid = NSCollectionLayoutSection(group: group)
                grid.interGroupSpacing = 20
                grid.contentInsets = NSDirectionalEdgeInsets(
                    top: Theme.Layout.sectionHeaderSpacing, leading: inset - 8,
                    bottom: 0, trailing: inset - 8)
                grid.boundarySupplementaryItems = [BrowseLayout.header()]
                shelf = grid
            case .artists:
                shelf = BrowseLayout.shelf(itemWidth: 140, height: ArtistCardView.Metrics.standard.height)
            }
            if section == .features {
                shelf.contentInsets.bottom += BrowseLayout.opticalTextTrim
            } else {
                shelf.contentInsets.bottom = 0
            }
            if index == 0 { shelf.contentInsets.top += Theme.Layout.pageTopPadding }
            return shelf
        }, configuration: configuration)
    }

    private func configureDataSource() {
        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
            collectionView, indexPath, item in
            switch item {
            case .mode(let mode):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ModeTileCell.reuseIdentifier,
                                                              for: indexPath) as! ModeTileCell
                cell.configure(mode: mode)
                return cell
            case .hero(let cover):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: HeroCoverCell.reuseIdentifier,
                                                              for: indexPath) as! HeroCoverCell
                cell.configure(cover: cover)
                return cell
            case .feature(let feature):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: FeatureCardCell.reuseIdentifier,
                                                              for: indexPath) as! FeatureCardCell
                cell.card.configure(with: feature)
                return cell
            case .cover(let card):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: CoverCardCell.reuseIdentifier,
                                                              for: indexPath) as! CoverCardCell
                cell.configure(with: card)
                return cell
            case .artist(let artist):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ArtistCardCell.reuseIdentifier,
                                                              for: indexPath) as! ArtistCardCell
                cell.configure(with: artist, metrics: .standard)
                return cell
            case .platformSong(let song):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: HomeSongRowCell.reuseIdentifier,
                                                              for: indexPath) as! HomeSongRowCell
                cell.configure(song: song)
                return cell
            }
        }
        dataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
            let header = collectionView.dequeueReusableSupplementaryView(
                ofKind: kind, withReuseIdentifier: SectionHeaderView.reuseIdentifier, for: indexPath) as! SectionHeaderView
            let platformSymbol = "music.note"
            header.horizontalInset = 20
            switch self?.dataSource.sectionIdentifier(for: indexPath.section) {
            case .features: header.configure(title: String(localized: "专属推荐"), platformSymbol: platformSymbol)
            case .modes: header.configure(title: String(localized: "听歌模式"), compact: true)
            case .hero:
                let platform = self?.model.sourcePlatform.displayName ?? ""
                header.configure(title: String(localized: "\(platform)为你推荐"))
            case .playlists: header.configure(title: String(localized: "推荐歌单"), platformSymbol: platformSymbol, showsChevron: true, compact: true)
            case .radar: header.configure(title: String(localized: "根据你喜爱的歌曲推荐"), platformSymbol: platformSymbol, showsChevron: true, compact: true)
            case .toplists: header.configure(title: String(localized: "近期热播"), platformSymbol: platformSymbol, showsChevron: true, compact: true)
            case .albums: header.configure(title: String(localized: "新碟上架"), platformSymbol: platformSymbol, showsChevron: true, compact: true)
            case .artists: header.configure(title: String(localized: "推荐歌手"), platformSymbol: platformSymbol, showsChevron: true, compact: true)
            case .platformShelf(let index):
                let shelf = self?.model.platformShelves[safe: index]
                header.configure(title: shelf?.title ?? "",
                                 platformSymbol: platformSymbol, showsChevron: true, compact: true)
            default: header.configure(title: "")
            }
            return header
        }
    }

    // MARK: Rendering

    private func render() {
        switch model.state {
        case .idle, .loading:
            showOverlay(HomeSkeletonView())
        case .error(let message):
            showOverlay(StateMessageView(.error(message: message) { [weak self] in self?.refresh() }))
        case .loaded:
            showOverlay(nil)
            applySnapshot()
        }
    }

    private func showOverlay(_ overlay: UIView?) {
        if overlay == nil, self.overlay == nil { return }
        if overlay is HomeSkeletonView, self.overlay is HomeSkeletonView { return }
        self.overlay?.removeFromSuperview()
        self.overlay = overlay
        collectionView.isHidden = overlay != nil
        guard let overlay else { return }
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
    }

    private func applySnapshot() {
        guard case .loaded = model.state else { return }
        let lines = Theme.Layout.shelfTitleLineLimit
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        func add(_ section: Section, _ items: [Item]) {
            guard !items.isEmpty else { return }
            snapshot.appendSections([section])
            snapshot.appendItems(items, toSection: section)
        }
        // 来源/回退说明走最高层规范提示条（实底大字、排队显示）：
        // navigationItem.prompt 是状态栏下裸文字，无背景看不清层级
        // （2026-12-12 截图）。同一说明只提示一次。
        navigationItem.prompt = nil
        if let note = model.sourceNote, note != lastShownSourceNote {
            lastShownSourceNote = note
            ToastCenter.shared.show(note)
        }
        // 2026-12-12 用户：「上面这个专属推荐不要，重新排版」——
        // 顶部专属推荐大标题与每日30首大渐变卡整块去掉，直接以
        // 歌曲货架排布；平台切换走点头像，第一位启用账号决定推荐。
        // 2026-12-12 首页重做（QQ/Spotify/Apple Music 融合，只借布局）：
        // 歌单大卡货架 → 玻璃胶囊入口行 → 歌曲货架(4首) → 雷达/榜单
        // 横滑 → 新歌货架(4首) → 新碟/歌手 → 其余歌曲分区。歌曲不再
        // 全屏堆叠，封面货架与玻璃歌曲行混排有呼吸感。
        let settings = SettingsManager.shared
        // Spotify 参考图结构（只借布局，保留高透明玻璃+自定义背景）：
        // 顶部胶囊标签行 → 大标题分区 → 大封面卡横滑 → 下一区货架。
        // 数据只来自当前账号所属平台自身推荐（2026-12-12 定版）。
        add(.modes, Mode.allCases.filter {
            ($0 != .shazam || settings.showHomeShazam) && ($0 != .stats || settings.showHomeStats)
        }.map(Item.mode))
        if model.sourcePlatform == .netease {
            add(.hero, model.recommendPlaylists.prefix(10).map {
                .hero(PlatformCover(platform: .netease, refID: String($0.id), title: $0.name,
                                    subtitle: $0.copywriter,
                                    coverURL: $0.coverURL.flatMap(URL.init(string:))))
            })
        } else {
            add(.hero, model.heroCovers.map(Item.hero))
        }
        add(.playlists, model.recommendPlaylists.dropFirst(10).prefix(8).map {
            .cover(.playlist($0, subtitle: $0.copywriter, titleLines: lines, idPrefix: "home-rec"))
        })
        func songShelf(_ index: Int) {
            guard let shelf = model.platformShelves[safe: index] else { return }
            add(.platformShelf(index), shelf.songs.prefix(4).map(Item.platformSong))
        }
        songShelf(0)
        add(.radar, model.radarPlaylists.map { radar in
            .cover(CoverCardModel(id: "radar-\(radar.id)", coverURL: radar.coverURL?.resizedImageURL(384),
                                  title: radar.title, subtitle: radar.subtitle, titleLines: lines,
                                  destination: .radarPlaylist(radar.id), play: .playlist(radar.id)))
        })
        add(.toplists, model.toplists.map { .cover(.toplist($0)) })
        songShelf(1)
        add(.albums, model.newAlbums.prefix(6).map {
            .cover(.album($0, subtitle: $0.artistName, playable: true, titleLines: lines, idPrefix: "home-album"))
        })
        add(.artists, model.topArtists.map { .artist(ArtistCardModel($0)) })
        for index in model.platformShelves.indices where index >= 2 { songShelf(index) }
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    // MARK: UICollectionViewDelegate

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        switch dataSource.itemIdentifier(for: indexPath) {
        case .feature(let feature):
            if let platform = feature.platform {
                if platform == model.sourcePlatform {
                    if platform == .netease { CardActions.open(.daily) }
                    else if let first = model.platformShelves.first?.songs.first {
                        let queue = model.platformShelves.flatMap(\.songs)
                        PlatformTrackRegistry.register(queue)
                        PlayerService.shared.play(tracks: queue.map(\.asTrack),
                                                  source: .none, startAt: first.asTrack)
                    }
                } else {
                    PlatformAccountStore.shared.moveToFront(platform)
                    ToastCenter.shared.show(String(localized: "推荐已切换到\(platform.displayName)"))
                }
            } else {
                CardActions.open(feature.kind)
            }
        case .mode(let mode):
            switch mode {
            case .shazam:
                navigationController?.pushViewController(ShazamRecognizeViewController(), animated: true)
            case .stats:
                navigationController?.pushViewController(ListeningStatsViewController(), animated: true)
            case .daily: CardActions.open(.daily)
            case .fm: CardActions.open(.fm)
            case .heartbeat: CardActions.open(.heartbeat)
            case .toplists: AppRouter.shared.open(.toplists)
            case .recents: AppRouter.shared.open(.recents)
            case .collections: AppRouter.shared.open(.collections)
            }
        case .hero(let cover):
            if cover.platform == .netease, let id = Int(cover.refID) {
                AppRouter.shared.open(.playlist(id))
            } else {
                Task { [weak self] in
                    let songs = await PlatformHomeFetcher.songs(for: cover)
                    guard let self else { return }
                    if songs.isEmpty {
                        ToastCenter.shared.show(String(localized: "\(cover.platform.displayName)歌单歌曲暂时取不到"))
                    } else {
                        PlatformTrackRegistry.register(songs)
                        PlayerService.shared.play(tracks: songs.map(\.asTrack),
                                                  source: .none, startAt: songs[0].asTrack)
                    }
                    _ = self
                }
            }
        case .cover(let card): card.destination.map { AppRouter.shared.open($0) }
        case .artist(let artist): AppRouter.shared.open(artist.destination)
        case .platformSong(let song):
            let queue = model.platformShelves.flatMap(\.songs)
            PlatformTrackRegistry.register(queue)
            PlayerService.shared.play(tracks: queue.map(\.asTrack),
                                      source: .none, startAt: song.asTrack)
        case nil: break
        }
    }
}

/// Three feature placeholders and two placeholder shelves.
private final class HomeSkeletonView: UIView {
    private let features = (0..<3).map { _ in ShimmerView(cornerRadius: Theme.Radius.large) }
    private let titles = (0..<2).map { _ in ShimmerView(cornerRadius: 4) }
    private let cards = (0..<2).map { _ in (0..<6).map { _ in (ShimmerView(), ShimmerView(cornerRadius: 4), ShimmerView(cornerRadius: 4)) } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        features.forEach(addSubview)
        titles.forEach(addSubview)
        for shelf in cards {
            for card in shelf { [card.0, card.1, card.2].forEach(addSubview) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = Theme.Layout.contentInset
        var y = inset
        for (index, feature) in features.enumerated() {
            feature.frame = CGRect(x: inset + CGFloat(index) * (FeatureCardModel.size.width + 16), y: y,
                                   width: FeatureCardModel.size.width, height: FeatureCardModel.size.height)
        }
        y += FeatureCardModel.size.height + Theme.Layout.sectionSpacing
        let width = bounds.width - 2 * inset
        let size = Theme.Layout.fittedShelfCardSize(availableWidth: width, leadingInset: 0)
        for (shelfIndex, shelf) in cards.enumerated() {
            titles[shelfIndex].frame = CGRect(x: inset, y: y, width: 120, height: 20)
            let top = y + 20 + Theme.Layout.sectionHeaderSpacing
            for (index, card) in shelf.enumerated() {
                let x = inset + CGFloat(index) * (size + 16)
                card.0.frame = CGRect(x: x, y: top, width: size, height: size)
                card.1.frame = CGRect(x: x, y: top + size + 8, width: size * 0.8, height: 12)
                card.2.frame = CGRect(x: x, y: top + size + 28, width: size * 0.5, height: 10)
            }
            y = top + Theme.Layout.coverShelfHeight + Theme.Layout.sectionSpacing
        }
    }
}

/// 大封面横滑宣传卡：封面占满整卡，标题压在下缘玻璃渐变层，
/// 高光描边，克制高级（Spotify 参考图结构 + 高透明玻璃）。
private final class HeroCoverCell: UICollectionViewCell {
    static let reuseIdentifier = "HeroCoverCell"
    private let cover = ArtworkImageView()
    private let gradient = CAGradientLayer()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 20
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true
        contentView.layer.borderWidth = 0.5
        contentView.layer.borderColor = UIColor.white.withAlphaComponent(0.45).cgColor
        cover.shape = .rounded(20)
        cover.placeholderSymbolPointSize = 40
        cover.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cover)
        gradient.colors = [UIColor.clear.cgColor,
                           UIColor.black.withAlphaComponent(0.55).cgColor]
        gradient.startPoint = CGPoint(x: 0.5, y: 0.55)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
        contentView.layer.addSublayer(gradient)
        titleLabel.font = .systemFont(ofSize: 17, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 2
        subtitleLabel.font = .systemFont(ofSize: 12.5)
        subtitleLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        subtitleLabel.numberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail
        let stack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        stack.axis = .vertical
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            cover.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cover.topAnchor.constraint(equalTo: contentView.topAnchor),
            cover.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(cover model: PlatformCover) {
        cover.setURL(model.coverURL)
        titleLabel.text = model.title
        subtitleLabel.text = model.subtitle
        subtitleLabel.isHidden = (model.subtitle ?? "").isEmpty
        accessibilityLabel = model.title
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = contentView.bounds
        CATransaction.commit()
    }
}

/// 首页玻璃卡透明度：模糊层 alpha 跟随全局滑杆（此前首页卡不跟随、
/// 模糊全不透明，用户嫌不够透）。填充只留极淡白雾，可读性靠描边
/// 高光 + 文字阴影，不靠加厚底色。
@MainActor
private func followGlassTransparency(blur: UIVisualEffectView, into bag: inout CancellableBag) {
    SettingsManager.shared.$glassTransparency
        .sinkDistinctOnMain { [weak blur] t in blur?.alpha = CGFloat(1 - 0.92 * t) }
        .store(in: &bag)
}

@MainActor
private func addTextShadow(_ labels: [UILabel]) {
    for label in labels {
        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowOpacity = 0.18
        label.layer.shadowRadius = 3
        label.layer.shadowOffset = CGSize(width: 0, height: 1)
    }
}

/// 听歌模式入口胶囊：高透明玻璃（超薄模糊+白雾+高光描边），
/// 单色图标加文字，无彩色填充——克制高级，不抢封面货架。
private final class ModeTileCell: UICollectionViewCell {
    static let reuseIdentifier = "ModeTileCell"
    private let icon = UIImageView()
    private let label = UILabel()
    private var bag = CancellableBag()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 22
        contentView.layer.cornerCurve = .continuous
        contentView.clipsToBounds = true
        contentView.layer.borderWidth = 0.5
        contentView.layer.borderColor = UIColor.white.withAlphaComponent(0.60).cgColor
        contentView.backgroundColor = UIColor.white.withAlphaComponent(0.04)
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        blur.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(blur)
        NSLayoutConstraint.activate([
            blur.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            blur.topAnchor.constraint(equalTo: contentView.topAnchor),
            blur.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
        followGlassTransparency(blur: blur, into: &bag)
        icon.tintColor = .label
        icon.contentMode = .center
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .label
        label.lineBreakMode = .byTruncatingTail
        addTextShadow([label])
        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .horizontal
        stack.spacing = 7
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -12),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(mode: HomeViewController.Mode) {
        icon.image = UIImage(systemName: mode.symbol,
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        label.text = mode.title
        accessibilityLabel = mode.title
    }
}

/// 参考视频推荐货架歌曲行：封面 + 歌名 + 歌手 + 时长，当前播放歌名变红。
private final class HomeSongRowCell: UICollectionViewCell {
    static let reuseIdentifier = "HomeSongRowCell"
    private let cover = ArtworkImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let durationLabel = UILabel()
    private var songID: String?
    private var bag = CancellableBag()

    override init(frame: CGRect) {
        super.init(frame: frame)
        // 高透明液态玻璃卡：超薄模糊+白雾+高光描边，文字不再裸压背景。
        contentView.layer.cornerRadius = 18
        contentView.layer.cornerCurve = .continuous
        contentView.layer.borderWidth = 0.5
        contentView.layer.borderColor = UIColor.white.withAlphaComponent(0.60).cgColor
        contentView.backgroundColor = UIColor.white.withAlphaComponent(0.04)
        contentView.clipsToBounds = true
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        blur.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(blur)
        NSLayoutConstraint.activate([
            blur.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            blur.topAnchor.constraint(equalTo: contentView.topAnchor),
            blur.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
        followGlassTransparency(blur: blur, into: &bag)
        addTextShadow([titleLabel, artistLabel, durationLabel])
        cover.shape = .rounded(10)
        cover.placeholderSymbolPointSize = 14
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        artistLabel.font = .systemFont(ofSize: 12.5)
        artistLabel.textColor = .secondaryLabel
        artistLabel.lineBreakMode = .byTruncatingTail
        // 时长固定右侧对齐，等宽数字，不再飘忽与歌名重叠。
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        durationLabel.textColor = .secondaryLabel
        durationLabel.textAlignment = .right
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)
        let labels = UIStackView(arrangedSubviews: [titleLabel, artistLabel])
        labels.axis = .vertical
        labels.spacing = 2
        labels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [cover, labels, durationLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            cover.widthAnchor.constraint(equalToConstant: 44),
            cover.heightAnchor.constraint(equalToConstant: 44),
            durationLabel.widthAnchor.constraint(equalToConstant: 40),
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(song: PlatformSong) {
        songID = song.id
        cover.setURL(song.coverURL)
        titleLabel.text = song.title
        let isCurrent = PlayerService.shared.currentTrack?.id == song.trackID
        titleLabel.textColor = isCurrent ? .systemRed : .label
        artistLabel.text = song.artist
        durationLabel.text = song.durationSeconds > 0
            ? String(format: "%d:%02d", song.durationSeconds / 60, song.durationSeconds % 60) : ""
        accessibilityLabel = "\(song.title)，\(song.artist)"
    }
}
#endif
