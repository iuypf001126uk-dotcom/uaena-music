#if os(iOS)
import UIKit

/// 悬浮底部导航胶囊（用户视频定版）：高度足、圆角大、极高透明——底下
/// 滚动卡片的文字图片能透过导航看出来，带背景模糊 + 边缘高光
/// （材质走 GlassSurfaceView，跟随全局透明度滑杆）；
///   • 68pt 内容 + 6pt 内边距 = 80pt 总高，距屏幕边缘 12pt；
///   • 选中项是放大的紫粉渐变半透明胶囊（比未选中格更宽、图标文字放大），
///     未选中只有图标 + 小字；
///   • 切换时选中胶囊弹性滑动，滑动中略拉伸形变，落定回弹；
///   • 胶囊可拖动横扫切换，点按滑动到位；
///   • 收缩态（滚动时由 shell 驱动，Safari 式三段）：左侧圆形主页钮、
///     中间迷你播放胶囊（小封面 + 歌名歌手跑马灯 + 播放键，左右滑切歌、
///     点按进播放页）、右侧圆形搜索钮；
///     材质同为高透明清玻璃（GlassSurfaceView 跟随全局透明度滑杆，
///     默认 0.92 接近清玻璃，靠边缘高光 + 轻微模糊保证可读）。
final class GlassTabBarView: UIView {
    struct Item {
        let tab: IOSTab
        let title: String
        let icon: String
    }

    static let contentHeight: CGFloat = 64
    static let innerInset: CGFloat = 5
    static let horizontalMargin: CGFloat = 12
    /// 收缩态总高（单胶囊 + 搜索圆钮同高带）。
    static let collapsedHeight: CGFloat = 60
    /// 收缩态左右圆形按钮直径（主页 / 搜索）。
    static let circleDiameter: CGFloat = 54
    private static let circleGap: CGFloat = 8

    var onSelect: ((IOSTab) -> Void)?
    var onReselect: ((IOSTab) -> Void)?
    /// 收缩态搜索圆钮点按（shell 推入搜索页）。
    var onSearch: (() -> Void)?
    /// 收缩态播放/暂停键点按（独立按钮，不触发进播放页）。
    var onTogglePlay: (() -> Void)?
    /// 收缩态点封面/歌名进播放页。
    var onOpenPlayer: (() -> Void)?
    /// 收缩态左侧圆形主页钮点按。
    var onHome: (() -> Void)?
    /// 收缩态胶囊左滑下一首 / 右滑上一首。
    var onNextTrack: (() -> Void)?
    var onPreviousTrack: (() -> Void)?

    private(set) var isCollapsed = false

    private(set) var selection: IOSTab
    private let items: [Item]
    private let surface = GlassSurfaceView(shape: .capsule, material: .glass(interactive: true, fallback: .systemUltraThinMaterial))
    private let pill = UIView()
    /// 选中胶囊的紫粉渐变层（半透明，透出底下内容）。
    private let pillGradient = CAGradientLayer()
    private var itemViews: [ItemView] = []

    // 收缩态子视图与可变约束（展开/收缩在同一弹簧动画里改 constant）。
    private var heightConstraint: NSLayoutConstraint?
    private var surfaceLeadingConstraint: NSLayoutConstraint?
    private var surfaceTrailingConstraint: NSLayoutConstraint?
    private let collapsedRow = UIStackView()
    private let collapsedSummary = UIControl()
    private let collapsedArtwork = ArtworkImageView()
    private let collapsedTitle = MarqueeLabel()
    private let collapsedPlayButton = UIButton(type: .custom)
    private let homeSurface = GlassSurfaceView(shape: .capsule, material: .glass(interactive: true, fallback: .systemUltraThinMaterial))
    private let homeButton = UIButton(type: .custom)
    private let searchSurface = GlassSurfaceView(shape: .capsule, material: .glass(interactive: true, fallback: .systemUltraThinMaterial))
    private let searchButton = UIButton(type: .custom)
    /// 滑动切歌后抑制紧随的点按进播放页。
    private var suppressOpenUntil: Date = .distantPast

    /// Finger x (in surface content space) while the pill is being dragged.
    private var dragX: CGFloat?
    private var touchStartX: CGFloat?

    init(items: [Item], selection: IOSTab) {
        self.items = items
        self.selection = selection
        super.init(frame: .zero)

        surface.strokeColor = .dynamic(light: UIColor.white.withAlphaComponent(0.85),
                                       dark: UIColor.white.withAlphaComponent(0.45))
        surface.strokeWidth = 0.8
        surface.shadow = .init(color: .dynamic(light: UIColor.black.withAlphaComponent(0.10),
                                               dark: UIColor.black.withAlphaComponent(0.28)),
                               radius: 12, offset: CGSize(width: 0, height: 4))
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        let leading = surface.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalMargin)
        let trailing = surface.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalMargin)
        surfaceLeadingConstraint = leading
        surfaceTrailingConstraint = trailing
        NSLayoutConstraint.activate([
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            leading,
            trailing,
        ])
        installCollapsedChrome()

        // 选中胶囊：紫粉/品牌红粉半透明渐变玻璃 + 亮描边，不要灰块。
        pill.backgroundColor = .clear
        pill.layer.borderWidth = 0.8
        pill.layer.cornerCurve = .continuous
        pill.clipsToBounds = true
        pill.isUserInteractionEnabled = false
        pillGradient.startPoint = CGPoint(x: 0, y: 0)
        pillGradient.endPoint = CGPoint(x: 1, y: 1)
        pill.layer.insertSublayer(pillGradient, at: 0)
        applyPillColors()
        surface.contentView.addSubview(pill)

        for item in items {
            let view = ItemView(item: item)
            view.owner = self
            itemViews.append(view)
            surface.contentView.addSubview(view)
        }
        updateItemStates()

        let height = heightAnchor.constraint(equalToConstant: Self.contentHeight + Self.innerInset * 2)
        heightConstraint = height
        height.isActive = true
        isAccessibilityElement = false
        accessibilityContainerType = .semanticGroup
        accessibilityTraits = .tabBar
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setSelection(_ tab: IOSTab, animated: Bool) {
        guard tab != selection else { return }
        selection = tab
        updateItemStates()
        if animated { settle() } else { setNeedsLayout() }
    }

    // MARK: 收缩态（迷你播放条缩进导航胶囊 + 独立搜索圆钮）

    private func installCollapsedChrome() {
        // 中间胶囊：小封面 + 歌名歌手（跑马灯）整块点按进播放页。
        collapsedArtwork.shape = .rounded(8)
        collapsedArtwork.placeholderSymbolPointSize = 12
        collapsedArtwork.isUserInteractionEnabled = false
        collapsedTitle.isUserInteractionEnabled = false
        collapsedTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let summaryStack = UIStackView(arrangedSubviews: [collapsedArtwork, collapsedTitle])
        summaryStack.axis = .horizontal
        summaryStack.alignment = .center
        summaryStack.spacing = 10
        summaryStack.isUserInteractionEnabled = false
        collapsedSummary.addPinnedSubview(summaryStack)
        collapsedSummary.accessibilityTraits = .button
        collapsedSummary.accessibilityIdentifier = "collapsed-mini-player"
        collapsedSummary.accessibilityHint = String(localized: "打开正在播放")
        collapsedSummary.addAction(UIAction { [weak self] _ in
            guard let self, Date() >= self.suppressOpenUntil else { return }
            self.onOpenPlayer?()
        }, for: .touchUpInside)
        collapsedSummary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // 胶囊内播放/暂停独立按钮（不误触进播放页）。
        collapsedPlayButton.tintColor = .label
        collapsedPlayButton.accessibilityIdentifier = "collapsed-play-pause"
        collapsedPlayButton.addAction(UIAction { [weak self] _ in self?.onTogglePlay?() }, for: .touchUpInside)

        collapsedRow.axis = .horizontal
        collapsedRow.alignment = .center
        collapsedRow.spacing = 6
        collapsedRow.addArrangedSubview(collapsedSummary)
        collapsedRow.addArrangedSubview(collapsedPlayButton)
        collapsedRow.alpha = 0
        collapsedRow.isHidden = true
        surface.contentView.addPinnedSubview(
            collapsedRow, insets: UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 8))
        NSLayoutConstraint.activate([
            collapsedArtwork.widthAnchor.constraint(equalToConstant: 36),
            collapsedArtwork.heightAnchor.constraint(equalToConstant: 36),
            collapsedTitle.heightAnchor.constraint(equalToConstant: 22),
            collapsedPlayButton.widthAnchor.constraint(equalToConstant: 44),
            collapsedPlayButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        updateCollapsedMini(title: nil, isPlaying: false, hasTrack: false, artworkURL: nil)

        // 胶囊左右滑动切歌（左滑下一首、右滑上一首），不吞点按。
        let swipe = UIPanGestureRecognizer(target: self, action: #selector(handleCollapsedSwipe(_:)))
        swipe.cancelsTouchesInView = false
        swipe.delaysTouchesBegan = false
        swipe.delaysTouchesEnded = false
        surface.contentView.addGestureRecognizer(swipe)

        // 左右独立圆形玻璃按钮：材质/描边/阴影与主胶囊一致，高透明清玻璃。
        installCircle(homeSurface, button: homeButton, symbol: "house.fill",
                      tint: NativeTheme.accent, label: String(localized: "推荐"),
                      identifier: "collapsed-home-button") { [weak self] in self?.onHome?() }
        installCircle(searchSurface, button: searchButton, symbol: "magnifyingglass",
                      tint: .label, label: String(localized: "搜索"),
                      identifier: "collapsed-search-button") { [weak self] in self?.onSearch?() }
        NSLayoutConstraint.activate([
            homeSurface.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalMargin),
            homeSurface.centerYAnchor.constraint(equalTo: centerYAnchor),
            searchSurface.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalMargin),
            searchSurface.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    private func installCircle(_ surface: GlassSurfaceView, button: UIButton, symbol: String,
                               tint: UIColor, label: String, identifier: String,
                               action: @escaping () -> Void) {
        surface.strokeColor = .dynamic(light: UIColor.white.withAlphaComponent(0.85),
                                       dark: UIColor.white.withAlphaComponent(0.45))
        surface.strokeWidth = 0.8
        surface.shadow = .init(color: .dynamic(light: UIColor.black.withAlphaComponent(0.10),
                                               dark: UIColor.black.withAlphaComponent(0.28)),
                               radius: 12, offset: CGSize(width: 0, height: 4))
        surface.alpha = 0
        surface.isHidden = true
        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        button.setImage(UIImage(systemName: symbol,
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)),
                        for: .normal)
        button.tintColor = tint
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        surface.contentView.addPinnedSubview(button)
        NSLayoutConstraint.activate([
            surface.widthAnchor.constraint(equalToConstant: Self.circleDiameter),
            surface.heightAnchor.constraint(equalToConstant: Self.circleDiameter),
        ])
    }

    /// 胶囊横滑：跟手小幅位移，松手过阈值切歌并弹簧回正。
    @objc private func handleCollapsedSwipe(_ gesture: UIPanGestureRecognizer) {
        guard isCollapsed else { return }
        let translation = gesture.translation(in: surface.contentView)
        switch gesture.state {
        case .changed:
            guard abs(translation.x) > abs(translation.y) else { return }
            let clamped = min(max(translation.x * 0.35, -36), 36)
            collapsedRow.transform = CGAffineTransform(translationX: clamped, y: 0)
        case .ended, .cancelled:
            let velocity = gesture.velocity(in: surface.contentView).x
            let shouldSkip = gesture.state == .ended
                && abs(translation.x) > abs(translation.y)
                && (abs(translation.x) > 48 || abs(velocity) > 500)
            UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.72,
                           initialSpringVelocity: 0.4,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.collapsedRow.transform = .identity
            }
            guard shouldSkip else { return }
            suppressOpenUntil = Date().addingTimeInterval(0.35)
            Haptics.selection()
            if translation.x < 0 || (abs(translation.x) <= 48 && velocity < 0) {
                onNextTrack?()
            } else {
                onPreviousTrack?()
            }
        default:
            break
        }
    }

    /// 跑马灯开关（设置「收缩态歌名跑马灯」），关闭则静态截断显示。
    func setMarqueeEnabled(_ enabled: Bool) {
        collapsedTitle.marqueeEnabled = enabled
    }

    /// shell 把当前曲目同步进收缩态（歌名截断、封面、播放键图标）。
    func updateCollapsedMini(title: String?, isPlaying: Bool, hasTrack: Bool, artworkURL: URL?) {
        collapsedTitle.text = hasTrack ? (title ?? "") : String(localized: "暂无播放")
        collapsedSummary.accessibilityLabel = collapsedTitle.text
        collapsedArtwork.setURL(artworkURL)
        let configuration = UIImage.SymbolConfiguration(pointSize: 20, weight: .bold)
        collapsedPlayButton.setImage(
            UIImage(systemName: isPlaying ? "pause.fill" : "play.fill", withConfiguration: configuration),
            for: .normal)
        collapsedPlayButton.isEnabled = hasTrack
        collapsedPlayButton.alpha = hasTrack ? 1 : 0.35
        collapsedPlayButton.accessibilityLabel = isPlaying ? String(localized: "暂停") : String(localized: "播放")
    }

    /// 动画前准备：要淡入的一组先取消隐藏（alpha 仍为当前值）。
    func prepareCollapsed(_ collapsed: Bool) {
        if collapsed {
            collapsedRow.isHidden = false
            homeSurface.isHidden = false
            searchSurface.isHidden = false
        } else {
            pill.isHidden = false
            for view in itemViews { view.isHidden = false }
        }
    }

    /// 在 shell 的弹簧动画块内调用：改约束 + alpha，形变不跳变。
    func applyCollapsed(_ collapsed: Bool) {
        isCollapsed = collapsed
        heightConstraint?.constant = collapsed
            ? Self.collapsedHeight
            : Self.contentHeight + Self.innerInset * 2
        let circleInset = Self.horizontalMargin + Self.circleDiameter + Self.circleGap
        surfaceLeadingConstraint?.constant = collapsed ? circleInset : Self.horizontalMargin
        surfaceTrailingConstraint?.constant = collapsed ? -circleInset : -Self.horizontalMargin
        collapsedRow.alpha = collapsed ? 1 : 0
        collapsedRow.transform = collapsed ? .identity : CGAffineTransform(scaleX: 0.96, y: 0.96)
        for circle in [homeSurface, searchSurface] {
            circle.alpha = collapsed ? 1 : 0
            circle.transform = collapsed ? .identity : CGAffineTransform(scaleX: 0.8, y: 0.8)
        }
        pill.alpha = collapsed ? 0 : 1
        for view in itemViews { view.alpha = collapsed ? 0 : 1 }
        collapsedTitle.isActive = collapsed
    }

    /// 动画结束后收尾：淡出的一组真正隐藏，不挡触摸与无障碍。
    func completeCollapsed(_ collapsed: Bool) {
        guard isCollapsed == collapsed else { return }
        collapsedRow.isHidden = !collapsed
        homeSurface.isHidden = !collapsed
        searchSurface.isHidden = !collapsed
        pill.isHidden = collapsed
        for view in itemViews { view.isHidden = collapsed }
    }

    // MARK: Layout

    private var contentBounds: CGRect { surface.contentView.bounds.insetBy(dx: Self.innerInset, dy: Self.innerInset) }

    private var cellWidth: CGFloat { contentBounds.width / CGFloat(max(items.count, 1)) }

    private var selectedIndex: Int { items.firstIndex { $0.tab == selection } ?? 0 }

    private func pillCenterX() -> CGFloat {
        let cell = cellWidth
        let rest = contentBounds.minX + cell * (CGFloat(selectedIndex) + 0.5)
        guard let dragX else { return rest }
        return min(max(dragX, contentBounds.minX + cell / 2), contentBounds.maxX - cell / 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        surface.layoutIfNeeded()
        let content = contentBounds
        let cell = cellWidth
        for (index, view) in itemViews.enumerated() {
            view.frame = CGRect(x: content.minX + cell * CGFloat(index), y: content.minY,
                                width: cell, height: content.height)
        }
        layoutPill()
    }

    private func layoutPill() {
        let content = contentBounds
        // 选中胶囊比未选中格更宽更突出（向两侧各探出约 8pt），高度留呼吸边。
        let width = min(content.width, cellWidth + 16)
        let size = CGSize(width: max(0, width), height: Self.contentHeight - 8)
        pill.bounds = CGRect(origin: .zero, size: size)
        pill.center = CGPoint(x: pillCenterX(), y: content.midY)
        pill.layer.cornerRadius = size.height / 2
        pillGradient.frame = pill.bounds
        pillGradient.cornerRadius = size.height / 2
        // 拖动中按偏离静止位的距离略拉伸（液态形变），松手回弹。
        if let dragX {
            let rest = content.minX + cellWidth * (CGFloat(selectedIndex) + 0.5)
            let stretch = 1 + min(0.18, abs(dragX - rest) / 240)
            pill.transform = CGAffineTransform(scaleX: stretch, y: 1 - (stretch - 1) * 0.4)
        }
    }

    private func settle() {
        // 先给一个拉伸初态，弹簧落定时形变回正——弹性滑动感。
        if dragX == nil {
            pill.transform = CGAffineTransform(scaleX: 1.14, y: 0.94)
        }
        let animator = UIViewPropertyAnimator(duration: 0, timingParameters: SpringTiming.parameters(response: 0.42, damping: 0.72))
        animator.addAnimations {
            self.pill.transform = .identity
            self.layoutPill()
        }
        animator.startAnimation()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyPillColors()
        }
    }

    private func applyPillColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let alpha: CGFloat = dark ? 0.40 : 0.30
        pillGradient.colors = [
            UIColor(red: 0.55, green: 0.50, blue: 0.88, alpha: alpha).cgColor,
            UIColor(red: 0.85, green: 0.48, blue: 0.62, alpha: alpha).cgColor,
            UIColor(red: 0.90, green: 0.56, blue: 0.58, alpha: alpha * 0.9).cgColor,
        ]
        pillGradient.locations = [0, 0.55, 1]
        pill.layer.borderColor = UIColor.white.withAlphaComponent(dark ? 0.55 : 0.85).cgColor
    }

    private func updateItemStates() {
        for view in itemViews { view.isSelected = view.item.tab == selection }
    }

    // MARK: Touches

    private func index(for x: CGFloat) -> Int {
        min(max(Int((x - contentBounds.minX) / cellWidth), 0), items.count - 1)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isCollapsed, let touch = touches.first else { return }
        touchStartX = touch.location(in: surface.contentView).x
        // 按压缩放反馈（松手由 settle 弹性回正）。
        UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.pill.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isCollapsed, let touch = touches.first, let start = touchStartX else { return }
        let x = touch.location(in: surface.contentView).x
        // Wait for a clear horizontal intent before lifting the pill, so a
        // plain tap slides rather than teleporting to the finger.
        if dragX == nil, abs(x - start) < 8 { return }
        dragX = x
        let tab = items[index(for: x)].tab
        if tab != selection {
            selection = tab
            updateItemStates()
            Haptics.selection()
            onSelect?(tab)
        }
        layoutPill()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        defer { touchStartX = nil }
        guard !isCollapsed, let touch = touches.first, touchStartX != nil else { return }
        let x = touch.location(in: surface.contentView).x
        let tab = items[index(for: x)].tab
        if dragX != nil {
            dragX = nil
            if tab != selection {
                selection = tab
                updateItemStates()
                onSelect?(tab)
            }
            settle()
        } else if tab == selection {
            UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.72,
                           initialSpringVelocity: 0.4, options: [.beginFromCurrentState]) {
                self.pill.transform = .identity
            }
            onReselect?(tab)
        } else {
            selection = tab
            updateItemStates()
            onSelect?(tab)
            settle()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchStartX = nil
        dragX = nil
        settle()
    }

    // MARK: Accessibility

    override var accessibilityElements: [Any]? {
        get { isCollapsed ? [homeButton, collapsedSummary, collapsedPlayButton, searchButton] : itemViews }
        set {}
    }

    fileprivate func activate(_ tab: IOSTab) {
        if tab == selection {
            onReselect?(tab)
        } else {
            setSelection(tab, animated: true)
            onSelect?(tab)
        }
    }

    private final class ItemView: UIView {
        let item: Item
        weak var owner: GlassTabBarView?
        private let iconView = UIImageView()
        private let label = UILabel()
        private let stack = UIStackView()

        var isSelected = false {
            didSet {
                let color = isSelected ? NativeTheme.accent : UIColor.label.withAlphaComponent(0.8)
                iconView.tintColor = color
                label.textColor = color
                accessibilityTraits = isSelected ? [.button, .selected] : .button
                // 选中项图标+文字整体放大，未选中略收——与放大胶囊呼应。
                let scale: CGFloat = isSelected ? 1.10 : 0.96
                UIView.animate(withDuration: 0.35, delay: 0,
                               usingSpringWithDamping: 0.72, initialSpringVelocity: 0.4,
                               options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.stack.transform = CGAffineTransform(scaleX: scale, y: scale)
                }
            }
        }

        init(item: Item) {
            self.item = item
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            let configuration = UIImage.SymbolConfiguration(pointSize: 25, weight: .semibold)
            iconView.image = UIImage(systemName: "\(item.icon).fill", withConfiguration: configuration)
                ?? UIImage(systemName: item.icon, withConfiguration: configuration)
            iconView.contentMode = .center
            label.text = item.title
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textAlignment = .center
            stack.addArrangedSubview(iconView)
            stack.addArrangedSubview(label)
            stack.axis = .vertical
            stack.alignment = .center
            stack.spacing = 5
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor),
                stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            ])
            isAccessibilityElement = true
            accessibilityLabel = item.title
            accessibilityIdentifier = "tab-\(item.tab)"
            isSelected = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func accessibilityActivate() -> Bool {
            owner?.activate(item.tab)
            return true
        }
    }
}

/// 歌名歌手跑马灯：文本超出宽度且开关开启、处于收缩态时无缝循环滚动
/// （双份文本 + 线性平移，iOS 16 可用）；否则静态截断显示。
final class MarqueeLabel: UIView {
    var text: String? {
        didSet { if text != oldValue { restart() } }
    }
    var marqueeEnabled = true {
        didSet { if marqueeEnabled != oldValue { restart() } }
    }
    /// 仅收缩态可见时滚动，展开即停，避免后台动画。
    var isActive = false {
        didSet { if isActive != oldValue { restart() } }
    }

    private let content = UIView()
    private let firstLabel = UILabel()
    private let secondLabel = UILabel()
    private let gap: CGFloat = 36
    private var animationKey: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isAccessibilityElement = false
        for label in [firstLabel, secondLabel] {
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            label.textColor = .label
            label.numberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            content.addSubview(label)
        }
        content.isUserInteractionEnabled = false
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restart()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 滚动动画中不改 frame（transform 非恒等时 frame 未定义）。
        if content.transform == .identity { content.frame = bounds }
        layoutLabels()
        startIfNeeded()
    }

    private var textWidth: CGFloat {
        guard let text, !text.isEmpty else { return 0 }
        return ceil((text as NSString).size(withAttributes: [.font: firstLabel.font as Any]).width)
    }

    private var shouldScroll: Bool {
        marqueeEnabled && isActive && window != nil && bounds.width > 0 && textWidth > bounds.width
    }

    private func layoutLabels() {
        firstLabel.text = text
        secondLabel.text = text
        if shouldScroll {
            firstLabel.lineBreakMode = .byClipping
            firstLabel.frame = CGRect(x: 0, y: 0, width: textWidth, height: bounds.height)
            secondLabel.isHidden = false
            secondLabel.frame = CGRect(x: textWidth + gap, y: 0, width: textWidth, height: bounds.height)
        } else {
            firstLabel.lineBreakMode = .byTruncatingTail
            firstLabel.frame = bounds
            secondLabel.isHidden = true
        }
    }

    private func restart() {
        animationKey = nil
        content.layer.removeAllAnimations()
        content.transform = .identity
        setNeedsLayout()
    }

    private func startIfNeeded() {
        guard shouldScroll else {
            if animationKey != nil { restart() }
            return
        }
        let distance = textWidth + gap
        // key 不含宽度：形变中宽度逐帧变化曾让跑马灯反复重启乱滚
        // （2026-12-12 录屏），只在文本/距离变化时重启动画。
        let key = "\(text ?? "")|\(Int(distance))"
        guard animationKey != key else { return }
        animationKey = key
        content.layer.removeAllAnimations()
        content.transform = .identity
        // 约 32pt/s 匀速，停顿 1 秒后起滚，无缝循环。
        UIView.animate(withDuration: Double(distance / 32), delay: 1.0,
                       options: [.curveLinear, .repeat, .allowUserInteraction]) {
            self.content.transform = CGAffineTransform(translationX: -distance, y: 0)
        }
    }
}

/// SwiftUI spring tokens as UIKit timing parameters.
enum SpringTiming {
    /// `Animation.spring(response:dampingFraction:)` → mass 1 spring.
    static func parameters(response: CGFloat, damping: CGFloat,
                           initialVelocity: CGVector = .zero) -> UISpringTimingParameters {
        let stiffness = pow(2 * .pi / response, 2)
        let dampingCoefficient = 4 * .pi * damping / response
        return UISpringTimingParameters(mass: 1, stiffness: stiffness, damping: dampingCoefficient,
                                        initialVelocity: initialVelocity)
    }
}
#endif
