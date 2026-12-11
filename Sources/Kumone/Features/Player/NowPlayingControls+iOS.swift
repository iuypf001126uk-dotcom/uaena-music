#if os(iOS)
import Combine
import UIKit

// The transport rows of the native iOS now-playing layouts. Each observes
// only the player values it shows.

/// One equal-width slot holding a control centred in it.
private func slot(_ view: UIView, alignment: UIControl.ContentHorizontalAlignment = .center) -> UIView {
    let container = UIView()
    view.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(view)
    var constraints = [
        view.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        view.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor),
    ]
    switch alignment {
    case .leading, .left: constraints.append(view.leadingAnchor.constraint(equalTo: container.leadingAnchor))
    case .trailing, .right: constraints.append(view.trailingAnchor.constraint(equalTo: container.trailingAnchor))
    default: constraints.append(view.centerXAnchor.constraint(equalTo: container.centerXAnchor))
    }
    NSLayoutConstraint.activate(constraints)
    return container
}

// MARK: - Classic row (`controls(showsSoundEffects:)`)

/// Like · shuffle (FM: dislike) · previous · play · next · AirPlay ·
/// [sound effects] · repeat (FM: the roaming mark), in equal-width slots so
/// the row fits any width. The like slot stays while a track is briefly
/// missing, so the others never shift.
final class NowPlayingClassicControlsRow: UIStackView {
    private let player = PlayerService.shared
    private let account = AccountStore.shared
    private var bag = CancellableBag()
    private let like = NowPlayingCircleButton(symbol: "heart", pointSize: 15)
    private let shuffle = NowPlayingCircleButton(symbol: "shuffle", pointSize: 14)
    private let trash = NowPlayingCircleButton(symbol: "trash", pointSize: 14)
    private let previous = NowPlayingCircleButton(symbol: "backward.fill", pointSize: 16)
    let play = NowPlayingPlayButton()
    private let nextButton = NowPlayingCircleButton(symbol: "forward.fill", pointSize: 16)
    let route = NowPlayingRoutePickerButton(diameter: 40, glyphSize: 15)
    let soundEffects = NowPlayingSoundEffectsButton(diameter: 40, glyphSize: 15)
    private let repeatButton = NowPlayingCircleButton(symbol: "repeat", pointSize: 14)
    private let fmMark = UIImageView(image: UIImage(systemName: "wave.3.right.circle.fill",
                                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 15)))
    private var shuffleSlot: UIView!
    private var trashSlot: UIView!
    private var previousSlot: UIView!
    private var repeatSlot: UIView!
    private var fmSlot: UIView!

    init(showsSoundEffects: Bool) {
        super.init(frame: .zero)
        axis = .horizontal
        distribution = .fillEqually
        alignment = .center
        fmMark.tintColor = UIColor.white.withAlphaComponent(0.5)
        fmMark.contentMode = .center
        fmMark.translatesAutoresizingMaskIntoConstraints = false
        fmMark.widthAnchor.constraint(equalToConstant: 40).isActive = true
        fmMark.heightAnchor.constraint(equalToConstant: 40).isActive = true
        addArrangedSubview(slot(like))
        trashSlot = slot(trash)
        shuffleSlot = slot(shuffle)
        previousSlot = slot(previous)
        addArrangedSubview(trashSlot)
        addArrangedSubview(shuffleSlot)
        addArrangedSubview(previousSlot)
        addArrangedSubview(slot(play))
        addArrangedSubview(slot(nextButton))
        addArrangedSubview(slot(route))
        if showsSoundEffects { addArrangedSubview(slot(soundEffects)) }
        fmSlot = slot(fmMark)
        repeatSlot = slot(repeatButton)
        addArrangedSubview(fmSlot)
        addArrangedSubview(repeatSlot)
        accessibilityIdentifier = "nowPlayingTransport"
        heightAnchor.constraint(equalToConstant: 58).isActive = true

        trash.accessibilityLabel = String(localized: "不喜欢")
        shuffle.accessibilityLabel = String(localized: "随机播放")
        previous.accessibilityLabel = String(localized: "上一首")
        nextButton.accessibilityLabel = String(localized: "下一首")
        repeatButton.accessibilityLabel = String(localized: "循环播放")
        like.addAction(UIAction { [weak self] _ in
            guard let id = self?.player.currentTrack?.id else { return }
            NowPlayingFeedback.tap()
            Task { await AccountStore.shared.toggleLike(trackID: id) }
        }, for: .touchUpInside)
        trash.addAction(UIAction { [weak self] _ in self?.player.fmTrash() }, for: .touchUpInside)
        shuffle.addAction(UIAction { [weak self] _ in self?.player.toggleShuffle() }, for: .touchUpInside)
        previous.addAction(UIAction { [weak self] _ in NowPlayingFeedback.tap(); self?.player.previous() }, for: .touchUpInside)
        play.addAction(UIAction { [weak self] _ in NowPlayingFeedback.tap(); self?.player.togglePlayPause() }, for: .touchUpInside)
        nextButton.addAction(UIAction { [weak self] _ in NowPlayingFeedback.tap(); self?.player.next() }, for: .touchUpInside)
        repeatButton.addAction(UIAction { [weak self] _ in self?.player.cycleRepeatMode() }, for: .touchUpInside)

        player.$isPlaying.sinkDistinctOnMain { [weak self] playing in self?.play.isPlaying = playing }.store(in: &bag)
        player.$isFMMode.sinkDistinctOnMain { [weak self] fm in self?.applyFM(fm) }.store(in: &bag)
        player.shuffleEnabledPublisher.sinkDistinctOnMain { [weak self] on in
            self?.shuffle.isActive = on
        }.store(in: &bag)
        player.$repeatMode.sinkDistinctOnMain { [weak self] mode in
            self?.repeatButton.setSymbol(mode == .one ? "repeat.1" : "repeat")
            self?.repeatButton.isActive = mode != .off
            self?.repeatButton.accessibilityValue = NowPlayingControlsText.repeatValue(mode)
        }.store(in: &bag)
        Publishers.CombineLatest(player.$currentTrack.map { $0?.id }, account.$likedTrackIDs)
            .sinkOnMain { [weak self] id, liked in self?.applyLike(id: id, liked: liked) }
            .store(in: &bag)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    /// Narrow columns (iPhone landscape, iPad portrait) can't fit nine 40pt
    /// circles: shrink the controls rather than let them overlap.
    override func layoutSubviews() {
        super.layoutSubviews()
        let slots = arrangedSubviews.filter { !$0.isHidden }
        guard !slots.isEmpty else { return }
        let slotWidth = bounds.width / CGFloat(slots.count)
        let scale = min(1, max(slotWidth - 2, 24) / 40)
        let transform = scale < 1 ? CGAffineTransform(scaleX: scale, y: scale) : .identity
        for slot in slots {
            for control in slot.subviews where control.transform != transform && (control as? UIControl)?.isTracking != true {
                control.transform = transform
            }
        }
    }

    private func applyFM(_ fm: Bool) {
        trashSlot.isHidden = !fm
        shuffleSlot.isHidden = fm
        previousSlot.isHidden = fm
        fmSlot.isHidden = !fm
        repeatSlot.isHidden = fm
    }

    private func applyLike(id: Int?, liked: Set<Int>) {
        like.isHidden = id == nil
        let isLiked = id.map { liked.contains($0) } ?? false
        like.setSymbol(isLiked ? "heart.fill" : "heart")
        like.isActive = isLiked
        like.accessibilityLabel = isLiked ? String(localized: "取消喜欢") : String(localized: "喜欢")
    }
}

enum NowPlayingControlsText {
    static func repeatValue(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: return String(localized: "不循环")
        case .all: return String(localized: "列表循环")
        case .one: return String(localized: "单曲循环")
        }
    }
}

extension PlayerService {
    /// `shuffleEnabled` as a publisher on both player flavours.
    var shuffleEnabledPublisher: AnyPublisher<Bool, Never> {
        $shuffleEnabled.eraseToAnyPublisher()
    }
}

// MARK: - Compact transport (`CompactTransportControls`)

/// Previous (FM: dislike) · play/pause · next as big bare glyphs.
final class NowPlayingCompactTransportRow: UIStackView {
    private let player = PlayerService.shared
    private var bag = CancellableBag()
    // 参考视频控制区：裸字形五键（随机·上一首·播放·下一首·循环），
    // 不再是三个玻璃圆钮；播放钮保留白色大圆盘突出。
    private let previous = NowPlayingGlyphButton(symbol: "backward.fill", pointSize: 27, weight: .semibold, tint: .white)
    private let play: NowPlayingPlayButton
    private let nextButton = NowPlayingGlyphButton(symbol: "forward.fill", pointSize: 27, weight: .semibold, tint: .white)
    private let shuffle = NowPlayingGlyphButton(symbol: "shuffle", pointSize: 17, weight: .semibold,
                                                tint: UIColor.white.withAlphaComponent(0.75))
    private let repeatButton = NowPlayingGlyphButton(symbol: "repeat", pointSize: 17, weight: .semibold,
                                                     tint: UIColor.white.withAlphaComponent(0.75))
    /// `.minimal`: the queue (leading) and order (trailing) buttons flank it.
    private let queue = NowPlayingGlyphButton(symbol: "list.bullet", pointSize: 20, weight: .semibold)
    private let order = NowPlayingGlyphButton(symbol: "repeat", pointSize: 19, weight: .semibold)
    var onQueue: (() -> Void)?

    init(minimal: Bool) {
        play = NowPlayingPlayButton(diameter: minimal ? 74 : 66, glyphSize: 26)
        super.init(frame: .zero)
        axis = .horizontal
        distribution = .fillEqually
        alignment = .fill
        if minimal {
            queue.contentAlignment = .leading
            queue.accessibilityLabel = String(localized: "播放列表")
            queue.accessibilityIdentifier = "immersivePlaylistButton"
            queue.addAction(UIAction { [weak self] _ in self?.onQueue?() }, for: .touchUpInside)
            addArrangedSubview(queue)
        } else {
            shuffle.accessibilityLabel = String(localized: "随机播放")
            shuffle.addAction(UIAction { [weak self] _ in self?.player.toggleShuffle() }, for: .touchUpInside)
            addArrangedSubview(slot(shuffle))
        }
        addArrangedSubview(slot(previous))
        addArrangedSubview(slot(play))
        addArrangedSubview(slot(nextButton))
        if minimal {
            order.contentAlignment = .trailing
            order.addAction(UIAction { [weak self] _ in self?.player.cyclePlaybackMode() }, for: .touchUpInside)
            addArrangedSubview(order)
        } else {
            repeatButton.accessibilityLabel = String(localized: "循环播放")
            repeatButton.addAction(UIAction { [weak self] _ in self?.player.cycleRepeatMode() }, for: .touchUpInside)
            addArrangedSubview(slot(repeatButton))
        }
        heightAnchor.constraint(equalToConstant: 72).isActive = true
        nextButton.accessibilityLabel = String(localized: "下一首")
        previous.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            NowPlayingFeedback.tap()
            if self.player.isFMMode { self.player.fmTrash() } else { self.player.previous() }
        }, for: .touchUpInside)
        play.addAction(UIAction { [weak self] _ in NowPlayingFeedback.tap(); self?.player.togglePlayPause() }, for: .touchUpInside)
        nextButton.addAction(UIAction { [weak self] _ in NowPlayingFeedback.tap(); self?.player.next() }, for: .touchUpInside)

        player.$isPlaying.sinkDistinctOnMain { [weak self] playing in
            self?.play.isPlaying = playing
        }.store(in: &bag)
        if !minimal {
            Publishers.CombineLatest(player.shuffleEnabledPublisher, player.$repeatMode)
                .sinkOnMain { [weak self] shuffled, mode in
                    guard let self else { return }
                    self.shuffle.tint = shuffled ? NativeTheme.accent : UIColor.white.withAlphaComponent(0.75)
                    self.repeatButton.setSymbol(mode == .one ? "repeat.1" : "repeat")
                    self.repeatButton.tint = mode != .off ? NativeTheme.accent : UIColor.white.withAlphaComponent(0.75)
                    self.repeatButton.accessibilityValue = NowPlayingControlsText.repeatValue(mode)
                }
                .store(in: &bag)
        }
        player.$isFMMode.sinkDistinctOnMain { [weak self] fm in
            self?.previous.setSymbol(fm ? "trash" : "backward.fill")
            self?.previous.accessibilityLabel = fm ? String(localized: "不喜欢") : String(localized: "上一首")
            self?.order.isHidden = false
            self?.order.alpha = fm ? 0 : 1
            self?.order.isUserInteractionEnabled = !fm
            self?.order.isAccessibilityElement = !fm
        }.store(in: &bag)
        if minimal {
            Publishers.CombineLatest(player.shuffleEnabledPublisher, player.$repeatMode)
                .sinkOnMain { [weak self] shuffled, mode in self?.applyOrder(shuffled: shuffled, mode: mode) }
                .store(in: &bag)
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    private func applyOrder(shuffled: Bool, mode: RepeatMode) {
        order.setSymbol(shuffled ? "shuffle" : (mode == .one ? "repeat.1" : "repeat"))
        order.tint = shuffled || mode != .off ? NativeTheme.accent : UIColor.white.withAlphaComponent(0.88)
        if shuffled {
            order.accessibilityLabel = String(localized: "随机播放")
        } else {
            switch mode {
            case .off: order.accessibilityLabel = String(localized: "顺序播放")
            case .all: order.accessibilityLabel = String(localized: "列表循环")
            case .one: order.accessibilityLabel = String(localized: "单曲循环")
            }
        }
    }
}


// MARK: - 音质徽标行（Apple Music 式，进度条下居中）

/// 徽标用 centerX 约束真正居中（旧版 stack 两侧空 UIView 无等宽约束，
/// 徽标被挤到左下，2026-12-12 真机反馈）。点按循环切换档位。
final class NowPlayingQualityBadgeRow: UIView {
    private let badge = UIButton(type: .system)
    private var bag = CancellableBag()
    override init(frame: CGRect) {
        super.init(frame: frame)
        badge.titleLabel?.font = .systemFont(ofSize: 11, weight: .semibold)
        badge.setTitleColor(UIColor.white.withAlphaComponent(0.85), for: .normal)
        badge.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        badge.layer.cornerRadius = 8
        badge.layer.cornerCurve = .continuous
        badge.contentEdgeInsets = UIEdgeInsets(top: 2, left: 8, bottom: 2, right: 8)
        badge.accessibilityLabel = String(localized: "播放音质，点按切换")
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        NSLayoutConstraint.activate([
            badge.centerXAnchor.constraint(equalTo: centerXAnchor),
            badge.topAnchor.constraint(equalTo: topAnchor),
            badge.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 20),
        ])
        update()
        badge.addAction(UIAction { [weak self] _ in
            let settings = SettingsManager.shared
            let all = AudioQuality.allCases
            let next = all[((all.firstIndex(of: settings.audioQuality) ?? 0) + 1) % all.count]
            settings.audioQuality = next
            self?.update()
            ToastCenter.shared.show(String(localized: "音质已切换为\(next.displayName)，实际以音源返回为准"))
        }, for: .touchUpInside)
        SettingsManager.shared.$audioQuality.sinkOnMain { [weak self] _ in self?.update() }.store(in: &bag)
    }
    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }
    private func update() { badge.setTitle(SettingsManager.shared.audioQuality.badge, for: .normal) }
}

// MARK: - Secondary row (`CompactSecondaryControls`)

/// Lyrics · AirPlay · sound effects · volume · queue, 44pt circles.
final class NowPlayingSecondaryControlsRow: UIStackView {
    private let player = PlayerService.shared
    private var bag = CancellableBag()
    // 底部工具区收进一条高透明玻璃胶囊（布局层提供胶囊底），
    // 钮本身不再套圆底，避免玻璃叠玻璃；只留图标+中文标签。
    let lyrics = NowPlayingCircleButton(symbol: "quote.bubble", pointSize: 18, diameter: 40, hitSize: 44,
                                        tint: UIColor.white.withAlphaComponent(0.9), circle: nil)
    let route = NowPlayingRoutePickerButton(diameter: 40, glyphSize: 18, tint: UIColor.white.withAlphaComponent(0.9),
                                            background: nil)
    let soundEffects = NowPlayingSoundEffectsButton(diameter: 40, glyphSize: 18, showsBackground: false)
    let volume = NowPlayingCircleButton(symbol: "speaker.wave.2", pointSize: 18, diameter: 40, hitSize: 44,
                                        tint: UIColor.white.withAlphaComponent(0.9), circle: nil)
    let queue = NowPlayingCircleButton(symbol: "list.bullet", pointSize: 18, diameter: 40, hitSize: 44,
                                       tint: UIColor.white.withAlphaComponent(0.9), circle: nil)
    /// 音质选择入口：点开「音源优选」半屏页。
    let quality = NowPlayingCircleButton(symbol: "dot.radiowaves.left.and.right", pointSize: 18, diameter: 40, hitSize: 44,
                                         tint: UIColor.white.withAlphaComponent(0.9), circle: nil)
    /// K 歌直达：听歌时点一下进 K 歌模式，当前歌曲不中断。
    let karaoke = NowPlayingCircleButton(symbol: "mic.fill", pointSize: 18, diameter: 40, hitSize: 44,
                                         tint: UIColor.white.withAlphaComponent(0.9), circle: nil)

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .horizontal
        distribution = .fillEqually
        alignment = .center
        // 每钮图标下中文小字标签，一眼知道功能，不让人猜。
        for (view, title) in [(lyrics, "歌词"), (route, "隔空"), (soundEffects, "音效"),
                              (quality, "音源"), (karaoke, "K歌"), (volume, "音量"),
                              (queue, "列表")] as [(UIView, String)] {
            addArrangedSubview(Self.labeledSlot(view, title: title))
        }
        route.accessibilityLabel = String(localized: "隔空播放")
        queue.accessibilityIdentifier = "nowPlayingQueueButton"
        quality.accessibilityLabel = String(localized: "音质选择")
        quality.accessibilityIdentifier = "nowPlayingQualityButton"
        quality.addAction(UIAction { [weak self] _ in
            guard let self, let presenter = window?.rootViewController else { return }
            var top = presenter
            while let presented = top.presentedViewController { top = presented }
            // 参考视频音质弹窗：各档勾选 + 切换音源入口，最高层呈现。
            let settings = SettingsManager.shared
            let alert = UIAlertController(title: String(localized: "播放音质"),
                                          message: String(localized: "实际音质以音源返回为准"),
                                          preferredStyle: .actionSheet)
            for qualityOption in AudioQuality.allCases {
                let mark = settings.audioQuality == qualityOption ? "✓ " : ""
                alert.addAction(UIAlertAction(title: mark + qualityOption.displayName, style: .default) { _ in
                    settings.audioQuality = qualityOption
                    ToastCenter.shared.show(String(localized: "音质已切换为\(qualityOption.displayName)"))
                })
            }
            alert.addAction(UIAlertAction(title: String(localized: "切换音源…"), style: .default) { _ in
                let sheet = UINavigationController(rootViewController: SourcePreferenceViewController())
                sheet.modalPresentationStyle = .pageSheet
                if let detent = sheet.sheetPresentationController {
                    detent.detents = [.medium(), .large()]
                    detent.prefersGrabberVisible = true
                }
                top.present(sheet, animated: true)
            })
            alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
            if let popover = alert.popoverPresentationController {
                popover.sourceView = quality
                popover.sourceRect = quality.bounds
            }
            top.present(alert, animated: true)
        }, for: .touchUpInside)
        karaoke.accessibilityLabel = String(localized: "K歌")
        karaoke.accessibilityIdentifier = "nowPlayingKaraokeButton"
        karaoke.addAction(UIAction { [weak self] _ in
            guard let presenter = self?.window?.rootViewController else { return }
            var top = presenter
            while let presented = top.presentedViewController { top = presented }
            let sheet = UINavigationController(rootViewController: KaraokeViewController())
            sheet.modalPresentationStyle = .pageSheet
            if let detent = sheet.sheetPresentationController {
                detent.detents = [.large()]
                detent.prefersGrabberVisible = true
            }
            top.present(sheet, animated: true)
        }, for: .touchUpInside)
        heightAnchor.constraint(equalToConstant: 58).isActive = true
        player.$volume.map(Self.volumeSymbol).removeDuplicates()
            .sinkOnMain { [weak self] symbol in self?.volume.setSymbol(symbol) }
            .store(in: &bag)
        apply(showsLyrics: false, showsQueue: false, showsVolume: false)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    static func volumeSymbol(_ volume: Float) -> String {
        if volume == 0 { return "speaker.slash" }
        if volume < 0.5 { return "speaker.wave.1" }
        return "speaker.wave.2"
    }

    private static func labeledSlot(_ view: UIView, title: String) -> UIView {
        let label = UILabel()
        label.text = String(localized: String.LocalizationValue(title))
        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.textColor = UIColor.white.withAlphaComponent(0.85)
        label.shadowColor = UIColor.black.withAlphaComponent(0.25)
        label.shadowOffset = CGSize(width: 0, height: 1)
        label.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [view, label])
        stack.axis = .vertical
        stack.spacing = 3
        stack.alignment = .center
        return slot(stack)
    }

    func apply(showsLyrics: Bool, showsQueue: Bool, showsVolume: Bool) {
        let lyricsOn = showsLyrics && !showsQueue
        lyrics.setSymbol(lyricsOn ? "quote.bubble.fill" : "quote.bubble")
        lyrics.isActive = lyricsOn
        lyrics.accessibilityLabel = showsLyrics ? String(localized: "显示封面") : String(localized: "显示歌词")
        volume.isActive = showsVolume
        volume.accessibilityLabel = showsVolume ? String(localized: "关闭音量控制") : String(localized: "显示音量控制")
        queue.isActive = showsQueue
        queue.accessibilityLabel = showsQueue ? String(localized: "关闭播放队列") : String(localized: "显示播放队列")
    }
}

// MARK: - Landscape transport (`landscapeTransportRow`)

/// Previous · play (50) · next · like, bottom-right of the karaoke page.
final class NowPlayingLandscapeTransportRow: UIStackView {
    private let player = PlayerService.shared
    private var bag = CancellableBag()
    private let previous = NowPlayingCircleButton(symbol: "backward.fill", pointSize: 18)
    private let play = NowPlayingPlayButton(diameter: 50, glyphSize: 20)
    private let nextButton = NowPlayingCircleButton(symbol: "forward.fill", pointSize: 18)
    private let like = NowPlayingCircleButton(symbol: "heart", pointSize: 20, tint: UIColor.white.withAlphaComponent(0.85), circle: nil)

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .horizontal
        spacing = 14
        alignment = .center
        for view in [previous, play, nextButton, like] as [UIView] { addArrangedSubview(view) }
        accessibilityIdentifier = "landscapeTransportRow"
        previous.accessibilityLabel = String(localized: "上一首")
        nextButton.accessibilityLabel = String(localized: "下一首")
        previous.addAction(UIAction { [weak self] _ in NowPlayingFeedback.tap(); self?.player.previous() }, for: .touchUpInside)
        play.addAction(UIAction { [weak self] _ in NowPlayingFeedback.tap(); self?.player.togglePlayPause() }, for: .touchUpInside)
        nextButton.addAction(UIAction { [weak self] _ in NowPlayingFeedback.tap(); self?.player.next() }, for: .touchUpInside)
        like.addAction(UIAction { [weak self] _ in
            guard let id = self?.player.currentTrack?.id else { return }
            NowPlayingFeedback.tap()
            Task { await AccountStore.shared.toggleLike(trackID: id) }
        }, for: .touchUpInside)
        player.$isPlaying.sinkDistinctOnMain { [weak self] playing in self?.play.isPlaying = playing }.store(in: &bag)
        Publishers.CombineLatest(player.$currentTrack.map { $0?.id }, AccountStore.shared.$likedTrackIDs)
            .sinkOnMain { [weak self] id, liked in
                guard let self else { return }
                // Keep the trailing slot so the transport never shifts.
                self.like.alpha = id == nil ? 0 : 1
                self.like.isUserInteractionEnabled = id != nil
                let isLiked = id.map { liked.contains($0) } ?? false
                self.like.setSymbol(isLiked ? "heart.fill" : "heart")
                self.like.isActive = isLiked
                self.like.accessibilityLabel = isLiked ? String(localized: "取消喜欢") : String(localized: "喜欢")
            }
            .store(in: &bag)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }
}

// MARK: - Like button (headers)

/// The 44pt heart of the compact headers (收藏 / 取消收藏).
final class NowPlayingLikeButton: NowPlayingGlyphButtonContainer {
    private var bag = CancellableBag()

    init(pointSize: CGFloat) {
        super.init(symbol: "heart", pointSize: pointSize)
        button.accessibilityIdentifier = "immersiveFavoriteButton"
        button.addAction(UIAction { _ in
            guard let id = PlayerService.shared.currentTrack?.id else { return }
            NowPlayingFeedback.tap()
            Task { await AccountStore.shared.toggleLike(trackID: id) }
        }, for: .touchUpInside)
        Publishers.CombineLatest(PlayerService.shared.$currentTrack.map { $0?.id }, AccountStore.shared.$likedTrackIDs)
            .sinkOnMain { [weak self] id, liked in
                guard let self else { return }
                let isLiked = id.map { liked.contains($0) } ?? false
                self.button.setSymbol(isLiked ? "heart.fill" : "heart")
                self.button.tint = isLiked ? NativeTheme.accent : UIColor.white.withAlphaComponent(0.88)
                self.button.accessibilityLabel = isLiked ? String(localized: "取消收藏") : String(localized: "收藏")
                self.isHidden = id == nil
            }
            .store(in: &bag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// A fixed 44pt square around a glyph button.
class NowPlayingGlyphButtonContainer: UIView {
    let button: NowPlayingGlyphButton

    init(symbol: String, pointSize: CGFloat) {
        button = NowPlayingGlyphButton(symbol: symbol, pointSize: pointSize, weight: .medium,
                                       tint: UIColor.white.withAlphaComponent(0.88))
        super.init(frame: .zero)
        addPinnedSubview(button)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 44),
            heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
#endif
