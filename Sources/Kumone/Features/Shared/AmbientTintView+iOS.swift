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

/// Bright lilac backdrop behind the browse pages: the high-transparency
/// clear glass needs something luminous to refract. Pastel in light mode,
/// luminous lilac (never black/grey) in dark mode.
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
            gradient.colors = [
                UIColor(red: 0.36, green: 0.24, blue: 0.58, alpha: 1).cgColor,
                UIColor(red: 0.22, green: 0.16, blue: 0.44, alpha: 1).cgColor,
                UIColor(red: 0.30, green: 0.18, blue: 0.40, alpha: 1).cgColor,
            ]
            glow.colors = [UIColor(red: 0.85, green: 0.55, blue: 0.95, alpha: 0.45).cgColor,
                           UIColor(red: 0.85, green: 0.55, blue: 0.95, alpha: 0).cgColor]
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
#endif
