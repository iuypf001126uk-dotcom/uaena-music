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
/// 自定义背景图存储：图片只存本地 Documents，不上报。
enum CustomBackgroundStore {
    static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("custom-background.jpg")
    }
    static func save(_ image: UIImage) {
        // 压缩到最长边 1600，避免原图占空间/解码卡顿。
        let maxSide: CGFloat = 1600
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let resized = UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        try? resized.jpegData(compressionQuality: 0.85)?.write(to: fileURL, options: .atomic)
        NotificationCenter.default.post(name: .customBackgroundChanged, object: nil)
    }
    static func remove() {
        try? FileManager.default.removeItem(at: fileURL)
        NotificationCenter.default.post(name: .customBackgroundChanged, object: nil)
    }
    static func load() -> UIImage? { UIImage(contentsOfFile: fileURL.path) }
}

extension Notification.Name {
    static let customBackgroundChanged = Notification.Name("uaena.customBackgroundChanged")
}

final class GlassBackdropView: UIView {
    private let gradient = CAGradientLayer()
    private let imageView = UIImageView()
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    private let dimView = UIView()
    private var bag = CancellableBag()
    private let glow = CAGradientLayer()
    private let glowPink = CAGradientLayer()
    private let glowBlue = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        for layer in [glow, glowPink, glowBlue] {
            layer.type = .radial
            layer.startPoint = CGPoint(x: 0.5, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 1)
        }
        layer.addSublayer(gradient)
        layer.addSublayer(glow)
        layer.addSublayer(glowPink)
        layer.addSublayer(glowBlue)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        for sub in [imageView, blurView, dimView] {
            sub.isUserInteractionEnabled = false
            sub.translatesAutoresizingMaskIntoConstraints = false
            addSubview(sub)
            NSLayoutConstraint.activate([
                sub.topAnchor.constraint(equalTo: topAnchor),
                sub.bottomAnchor.constraint(equalTo: bottomAnchor),
                sub.leadingAnchor.constraint(equalTo: leadingAnchor),
                sub.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }
        let settings = SettingsManager.shared
        settings.$customBackgroundEnabled.sinkDistinctOnMain { [weak self] _ in self?.applyBackgroundImage() }.store(in: &bag)
        settings.$customBackgroundOpacity.sinkDistinctOnMain { [weak self] _ in self?.applyBackgroundImage() }.store(in: &bag)
        settings.$customBackgroundBlur.sinkDistinctOnMain { [weak self] _ in self?.applyBackgroundImage() }.store(in: &bag)
        settings.$customBackgroundDim.sinkDistinctOnMain { [weak self] _ in self?.applyBackgroundImage() }.store(in: &bag)
        NotificationCenter.default.publisher(for: .customBackgroundChanged)
            .sinkOnMain { [weak self] _ in self?.applyBackgroundImage(reload: true) }
            .store(in: &bag)
        apply()
        applyBackgroundImage(reload: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        glow.frame = CGRect(x: bounds.maxX - 560, y: -560, width: 1120, height: 1120)
        glowPink.frame = CGRect(x: -420, y: bounds.maxY - 620, width: 980, height: 980)
        glowBlue.frame = CGRect(x: bounds.maxX - 480, y: bounds.maxY - 520, width: 900, height: 900)
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            apply()
            applyBackgroundImage()
        }
    }

    /// 自定义背景图层：不透明度/模糊/暗化实时跟随设置；无图或关闭
    /// 时整层隐藏，恢复默认低饱和渐变。遮罩保底保证文字对比度。
    private func applyBackgroundImage(reload: Bool = false) {
        let settings = SettingsManager.shared
        if reload { imageView.image = CustomBackgroundStore.load() }
        let show = settings.customBackgroundEnabled && imageView.image != nil
        imageView.isHidden = !show
        blurView.isHidden = !show
        dimView.isHidden = !show
        guard show else { return }
        imageView.alpha = CGFloat(min(max(settings.customBackgroundOpacity, 0), 1))
        blurView.alpha = CGFloat(min(max(settings.customBackgroundBlur, 0), 1))
        let dark = traitCollection.userInterfaceStyle == .dark
        // 暗化滑杆 + 0.08 保底遮罩：浅色压白、深色压黑。
        let dim = min(max(settings.customBackgroundDim, 0), 1) * 0.7 + 0.08
        dimView.backgroundColor = (dark ? UIColor.black : UIColor.white).withAlphaComponent(CGFloat(dim))
    }

    private func apply() {
        let dark = traitCollection.userInterfaceStyle == .dark
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if dark {
            // 深色：有饱和度的深紫/深蓝/酒红光斑，透过玻璃看得见色彩，
            // 不是黑、不是灰。
            // 深色：深蓝紫低饱和，不死黑、光斑克制。
            gradient.colors = [
                UIColor(red: 0.10, green: 0.11, blue: 0.18, alpha: 1).cgColor,
                UIColor(red: 0.08, green: 0.10, blue: 0.16, alpha: 1).cgColor,
                UIColor(red: 0.13, green: 0.10, blue: 0.17, alpha: 1).cgColor,
            ]
            glow.colors = [UIColor(red: 0.45, green: 0.42, blue: 0.72, alpha: 0.22).cgColor,
                           UIColor(red: 0.45, green: 0.42, blue: 0.72, alpha: 0).cgColor]
            glowPink.colors = [UIColor(red: 0.72, green: 0.42, blue: 0.52, alpha: 0.15).cgColor,
                               UIColor(red: 0.72, green: 0.42, blue: 0.52, alpha: 0).cgColor]
            glowBlue.colors = [UIColor(red: 0.35, green: 0.52, blue: 0.78, alpha: 0.20).cgColor,
                               UIColor(red: 0.35, green: 0.52, blue: 0.78, alpha: 0).cgColor]
        } else {
            // 浅色：丁香紫/樱粉/天蓝的高饱和柔光——背板有色彩，玻璃的
            // 透明才看得见；此前背板近乎纯白，卡片再透也像实心。
            // 浅色：微蓝灰/暖白低饱和，只带一点品牌色光晕衬玻璃，
            // 不要粉紫大面积高饱和（廉价感来源）。
            gradient.colors = [
                UIColor(red: 0.93, green: 0.95, blue: 0.98, alpha: 1).cgColor,
                UIColor(red: 0.96, green: 0.94, blue: 0.96, alpha: 1).cgColor,
                UIColor(red: 0.90, green: 0.94, blue: 0.98, alpha: 1).cgColor,
            ]
            glow.colors = [UIColor(red: 0.62, green: 0.60, blue: 0.88, alpha: 0.16).cgColor,
                           UIColor(red: 0.62, green: 0.60, blue: 0.88, alpha: 0).cgColor]
            glowPink.colors = [UIColor(red: 0.92, green: 0.62, blue: 0.72, alpha: 0.12).cgColor,
                               UIColor(red: 0.92, green: 0.62, blue: 0.72, alpha: 0).cgColor]
            glowBlue.colors = [UIColor(red: 0.55, green: 0.72, blue: 0.92, alpha: 0.14).cgColor,
                               UIColor(red: 0.55, green: 0.72, blue: 0.92, alpha: 0).cgColor]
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
