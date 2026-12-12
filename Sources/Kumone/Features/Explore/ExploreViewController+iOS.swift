#if os(iOS)
// 探索 — the native iOS explore page: a sideways row of category chips over
// a grid of playlists (paged as it scrolls), or toplist cards for 排行榜.
// State lives in the shared `ExploreViewModel`.
import Combine
import UIKit

@MainActor
final class ExploreViewController: UIViewController, UICollectionViewDelegate {
    private enum Section: Hashable { case chips, grid }

    private enum Item: Hashable {
        case chip(String)
        case playlist(CoverCardModel)
        case toplist(ToplistItem)
        case platformCover(PlatformCover)
    }

    private let model = ExploreViewModel.shared
    private var bag = CancellableBag()
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!

    private var showsToplists: Bool { model.selectedCategory == "排行榜" }
    /// 探索跟随当前平台（点头像切账号整页换）：非网易云显示该平台
    /// 本平台推荐封面，不拿网易云分类冒充。
    private var currentPlatform: MusicPlatform { PlatformAccountStore.shared.currentPlatform }
    private var platformCovers: [PlatformCover] = []
    private var platformCoversPlatform: MusicPlatform?

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = String(localized: "探索")
        // 聚合搜索入口（视频布局：探索页顶部搜索）。当前接网易云搜索，
        // 多平台聚合筛选随平台适配层在后续版本接入。
        let search = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), primaryAction: UIAction { [weak self] _ in
            self?.navigationController?.pushDestination(.search(""))
        })
        search.accessibilityLabel = String(localized: "搜索歌曲、歌手、专辑、歌单")
        navigationItem.rightBarButtonItem = search
        navigationItem.largeTitleDisplayMode = .always
        installGlassBackdrop(inNavigationBar: true) // 与搜索按钮并排

        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.interSectionSpacing = 20
        let layout = UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            guard let self, let section = self.dataSource?.sectionIdentifier(for: index) else { return nil }
            switch section {
            case .chips:
                let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
                    widthDimension: .estimated(60), heightDimension: .fractionalHeight(1)))
                let height = ChipCell.size(for: "A").height
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: NSCollectionLayoutSize(
                    widthDimension: .estimated(60), heightDimension: .absolute(height)), subitems: [item])
                let chips = NSCollectionLayoutSection(group: group)
                chips.orthogonalScrollingBehavior = .continuous
                chips.interGroupSpacing = 10
                chips.contentInsets = NSDirectionalEdgeInsets(top: 8 + 2, leading: Theme.Layout.contentInset,
                                                              bottom: 2, trailing: Theme.Layout.contentInset)
                return chips
            case .grid:
                let grid: NSCollectionLayoutSection
                if self.showsToplists {
                    grid = BrowseLayout.grid(environment: environment, minColumn: 300, maxColumn: 420,
                                             regularSpacing: (20, 20), forceAdaptive: true) { _, _ in ToplistCardView.height }
                } else {
                    // 大图卡：封面即卡片，标题叠加底部渐隐（高度=列宽）。
                    grid = BrowseLayout.grid(environment: environment,
                                             compactSpacing: (14, 16), regularSpacing: (18, 20)) { column, compact in
                        compact ? column : Theme.Layout.cardSize
                    }
                }
                grid.boundarySupplementaryItems = [BrowseLayout.footer(height: 56)]
                return grid
            }
        }, configuration: configuration)

        collectionView = ShelfCollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.contentInset.bottom = 16
        collectionView.verticalScrollIndicatorInsets.bottom = collectionView.contentInset.bottom
        collectionView.register(ChipCell.self, forCellWithReuseIdentifier: ChipCell.reuseIdentifier)
        collectionView.register(CoverCardCell.self, forCellWithReuseIdentifier: CoverCardCell.reuseIdentifier)
        collectionView.register(ToplistCardCell.self, forCellWithReuseIdentifier: ToplistCardCell.reuseIdentifier)
        collectionView.register(LoadingFooterView.self, forSupplementaryViewOfKind: BrowseLayout.footerKind,
                                withReuseIdentifier: LoadingFooterView.reuseIdentifier)
        IOSPageMetrics.pinHorizontallyToSafeArea(collectionView, in: view)
        adoptContentScrollView(collectionView)

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
            [weak self] collectionView, indexPath, item in
            switch item {
            case .chip(let category):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChipCell.reuseIdentifier,
                                                              for: indexPath) as! ChipCell
                cell.configure(title: NSLocalizedString(category, comment: "Explore category"),
                               selected: self?.model.selectedCategory == category)
                return cell
            case .playlist(let card):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: CoverCardCell.reuseIdentifier,
                                                              for: indexPath) as! CoverCardCell
                let compact = BrowseLayout.isCompact(collectionView.traitCollection)
                cell.configure(with: card, cardWidth: compact ? nil : Theme.Layout.cardSize,
                               overlayTitle: true)
                return cell
            case .toplist(let toplist):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ToplistCardCell.reuseIdentifier,
                                                              for: indexPath) as! ToplistCardCell
                cell.card.configure(with: toplist)
                return cell
            case .platformCover(let cover):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: CoverCardCell.reuseIdentifier,
                                                              for: indexPath) as! CoverCardCell
                let compact = BrowseLayout.isCompact(collectionView.traitCollection)
                cell.configure(with: CoverCardModel(id: "explore-\(cover.id)", coverURL: cover.coverURL,
                                                    title: cover.title, subtitle: cover.subtitle),
                               cardWidth: compact ? nil : Theme.Layout.cardSize, overlayTitle: true)
                return cell
            }
        }
        dataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
            let footer = collectionView.dequeueReusableSupplementaryView(
                ofKind: kind, withReuseIdentifier: LoadingFooterView.reuseIdentifier, for: indexPath) as! LoadingFooterView
            footer.setLoading(self.map { $0.model.isLoading && !$0.showsToplists } ?? false)
            return footer
        }

        coalescedChanges(of: model) { [weak self] in self?.render() }.store(in: &bag)
        PlatformAccountStore.shared.objectWillChange
            .sinkOnMain { [weak self] _ in DispatchQueue.main.async { self?.platformChanged() } }
            .store(in: &bag)
        platformChanged()
        render()
        if model.playlists.isEmpty, model.toplists.isEmpty {
            Task { [weak self] in await self?.model.loadMore() }
        }
    }

    private func platformChanged() {
        let platform = currentPlatform
        navigationItem.title = platform == .netease
            ? String(localized: "探索") : "\(platform.displayName)·探索"
        guard platform != .netease, platformCoversPlatform != platform else { render(); return }
        platformCoversPlatform = platform
        platformCovers = []
        render()
        Task { [weak self] in
            let result = await PlatformHomeFetcher.fetch(platform)
            guard let self, self.currentPlatform == platform else { return }
            self.platformCovers = result.covers
            if result.covers.isEmpty {
                ToastCenter.shared.show(String(localized: "\(platform.displayName)推荐暂时取不到"))
            }
            self.render()
        }
    }

    private var lastCategory: String?

    private func render() {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections([.chips, .grid])
        if currentPlatform != .netease {
            snapshot.appendItems([Item.chip("\(currentPlatform.displayName)推荐")], toSection: .chips)
            snapshot.appendItems(platformCovers.map(Item.platformCover), toSection: .grid)
            dataSource.apply(snapshot, animatingDifferences: false)
            return
        }
        snapshot.appendItems(ExploreViewModel.categories.map(Item.chip), toSection: .chips)
        if showsToplists {
            snapshot.appendItems(model.toplists.map(Item.toplist), toSection: .grid)
        } else {
            snapshot.appendItems(model.playlists.map { .playlist(.playlist($0, idPrefix: "explore")) }, toSection: .grid)
        }
        if lastCategory != model.selectedCategory {
            lastCategory = model.selectedCategory
            // Selection restyles every chip and the grid may change shape.
            snapshot.reconfigureItems(ExploreViewModel.categories.map(Item.chip))
            dataSource.apply(snapshot, animatingDifferences: false)
            collectionView.collectionViewLayout.invalidateLayout()
        } else {
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        for case let footer as LoadingFooterView in collectionView.visibleSupplementaryViews(ofKind: BrowseLayout.footerKind) {
            footer.setLoading(model.isLoading && !showsToplists)
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        switch dataSource.itemIdentifier(for: indexPath) {
        case .chip(let category): model.select(category)
        case .playlist(let card): card.destination.map { AppRouter.shared.open($0) }
        case .toplist(let toplist): AppRouter.shared.open(.playlist(toplist.id))
        case .platformCover(let cover):
            Task {
                let songs = await PlatformHomeFetcher.songs(for: cover)
                if songs.isEmpty {
                    ToastCenter.shared.show(String(localized: "\(cover.platform.displayName)歌单歌曲暂时取不到"))
                } else {
                    PlatformTrackRegistry.register(songs)
                    PlayerService.shared.play(tracks: songs.map(\.asTrack), source: .none, startAt: songs[0].asTrack)
                }
            }
        case nil: break
        }
    }

    func collectionView(_ collectionView: UICollectionView, willDisplaySupplementaryView view: UICollectionReusableView,
                        forElementKind elementKind: String, at indexPath: IndexPath) {
        guard elementKind == BrowseLayout.footerKind, !showsToplists, model.hasMore, !model.isLoading,
              !model.playlists.isEmpty else { return }
        Task { [weak self] in await self?.model.loadMore() }
    }
}

/// A grid's footer: a small spinner while the next page loads.
final class LoadingFooterView: UICollectionReusableView {
    static let reuseIdentifier = "LoadingFooterView"
    private let spinner = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        spinner.hidesWhenStopped = true
        addSubview(spinner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setLoading(_ loading: Bool) {
        if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}
#endif
