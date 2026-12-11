#if os(iOS)
import Combine
import UIKit

/// The iPhone mini player: the iOS 26 tab bar's bottom accessory, or the
/// floating capsule above the custom tab bar before iOS 26. Tapping (or
/// swiping up on) the track opens Now Playing.
///
/// In the accessory presentations the system owns the Liquid Glass surface,
/// so the view draws no background of its own (a second material would read
/// as a nested card).
final class IOSMiniPlayerView: UIView {
    enum Presentation {
        case bottomAccessory
        case inlineAccessory
        case legacyOverlay

        var isInline: Bool { self == .inlineAccessory }
    }

    var presentation: Presentation {
        didSet { if presentation != oldValue { applyPresentation() } }
    }

    private let player = PlayerService.shared
    private var bag = CancellableBag()

    private var surface: GlassSurfaceView?
    private let row = UIStackView()
    private let summary = SummaryControl()
    private let previousButton = IconButton(symbol: "backward.fill", pointSize: 17, weight: .semibold, tint: .secondaryLabel, hitSize: 48)
    private let playButton = IconButton(symbol: "play.fill", pointSize: 19, weight: .bold, tint: .label, hitSize: 48)
    private let nextButton = IconButton(symbol: "forward.fill", pointSize: 17, weight: .semibold, tint: .secondaryLabel, hitSize: 48)

    init(presentation: Presentation) {
        self.presentation = presentation
        super.init(frame: .zero)

        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 6
        row.addArrangedSubview(summary)

        if presentation == .legacyOverlay {
            // 播放胶囊内部排布：小封面+歌名歌手+上一首/播放/下一首
            // 全在胶囊内，切歌按钮不悬在外侧。
            let surface = GlassSurfaceView(shape: .capsule, material: .glass(interactive: true, fallback: .systemUltraThinMaterial))
            // 68pt 高胶囊（Theme.FloatingChrome.miniPlayerHeight），
            // 材质走 GlassSurfaceView 自动跟随全局透明度。
            surface.strokeColor = .dynamic(light: UIColor.white.withAlphaComponent(0.85),
                                           dark: UIColor.white.withAlphaComponent(0.45))
            surface.strokeWidth = 0.8
            surface.shadow = .init(color: UIColor.black.withAlphaComponent(0.08), radius: 8, offset: CGSize(width: 0, height: 3))
            self.surface = surface
            row.addArrangedSubview(previousButton)
            row.addArrangedSubview(playButton)
            row.addArrangedSubview(nextButton)
            surface.contentView.addPinnedSubview(row, insets: UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 8))
            addPinnedSubview(surface)
        } else {
            row.addArrangedSubview(previousButton)
            row.addArrangedSubview(playButton)
            row.addArrangedSubview(nextButton)
            addPinnedSubview(row, insets: UIEdgeInsets(top: 4, left: 12, bottom: 4, right: 6))
        }

        summary.addTarget(self, action: #selector(expand), for: .touchUpInside)
        summary.accessibilityHint = String(localized: "打开正在播放")
        summary.accessibilityIdentifier = "mini-player-now-playing"
        previousButton.accessibilityLabel = String(localized: "上一首")
        nextButton.accessibilityLabel = String(localized: "下一首")
        previousButton.addAction(UIAction { [weak self] _ in self?.player.previous() }, for: .touchUpInside)
        playButton.addAction(UIAction { [weak self] _ in self?.player.togglePlayPause(); self?.burstAtPlayButton() }, for: .touchUpInside)
        nextButton.addAction(UIAction { [weak self] _ in self?.player.next() }, for: .touchUpInside)

        // 上滑展开 + 左右滑切歌。cancelsTouchesInView=true：滑动成立后
        // 不再触发点按进播放页/按钮（此前 false，横滑也只判纵向，
        // 迷你条左右滑切歌没效果，2026-12-12 05:43 反馈）。
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.cancelsTouchesInView = true
        addGestureRecognizer(pan)
        // Finger trail across the glass + beat rain while playing.
        let trail = UIPanGestureRecognizer(target: self, action: #selector(handleTrail(_:)))
        trail.cancelsTouchesInView = false
        addGestureRecognizer(trail)
        startBeatRain()

        applyPresentation()
        observePlayer()

        if #available(iOS 26.0, *) {
            registerForTraitChanges([UITraitTabAccessoryEnvironment.self]) { (view: IOSMiniPlayerView, _) in
                view.updateAccessoryEnvironment()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var beatTimer: Timer?

    private func burstAtPlayButton() {
        guard let surface else { return }
        surface.particleBurst(at: surface.convert(playButton.center, from: playButton.superview),
                              intensity: 0.7)
    }

    @objc private func handleTrail(_ gesture: UIPanGestureRecognizer) {
        guard let surface else { return }
        surface.ripple(at: gesture.location(in: surface))
    }



    /// Raindrops on the glass while music plays (about one per beat at
    /// a typical tempo); stops with playback and honours the setting.
    private func startBeatRain() {
        beatTimer?.invalidate()
        beatTimer = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: true) { [weak self] _ in
            guard let self, let surface = self.surface, self.player.isPlaying,
                  SettingsManager.shared.glassRippleEnabled else { return }
            let x = CGFloat.random(in: 24...max(25, surface.bounds.width - 24))
            surface.ripple(at: CGPoint(x: x, y: surface.bounds.midY))
        }
    }

    // MARK: Placement

    /// The system reports no environment while it reparents the accessory
    /// (between the expanded and inline containers, and after the page hands
    /// it back). Keep the last reported placement through that window.
    private var lastKnownPlacementIsInline: Bool?

    @available(iOS 26.0, *)
    private func updateAccessoryEnvironment() {
        guard presentation != .legacyOverlay else { return }
        let placementIsInline: Bool?
        switch traitCollection.tabAccessoryEnvironment {
        case .inline: placementIsInline = true
        case .regular: placementIsInline = false
        default: placementIsInline = nil
        }
        if let placementIsInline { lastKnownPlacementIsInline = placementIsInline }
        let inline = NowPlayingPresentationMetrics.shouldUseInlineMiniPlayerLayout(
            placementIsInline: placementIsInline,
            lastKnownPlacementIsInline: lastKnownPlacementIsInline
        )
        presentation = inline ? .inlineAccessory : .bottomAccessory
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if #available(iOS 26.0, *), window != nil { updateAccessoryEnvironment() }
    }

    private func applyPresentation() {
        let inline = presentation.isInline
        previousButton.isHidden = inline
        nextButton.isHidden = inline
        summary.apply(inline: inline)
    }

    // MARK: Player

    private func observePlayer() {
        player.$currentTrack
            .sinkDistinctOnMain { [weak self] track in self?.show(track) }
            .store(in: &bag)
        player.$isPlaying
            .sinkDistinctOnMain { [weak self] playing in
                guard let self else { return }
                playButton.setSymbol(playing ? "pause.fill" : "play.fill")
                playButton.accessibilityLabel = playing ? String(localized: "暂停") : String(localized: "播放")
            }
            .store(in: &bag)
        player.$isFMMode
            .sinkDistinctOnMain { [weak self] fm in self?.previousButton.isEnabled = !fm }
            .store(in: &bag)
        // 播放时迷你条第二行显示当前歌词行（整行）；相声等直链
        // 曲目无歌词，显示专辑名与播放进度。
        player.lyricsCursor.$activeIndex
            .sinkDistinctOnMain { [weak self] _ in self?.refreshLyricLine() }
            .store(in: &bag)
        player.$lyrics
            .sinkDistinctOnMain { [weak self] _ in self?.refreshLyricLine() }
            .store(in: &bag)
        player.clock.$progress
            .map { Int($0) }
            .sinkDistinctOnMain { [weak self] _ in self?.refreshLyricLine() }
            .store(in: &bag)
    }

    private func refreshLyricLine() {
        guard let track = player.currentTrack else { return }
        if let index = player.lyricsCursor.activeIndex,
           let lines = player.lyrics?.lines, lines.indices.contains(index),
           !lines[index].text.isEmpty {
            summary.showSubtitle(lines[index].text)
        } else if DirectStreamRegistry.url(forTrackID: track.id) != nil {
            let progress = Int(player.progress)
            let total = Int(player.duration)
            summary.showSubtitle(
                "\(track.album.name) · \(progress / 60):\(String(format: "%02d", progress % 60))"
                + (total > 0 ? " / \(total / 60):\(String(format: "%02d", total % 60))" : ""))
        } else {
            summary.showSubtitle(track.playerSubtitle)
        }
    }

    private func show(_ track: Track?) {
        summary.show(track)
        refreshLyricLine()
        let title = track?.name ?? String(localized: "正在播放")
        if let artist = track?.playerSubtitle, !artist.isEmpty {
            summary.accessibilityLabel = "\(title)，\(artist)"
        } else {
            summary.accessibilityLabel = title
        }
    }

    // MARK: Expanding

    @objc private func expand() {
        player.showNowPlaying = true
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        let translation = pan.translation(in: self)
        switch pan.state {
        case .changed:
            // 横滑跟手小幅位移（纵向展开不位移，避免与上滑打架）。
            if abs(translation.x) > abs(translation.y) {
                let clamped = min(max(translation.x * 0.35, -36), 36)
                row.transform = CGAffineTransform(translationX: clamped, y: 0)
            }
        case .ended, .cancelled, .failed:
            UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.72,
                           initialSpringVelocity: 0.4,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.row.transform = .identity
            }
            guard pan.state == .ended else { return }
            let velocity = pan.velocity(in: self)
            if abs(translation.x) > abs(translation.y),
               abs(translation.x) > 48 || abs(velocity.x) > 500 {
                Haptics.selection()
                if translation.x < 0 || (abs(translation.x) <= 48 && velocity.x < 0) {
                    player.next()
                } else {
                    player.previous()
                }
                return
            }
            if NowPlayingPresentationMetrics.shouldExpandFromMiniPlayer(
                translation: translation.y,
                predictedTranslation: translation.y + NowPlayingGestureMath.projection(velocity: velocity.y)
            ) {
                expand()
            }
        default:
            break
        }
    }
}

/// Artwork plus title/artist, one tappable control.
private final class SummaryControl: UIControl {
    private let artwork = ArtworkImageView()
    private let artworkShadow = UIView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let labels = UIStackView()
    private var artworkSize: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button

        artwork.shape = .rounded(Theme.Radius.small)
        artwork.placeholderSymbolPointSize = 12
        artworkShadow.layer.shadowColor = UIColor.black.cgColor
        artworkShadow.layer.shadowOpacity = 0.15
        artworkShadow.layer.shadowRadius = 2
        artworkShadow.layer.shadowOffset = CGSize(width: 0, height: 1)
        artworkShadow.isUserInteractionEnabled = false
        artwork.isUserInteractionEnabled = false
        artworkShadow.addPinnedSubview(artwork)

        titleLabel.textColor = .label
        artistLabel.textColor = .secondaryLabel
        for label in [titleLabel, artistLabel] {
            label.numberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        labels.axis = .vertical
        labels.alignment = .leading
        labels.isUserInteractionEnabled = false
        labels.addArrangedSubview(titleLabel)
        labels.addArrangedSubview(artistLabel)

        artworkShadow.translatesAutoresizingMaskIntoConstraints = false
        labels.translatesAutoresizingMaskIntoConstraints = false
        addSubview(artworkShadow)
        addSubview(labels)
        artworkSize = artworkShadow.widthAnchor.constraint(equalToConstant: 44)
        NSLayoutConstraint.activate([
            artworkSize,
            artworkShadow.heightAnchor.constraint(equalTo: artworkShadow.widthAnchor),
            artworkShadow.leadingAnchor.constraint(equalTo: leadingAnchor),
            artworkShadow.topAnchor.constraint(equalTo: topAnchor),
            artworkShadow.bottomAnchor.constraint(equalTo: bottomAnchor),
            labels.leadingAnchor.constraint(equalTo: artworkShadow.trailingAnchor, constant: 8),
            labels.trailingAnchor.constraint(equalTo: trailingAnchor),
            labels.topAnchor.constraint(equalTo: topAnchor),
            labels.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
        ])
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }



    func apply(inline: Bool) {
        artworkSize.constant = inline ? 28 : 44
        titleLabel.font = .systemFont(ofSize: inline ? 10 : 15, weight: .semibold)
        artistLabel.font = .systemFont(ofSize: inline ? 8 : 12)
        labels.spacing = inline ? 2 : 3
    }

    func show(_ track: Track?) {
        titleLabel.text = track?.name ?? ""
        artistLabel.text = track?.playerSubtitle ?? ""
        artwork.setURL(track?.album.picUrl?.resizedImageURL(128))
    }

    /// 第二行：当前歌词行 / 相声专辑与进度 / 歌手名。
    func showSubtitle(_ text: String) {
        if artistLabel.text != text { artistLabel.text = text }
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }
}

/// Shared math for the Now Playing drag gestures.
enum NowPlayingGestureMath {
    /// Where a fling would come to rest (UIScrollView's normal deceleration),
    /// the UIKit equivalent of SwiftUI's `predictedEndTranslation`.
    static func projection(velocity: CGFloat, decelerationRate: CGFloat = UIScrollView.DecelerationRate.normal.rawValue) -> CGFloat {
        (velocity / 1000) * decelerationRate / (1 - decelerationRate)
    }
}
#endif
