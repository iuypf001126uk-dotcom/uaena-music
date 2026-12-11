#if os(iOS)
import Combine
import PhotosUI
import UniformTypeIdentifiers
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
    static func fileURL(for key: String = "global") -> URL {
        let safe = key.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("custom-background-\(safe.isEmpty ? "global" : safe).jpg")
    }
    static var fileURL: URL { fileURL(for: "global") }
    /// 每弹窗独立参数（opacity/blur/dim），未定制返回 nil 跟随全局。
    static func params(for key: String) -> [String: Double]? {
        UserDefaults.standard.dictionary(forKey: "uaena.bgParams.\(key)") as? [String: Double]
    }
    static func setParams(_ params: [String: Double]?, for key: String) {
        if let params {
            UserDefaults.standard.set(params, forKey: "uaena.bgParams.\(key)")
        } else {
            UserDefaults.standard.removeObject(forKey: "uaena.bgParams.\(key)")
        }
        NotificationCenter.default.post(name: .customBackgroundChanged, object: key)
    }
    static func save(_ image: UIImage, for key: String = "global") {
        // 压缩到最长边 1600，避免原图占空间/解码卡顿。
        let maxSide: CGFloat = 1600
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let resized = UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        try? resized.jpegData(compressionQuality: 0.85)?.write(to: fileURL(for: key), options: .atomic)
        NotificationCenter.default.post(name: .customBackgroundChanged, object: key)
    }
    static func remove(for key: String = "global") {
        try? FileManager.default.removeItem(at: fileURL(for: key))
        NotificationCenter.default.post(name: .customBackgroundChanged, object: key)
    }
    static func load(for key: String = "global") -> UIImage? {
        UIImage(contentsOfFile: fileURL(for: key).path)
    }
    /// 一键用到全局：当前页背景图+四项参数设为全局默认，并清除
    /// 所有逐页定制差异，全 App 页面实时跟随全局。
    @MainActor static func applyToGlobal(from key: String, params: [String: Double]) {
        let fm = FileManager.default
        if key != "global" {
            try? fm.removeItem(at: fileURL(for: "global"))
            if fm.fileExists(atPath: fileURL(for: key).path) {
                try? fm.copyItem(at: fileURL(for: key), to: fileURL(for: "global"))
            }
        }
        let settings = SettingsManager.shared
        settings.customBackgroundEnabled = fm.fileExists(atPath: fileURL(for: "global").path)
        settings.customBackgroundOpacity = params["opacity"] ?? settings.customBackgroundOpacity
        settings.customBackgroundBlur = params["blur"] ?? settings.customBackgroundBlur
        settings.customBackgroundDim = params["dim"] ?? settings.customBackgroundDim
        if let glass = params["glass"] { settings.glassTransparency = glass }
        // 清除逐页差异：参数与逐页图片文件。
        for defaultsKey in UserDefaults.standard.dictionaryRepresentation().keys
        where defaultsKey.hasPrefix("uaena.bgParams.") {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        }
        if let files = try? fm.contentsOfDirectory(atPath: fileURL(for: "global").deletingLastPathComponent().path) {
            for file in files where file.hasPrefix("custom-background-")
                && file != "custom-background-global.jpg" {
                try? fm.removeItem(at: fileURL(for: "global").deletingLastPathComponent()
                    .appendingPathComponent(file))
            }
        }
        NotificationCenter.default.post(name: .customBackgroundChanged, object: "global")
    }
}

extension Notification.Name {
    static let customBackgroundChanged = Notification.Name("uaena.customBackgroundChanged")
}

final class GlassBackdropView: UIView {
    /// 本页面/弹窗的背景定制键；未定制跟随全局。
    var backgroundKey: String = "global" {
        didSet { applyBackgroundImage(reload: true) }
    }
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
        // 图片层不钉本视图边界：layoutSubviews 里按窗口全屏对齐，
        // 页面区被壳层裁到悬浮条上方时，裁切仍与全屏背板一致，
        // 底部悬浮区与页面背景同图同裁切连续（2026-12-12 录屏）。
        for sub in [imageView, blurView, dimView] {
            sub.isUserInteractionEnabled = false
            addSubview(sub)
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
        // 图片/模糊/暗化层对齐窗口全屏（换算到本视图坐标，可超出
        // bounds 向下延伸到悬浮条之后）；无窗口时退回 bounds。
        let fullFrame: CGRect
        if let window {
            fullFrame = convert(window.bounds, from: window)
        } else {
            fullFrame = bounds
        }
        for sub in [imageView, blurView, dimView] where sub.frame != fullFrame {
            sub.frame = fullFrame
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = fullFrame
        glow.frame = CGRect(x: fullFrame.maxX - 560, y: fullFrame.minY - 560, width: 1120, height: 1120)
        glowPink.frame = CGRect(x: fullFrame.minX - 420, y: fullFrame.maxY - 620, width: 980, height: 980)
        glowBlue.frame = CGRect(x: fullFrame.maxX - 480, y: fullFrame.maxY - 520, width: 900, height: 900)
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
    func refreshBackground() { applyBackgroundImage(reload: true) }

    private func applyBackgroundImage(reload: Bool = false) {
        let settings = SettingsManager.shared
        if reload {
            imageView.image = CustomBackgroundStore.load(for: backgroundKey)
                ?? (backgroundKey == "global" ? nil : CustomBackgroundStore.load())
        }
        let ownParams = CustomBackgroundStore.params(for: backgroundKey)
        let show = (ownParams != nil || settings.customBackgroundEnabled) && imageView.image != nil
        imageView.isHidden = !show
        blurView.isHidden = !show
        dimView.isHidden = !show
        guard show else { return }
        imageView.alpha = CGFloat(min(max(ownParams?["opacity"] ?? settings.customBackgroundOpacity, 0), 1))
        // 本页玻璃透明度（逐页持久化）：越透，模糊与遮罩越弱，背景图越清晰。
        blurView.alpha = CGFloat(min(max(ownParams?["blur"] ?? settings.customBackgroundBlur, 0), 1))
        let dark = traitCollection.userInterfaceStyle == .dark
        // 暗化滑杆 + 0.04 保底遮罩：浅色压白、深色压黑。
        let dim = min(max(ownParams?["dim"] ?? settings.customBackgroundDim, 0), 1) * 0.88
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
                UIColor(red: 0.84, green: 0.88, blue: 0.98, alpha: 1).cgColor,
                UIColor(red: 0.93, green: 0.86, blue: 0.96, alpha: 1).cgColor,
                UIColor(red: 0.82, green: 0.91, blue: 0.98, alpha: 1).cgColor,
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
    func installGlassBackdrop(inNavigationBar: Bool = false,
                              buttonTopOffset: CGFloat = 8,
                              buttonTrailingOffset: CGFloat = -14,
                              customizeButton: Bool = true) {
        view.backgroundColor = .clear
        // 背景图全面屏：延伸到状态栏、导航栏、搜索栏与底栏之下。
        edgesForExtendedLayout = .all
        extendedLayoutIncludesOpaqueBars = true
        let key = String(describing: type(of: self))
        // 表格页背板在 tableView.backgroundView（不随滚动）：只换 key。
        if let table = (self as? UITableViewController)?.tableView,
           let existing = table.backgroundView as? GlassBackdropView {
            existing.backgroundKey = key
        } else if let existing = view.subviews.first(where: { $0 is GlassBackdropView }) as? GlassBackdropView {
            existing.backgroundKey = key
            view.sendSubviewToBack(existing)
        } else {
            let backdrop = GlassBackdropView()
            backdrop.backgroundKey = key
            backdrop.translatesAutoresizingMaskIntoConstraints = false
            view.insertSubview(backdrop, at: 0)
            NSLayoutConstraint.activate([
                backdrop.topAnchor.constraint(equalTo: view.topAnchor),
                backdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }
        // 内容滚动视图不许自带实心底盖住背板（设置页灰底即此类）。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            func clear(_ view: UIView) {
                if view is GlassBackdropView { return }
                if let scroll = view as? UIScrollView { scroll.backgroundColor = .clear }
                if let table = view as? UITableView, !(table.backgroundView is GlassBackdropView) {
                    table.backgroundView = nil
                }
                view.subviews.forEach(clear)
            }
            clear(self.view)
            self.refreshGlassBackdrop()
        }
        guard customizeButton else { return }
        if inNavigationBar {
            installBackgroundCustomizeBarButton(key: key)
        } else {
            installBackgroundCustomizeButton(key: key, topOffset: buttonTopOffset,
                                             trailingOffset: buttonTrailingOffset)
        }
    }

    /// 导航栏右上角定制按钮：与已有搜索/齿轮并排，不重叠、不遮内容。
    private func installBackgroundCustomizeBarButton(key: String) {
        // 延后一拍：不少页面在 install 之后才赋值 rightBarButtonItem，
        // 立即追加会被覆盖（已下载页「选择」即如此）。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            var items = self.navigationItem.rightBarButtonItems ?? []
        guard !items.contains(where: { $0.accessibilityIdentifier == "background-customize" }) else { return }
        let item = UIBarButtonItem(
            image: UIImage(systemName: "photo.on.rectangle.angled"),
            primaryAction: UIAction { [weak self] _ in self?.presentBackgroundCustomize(key: key) })
        item.accessibilityLabel = String(localized: "自定义背景")
        item.accessibilityIdentifier = "background-customize"
            items.append(item)
            self.navigationItem.rightBarButtonItems = items
        }
    }

    /// 直接刷新本页背板（定制面板改动实时作用于页面，不只靠通知）。
    func refreshGlassBackdrop() {
        if let table = (self as? UITableViewController)?.tableView,
           let backdrop = table.backgroundView as? GlassBackdropView {
            backdrop.refreshBackground()
        }
        view.subviews.compactMap { $0 as? GlassBackdropView }.forEach { $0.refreshBackground() }
    }

    func presentBackgroundCustomize(key: String) {
        let panel = BackgroundCustomizeViewController(key: key)
        panel.onChange = { [weak self] in self?.refreshGlassBackdrop() }
        panel.modalPresentationStyle = .pageSheet
        if let sheet = panel.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.largestUndimmedDetentIdentifier = .medium
        }
        present(panel, animated: true)
    }

    /// 右上角玻璃图标按钮：点开本页面/弹窗的背景定制小面板
    /// （选图、透明度/模糊/暗化、玻璃透明度、恢复默认）。
    private func installBackgroundCustomizeButton(key: String, topOffset: CGFloat = 8,
                                                  trailingOffset: CGFloat = -14) {
        guard !view.subviews.contains(where: { $0.accessibilityIdentifier == "background-customize" }) else { return }
        let button = UIButton(type: .custom)
        button.setImage(UIImage(systemName: "photo.on.rectangle.angled",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)),
                        for: .normal)
        button.tintColor = .label
        button.accessibilityLabel = String(localized: "自定义背景")
        button.accessibilityIdentifier = "background-customize"
        button.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        button.layer.cornerRadius = 18
        button.layer.cornerCurve = .continuous
        button.layer.borderWidth = 0.7
        button.layer.borderColor = UIColor.white.withAlphaComponent(0.55).cgColor
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addAction(UIAction { [weak self] _ in
            self?.presentBackgroundCustomize(key: key)
        }, for: .touchUpInside)
        view.addSubview(button)
        // 内容视图常在 install 之后添加，异步置顶保证按钮可见可点。
        DispatchQueue.main.async { [weak view, weak button] in
            if let view, let button { view.bringSubviewToFront(button) }
        }
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 36),
            button.heightAnchor.constraint(equalToConstant: 36),
            button.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: trailingOffset),
            button.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: topOffset),
        ])
    }
}

/// 背景定制小面板：按页面/弹窗 key 分别持久化，未定制跟随全局。
final class BackgroundCustomizeViewController: UIViewController, PHPickerViewControllerDelegate {
    private let key: String
    private var params: [String: Double]
    /// 改动后直接刷新被定制页面的背板（预览即页面）。
    var onChange: (() -> Void)?
    private let statusLabel = UILabel()

    init(key: String) {
        self.key = key
        let settings = SettingsManager.shared
        params = CustomBackgroundStore.params(for: key) ?? [
            "opacity": settings.customBackgroundOpacity,
            "blur": settings.customBackgroundBlur,
            "dim": settings.customBackgroundDim,
            "glass": settings.glassTransparency,
        ]
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "自定义背景")
        // 面板本身只做半透明玻璃，不铺背景图：改的是身后当前页面，
        // 选图/滑杆变化透过面板实时看页面效果（此前图片只铺面板，
        // 页面仍灰底，用户反馈改错地方）。
        view.backgroundColor = .clear
        let glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        glass.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(glass, at: 0)
        let tint = UIView()
        tint.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.black.withAlphaComponent(0.18)
                : UIColor.white.withAlphaComponent(0.22)
        }
        tint.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(tint, at: 1)
        for sub in [glass, tint] {
            NSLayoutConstraint.activate([
                sub.topAnchor.constraint(equalTo: view.topAnchor),
                sub.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                sub.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                sub.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }

        func label(_ text: String) -> UILabel {
            let label = UILabel()
            label.text = text
            label.font = .preferredFont(forTextStyle: .body)
            label.numberOfLines = 0
            return label
        }
        func slider(_ name: String, value: Double,
                    action: @escaping (Double) -> Void) -> UIStackView {
            let slider = UISlider()
            slider.minimumValue = 0
            slider.maximumValue = 1
            slider.value = Float(value)
            slider.accessibilityLabel = name
            slider.addAction(UIAction { _ in action(Double(slider.value)) }, for: .valueChanged)
            let row = UIStackView(arrangedSubviews: [label(name), slider])
            row.axis = .horizontal
            row.spacing = 12
            row.alignment = .center
            return row
        }
        func button(_ title: String, destructive: Bool = false,
                    action: @escaping () -> Void) -> UIButton {
            var config = GlassStyle.buttonConfiguration()
            config.title = title
            config.cornerStyle = .capsule
            if destructive { config.baseForegroundColor = .systemRed }
            let button = UIButton(configuration: config)
            button.heightAnchor.constraint(equalToConstant: 50).isActive = true
            button.addAction(UIAction { _ in action() }, for: .touchUpInside)
            return button
        }
        let stack = UIStackView(arrangedSubviews: [
            label(String(localized: "改的是当前页面背景（面板半透明，页面变化实时可见）；图片只存本机")),
            button(String(localized: "从相册选择背景图")) { [weak self] in self?.pick() },
            slider(String(localized: "背景透明度"), value: params["opacity"] ?? 0.85) { [weak self] in
                self?.update("opacity", $0)
            },
            slider(String(localized: "背景模糊"), value: params["blur"] ?? 0.35) { [weak self] in
                self?.update("blur", $0)
            },
            slider(String(localized: "背景暗化"), value: params["dim"] ?? 0.18) { [weak self] in
                self?.update("dim", $0)
            },
            slider(String(localized: "玻璃透明度"),
                   value: params["glass"] ?? SettingsManager.shared.glassTransparency) { [weak self] in
                self?.update("glass", $0)
            },
            button(String(localized: "一键用到全局")) { [weak self] in
                guard let self else { return }
                CustomBackgroundStore.applyToGlobal(from: self.key, params: self.params)
                self.onChange?()
                self.statusLabel.text = String(localized: "已用到全局：全 App 页面统一此背景，逐页差异已清除")
            },
            label(String(localized: "一键用到全局会把本页图片与四项参数设为全局默认，并清除其他页面的单独定制")),
            statusLabel,
            button(String(localized: "恢复默认（跟随全局）"), destructive: true) { [weak self] in
                guard let self else { return }
                CustomBackgroundStore.remove(for: self.key)
                CustomBackgroundStore.setParams(nil, for: self.key)
                self.onChange?()
                self.dismiss(animated: true)
            },
        ])
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])
    }

    private func update(_ name: String, _ value: Double) {
        params[name] = value
        if name == "glass" { SettingsManager.shared.glassTransparency = value }
        CustomBackgroundStore.setParams(params, for: key)
        onChange?()
    }

    private func pick() {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider else { return }
        let key = key
        let onChange = onChange
        statusLabel.text = String(localized: "正在应用背景图…")
        // HEIC 等格式 loadObject(UIImage) 可能失败，改读原始数据解码。
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
            let image = data.flatMap(UIImage.init(data:))
            DispatchQueue.main.async {
                guard let image else {
                    self?.statusLabel.text = String(localized: "这张图读不出来，请换一张再试")
                    RunLog.warning(.exception, "背景选图解码失败")
                    return
                }
                CustomBackgroundStore.save(image, for: key)
                CustomBackgroundStore.setParams(
                    ["opacity": 1.0, "blur": 0.12, "dim": 0.06,
                     "glass": SettingsManager.shared.glassTransparency],
                    for: key)
                self?.statusLabel.text = String(localized: "背景已应用到当前页面；拖滑杆实时调整，或点一键用到全局")
                RunLog.info(.launch, "背景图已保存并应用（\(key)）")
                onChange?()
            }
        }
    }
}

#endif
