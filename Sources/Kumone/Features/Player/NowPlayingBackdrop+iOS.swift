#if os(iOS)
import CoreImage
import UIKit

/// The page's artwork-tinted backdrop (`NowPlayingView.backdrop`): a
/// primary → secondary diagonal, a soft white glow from the top-leading
/// corner and a darkening toward the bottom. Colour changes crossfade over
/// 0.8 s.
final class NowPlayingBackdropView: UIView {
    private let base = CAGradientLayer()
    private let glow = CAGradientLayer()
    private let shade = CAGradientLayer()
    private let artworkLayer = CALayer()
    private var artworkKey: ObjectIdentifier?
    private var blurTask: Task<Void, Never>?
    /// Coda 流动背景思路独立实现：两团取色光晕缓慢漂移 + 模糊封面呼吸，
    /// 全部走 Core Animation 渲染服，主线程零逐帧开销；暂停冻结。
    private let flowGlowA = CAGradientLayer()
    private let flowGlowB = CAGradientLayer()
    var isPlaying = true { didSet { if isPlaying != oldValue { applyFlowPause() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        base.startPoint = CGPoint(x: 0, y: 0)
        base.endPoint = CGPoint(x: 1, y: 1)
        glow.type = .radial
        glow.colors = [UIColor.white.withAlphaComponent(0.12).cgColor, UIColor.white.withAlphaComponent(0).cgColor]
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        shade.colors = [UIColor.white.withAlphaComponent(0.10).cgColor, UIColor.white.withAlphaComponent(0).cgColor]
        artworkLayer.contentsGravity = .resizeAspectFill
        artworkLayer.opacity = 0.5
        for flow in [flowGlowA, flowGlowB] {
            flow.type = .radial
            flow.startPoint = CGPoint(x: 0.5, y: 0.5)
            flow.endPoint = CGPoint(x: 1, y: 1)
            flow.compositingFilter = "plusL"
        }
        for layer in [base, artworkLayer, flowGlowA, flowGlowB, glow, shade] { self.layer.addSublayer(layer) }
        setColors(.fallback, animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        base.frame = bounds
        artworkLayer.frame = bounds.insetBy(dx: -bounds.width * 0.1, dy: -bounds.height * 0.1)
        glow.frame = CGRect(x: -700, y: -700, width: 1400, height: 1400)
        shade.frame = bounds
        let w = bounds.width, h = bounds.height
        flowGlowA.frame = CGRect(x: -w * 0.35, y: -h * 0.25, width: w * 1.1, height: w * 1.1)
        flowGlowB.frame = CGRect(x: w * 0.25, y: h * 0.45, width: w, height: w)
        CATransaction.commit()
        installFlowAnimations()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { installFlowAnimations() }
    }

    private func installFlowAnimations() {
        for layer in [artworkLayer, flowGlowA, flowGlowB] { layer.removeAllAnimations() }
        guard window != nil, !UIAccessibility.isReduceMotionEnabled, bounds.width > 0 else { return }
        func drift(_ layer: CALayer, _ keyPath: String, _ amplitude: Double, _ period: Double,
                   base: Double = 0, cosine: Bool = false) {
            let steps = 48
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = (0...steps).map { step -> Double in
                let phase = Double(step) / Double(steps) * 2 * .pi
                return base + amplitude * (cosine ? cos(phase) : sin(phase))
            }
            animation.duration = period
            animation.repeatCount = .infinity
            animation.calculationMode = .linear
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: "flow-\(keyPath)")
        }
        // 缩放是绝对值：必须以 1 为基准呼吸。写成 ±0.05 会把整页模糊
        // 封面缩成屏幕中间一个小方块（0.5.25 真机录屏）。
        drift(artworkLayer, "transform.scale", 0.05, 16, base: 1, cosine: true)
        drift(artworkLayer, "transform.translation.x", Double(bounds.width) * 0.03, 21)
        drift(flowGlowA, "transform.translation.x", 70, 19)
        drift(flowGlowA, "transform.translation.y", 46, 15, cosine: true)
        drift(flowGlowB, "transform.translation.x", -60, 17, cosine: true)
        drift(flowGlowB, "transform.translation.y", -40, 23)
        applyFlowPause()
    }

    private func applyFlowPause() {
        if !isPlaying, layer.speed != 0 {
            let time = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.speed = 0
            layer.timeOffset = time
        } else if isPlaying, layer.speed == 0 {
            let pausedTime = layer.timeOffset
            layer.speed = 1
            layer.timeOffset = 0
            layer.beginTime = 0
            layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - pausedTime
        }
    }

    private static func lifted(_ color: UIColor) -> UIColor {
        // Clear-glass wash: keep the artwork hue, push saturation up and
        // brightness into a luminous mid-tone, blend toward lilac. The old
        // plain blend turned dark covers into flat grey-purple; white
        // lyrics/controls (dark trait) still need contrast, so not pastel.
        var h: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, a: CGFloat = 0
        color.getHue(&h, saturation: &sat, brightness: &bri, alpha: &a)
        let vivid = UIColor(hue: h, saturation: min(1, sat * 1.35 + 0.12),
                            brightness: min(0.92, max(0.58, bri * 1.25)), alpha: 1)
        var r: CGFloat = 0, g: CGFloat = 0, bl: CGFloat = 0
        vivid.getRed(&r, green: &g, blue: &bl, alpha: &a)
        return UIColor(red: r * 0.72 + 0.72 * 0.28,
                       green: g * 0.72 + 0.62 * 0.28,
                       blue: bl * 0.72 + 0.95 * 0.28, alpha: 0.30) // 取色罩层大幅降不透明度，自定义图透出
    }

    /// 参考视频播放页：封面大图模糊铺满整页作氛围底，取色渐变叠其上，
    /// 切歌交叉淡入。高透明适配：模糊层半透明，自定义背景仍透出。
    func setArtwork(_ image: UIImage?) {
        let key = image.map(ObjectIdentifier.init)
        guard key != artworkKey else { return }
        artworkKey = key
        blurTask?.cancel()
        guard let image, let cgImage = image.cgImage else {
            artworkLayer.contents = nil
            return
        }
        blurTask = Task.detached(priority: .utility) { [weak self] in
            let blurred = NowPlayingKaraokeBackdropView.blur(cgImage)
            await MainActor.run {
                guard let self, !Task.isCancelled, self.artworkKey == key else { return }
                let fade = CATransition()
                fade.duration = 0.6
                self.artworkLayer.add(fade, forKey: "contents")
                self.artworkLayer.contents = blurred
            }
        }
    }

    func setColors(_ colors: ArtworkColors, animated: Bool) {
        // Lift artwork colours toward lilac/white: a luminous clear-glass
        // wash, never the old deep-blue/black atmosphere.
        let new = [Self.lifted(colors.primaryColor).cgColor,
                   Self.lifted(colors.secondaryColor).cgColor]
        if animated, window != nil, !UIAccessibility.isReduceMotionEnabled {
            let animation = CABasicAnimation(keyPath: "colors")
            animation.fromValue = base.presentation()?.colors ?? base.colors
            animation.toValue = new
            animation.duration = 0.8
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            base.add(animation, forKey: "colors")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        base.colors = new
        flowGlowA.colors = [Self.lifted(colors.primaryColor).withAlphaComponent(0.34).cgColor,
                            Self.lifted(colors.primaryColor).withAlphaComponent(0).cgColor]
        flowGlowB.colors = [Self.lifted(colors.secondaryColor).withAlphaComponent(0.30).cgColor,
                            Self.lifted(colors.secondaryColor).withAlphaComponent(0).cgColor]
        CATransaction.commit()
    }
}

/// The landscape karaoke page's moving backdrop (`AnimatedKaraokeBackdrop`):
/// the blurred cover drifts and breathes while two artwork-tinted glows slide
/// across it. Core Animation runs the loops on the render server; pausing
/// freezes the layers in place, Reduce Motion holds the rest pose.
final class NowPlayingKaraokeBackdropView: UIView {
    private static let cycle: CFTimeInterval = 18
    private let base = CAGradientLayer()
    private let imageSway = CALayer()
    private let imageBreathe = CALayer()
    private let glowOneX = CALayer()
    private let glowOne = CAGradientLayer()
    private let glowTwoX = CALayer()
    private let glowTwo = CAGradientLayer()
    private let shade = CAGradientLayer()
    private var colors: ArtworkColors = .fallback
    private var artworkKey: ObjectIdentifier?
    private var blurTask: Task<Void, Never>?
    private var laidOutSize: CGSize = .zero

    var isPaused = false { didSet { if isPaused != oldValue { applyPause() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        isAccessibilityElement = false
        base.startPoint = .zero
        base.endPoint = CGPoint(x: 1, y: 1)
        imageBreathe.contentsGravity = .resizeAspectFill
        imageBreathe.opacity = 0.38
        imageSway.addSublayer(imageBreathe)
        for glow in [glowOne, glowTwo] {
            glow.type = .radial
            glow.startPoint = CGPoint(x: 0.5, y: 0.5)
            glow.endPoint = CGPoint(x: 1, y: 1)
            glow.compositingFilter = "plusL"
        }
        glowOneX.addSublayer(glowOne)
        glowTwoX.addSublayer(glowTwo)
        glowOneX.compositingFilter = "plusL"
        glowTwoX.compositingFilter = "plusL"
        shade.colors = [UIColor.black.withAlphaComponent(0.05).cgColor, UIColor.black.withAlphaComponent(0.22).cgColor]
        for sublayer in [base, imageSway, glowOneX, glowTwoX, shade] { layer.addSublayer(sublayer) }
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { blurTask?.cancel() }

    func setColors(_ colors: ArtworkColors) {
        guard colors != self.colors else { return }
        self.colors = colors
        applyColors()
    }

    private func applyColors() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.8)
        base.colors = [colors.primaryColor.cgColor, colors.secondaryColor.cgColor]
        glowOne.colors = [colors.primaryColor.withAlphaComponent(0.55).cgColor, colors.primaryColor.withAlphaComponent(0).cgColor]
        glowTwo.colors = [colors.secondaryColor.withAlphaComponent(0.5).cgColor, colors.secondaryColor.withAlphaComponent(0).cgColor]
        CATransaction.commit()
    }

    /// The cover, blurred once off the main thread at a small size (a 70pt
    /// blur over a 1.5× screen-sized image looks the same from 160 pixels).
    func setArtwork(_ image: UIImage?) {
        let key = image.map(ObjectIdentifier.init)
        guard key != artworkKey else { return }
        artworkKey = key
        blurTask?.cancel()
        guard let image, let cgImage = image.cgImage else {
            imageBreathe.contents = nil
            return
        }
        blurTask = Task.detached(priority: .utility) { [weak self] in
            let blurred = Self.blur(cgImage)
            await MainActor.run {
                guard let self, !Task.isCancelled, self.artworkKey == key else { return }
                let fade = CATransition()
                fade.duration = 0.4
                self.imageBreathe.add(fade, forKey: "contents")
                self.imageBreathe.contents = blurred
            }
        }
    }

    private static let blurCache: NSCache<NSNumber, CGImageBox> = {
        let cache = NSCache<NSNumber, CGImageBox>()
        cache.countLimit = 8
        return cache
    }()
    private static let blurContext = CIContext(options: [.useSoftwareRenderer: false])

    final class CGImageBox { let image: CGImage; init(_ image: CGImage) { self.image = image } }

    nonisolated static func blur(_ image: CGImage) -> CGImage? {
        // 普通/卡拉 OK 背景共用同一模糊结果，避免切歌重复计算。
        let key = NSNumber(value: Int(bitPattern: Unmanaged.passUnretained(image).toOpaque()))
        if let cached = blurCache.object(forKey: key) { return cached.image }
        let input = CIImage(cgImage: image)
        let scale = 160 / max(input.extent.width, 1)
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: 7).cropped(to: small.extent)
        let result = blurContext.createCGImage(blurred, from: small.extent)
        if let result { blurCache.setObject(CGImageBox(result), forKey: key) }
        return result
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        let width = bounds.width, height = bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        base.frame = bounds
        shade.frame = bounds
        imageSway.bounds = CGRect(x: 0, y: 0, width: width * 1.5, height: height * 1.5)
        imageSway.position = CGPoint(x: width / 2, y: height / 2)
        imageBreathe.frame = imageSway.bounds
        glowOneX.bounds = CGRect(x: 0, y: 0, width: width * 1.2, height: width * 1.2)
        glowOneX.position = CGPoint(x: width / 2 - width * 0.28, y: height / 2 - height * 0.22)
        glowOne.frame = glowOneX.bounds
        // endRadius 0.75w over a 1.2w square.
        glowOne.endPoint = CGPoint(x: 0.5 + 0.75 / 1.2, y: 0.5 + 0.75 / 1.2)
        glowTwoX.bounds = CGRect(x: 0, y: 0, width: width, height: width)
        glowTwoX.position = CGPoint(x: width / 2 + width * 0.3, y: height / 2 + height * 0.25)
        glowTwo.frame = glowTwoX.bounds
        glowTwo.endPoint = CGPoint(x: 0.5 + 0.7, y: 0.5 + 0.7)
        CATransaction.commit()
        installAnimations()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { installAnimations() }
    }

    private func installAnimations() {
        for layer in [imageSway, imageBreathe, glowOneX, glowOne, glowTwoX, glowTwo] { layer.removeAllAnimations() }
        guard window != nil, !UIAccessibility.isReduceMotionEnabled, bounds.width > 0 else { return }
        let width = bounds.width, height = bounds.height
        let swayPeriod = Self.cycle
        let breathePeriod = Self.cycle * 0.78
        func loop(_ keyPath: String, period: CFTimeInterval, cosine: Bool = false, _ value: @escaping (Double) -> Double) -> CAKeyframeAnimation {
            let steps = 48
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = (0...steps).map { step in
                let phase = Double(step) / Double(steps) * 2 * .pi
                return value(cosine ? cos(phase) : sin(phase))
            }
            animation.duration = period
            animation.repeatCount = .infinity
            animation.calculationMode = .linear
            animation.isRemovedOnCompletion = false
            return animation
        }
        imageSway.add(loop("transform.rotation.z", period: swayPeriod) { $0 * 2.5 * .pi / 180 }, forKey: "rotate")
        imageSway.add(loop("transform.translation.x", period: swayPeriod) { $0 * width * 0.06 }, forKey: "x")
        imageBreathe.add(loop("transform.scale", period: breathePeriod, cosine: true) { 1.02 + 0.08 * $0 }, forKey: "scale")
        imageBreathe.add(loop("transform.translation.y", period: breathePeriod, cosine: true) { $0 * height * 0.05 }, forKey: "y")
        glowOneX.add(loop("transform.translation.x", period: swayPeriod) { 60 * $0 }, forKey: "x")
        glowOne.add(loop("transform.translation.y", period: breathePeriod, cosine: true) { 40 * $0 }, forKey: "y")
        glowTwoX.add(loop("transform.translation.x", period: breathePeriod, cosine: true) { -50 * $0 }, forKey: "x")
        glowTwo.add(loop("transform.translation.y", period: swayPeriod) { -30 * $0 }, forKey: "y")
        // Share one clock so the loops stay in phase with each other.
        applyPause()
    }

    private func applyPause() {
        let paused = isPaused
        if paused, layer.speed != 0 {
            let time = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.speed = 0
            layer.timeOffset = time
        } else if !paused, layer.speed == 0 {
            let pausedTime = layer.timeOffset
            layer.speed = 1
            layer.timeOffset = 0
            layer.beginTime = 0
            layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - pausedTime
        }
    }
}

#endif
