#if os(iOS)
import Combine
import UIKit

/// Native `MainWindowAmbientBackground`: a non-interactive artwork tint laid
/// over the browse UI when Settings ▸ ambient background is on. Follows
/// `NowPlayingArtworkStore.shared` and the intensity setting.
final class AmbientTintView: UIView {
    private let linear = CAGradientLayer()
    private let glow = CAGradientLayer()
    private var colors: ArtworkColors = .fallback
    private var intensity: Double = 1
    private var bag = CancellableBag()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        linear.startPoint = CGPoint(x: 0, y: 0)
        linear.endPoint = CGPoint(x: 1, y: 1)
        glow.type = .radial
        layer.addSublayer(linear)
        layer.addSublayer(glow)

        let settings = SettingsManager.shared
        settings.$showMainWindowAmbientBackground
            .sinkDistinctOnMain { [weak self] enabled in
                self?.isHidden = !enabled
                NowPlayingArtworkStore.shared.setArtworkNeeded(enabled)
            }
            .store(in: &bag)
        settings.$mainWindowAmbientBackgroundIntensity
            .sinkDistinctOnMain { [weak self] value in
                self?.intensity = value
                self?.apply(animated: true)
            }
            .store(in: &bag)
        NowPlayingArtworkStore.shared.$colors
            .sinkDistinctOnMain { [weak self] value in
                self?.colors = value
                self?.apply(animated: true)
            }
            .store(in: &bag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        linear.frame = bounds
        // RadialGradient(center: .topTrailing, endRadius: 680).
        glow.frame = CGRect(x: bounds.maxX - 680, y: -680, width: 1360, height: 1360)
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            apply(animated: false)
        }
    }

    private func apply(animated: Bool) {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let primary = colors.primaryColor
        let secondary = colors.secondaryColor
        let gradientOpacity = MainWindowAmbientOpacity.gradient(isDark: isDark, intensity: intensity)
        let glowOpacity = MainWindowAmbientOpacity.glow(isDark: isDark, intensity: intensity)

        CATransaction.begin()
        let animate = animated && !UIAccessibility.isReduceMotionEnabled && window != nil
        CATransaction.setDisableActions(!animate)
        CATransaction.setAnimationDuration(0.6)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        linear.colors = [primary.cgColor, secondary.cgColor]
        linear.opacity = Float(gradientOpacity)
        glow.colors = [primary.withAlphaComponent(glowOpacity).cgColor, primary.withAlphaComponent(0).cgColor]
        CATransaction.commit()
    }
}

/// 高透明液态玻璃的页面背板：浅色清透丁香/粉紫柔和渐变，深色低饱和
/// 深紫灰渐变——绝不纯黑死黑、绝不深色玻璃氛围。玻璃表面透出的就是它。
final class GlassBackdropView: UIView {
    private let gradient = CAGradientLayer()
    private let glow = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(gradient)
        layer.addSublayer(glow)
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        glow.frame = CGRect(x: bounds.maxX - 560, y: -560, width: 1120, height: 1120)
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            apply()
        }
    }

    private func apply() {
        let dark = traitCollection.userInterfaceStyle == .dark
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if dark {
            // 深色：低饱和深紫灰，有色相、有光感，不是黑。
            gradient.colors = [
                UIColor(red: 0.24, green: 0.20, blue: 0.36, alpha: 1).cgColor,
                UIColor(red: 0.17, green: 0.15, blue: 0.27, alpha: 1).cgColor,
                UIColor(red: 0.21, green: 0.16, blue: 0.29, alpha: 1).cgColor,
            ]
            glow.colors = [UIColor(red: 0.78, green: 0.58, blue: 0.95, alpha: 0.32).cgColor,
                           UIColor(red: 0.78, green: 0.58, blue: 0.95, alpha: 0).cgColor]
        } else {
            gradient.colors = [
                UIColor(red: 0.96, green: 0.92, blue: 1.00, alpha: 1).cgColor,
                UIColor(red: 0.90, green: 0.86, blue: 1.00, alpha: 1).cgColor,
                UIColor(red: 1.00, green: 0.90, blue: 0.96, alpha: 1).cgColor,
            ]
            glow.colors = [UIColor(red: 0.80, green: 0.62, blue: 1.00, alpha: 0.35).cgColor,
                           UIColor(red: 0.80, green: 0.62, blue: 1.00, alpha: 0).cgColor]
        }
        gradient.locations = [0, 0.55, 1]
        CATransaction.commit()
    }
}

extension UIViewController {
    /// 页面级高透明底：铺一层丁香渐变背板并把 view 设为透明，替代
    /// systemBackground 实心底（深色下即纯黑）。在 viewDidLoad 最前面、
    /// 添加其它子视图之前调用；重复调用只铺一次。
    func installGlassBackdrop() {
        view.backgroundColor = .clear
        guard !view.subviews.contains(where: { $0 is GlassBackdropView }) else { return }
        let backdrop = GlassBackdropView()
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(backdrop, at: 0)
    }
}
#endif
