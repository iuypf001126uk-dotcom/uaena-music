#if os(iOS)
import Combine
import UIKit

/// The iPhone 我的 tab: account header, downloads, the signed-in library
/// shortcuts and the user's playlists, as an inset-grouped collection list.
final class IOSLibraryViewController: UIViewController, UICollectionViewDelegate {
    private enum Section: Hashable {
        case account, downloads, music, created, subscribed
    }

    private enum Item: Hashable {
        case syncedLogins
        case profile
        case login
        case downloaded
        case liked(Int)
        case daily, recents, collections, cloud
        case podcasts
        case playlist(id: Int, section: Section)
        case platformNote(String)
    }

    private let account = AccountStore.shared
    private let sync = SyncService.shared
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private var playlists: [Int: PlaylistSummary] = [:]
    private var bag = CancellableBag()

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = String(localized: "我的")
        navigationItem.largeTitleDisplayMode = .always
        let settings = UIBarButtonItem(image: UIImage(systemName: "gearshape"), style: .plain,
                                       target: self, action: #selector(openSettings))
        settings.accessibilityLabel = String(localized: "设置")
        navigationItem.rightBarButtonItem = settings
        let coverFlow = UIBarButtonItem(image: UIImage(systemName: "rectangle.stack"),
                                        style: .plain, target: self, action: #selector(openCoverFlow))
        coverFlow.accessibilityLabel = String(localized: "封面流")
        navigationItem.leftBarButtonItem = coverFlow
        installGlassBackdrop(inNavigationBar: true) // 与齿轮并排

        var configuration = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        configuration.backgroundColor = .clear // 分组灰底盖住定制背景的根因
        configuration.headerMode = .supplementary
        configuration.showsSeparators = false // 行自带细亮边框
        let layout = UICollectionViewCompositionalLayout { [weak self] index, environment in
            var config = configuration
            let section = self?.dataSource?.sectionIdentifier(for: index)
            config.headerMode = (section == .music || section == .created || section == .subscribed)
                ? .supplementary : .none
            return NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
        }
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.delegate = self
        collectionView.backgroundColor = .clear
        // The last row keeps the breathing margin above the player chrome.
        collectionView.contentInset.bottom = 16
        collectionView.verticalScrollIndicatorInsets.bottom = collectionView.contentInset.bottom
        view.addSubview(collectionView)
        adoptContentScrollView(collectionView)

        configureDataSource()
        applySnapshot(animated: false)

        coalescedChanges(of: account, sync, PlatformAccountStore.shared) { [weak self] in self?.applySnapshot(animated: true) }
            .store(in: &bag)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        PlatformAccountStore.shared.refreshCurrentProfile()
        applySnapshot(animated: false)
        if let selected = collectionView.indexPathsForSelectedItems?.first {
            if let coordinator = transitionCoordinator {
                coordinator.animate { _ in
                    self.collectionView.deselectItem(at: selected, animated: true)
                } completion: { context in
                    if context.isCancelled {
                        self.collectionView.selectItem(at: selected, animated: false, scrollPosition: [])
                    }
                }
            } else {
                collectionView.deselectItem(at: selected, animated: animated)
            }
        }
    }

    // MARK: Data

    private var showsSyncedLogins: Bool {
        sync.enabled && sync.connected && account.isBootstrapped
            && account.authenticatedAccountID == nil && !sync.logins.isEmpty
    }

    private func applySnapshot(animated: Bool) {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections([.account])
        if showsSyncedLogins { snapshot.appendItems([.syncedLogins], toSection: .account) }
        // 头部跟随当前第一位启用账号的真实资料（切换后立即换头像昵称）；
        // 当前平台未登录显示未登录态，点头像可切换/登录。
        snapshot.appendItems([.profile], toSection: .account)

        snapshot.appendSections([.downloads])
        snapshot.appendItems([.downloaded, .podcasts], toSection: .downloads)

        var lookup: [Int: PlaylistSummary] = [:]
        if account.hasAuthCookie && PlatformAccountStore.shared.currentPlatform == .netease {
            snapshot.appendSections([.music])
            var music: [Item] = []
            if let liked = account.likedSongsPlaylist { music.append(.liked(liked.id)) }
            music += [.daily, .recents, .collections, .cloud]
            snapshot.appendItems(music, toSection: .music)

            let created = account.createdPlaylists
            if !created.isEmpty {
                snapshot.appendSections([.created])
                snapshot.appendItems(created.map { .playlist(id: $0.id, section: .created) }, toSection: .created)
            }
            let subscribed = account.subscribedPlaylists
            if !subscribed.isEmpty {
                snapshot.appendSections([.subscribed])
                snapshot.appendItems(subscribed.map { .playlist(id: $0.id, section: .subscribed) }, toSection: .subscribed)
            }
            for playlist in created + subscribed { lookup[playlist.id] = playlist }
        } else if PlatformAccountStore.shared.currentPlatform != .netease {
            // 非网易云诚实空状态：不拿网易云歌单冒充当前平台。
            let platform = PlatformAccountStore.shared.currentPlatform
            snapshot.appendSections([.music])
            snapshot.appendItems([.platformNote(String(localized: "\(platform.displayName)歌单接口接入中，推荐与探索已跟随该平台；点头像可切换账号"))], toSection: .music)
        }

        // Rows whose identity stayed but whose content may have changed.
        let previous = dataSource.snapshot()
        let changedPlaylists = lookup.filter { playlists[$0.key] != nil && playlists[$0.key] != $0.value }.keys
        playlists = lookup
        let reconfigure = snapshot.itemIdentifiers.filter { item in
            guard previous.indexOfItem(item) != nil else { return false }
            switch item {
            case .profile, .syncedLogins: return true
            case .playlist(let id, _): return changedPlaylists.contains(id)
            default: return false
            }
        }
        snapshot.reconfigureItems(reconfigure)
        dataSource.apply(snapshot, animatingDifferences: animated && view.window != nil)
    }

    private func configureDataSource() {
        let navigationRow = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { cell, _, item in
            var content = cell.defaultContentConfiguration()
            let (title, symbol) = Self.navigationRow(for: item)
            content.text = title
            content.image = UIImage(systemName: symbol)
            content.imageProperties.tintColor = NativeTheme.accent
            content.textProperties.font = .preferredFont(forTextStyle: .body)
            if case .liked = item { content.textProperties.color = NativeTheme.accent }
            cell.contentConfiguration = content
            GlassStyle.applyCardBackground(to: cell)
            cell.accessories = [.disclosureIndicator()]
        }
        let playlistRow = UICollectionView.CellRegistration<PlaylistRowCell, Item> { [weak self] cell, _, item in
            guard case .playlist(let id, _) = item, let playlist = self?.playlists[id] else { return }
            cell.show(playlist)
            GlassStyle.applyCardBackground(to: cell)
            cell.accessories = [.disclosureIndicator()]
        }
        let profileRow = UICollectionView.CellRegistration<ProfileRowCell, Item> { [weak self] cell, _, _ in
            cell.show(PlatformAccountStore.shared.headerProfile)
            cell.onAction = { [weak self] action in
                guard let self else { return }
                switch action {
                case .recents: navigationController?.pushDestination(.recents)
                case .downloads: navigationController?.pushDestination(.downloaded)
                case .collections: navigationController?.pushDestination(.collections)
                case .more:
                    navigationController?.pushViewController(PlatformAccountsViewController(), animated: true)
                case .avatar:
                    presentAccountSwitcher()
                }
            }
            GlassStyle.applyCardBackground(to: cell)
        }
        let loginRow = UICollectionView.CellRegistration<LoginRowCell, Item> { cell, _, _ in
            GlassStyle.applyCardBackground(to: cell)
        }
        let syncedLoginsRow = UICollectionView.CellRegistration<SyncedLoginsCell, Item> { cell, _, _ in
            GlassStyle.applyCardBackground(to: cell)
        }

        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, item in
            switch item {
            case .syncedLogins:
                return collectionView.dequeueConfiguredReusableCell(using: syncedLoginsRow, for: indexPath, item: item)
            case .profile:
                return collectionView.dequeueConfiguredReusableCell(using: profileRow, for: indexPath, item: item)
            case .login:
                return collectionView.dequeueConfiguredReusableCell(using: loginRow, for: indexPath, item: item)
            case .playlist:
                return collectionView.dequeueConfiguredReusableCell(using: playlistRow, for: indexPath, item: item)
            default:
                return collectionView.dequeueConfiguredReusableCell(using: navigationRow, for: indexPath, item: item)
            }
        }

        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] cell, _, indexPath in
            guard let self, let section = dataSource.sectionIdentifier(for: indexPath.section) else { return }
            var content = UIListContentConfiguration.groupedHeader()
            switch section {
            case .music: content.text = String(localized: "我的音乐")
            case .created: content.text = String(localized: "创建的歌单")
            case .subscribed: content.text = String(localized: "收藏的歌单")
            default: content.text = nil
            }
            cell.contentConfiguration = content
            cell.backgroundConfiguration = .clear()
            if section == .created {
                let button = UIButton(type: .system)
                button.setImage(UIImage(systemName: "plus",
                                        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)),
                                for: .normal)
                button.tintColor = NativeTheme.accent
                button.accessibilityLabel = String(localized: "新建歌单")
                button.addAction(UIAction { [weak self] _ in self?.promptNewPlaylist() }, for: .touchUpInside)
                button.frame = CGRect(x: 0, y: 0, width: 32, height: 28)
                cell.accessories = [.customView(configuration: .init(customView: button, placement: .trailing()))]
            } else {
                cell.accessories = []
            }
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
        }
    }

    private static func navigationRow(for item: Item) -> (String, String) {
        switch item {
        case .downloaded: return (String(localized: "已下载"), "arrow.down.circle.fill")
        case .liked: return (String(localized: "我喜欢的音乐"), "heart.fill")
        case .daily: return (String(localized: "每日推荐"), "calendar")
        case .recents: return (String(localized: "最近播放"), "clock.fill")
        case .collections: return (String(localized: "我的收藏"), "star.fill")
        case .podcasts: return (String(localized: "播客"), "mic.fill")
        case .cloud: return (String(localized: "音乐云盘"), "icloud.fill")
        case .platformNote(let text): return (text, "info.circle")
        default: return ("", "circle")
        }
    }

    @objc private func openCoverFlow() {
        let all = account.createdPlaylists + account.subscribedPlaylists
        guard !all.isEmpty else {
            ToastCenter.shared.show(String(localized: "暂无歌单封面，登录网易云后显示你的歌单"))
            return
        }
        let items = all.map { playlist in
            CoverFlowItem(title: playlist.name,
                          subtitle: playlist.trackCount > 0 ? "\(playlist.trackCount) 首" : nil,
                          coverURL: playlist.coverURL.flatMap(URL.init(string:))) { [weak self] in
                self?.navigationController?.pushDestination(.playlist(playlist.id))
            }
        }
        navigationController?.pushViewController(CoverFlowViewController(items: items), animated: true)
    }

    // MARK: Actions

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        dataSource.itemIdentifier(for: indexPath).map {
            if case .platformNote = $0 { return false }
            return $0 != .profile && $0 != .syncedLogins
        } ?? false
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        let destination: Destination?
        switch item {
        case .login:
            collectionView.deselectItem(at: indexPath, animated: true)
            let login = PlatformLoginViewController(platform: .netease)
            let nav = UINavigationController(rootViewController: login)
            nav.modalPresentationStyle = .pageSheet
            present(nav, animated: true)
            return
        case .downloaded: destination = .downloaded
        case .liked(let id): destination = .playlist(id)
        case .daily: destination = .daily
        case .recents: destination = .recents
        case .collections: destination = .collections
        case .podcasts: destination = .podcasts
        case .cloud: destination = .cloud
        case .playlist(let id, _): destination = .playlist(id)
        case .profile, .syncedLogins, .platformNote: destination = nil
        }
        guard let destination else { return }
        if let navigationController {
            navigationController.pushDestination(destination)
        } else {
            AppRouter.shared.open(destination)
        }
    }

    /// 点头像直接切换账号（2026-12-12 用户要求）：最高层玻璃卡片
    /// 列六平台，点选已登录平台即移到第一位启用、推荐跟随；
    /// 未登录点选进登录；账号管理入口在卡片底部。
    private func presentAccountSwitcher() {
        let switcher = AccountSwitcherViewController()
        switcher.onSelect = { [weak self] platform in
            guard let self else { return }
            let store = PlatformAccountStore.shared
            if store.isLoggedIn(platform) {
                store.moveToFront(platform)
                ToastCenter.shared.show(String(localized: "已切换到\(platform.displayName)，推荐跟随该账号"))
            } else if platform == .netease {
                AppRouter.shared.openLogin()
            } else {
                let login = PlatformLoginViewController(platform: platform)
                let nav = UINavigationController(rootViewController: login)
                nav.modalPresentationStyle = .pageSheet
                present(nav, animated: true)
            }
        }
        switcher.onManage = { [weak self] in
            self?.navigationController?.pushViewController(PlatformAccountsViewController(), animated: true)
        }
        switcher.modalPresentationStyle = .overFullScreen
        switcher.modalTransitionStyle = .crossDissolve
        present(switcher, animated: true)
    }

    @objc private func openSettings() {
        AppRouter.shared.presentSettings()
    }

    private func promptNewPlaylist() {
        let alert = UIAlertController(title: String(localized: "新建歌单"), message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = String(localized: "歌单名称") }
        alert.addAction(UIAlertAction(title: String(localized: "创建"), style: .default) { [weak alert, weak self] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !name.isEmpty, let self else { return }
            Task {
                do {
                    try await MusicAPI.createPlaylist(name: name, isPrivate: false)
                    await self.account.refreshLibrary()
                    ToastCenter.shared.show(String(localized: "歌单已创建"))
                } catch {
                    ToastCenter.shared.show(error.localizedDescription)
                }
            }
        })
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        present(alert, animated: true)
    }
}

// MARK: - Cells

/// Playlist row: 32pt rounded cover, 14pt name, track count caption.
private final class PlaylistRowCell: UICollectionViewListCell {
    private let cover = ArtworkImageView()
    private let nameLabel = UILabel()
    private let countLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        cover.shape = .rounded(10)
        cover.placeholderSymbolPointSize = 12
        cover.animatesReveal = false
        nameLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 14))
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = .label
        countLabel.font = .preferredFont(forTextStyle: .caption1)
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = .secondaryLabel
        let labels = UIStackView(arrangedSubviews: [nameLabel, countLabel])
        labels.axis = .vertical
        labels.spacing = 1
        let row = UIStackView(arrangedSubviews: [cover, labels])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            cover.widthAnchor.constraint(equalToConstant: 56),
            cover.heightAnchor.constraint(equalToConstant: 56),
            row.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
        ])
        separatorLayoutGuide.leadingAnchor.constraint(equalTo: labels.leadingAnchor).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ playlist: PlaylistSummary) {
        nameLabel.text = playlist.name
        countLabel.text = String(localized: "\(playlist.trackCount) 首")
        cover.setURL(playlist.coverURL?.resizedImageURL(80))
        accessibilityLabel = "\(playlist.name)，\(countLabel.text ?? "")"
    }
}

/// Signed-in header: 52pt avatar, nickname (+ VIP), signature.
private final class ProfileRowCell: UICollectionViewListCell {
    enum Action { case recents, downloads, collections, more, avatar }
    var onAction: ((Action) -> Void)?
    private let avatar = ArtworkImageView()
    private let platformLabel = UILabel()
    private let nameLabel = UILabel()
    private let vipBadge = VIPBadgeView()
    private let signatureLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        avatar.shape = .circle
        nameLabel.font = .preferredFont(forTextStyle: .headline)
        nameLabel.adjustsFontForContentSizeCategory = true
        signatureLabel.font = .preferredFont(forTextStyle: .caption1)
        signatureLabel.adjustsFontForContentSizeCategory = true
        signatureLabel.textColor = .secondaryLabel
        platformLabel.font = .systemFont(ofSize: 12, weight: .medium)
        platformLabel.textColor = .secondaryLabel
        let nameRow = UIStackView(arrangedSubviews: [nameLabel, vipBadge])
        nameRow.spacing = 6
        nameRow.alignment = .center
        let labels = UIStackView(arrangedSubviews: [platformLabel, nameRow, signatureLabel])
        labels.axis = .vertical
        labels.alignment = .leading
        labels.spacing = 3
        // 参考视频右侧四圆形钮：最近播放时钟、下载、收藏星标、…。
        func circle(_ symbol: String, _ label: String, _ action: Action) -> CircleIconButton {
            let button = CircleIconButton(symbol: symbol, pointSize: 16, tint: .label, side: 42)
            button.accessibilityLabel = label
            button.addAction(UIAction { [weak self] _ in self?.onAction?(action) }, for: .touchUpInside)
            return button
        }
        let buttons = UIStackView(arrangedSubviews: [
            circle("clock", String(localized: "最近播放"), .recents),
            circle("arrow.down", String(localized: "已下载"), .downloads),
            circle("star", String(localized: "我的收藏"), .collections),
            circle("ellipsis", String(localized: "账号管理"), .more),
        ])
        buttons.spacing = 10
        buttons.alignment = .center
        let top = UIStackView(arrangedSubviews: [avatar, labels])
        top.spacing = 14
        top.alignment = .center
        // 点头像/昵称区直接弹账号切换（不用点进账号管理）。
        top.isUserInteractionEnabled = true
        top.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(avatarTapped)))
        avatar.accessibilityLabel = String(localized: "切换账号")
        avatar.accessibilityTraits = .button
        let row = UIStackView(arrangedSubviews: [top, buttons])
        row.axis = .vertical
        row.alignment = .leading
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 72),
            avatar.heightAnchor.constraint(equalToConstant: 72),
            row.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: contentView.layoutMarginsGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor, constant: -8),
        ])
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func avatarTapped() { onAction?(.avatar) }

    func show(_ profile: PlatformHeaderProfile) {
        platformLabel.text = profile.platform.displayName
        nameLabel.text = profile.isLoggedIn
            ? (profile.nickname ?? String(localized: "\(profile.platform.displayName)用户"))
            : String(localized: "未登录")
        nameLabel.font = .systemFont(ofSize: 20, weight: .bold)
        vipBadge.isHidden = !profile.isVIP
        let signature = profile.isLoggedIn ? (profile.signature ?? "") : String(localized: "点按头像切换或登录账号")
        signatureLabel.text = signature
        signatureLabel.isHidden = signature.isEmpty
        avatar.setURL(profile.avatarURL)
        accessibilityLabel = [profile.platform.displayName, nameLabel.text,
                              vipBadge.isHidden ? nil : "VIP", signature.isEmpty ? nil : signature]
            .compactMap { $0 }.joined(separator: "，")
    }
}

/// Signed-out header: accent badge icon, 登录账号 and its explanation.
private final class LoginRowCell: UICollectionViewListCell {
    override init(frame: CGRect) {
        super.init(frame: frame)
        let icon = UIImageView(image: UIImage(systemName: "person.crop.circle.badge.plus",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: 32)))
        icon.tintColor = NativeTheme.accent
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let title = UILabel()
        title.text = String(localized: "登录账号")
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        let subtitle = UILabel()
        subtitle.text = String(localized: "同步我喜欢的音乐、歌单与每日推荐")
        subtitle.font = .preferredFont(forTextStyle: .caption1)
        subtitle.adjustsFontForContentSizeCategory = true
        subtitle.textColor = .secondaryLabel
        subtitle.numberOfLines = 0
        let labels = UIStackView(arrangedSubviews: [title, subtitle])
        labels.axis = .vertical
        labels.spacing = 2
        let row = UIStackView(arrangedSubviews: [icon, labels])
        row.spacing = 12
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: contentView.layoutMarginsGuide.trailingAnchor),
            row.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor, constant: -6),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "\(title.text ?? "")，\(subtitle.text ?? "")"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// The small outlined accent "VIP" tag (SwiftUI `VIPBadge`).
final class VIPBadgeView: UIView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.text = "VIP"
        label.font = .systemFont(ofSize: 8.5, weight: .bold)
        label.textColor = NativeTheme.accent
        addPinnedSubview(label, insets: UIEdgeInsets(top: 1, left: 4, bottom: 1, right: 4))
        layer.cornerRadius = 3
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = NativeTheme.accent.withAlphaComponent(0.8).cgColor
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
/// The synced-login offers (「以…登录」) as a list row.
private final class SyncedLoginsCell: UICollectionViewListCell {
    private let buttons = SyncedLoginButtonsView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addPinnedSubview(buttons, to: contentView.layoutMarginsGuide)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// 头像账号切换弹窗：最高层高透明玻璃卡片，六平台账号列表，
/// 当前第一位启用账号打勾，点选即切换并关闭。
private final class AccountSwitcherViewController: UIViewController {
    var onSelect: ((MusicPlatform) -> Void)?
    var onManage: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        let catcher = UIControl()
        catcher.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        view.addPinnedSubview(catcher)

        let store = PlatformAccountStore.shared
        let current = store.enabledInOrder.first
        let card = GlassSurfaceView(shape: .rounded(28),
                                    material: .glass(interactive: true, fallback: .systemUltraThinMaterial))
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        let title = UILabel()
        title.text = String(localized: "切换账号")
        title.font = .systemFont(ofSize: 18, weight: .bold)
        let subtitle = UILabel()
        subtitle.text = String(localized: "点选即切换，推荐跟随该账号")
        subtitle.font = .preferredFont(forTextStyle: .caption1)
        subtitle.textColor = .secondaryLabel

        let stack = UIStackView(arrangedSubviews: [title, subtitle])
        stack.axis = .vertical
        stack.spacing = 4
        for platform in store.order {
            let row = UIButton(type: .custom)
            var config = UIButton.Configuration.plain()
            config.title = platform.displayName
            config.subtitle = store.loginStateText(for: platform)
                + (platform == current ? String(localized: " · 当前") : "")
            config.image = UIImage(systemName: platform == current ? "checkmark.circle.fill" : "circle")
            config.imagePlacement = .trailing
            config.titleAlignment = .leading
            config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
            row.configuration = config
            row.tintColor = platform == current ? NativeTheme.accent : .secondaryLabel
            row.backgroundColor = UIColor.white.withAlphaComponent(0.14)
            row.layer.cornerRadius = 16
            row.layer.cornerCurve = .continuous
            row.contentHorizontalAlignment = .leading
            row.accessibilityLabel = "\(platform.displayName)，\(store.loginStateText(for: platform))"
            row.addAction(UIAction { [weak self] _ in
                self?.dismiss(animated: true) { self?.onSelect?(platform) }
            }, for: .touchUpInside)
            stack.addArrangedSubview(row)
        }
        let manage = UIButton(type: .system)
        manage.setTitle(String(localized: "账号管理（登录/移除/排序）"), for: .normal)
        manage.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        manage.addAction(UIAction { [weak self] _ in
            self?.dismiss(animated: true) { self?.onManage?() }
        }, for: .touchUpInside)
        // 透明度调节（2026-12-12 用户要求，与背景定制同款滑杆，
        // 不加图片上传）：绑定全局玻璃透明度，实时生效并持久化，
        // 同类玻璃弹窗一并跟随。弹窗太透看不清时往左拉变实。
        let opacityRow = UIStackView()
        opacityRow.axis = .horizontal
        opacityRow.spacing = 10
        opacityRow.alignment = .center
        let opacityLabel = UILabel()
        opacityLabel.text = String(localized: "透明度")
        opacityLabel.font = .systemFont(ofSize: 14, weight: .medium)
        opacityLabel.setContentHuggingPriority(.required, for: .horizontal)
        let opacityValue = UILabel()
        opacityValue.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        opacityValue.textColor = .secondaryLabel
        opacityValue.setContentHuggingPriority(.required, for: .horizontal)
        let opacitySlider = UISlider()
        opacitySlider.minimumValue = 0
        opacitySlider.maximumValue = 1
        opacitySlider.value = Float(SettingsManager.shared.glassTransparency)
        opacityValue.text = "\(Int((SettingsManager.shared.glassTransparency * 100).rounded()))%"
        opacitySlider.addAction(UIAction { _ in
            let value = (Double(opacitySlider.value) * 20).rounded() / 20
            SettingsManager.shared.glassTransparency = value
            opacityValue.text = "\(Int((value * 100).rounded()))%"
        }, for: .valueChanged)
        opacityRow.addArrangedSubview(opacityLabel)
        opacityRow.addArrangedSubview(opacitySlider)
        opacityRow.addArrangedSubview(opacityValue)
        stack.addArrangedSubview(opacityRow)
        stack.addArrangedSubview(manage)
        stack.setCustomSpacing(14, after: subtitle)
        stack.setCustomSpacing(16, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])

        card.contentView.addPinnedSubview(stack, insets: UIEdgeInsets(top: 20, left: 20, bottom: 16, right: 20))
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }
}
#endif
