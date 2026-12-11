#if os(iOS)
import Combine
import ObjectiveC
import UIKit

/// iPhone tabs.
enum IOSTab: String, Hashable, CaseIterable {
    case home, explore, xiangsheng, fm, search, library

    var title: String {
        switch self {
        case .home: return String(localized: "推荐")
        case .explore: return String(localized: "探索")
        case .xiangsheng: return String(localized: "相声")
        case .fm: return String(localized: "漫游")
        case .search: return String(localized: "搜索")
        case .library: return String(localized: "我的")
        }
    }

    /// Symbol on the iOS 26 system tab bar.
    var systemImage: String {
        switch self {
        case .home: return "house"
        case .explore: return "safari"
        case .xiangsheng: return "waveform.and.mic"
        case .fm: return "wave.3.right.circle"
        case .search: return "magnifyingglass"
        case .library: return "person.crop.circle"
        }
    }

    /// Symbol on the pre-26 floating glass bar (drawn filled when possible).
    var legacyIcon: String {
        self == .fm ? "dot.radiowaves.left.and.right" : systemImage
    }
}

extension UIViewController {
    private static var destinationKey: UInt8 = 0

    private final class DestinationBox {
        let destination: Destination
        init(_ destination: Destination) { self.destination = destination }
    }

    /// The navigation destination this controller shows, when pushed by the shell.
    var shownDestination: Destination? {
        get { (objc_getAssociatedObject(self, &Self.destinationKey) as? DestinationBox)?.destination }
        set { objc_setAssociatedObject(self, &Self.destinationKey, newValue.map(DestinationBox.init),
                                       .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}

extension UINavigationController {
    /// Pushes the destination's page unless it is already on top.
    func pushDestination(_ destination: Destination, animated: Bool = true) {
        guard topViewController?.shownDestination != destination else { return }
        let controller = DestinationControllers.make(destination)
        controller.shownDestination = destination
        pushViewController(controller, animated: animated)
    }

    /// A navigation controller for a shell column, large titles on like
    /// SwiftUI's `NavigationStack` root.
    static func shellStack(root: UIViewController) -> UINavigationController {
        let navigation = UINavigationController(rootViewController: root)
        navigation.navigationBar.prefersLargeTitles = true
        navigation.view.backgroundColor = .clear
        // High-transparency clear glass navigation bar: no dark wash, no
        // separator; the lilac backdrop and content show through.
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        // 滚动后给导航栏一层高透明玻璃模糊：标题不再与滚到其下的
        // 列表文字叠字（2026-12-12 录屏），背景图仍透出。
        // 上下边缘模糊过重（2026-12-12 录屏）：去掉导航栏模糊层，
        // 只留极淡底色，背景图与列表文字都清晰。
        appearance.backgroundEffect = nil
        appearance.backgroundColor = UIColor.white.withAlphaComponent(0.04)
        appearance.shadowColor = .clear
        navigation.navigationBar.standardAppearance = appearance
        navigation.navigationBar.compactAppearance = appearance
        // At the scroll edge the bar is fully transparent glass.
        let edge = UINavigationBarAppearance()
        edge.configureWithTransparentBackground()
        edge.backgroundEffect = nil
        edge.backgroundColor = .clear
        edge.shadowColor = .clear
        navigation.navigationBar.scrollEdgeAppearance = edge
        navigation.navigationBar.compactScrollEdgeAppearance = edge
        return navigation
    }
}

/// The iPhone shell: a `UITabBarController` with one navigation stack per tab.
/// iOS 26+ shows the system Liquid Glass tab bar (minimizing on scroll) with
/// the mini player as its bottom accessory; earlier systems hide the system
/// bar and float the custom glass tab bar and mini player over the content,
/// insetting the pages' safe area to clear them.
final class IOSPhoneShellController: UIViewController, UITabBarControllerDelegate, UINavigationControllerDelegate {
    let tabController = UITabBarController()
    private var stacks: [IOSTab: UINavigationController] = [:]
    private let player = PlayerService.shared
    private var bag = CancellableBag()
    private let ambientView = AmbientTintView()

    private let settings = SettingsManager.shared
    /// The tabs on screen (#110: 精选, 漫游 and 搜索 can be turned off).
    private var visibleTabs: [IOSTab] = []
    /// One `UITab` per tab, kept so a rebuilt tab list reuses them (iOS 26).
    private var systemTabs: [IOSTab: AnyObject] = [:]
    private lazy var searchBarButton: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), primaryAction: UIAction { [weak self] _ in
            self?.stacks[.home]?.pushDestination(.search(""))
        })
        item.accessibilityLabel = IOSTab.search.title
        item.accessibilityIdentifier = "home-search-button"
        return item
    }()

    // iOS < 26 chrome
    private var glassBar: GlassTabBarView?
    /// 全屏背板：key 跟随当前页，底部悬浮区透出的背景与页面同图
    /// 同裁切（此前壳层固定 global、页面逐页定制，底部与页面不是
    /// 同一张图，2026-12-12 录屏）。
    private weak var shellBackdrop: GlassBackdropView?
    private var lastChromeTransitionAt: Date = .distantPast
    private var chromeStack: UIStackView?
    /// 内容区底边约束：页面区域物理上结束在悬浮条上方，滚动内容
    /// 永远钻不到迷你条/底栏下面（只靠 contentInset 只能救滚到底，
    /// 中途标题仍被压住，2026-12-12 截图反复投诉）。
    private var tabBottomConstraint: NSLayoutConstraint?
    private var legacyMiniPlayer: IOSMiniPlayerView?
    private var legacyMiniContainer: UIView?

    // iOS 26 accessory
    private var accessoryMiniPlayer: IOSMiniPlayerView?

    // 底栏收缩（滚动联动）：KVO 监听当前页主 scrollView 的 contentOffset。
    private var isChromeCollapsed = false
    private var scrollObservation: NSKeyValueObservation?
    private weak var observedScrollView: UIScrollView?
    private var lastScrollOffsetY: CGFloat = 0
    private var accumulatedDown: CGFloat = 0
    private var accumulatedUp: CGFloat = 0
    private var expandWorkItem: DispatchWorkItem?
    /// 形变动画进行中不接受反向触发（上下滑反复触发会叠字叠影，
    /// 2026-12-11 录屏反馈）：动画结束后再执行最后一次待办状态。
    private var chromeTransitioning = false
    private var pendingChromeCollapsed: Bool?

    var selectedNavigationController: UINavigationController? {
        tabController.selectedViewController as? UINavigationController
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        for tab in IOSTab.allCases {
            let root = Self.rootController(for: tab)
            root.navigationItem.title = tab.title
            let stack = UINavigationController.shellStack(root: root)
            stack.tabBarItem = UITabBarItem(title: tab.title, image: UIImage(systemName: tab.systemImage), tag: 0)
            // 推/退页后重绑当前页主 scrollView 并展开底栏。
            stack.delegate = self
            stacks[tab] = stack
        }

        tabController.delegate = self
        visibleTabs = Self.tabs(explore: settings.showExploreTab, fm: settings.showFMTab, search: settings.showSearchTab)
        // Always the custom high-transparency clear-glass chrome, iOS 26
        // included: the system tab bar / accessory use the darker regular
        // glass and cannot host the ripple/particle effects.
        configureLegacyTabs()
        // Clear lilac backdrop behind the pages so the transparent glass
        // has something bright to refract (never a dark atmosphere).
        let shellBackdrop = GlassBackdropView()
        self.shellBackdrop = shellBackdrop
        view.addPinnedSubview(shellBackdrop)
        // 内容区裁到悬浮条上方：底边由 updateLegacySafeArea 按
        // 迷你条是否出现调整；背景背板仍全屏，玻璃条下透出背景。
        addChild(tabController)
        tabController.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tabController.view)
        let bottom = tabController.view.bottomAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -88)
        tabBottomConstraint = bottom
        NSLayoutConstraint.activate([
            tabController.view.topAnchor.constraint(equalTo: view.topAnchor),
            tabController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottom,
        ])
        tabController.didMove(toParent: self)
        installLegacyChrome()
        updateSearchButton()
        Publishers.CombineLatest3(settings.$showExploreTab, settings.$showFMTab, settings.$showSearchTab)
            .dropFirst()
            .map { Self.tabs(explore: $0, fm: $1, search: $2) }
            .sinkDistinctOnMain { [weak self] tabs in self?.applyTabs(tabs) }
            .store(in: &bag)
        // Laid over everything, chrome included, like the SwiftUI overlay.
        view.addPinnedSubview(ambientView)

        player.$currentTrack
            .map { $0 != nil }
            .sinkDistinctOnMain { [weak self] hasTrack in
                // `@Published` fires in willSet: build the player once the
                // track is stored, so it reads the new one.
                DispatchQueue.main.async { self?.updateMiniPlayer(hasTrack: hasTrack) }
            }
            .store(in: &bag)
        // 收缩态胶囊内的封面/歌名/播放键与播放器同步。
        Publishers.CombineLatest(player.$currentTrack, player.$isPlaying)
            .sinkOnMain { [weak self] pair in
                let (track, playing) = pair
                self?.glassBar?.updateCollapsedMini(
                    title: Self.collapsedTitle(for: track), isPlaying: playing, hasTrack: track != nil,
                    artworkURL: track?.album.picUrl?.resizedImageURL(128))
            }
            .store(in: &bag)
        // 底栏开关组：收缩行为关闭立即展开，跑马灯开关同步到胶囊。
        settings.$bottomBarCollapseEnabled
            .sinkOnMain { [weak self] enabled in
                if !enabled { self?.setChromeCollapsed(false, animated: true) }
            }
            .store(in: &bag)
        settings.$bottomBarMarqueeEnabled
            .sinkOnMain { [weak self] enabled in self?.glassBar?.setMarqueeEnabled(enabled) }
            .store(in: &bag)
        DispatchQueue.main.async { [weak self] in self?.bindScrollObservation() }
        #if DEBUG
        DispatchQueue.main.async { [weak self] in self?.debugStart() }
        #endif
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        bindScrollObservation()
    }

    #if DEBUG
    /// `KUMONE_DEBUG_START=<tab>` or `<tab>/<destination>` (e.g.
    /// `home/artist:6452`, `explore`, `library/collections`) opens a page at
    /// launch, for screenshots without UI automation.
    private func debugStart() {
        guard let start = ProcessInfo.processInfo.environment["KUMONE_DEBUG_START"] else { return }
        let parts = start.split(separator: "/").map(String.init)
        guard let tab = IOSTab(rawValue: parts[0]) else { return }
        select(tab)
        guard parts.count > 1 else { return }
        let target = parts[1].split(separator: ":").map(String.init)
        let id = target.count > 1 ? Int(target[1]) : nil
        let destination: Destination?
        switch target[0] {
        case "artist": destination = id.map { .artist($0) }
        case "artistsongs": destination = id.map { .artistSongs(id: $0, name: "") }
        case "playlist": destination = id.map { .playlist($0) }
        case "album": destination = id.map { .album($0) }
        case "toplists": destination = .toplists
        case "collections": destination = .collections
        case "podcasts": destination = .podcasts
        case "radio": destination = id.map { .radio($0) }
        case "search": destination = target.count > 1 ? .search(target[1]) : nil
        default: destination = nil
        }
        if let destination { stacks[tab]?.pushDestination(destination, animated: false) }
    }
    #endif

    private static func rootController(for tab: IOSTab) -> UIViewController {
        switch tab {
        case .home: return HomeViewController()
        case .explore: return ExploreViewController()
        case .xiangsheng: return XimalayaCrosstalkViewController()
        case .fm: return FMViewController()
        case .search: return SearchViewController(query: "")
        case .library: return IOSLibraryViewController()
        }
    }

    // MARK: Navigation

    func open(_ destination: Destination) {
        selectedNavigationController?.pushDestination(destination)
    }

    // MARK: Tab customization (#110)

    /// Uaena Music信息架构：固定四标签
    /// 推荐 / 探索 / 相声 / 我的 + 悬浮播放条。漫游与搜索不再占标签位：
    /// 搜索入口在推荐与探索页的导航栏，漫游从推荐页卡片进入。
    /// 旧的标签开关设置保留但不再影响标签栏。
    private static func tabs(explore: Bool, fm: Bool, search: Bool) -> [IOSTab] {
        [.home, .explore, .xiangsheng, .library]
    }

    /// The tab whose stack is selected now.
    private var selectedTab: IOSTab? {
        guard let selected = tabController.selectedViewController else { return nil }
        return stacks.first { $0.value === selected }?.key
    }

    /// Rebuilds the tab list live. The per-tab navigation stacks are kept,
    /// so a tab that stays keeps its pushed pages; a tab that goes away
    /// hands the selection to 推荐.
    private func applyTabs(_ tabs: [IOSTab]) {
        guard tabs != visibleTabs else { return }
        let previous = selectedTab ?? .home
        visibleTabs = tabs
        let selection = tabs.contains(previous) ? previous : .home
        tabController.setViewControllers(tabs.map { stacks[$0]! }, animated: false)
        tabController.selectedViewController = stacks[selection]
        rebuildGlassBar(selection: selection)
        updateSearchButton()
    }

    /// Without a search tab, search lives behind a magnifying glass in
    /// 推荐's navigation bar.
    private func updateSearchButton() {
        guard let home = stacks[.home]?.viewControllers.first else { return }
        var items = home.navigationItem.rightBarButtonItems ?? []
        items.removeAll { $0 === searchBarButton }
        if !visibleTabs.contains(.search) { items.insert(searchBarButton, at: 0) }
        home.navigationItem.rightBarButtonItems = items.isEmpty ? nil : items
    }

    // MARK: iOS 26 system tab bar

    @available(iOS 26.0, *)
    private func systemTabList() -> [UITab] {
        // The system search tab sits apart at the trailing end.
        let ordered = visibleTabs.filter { $0 != .search } + (visibleTabs.contains(.search) ? [.search] : [])
        return ordered.map { tab in
            if let existing = systemTabs[tab] as? UITab { return existing }
            let stack = stacks[tab]!
            let made: UITab
            if tab == .search {
                let search = UISearchTab { _ in stack }
                search.title = IOSTab.search.title
                made = search
            } else {
                made = UITab(title: tab.title, image: UIImage(systemName: tab.systemImage),
                             identifier: tab.rawValue) { _ in stack }
            }
            systemTabs[tab] = made
            return made
        }
    }

    @available(iOS 26.0, *)
    private func configureSystemTabs() {
        tabController.tabs = systemTabList()
        tabController.tabBarMinimizeBehavior = .onScrollDown
    }

    private var hasMiniPlayer = false

    private func updateMiniPlayer(hasTrack: Bool) {
        guard hasTrack != hasMiniPlayer else { return }
        hasMiniPlayer = hasTrack
        setLegacyMiniPlayerVisible(hasTrack, animated: view.window != nil)
    }

    // MARK: Pre-26 floating chrome

    private func configureLegacyTabs() {
        // Same order as the glass bar.
        tabController.viewControllers = visibleTabs.map { stacks[$0]! }
        if #available(iOS 18.0, *) {
            tabController.isTabBarHidden = true
        } else {
            tabController.tabBar.isHidden = true
        }
    }

    private func makeGlassBar(selection: IOSTab) -> GlassTabBarView {
        let items: [GlassTabBarView.Item] = visibleTabs.map {
            .init(tab: $0, title: $0.title, icon: $0.legacyIcon)
        }
        let bar = GlassTabBarView(items: items, selection: selection)
        bar.onSelect = { [weak self] tab in self?.select(tab) }
        bar.onReselect = { [weak self] tab in self?.stacks[tab]?.popToRootViewController(animated: true) }
        // 收缩态：搜索圆钮走现有搜索入口（当前栈推入搜索页），
        // 播放键独立切换，点封面/歌名进播放页。
        bar.onSearch = { [weak self] in
            guard let self else { return }
            self.setChromeCollapsed(false, animated: true)
            self.selectedNavigationController?.pushDestination(.search(""))
        }
        bar.onTogglePlay = { [weak self] in self?.player.togglePlayPause() }
        bar.onHome = { [weak self] in
            guard let self else { return }
            self.setChromeCollapsed(false, animated: true)
            self.select(.home)
            self.stacks[.home]?.popToRootViewController(animated: true)
        }
        bar.onNextTrack = { [weak self] in self?.player.next() }
        bar.onPreviousTrack = { [weak self] in self?.player.previous() }
        bar.setMarqueeEnabled(settings.bottomBarMarqueeEnabled)
        bar.onOpenPlayer = { [weak self] in
            guard let self, self.player.hasCurrentTrack else { return }
            self.player.showNowPlaying = true
        }
        bar.updateCollapsedMini(title: Self.collapsedTitle(for: player.currentTrack), isPlaying: player.isPlaying,
                                hasTrack: player.hasCurrentTrack,
                                artworkURL: player.currentTrack?.album.picUrl?.resizedImageURL(128))
        if isChromeCollapsed {
            bar.prepareCollapsed(true)
            bar.applyCollapsed(true)
            bar.completeCollapsed(true)
        }
        return bar
    }

    /// The glass bar's items are fixed at creation: swap in a new bar.
    private func rebuildGlassBar(selection: IOSTab) {
        guard let chromeStack, let old = glassBar else { return }
        let bar = makeGlassBar(selection: selection)
        let index = chromeStack.arrangedSubviews.firstIndex(of: old) ?? chromeStack.arrangedSubviews.count
        old.removeFromSuperview()
        chromeStack.insertArrangedSubview(bar, at: index)
        glassBar = bar
    }

    private func installLegacyChrome() {
        let bar = makeGlassBar(selection: .home)
        glassBar = bar

        let mini = IOSMiniPlayerView(presentation: .legacyOverlay)
        legacyMiniPlayer = mini
        let miniContainer = UIView()
        miniContainer.addPinnedSubview(mini, insets: UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12))
        mini.heightAnchor.constraint(equalToConstant: Theme.Layout.FloatingChrome.miniPlayerHeight).isActive = true
        miniContainer.isHidden = true
        miniContainer.alpha = 0
        legacyMiniContainer = miniContainer

        let stack = UIStackView(arrangedSubviews: [miniContainer, bar])
        chromeStack = stack
        stack.axis = .vertical
        stack.spacing = Theme.Layout.FloatingChrome.barSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                                          constant: -Theme.Layout.FloatingChrome.bottomMargin),
        ])
        updateLegacySafeArea()
    }

    private func select(_ tab: IOSTab) {
        guard let stack = stacks[tab] else { return }
        tabController.selectedViewController = stack
        setChromeCollapsed(false, animated: true)
        DispatchQueue.main.async { [weak self] in self?.bindScrollObservation() }
    }

    private func setLegacyMiniPlayerVisible(_ visible: Bool, animated: Bool) {
        // 收缩态迷你播放条已缩进导航胶囊，独立播放条不出现。
        applyMiniPlayerVisibility(visible && !isChromeCollapsed, animated: animated)
    }

    private func applyMiniPlayerVisibility(_ visible: Bool, animated: Bool) {
        guard let container = legacyMiniContainer else { return }
        let offset = Theme.Layout.FloatingChrome.miniPlayerHeight + Theme.Layout.FloatingChrome.barSpacing
        let changes = {
            container.isHidden = !visible
            container.alpha = visible ? 1 : 0
            container.transform = visible ? .identity : CGAffineTransform(translationX: 0, y: offset)
            self.updateLegacySafeArea()
            self.view.layoutIfNeeded()
        }
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            changes()
            return
        }
        if visible { container.transform = CGAffineTransform(translationX: 0, y: offset) }
        // AppAnimation.standard: 0.25s ease-in-out.
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState],
                       animations: changes)
    }

    // MARK: 底栏收缩（滚动联动）

    /// 收缩态跑马灯文本：歌名 — 歌手。
    private static func collapsedTitle(for track: Track?) -> String? {
        guard let track else { return nil }
        let artist = track.playerSubtitle
        if !artist.isEmpty {
            return "\(track.name) — \(artist)"
        }
        return track.name
    }

    /// 展开/收缩底栏：导航胶囊形变、迷你播放条收放、列表底部安全间距
    /// 在同一个弹簧动画里完成，不生硬跳变。
    private func setChromeCollapsed(_ collapsed: Bool, animated: Bool) {
        guard collapsed != isChromeCollapsed, let bar = glassBar,
              let container = legacyMiniContainer else { return }
        if chromeTransitioning {
            pendingChromeCollapsed = collapsed
            return
        }
        chromeTransitioning = true
        lastChromeTransitionAt = Date()
        isChromeCollapsed = collapsed
        accumulatedDown = 0
        accumulatedUp = 0
        if !collapsed { expandWorkItem?.cancel(); expandWorkItem = nil }
        bar.prepareCollapsed(collapsed)
        let miniVisible = hasMiniPlayer && !collapsed
        if miniVisible { container.isHidden = false }
        let changes = {
            bar.applyCollapsed(collapsed)
            container.alpha = miniVisible ? 1 : 0
            container.transform = miniVisible
                ? .identity
                : CGAffineTransform(translationX: 0, y: 14).scaledBy(x: 0.94, y: 0.94)
            self.updateLegacySafeArea()
            self.view.layoutIfNeeded()
        }
        let finish = {
            bar.completeCollapsed(collapsed)
            container.isHidden = !miniVisible
            self.chromeTransitioning = false
            if let pending = self.pendingChromeCollapsed {
                self.pendingChromeCollapsed = nil
                if pending != self.isChromeCollapsed {
                    self.setChromeCollapsed(pending, animated: true)
                }
            }
        }
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            changes()
            finish()
            return
        }
        UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.86,
                       initialSpringVelocity: 0.35,
                       options: [.beginFromCurrentState, .allowUserInteraction],
                       animations: changes, completion: { _ in finish() })
    }

    /// 停滚约 2.5 秒自动展开（手指离开且惯性结束才计时，
    /// 滚动中不反复重置触发形变）。
    private func scheduleChromeExpand() {
        expandWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isChromeCollapsed else { return }
                // 还在滑/惯性中不展开，顺延再查——此前收缩即排 2.5 秒
                // 展开，滑动中途展开又被滑回收缩，迷你条反复乱动
                // （2026-12-12 录屏）。
                if let scroll = self.observedScrollView, scroll.isDragging || scroll.isDecelerating {
                    self.scheduleChromeExpand()
                    return
                }
                self.setChromeCollapsed(false, animated: true)
            }
        }
        expandWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    /// 找当前页主 scrollView：面积最大的纵向滚动视图（排除横向轮播、
    /// 文本视图与小尺寸内嵌滚动区）。拿不到则不收缩，底栏保持展开。
    private func mainScrollView(in view: UIView) -> UIScrollView? {
        var best: UIScrollView?
        var bestArea: CGFloat = 0
        func walk(_ candidate: UIView) {
            if let scroll = candidate as? UIScrollView, !(scroll is UITextView),
               scroll.bounds.width > 200, scroll.bounds.height > 200 {
                let horizontalOnly = scroll.contentSize.width > scroll.bounds.width + 1
                    && scroll.contentSize.height <= scroll.bounds.height + 1
                let area = scroll.bounds.width * scroll.bounds.height
                if !horizontalOnly, area > bestArea {
                    best = scroll
                    bestArea = area
                }
            }
            for subview in candidate.subviews { walk(subview) }
        }
        walk(view)
        return best
    }

    /// KVO 挂到当前 tab 顶层页的主 scrollView；切 tab / 推退页时重绑。
    private func bindScrollObservation() {
        guard isViewLoaded, view.window != nil || tabController.view.window != nil else { return }
        guard let top = selectedNavigationController?.topViewController else { return }
        top.loadViewIfNeeded()
        guard let scroll = mainScrollView(in: top.view) else {
            scrollObservation?.invalidate()
            scrollObservation = nil
            observedScrollView = nil
            return
        }
        guard scroll !== observedScrollView else { return }
        scrollObservation?.invalidate()
        observedScrollView = scroll
        lastScrollOffsetY = scroll.contentOffset.y
        accumulatedDown = 0
        accumulatedUp = 0
        scrollObservation = scroll.observe(\.contentOffset, options: [.new]) { [weak self, weak scroll] _, change in
            guard let offsetY = change.newValue?.y else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let scroll, scroll === self.observedScrollView else { return }
                    self.handleScroll(offsetY: offsetY, scrollView: scroll)
                }
            }
        }
    }

    /// 向下滚动累计超过阈值收缩；向上滚动累计超过阈值或回到顶部展开；
    /// 停滚 1.2 秒展开。只认手指拖动/惯性滚动，程序化跳变不触发收缩。
    private func handleScroll(offsetY: CGFloat, scrollView: UIScrollView) {
        // 0.5.17 恢复滚动收缩动态（用户 2026-12-12「播放和导航栏的
        // 动态效果没了」）：此前 0.5.14 因形变叠字停用；0.5.16 起
        // 内容区底边已物理裁到悬浮条上方，收缩只改裁切高度，
        // 内容永远钻不到条下，不再叠字遮挡。
        guard settings.bottomBarCollapseEnabled else {
            lastScrollOffsetY = offsetY
            return
        }
        let delta = offsetY - lastScrollOffsetY
        lastScrollOffsetY = offsetY
        guard abs(delta) > 0.5 else { return }
        let topOffset = -scrollView.adjustedContentInset.top
        if offsetY <= topOffset + 4 {
            accumulatedDown = 0
            accumulatedUp = 0
            setChromeCollapsed(false, animated: true)
            return
        }
        guard scrollView.isDragging || scrollView.isDecelerating else { return }
        // 防抖迟滞（2026-12-12 录屏乱动）：形变后 0.9 秒内不再反向
        // 触发；反向滑动只衰减累计不清零，阈值加大（收缩 150 /
        // 展开 180），小幅上下抖动不切换。
        guard Date().timeIntervalSince(lastChromeTransitionAt) > 0.9 else { return }
        if delta > 0 {
            accumulatedDown += delta
            accumulatedUp = max(0, accumulatedUp - delta)
            if !isChromeCollapsed, accumulatedDown > 150, offsetY > topOffset + 160 {
                setChromeCollapsed(true, animated: true)
                scheduleChromeExpand()
            }
        } else {
            accumulatedUp += -delta
            accumulatedDown = max(0, accumulatedDown + delta)
            if isChromeCollapsed, accumulatedUp > 180 {
                setChromeCollapsed(false, animated: true)
            }
        }
    }

    // MARK: UINavigationControllerDelegate

    func navigationController(_ navigationController: UINavigationController,
                              didShow viewController: UIViewController, animated: Bool) {
        guard navigationController === selectedNavigationController else { return }
        shellBackdrop?.backgroundKey = String(describing: type(of: viewController))
        setChromeCollapsed(false, animated: true)
        DispatchQueue.main.async { [weak self] in self?.bindScrollObservation() }
    }

    /// 内容区底边 = 悬浮条顶部再留 8pt 呼吸边距。各页只需
    /// contentInset.bottom = 16，不再叠加 additionalSafeAreaInsets
    /// （此前 tabController 与每个导航栈各设一份、祖先链累加约
    /// 350pt，且中途滚动内容照样钻到条下）。
    private func updateLegacySafeArea() {
        let chrome = Theme.Layout.FloatingChrome.self
        var bottom = (isChromeCollapsed ? GlassTabBarView.collapsedHeight : chrome.tabBarHeight)
            + chrome.bottomMargin + 8
        if hasMiniPlayer, !isChromeCollapsed {
            bottom += chrome.miniPlayerHeight + chrome.barSpacing
        }
        tabBottomConstraint?.constant = -bottom
        tabController.additionalSafeAreaInsets.bottom = 0
        for stack in stacks.values {
            stack.additionalSafeAreaInsets.bottom = 0
        }
    }

    // MARK: UITabBarControllerDelegate

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        if let tab = stacks.first(where: { $0.value === viewController })?.key {
            glassBar?.setSelection(tab, animated: true)
        }
        if let top = (viewController as? UINavigationController)?.topViewController {
            shellBackdrop?.backgroundKey = String(describing: type(of: top))
        }
        setChromeCollapsed(false, animated: true)
        DispatchQueue.main.async { [weak self] in self?.bindScrollObservation() }
    }
}
#endif
