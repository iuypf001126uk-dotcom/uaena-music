#if os(iOS)
import Combine
import UIKit

/// A capsule or rounded-rect surface in Uaena Music's high-transparency liquid
/// glass style: Liquid Glass (`UIGlassEffect`, clear tint) on iOS 26+ when
/// asked, otherwise the most transparent system blur
/// (`.systemUltraThinMaterial`), plus a specular top-edge highlight and a
/// faint bottom refraction band so the surface reads as glass over any
/// background, light or dark. Put content in `contentView`.
final class GlassSurfaceView: UIView {
    enum Shape: Equatable {
        case capsule
        case rounded(CGFloat)
    }

    enum Material: Equatable {
        /// Liquid Glass on iOS 26+, `fallback` blur before.
        case glass(interactive: Bool, fallback: UIBlurEffect.Style)
        /// Always a blur (SwiftUI `.regularMaterial` = `.systemMaterial`,
        /// `.ultraThinMaterial` = `.systemUltraThinMaterial`).
        case blur(UIBlurEffect.Style)
    }

    struct Shadow {
        var color: UIColor
        var radius: CGFloat
        var offset: CGSize
    }

    var shape: Shape { didSet { setNeedsLayout() } }
    /// 内容层在材质层之上独立存在：调材质 alpha 时内容（图标/文字/按钮）
    /// 不跟着变淡，这是全局透明度能拉到极透还可读的前提。
    let contentView = UIView()

    /// Hairline stroke; a dynamic color is re-resolved on trait changes.
    var strokeColor: UIColor? { didSet { applyColors() } }
    var strokeWidth: CGFloat = 0.5 { didSet { strokeLayer.lineWidth = strokeWidth } }
    /// Shadow color per appearance (dynamic colors welcome).
    var shadow: Shadow? { didSet { applyColors(); setNeedsLayout() } }

    private let material: Material
    private let effectView: UIVisualEffectView
    /// 材质与内容之间的半透明填充：透明度低时偏实（磨砂感），
    /// 透明度高时几乎消失，只剩模糊 + 描边高光。
    private let tintView = UIView()
    private var bag = CancellableBag()
    private let strokeLayer = CAShapeLayer()
    /// Specular highlight along the top edge (glass reflection).
    private let highlightLayer = CAGradientLayer()
    /// Faint refraction band along the bottom edge.
    private let refractionLayer = CAGradientLayer()

    init(shape: Shape, material: Material) {
        self.shape = shape
        self.material = material
        effectView = UIVisualEffectView(effect: Self.effect(for: material))
        super.init(frame: .zero)
        backgroundColor = .clear
        effectView.clipsToBounds = true
        effectView.layer.cornerCurve = .continuous
        effectView.frame = bounds
        effectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        effectView.isUserInteractionEnabled = false
        addSubview(effectView)
        tintView.isUserInteractionEnabled = false
        tintView.frame = bounds
        tintView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tintView.layer.cornerCurve = .continuous
        tintView.clipsToBounds = true
        addSubview(tintView)
        contentView.frame = bounds
        contentView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.clipsToBounds = true
        contentView.layer.cornerCurve = .continuous
        addSubview(contentView)
        // 全局透明度滑杆实时刷新所有玻璃表面（与 AmbientTintView 同一订阅方式）。
        SettingsManager.shared.$glassTransparency
            .sinkDistinctOnMain { [weak self] value in self?.applyTransparency(value) }
            .store(in: &bag)

        strokeLayer.fillColor = nil
        strokeLayer.lineWidth = strokeWidth
        // Default edge highlight: bright in light mode, softer in dark,
        // always translucent so the glass stays see-through.
        if strokeColor == nil {
            strokeColor = UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor.white.withAlphaComponent(0.28)
                    : UIColor.white.withAlphaComponent(0.65)
            }
        }
        highlightLayer.startPoint = CGPoint(x: 0.5, y: 0)
        highlightLayer.endPoint = CGPoint(x: 0.5, y: 1)
        highlightLayer.locations = [0, 0.45, 1]
        refractionLayer.startPoint = CGPoint(x: 0.5, y: 0)
        refractionLayer.endPoint = CGPoint(x: 0.5, y: 1)
        refractionLayer.locations = [0, 0.7, 1]
        layer.addSublayer(highlightLayer)
        layer.addSublayer(refractionLayer)
        layer.addSublayer(strokeLayer)
        layer.shadowOpacity = 0
        applyTransparency()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func effect(for material: Material) -> UIVisualEffect {
        switch material {
        case let .glass(interactive, fallback):
            if #available(iOS 26.0, *) {
                // .clear style is the high-transparency glass; the default
                // .regular style reads dark/frosted, which the user rejected.
                let glass = UIGlassEffect(style: .clear)
                glass.isInteractive = interactive
                glass.tintColor = UIColor.clear
                return glass
            }
            return UIBlurEffect(style: fallback)
        case .blur(let style):
            return UIBlurEffect(style: style)
        }
    }

    var cornerRadius: CGFloat {
        switch shape {
        case .capsule: return min(bounds.width, bounds.height) / 2
        case .rounded(let radius): return radius
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = cornerRadius
        effectView.layer.cornerRadius = radius
        tintView.layer.cornerRadius = radius
        contentView.layer.cornerRadius = radius
        let path = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
        let inset = strokeWidth / 2
        strokeLayer.path = UIBezierPath(
            roundedRect: bounds.insetBy(dx: inset, dy: inset),
            cornerRadius: max(0, radius - inset)
        ).cgPath
        strokeLayer.frame = bounds
        for gradient in [highlightLayer, refractionLayer] {
            gradient.frame = bounds
            gradient.cornerRadius = radius
            gradient.cornerCurve = .continuous
            gradient.masksToBounds = true
        }
        layer.shadowPath = shadow == nil ? nil : path
    }

    /// Water-on-glass ripple: an expanding ring that fades, like a raindrop
    /// or a fingertip trailing across the surface. Cheap (one shape layer,
    /// removed on completion) and purely decorative.
    func ripple(at point: CGPoint) {
        guard SettingsManager.shared.glassRippleEnabled, bounds.width > 0 else { return }
        let ring = CAShapeLayer()
        let radius: CGFloat = 6
        ring.path = UIBezierPath(ovalIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                width: radius * 2, height: radius * 2)).cgPath
        ring.fillColor = nil
        ring.strokeColor = UIColor.white.withAlphaComponent(0.9).cgColor
        ring.lineWidth = 1.8
        layer.addSublayer(ring)
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1
        scale.toValue = 9
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.8
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.9
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.add(group, forKey: "ripple")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.95) { ring.removeFromSuperlayer() }
    }

    /// White particle burst (slider-at-extreme / favourite feedback):
    /// a bounded ring of dots scattering and fading. Density scales with
    /// `intensity` (0...1); honours the ripple setting.
    func particleBurst(at point: CGPoint, intensity: Double = 0.6) {
        guard SettingsManager.shared.glassRippleEnabled, bounds.width > 0 else { return }
        let count = Int(16 + 34 * min(1, max(0, intensity)))
        for i in 0..<count {
            let dot = CAShapeLayer()
            let r: CGFloat = CGFloat.random(in: 1.2...2.6)
            dot.path = UIBezierPath(ovalIn: CGRect(x: point.x - r, y: point.y - r,
                                                   width: r * 2, height: r * 2)).cgPath
            dot.fillColor = UIColor.white.withAlphaComponent(0.9).cgColor
            layer.addSublayer(dot)
            let angle = Double(i) / Double(count) * 2 * Double.pi + Double.random(in: -0.2...0.2)
            let distance = CGFloat.random(in: 26...64) * CGFloat(0.6 + intensity)
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = NSValue(cgPoint: point)
            move.toValue = NSValue(cgPoint: CGPoint(x: point.x + cos(angle) * distance,
                                                    y: point.y + sin(angle) * distance))
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [move, fade]
            group.duration = 0.75
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            dot.add(group, forKey: "burst")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { dot.removeFromSuperlayer() }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyTransparency()
        }
    }

    /// 全局透明度映射（t = 0 最实 … 1 最透，默认 0.85）：
    /// - 材质层 alpha 1 → 0.45：模糊始终保留一层，底下文字透得出但不刺眼；
    /// - 半透明填充 alpha 0.42 → 0.02：t 低时是磨砂实底，t 高时近乎全透；
    /// - iOS 26 UIGlassEffect clear 的 tint 同步变淡；
    /// - 描边/高光随 t 增强（见 applyColors），极透时靠边缘保证可读。
    private func applyTransparency() { applyTransparency(SettingsManager.shared.glassTransparency) }

    private func applyTransparency(_ t: Double) {
        effectView.alpha = CGFloat(1 - 0.94 * t)
        let dark = traitCollection.userInterfaceStyle == .dark
        let tintAlpha = CGFloat(0.003 + 0.26 * (1 - t))
        tintView.backgroundColor = dark
            ? UIColor(red: 0.78, green: 0.70, blue: 1.0, alpha: tintAlpha * 0.55)
            : UIColor.white.withAlphaComponent(tintAlpha)
        if #available(iOS 26.0, *), case .glass = material,
           let glass = effectView.effect as? UIGlassEffect {
            glass.tintColor = UIColor.white.withAlphaComponent(CGFloat(0.10 * (1 - t)))
            effectView.effect = glass
        }
        applyColors(transparency: t)
    }

    private func applyColors() { applyColors(transparency: SettingsManager.shared.glassTransparency) }

    private func applyColors(transparency: Double) {
        let traits = traitCollection
        // 极透时描边加亮：边缘高光是玻璃形状与可读性的最后保障。
        let t = transparency
        if let strokeColor {
            let base = strokeColor.resolvedColor(with: traits)
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
            if base.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) {
                strokeLayer.strokeColor = UIColor(
                    hue: hue, saturation: saturation, brightness: brightness,
                    alpha: min(1, alpha + CGFloat(0.25 * t))).cgColor
            } else {
                strokeLayer.strokeColor = base.cgColor
            }
        } else {
            strokeLayer.strokeColor = nil
        }
        let dark = traits.userInterfaceStyle == .dark
        let boost = CGFloat(0.75 + 0.55 * t)
        highlightLayer.colors = [
            UIColor.white.withAlphaComponent(min(0.55, (dark ? 0.22 : 0.34) * boost)).cgColor,
            UIColor.white.withAlphaComponent((dark ? 0.04 : 0.10) * boost).cgColor,
            UIColor.clear.cgColor,
        ]
        refractionLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.clear.cgColor,
            UIColor.white.withAlphaComponent(min(0.6, (dark ? 0.18 : 0.28) * boost)).cgColor,
        ]
        if let shadow {
            layer.shadowColor = shadow.color.resolvedColor(with: traits).cgColor
            layer.shadowOpacity = 1
            // SwiftUI's shadow radius is a blur radius; Core Animation's is
            // roughly twice as soft for the same number.
            layer.shadowRadius = shadow.radius / 2
            layer.shadowOffset = shadow.offset
        } else {
            layer.shadowOpacity = 0
        }
    }
}

/// 卡片类表面的半透明填充 + 细亮边框（设置行/账号卡/列表卡片共用），
/// 填充 alpha 跟随全局透明度：默认 0.85 时浅色约 26%、深色约 12% 白，
/// 底下渐变透得出来；滑杆拉实则同步变实。
enum GlassStyle {
    @MainActor
    static func cardFill() -> UIColor {
        // 动态颜色闭包里现读持久化值：滑杆拖动后新解析的填充立即跟随，
        // 不依赖调用方在拖动前捕获的旧 t。默认 0.92 时浅色约 4% 白、
        // 深色约 5% 白，背板色彩与底下内容真正透出来。
        UIColor { traits in
            let t = SettingsManager.normalizedGlassTransparency(
                UserDefaults.standard.object(forKey: "settings.glassTransparency") as? Double
                    ?? SettingsManager.defaultGlassTransparency)
            return traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(CGFloat(0.11 - 0.09 * t))
                : UIColor.white.withAlphaComponent(CGFloat(0.27 - 0.26 * t))
        }
    }

    static func cardStroke() -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.16)
                : UIColor.white.withAlphaComponent(0.22)
        }
    }

    /// 玻璃按钮配置：iOS 26 系统 glass，旧系统半透明 tinted。
    /// 全 App 按钮统一走这里，不要实心 filled 大按钮。
    static func buttonConfiguration(prominent: Bool = false,
                                    tint: UIColor? = nil) -> UIButton.Configuration {
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) {
            config = prominent ? .prominentGlass() : .glass()
        } else {
            config = .tinted()
            config.baseBackgroundColor = (tint ?? .systemBlue)
                .withAlphaComponent(prominent ? 0.42 : 0.26)
        }
        if let tint { config.baseForegroundColor = tint }
        config.cornerStyle = .capsule
        return config
    }

    /// 分段控件玻璃化：轨道极淡、选中段半透明高光，不要系统实心灰。
    static func styleSegmented(_ control: UISegmentedControl) {
        control.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.10)
                : UIColor.white.withAlphaComponent(0.22)
        }
        control.selectedSegmentTintColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.32)
                : UIColor.white.withAlphaComponent(0.55)
        }
    }

    /// 给列表行套半透明玻璃卡背景（保留 insetGrouped 的分组圆角）。
    @MainActor
    static func applyCardBackground(to cell: UICollectionViewListCell, plain: Bool = false) {
        if plain {
            cell.backgroundConfiguration = .clear()
            return
        }
        var background = UIBackgroundConfiguration.listGroupedCell()
        background.backgroundColor = cardFill()
        background.strokeColor = cardStroke()
        background.strokeWidth = 0.5
        cell.backgroundConfiguration = background
    }
}
#endif
