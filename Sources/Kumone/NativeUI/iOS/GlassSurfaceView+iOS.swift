#if os(iOS)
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
    var contentView: UIView { effectView.contentView }

    /// Hairline stroke; a dynamic color is re-resolved on trait changes.
    var strokeColor: UIColor? { didSet { applyColors() } }
    var strokeWidth: CGFloat = 0.5 { didSet { strokeLayer.lineWidth = strokeWidth } }
    /// Shadow color per appearance (dynamic colors welcome).
    var shadow: Shadow? { didSet { applyColors(); setNeedsLayout() } }

    private let effectView: UIVisualEffectView
    private let strokeLayer = CAShapeLayer()
    /// Specular highlight along the top edge (glass reflection).
    private let highlightLayer = CAGradientLayer()
    /// Faint refraction band along the bottom edge.
    private let refractionLayer = CAGradientLayer()

    init(shape: Shape, material: Material) {
        self.shape = shape
        effectView = UIVisualEffectView(effect: Self.effect(for: material))
        super.init(frame: .zero)
        backgroundColor = .clear
        effectView.clipsToBounds = true
        effectView.layer.cornerCurve = .continuous
        effectView.frame = bounds
        effectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(effectView)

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
        applyColors()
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
            applyColors()
        }
    }

    private func applyColors() {
        let traits = traitCollection
        strokeLayer.strokeColor = strokeColor?.resolvedColor(with: traits).cgColor
        let dark = traits.userInterfaceStyle == .dark
        highlightLayer.colors = [
            UIColor.white.withAlphaComponent(dark ? 0.32 : 0.5).cgColor,
            UIColor.white.withAlphaComponent(dark ? 0.04 : 0.10).cgColor,
            UIColor.clear.cgColor,
        ]
        refractionLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.clear.cgColor,
            UIColor.white.withAlphaComponent(dark ? 0.18 : 0.28).cgColor,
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
#endif
