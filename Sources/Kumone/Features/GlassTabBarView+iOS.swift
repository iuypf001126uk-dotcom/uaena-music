#if os(iOS)
import UIKit

/// 悬浮底部导航胶囊（用户视频定版）：高度足、圆角大、极高透明——底下
/// 滚动卡片的文字图片能透过导航看出来，带背景模糊 + 边缘高光
/// （材质走 GlassSurfaceView，跟随全局透明度滑杆）；
///   • 68pt 内容 + 6pt 内边距 = 80pt 总高，距屏幕边缘 12pt；
///   • 选中项是放大的紫粉渐变半透明胶囊（比未选中格更宽、图标文字放大），
///     未选中只有图标 + 小字；
///   • 切换时选中胶囊弹性滑动，滑动中略拉伸形变，落定回弹；
///   • 胶囊可拖动横扫切换，点按滑动到位。
final class GlassTabBarView: UIView {
    struct Item {
        let tab: IOSTab
        let title: String
        let icon: String
    }

    static let contentHeight: CGFloat = 68
    static let innerInset: CGFloat = 6
    static let horizontalMargin: CGFloat = 12

    var onSelect: ((IOSTab) -> Void)?
    var onReselect: ((IOSTab) -> Void)?

    private(set) var selection: IOSTab
    private let items: [Item]
    private let surface = GlassSurfaceView(shape: .capsule, material: .glass(interactive: true, fallback: .systemUltraThinMaterial))
    private let pill = UIView()
    /// 选中胶囊的紫粉渐变层（半透明，透出底下内容）。
    private let pillGradient = CAGradientLayer()
    private var itemViews: [ItemView] = []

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
        addPinnedSubview(surface, insets: UIEdgeInsets(top: 0, left: Self.horizontalMargin,
                                                       bottom: 0, right: Self.horizontalMargin))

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

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.contentHeight + Self.innerInset * 2),
        ])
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
        let alpha: CGFloat = dark ? 0.52 : 0.42
        pillGradient.colors = [
            UIColor(red: 0.62, green: 0.45, blue: 0.98, alpha: alpha).cgColor,
            UIColor(red: 0.93, green: 0.38, blue: 0.62, alpha: alpha).cgColor,
            UIColor(red: 0.98, green: 0.50, blue: 0.55, alpha: alpha * 0.9).cgColor,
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
        guard let touch = touches.first else { return }
        touchStartX = touch.location(in: surface.contentView).x
        // 按压缩放反馈（松手由 settle 弹性回正）。
        UIView.animate(withDuration: 0.15, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.pill.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, let start = touchStartX else { return }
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
        guard let touch = touches.first, touchStartX != nil else { return }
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
        get { itemViews }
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
