#if os(iOS)
import Combine
import UIKit

/// 专业音效页（参考截图结构，高透明清玻璃配色）：歌曲卡、进度卡、
/// 大播放钮控制区、五功能方块、专业音乐音效预设网格、专业音乐调节
/// （升降调/变速）。所有控件接真实功能：预设走 EQ+空间/混响/压缩
/// DSP 链，升降调走音频 tap 变调，变速走 AVPlayer spectral 拉伸。
final class ProSoundEffectsViewController: UIViewController {
    private let settings = SettingsManager.shared
    private let player = PlayerService.shared
    private var bag = CancellableBag()
    private var timer: Timer?

    private static let accent = UIColor(red: 224 / 255, green: 32 / 255, blue: 44 / 255, alpha: 1)
    private let presets: [SoundEffectPreset] = [
        .appleMaster, .harmanFlagship, .poundingBass,
        .clearVocal, .spatial3D, .live,
        .vinylTube, .cinemaAtmos,
    ]
    private var presetButtons: [SoundEffectPreset: UIButton] = [:]

    private let artwork = ArtworkImageView()
    private let songTitle = UILabel()
    private let songArtist = UILabel()
    private let progressSlider = UISlider()
    private let elapsedLabel = UILabel()
    private let remainingLabel = UILabel()
    private let playButton = UIButton(type: .system)
    private let listTile = TileButton(symbol: "list.bullet", title: "列表")
    private let likeTile = TileButton(symbol: "heart", title: "喜欢")
    private let similarTile = TileButton(symbol: "sparkles", title: "相似")
    private let timerTile = TileButton(symbol: "moon.zzz.fill", title: "定时")
    private let orderTile = TileButton(symbol: "repeat", title: "顺序")
    private let presetBadge = UILabel()
    private let proSwitch = UISwitch()
    private let effectBody = UIStackView()
    private let carButton = UIButton(type: .system)
    private let adjustBadge = UILabel()
    private let pitchSlider = UISlider()
    private let pitchValueLabel = UILabel()
    private let rateSlider = UISlider()
    private let rateValueLabel = UILabel()
    private var pitchQuickButtons: [(value: Float, button: UIButton)] = []

    static func sheet() -> UIViewController {
        let controller = ProSoundEffectsViewController()
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = UIDevice.current.userInterfaceIdiom == .pad ? .formSheet : .pageSheet
        if let detent = navigation.sheetPresentationController {
            detent.detents = [.large()]
            detent.prefersGrabberVisible = true
        }
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: String(localized: "完成"),
            primaryAction: UIAction { [weak navigation] _ in navigation?.dismiss(animated: true) })
        return navigation
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "专业音效")
        navigationItem.largeTitleDisplayMode = .never
        installGlassBackdrop(inNavigationBar: true)
        view.accessibilityIdentifier = "proSoundEffectsPage"

        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let column = UIStackView()
        column.axis = .vertical
        column.spacing = 14
        column.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(column)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            column.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            column.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -16),
            column.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -28),
        ])

        column.addArrangedSubview(makeSongCard())
        column.addArrangedSubview(makeProgressCard())
        column.addArrangedSubview(makeControlRow())
        column.addArrangedSubview(makeTileRow())
        column.addArrangedSubview(makeEffectCard())
        column.addArrangedSubview(makeAdjustCard())

        observe()
        refreshAll()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refreshProgress()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed { timer?.invalidate() }
    }

    // MARK: Cards

    private func card() -> GlassSurfaceView {
        let surface = GlassSurfaceView(shape: .rounded(24),
                                       material: .glass(interactive: false, fallback: .systemUltraThinMaterial))
        surface.shadow = .init(color: UIColor.black.withAlphaComponent(0.14), radius: 16,
                               offset: CGSize(width: 0, height: 5))
        return surface
    }

    private func makeSongCard() -> UIView {
        let surface = card()
        artwork.shape = .rounded(14)
        artwork.translatesAutoresizingMaskIntoConstraints = false
        songTitle.font = .systemFont(ofSize: 21, weight: .bold)
        songTitle.textColor = .label
        songTitle.numberOfLines = 1
        songTitle.lineBreakMode = .byTruncatingTail
        songArtist.font = .systemFont(ofSize: 14, weight: .medium)
        songArtist.textColor = .secondaryLabel
        let labels = UIStackView(arrangedSubviews: [songTitle, songArtist])
        labels.axis = .vertical
        labels.spacing = 3
        let cycle = UIButton(type: .system)
        cycle.setImage(UIImage(systemName: "arrow.triangle.2.circlepath",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)),
                       for: .normal)
        cycle.tintColor = .secondaryLabel
        cycle.accessibilityLabel = String(localized: "切换播放顺序")
        cycle.addAction(UIAction { [weak self] _ in self?.cycleOrder() }, for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [artwork, labels, cycle])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 14
        surface.contentView.addPinnedSubview(row, insets: UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14))
        NSLayoutConstraint.activate([
            artwork.widthAnchor.constraint(equalToConstant: 62),
            artwork.heightAnchor.constraint(equalToConstant: 62),
            cycle.widthAnchor.constraint(equalToConstant: 44),
            cycle.heightAnchor.constraint(equalToConstant: 44),
        ])
        return surface
    }

    private func makeProgressCard() -> UIView {
        let surface = card()
        progressSlider.minimumValue = 0
        progressSlider.maximumValue = 1
        progressSlider.minimumTrackTintColor = .label
        progressSlider.maximumTrackTintColor = UIColor.label.withAlphaComponent(0.18)
        progressSlider.setThumbImage(Self.thumbImage(diameter: 16), for: .normal)
        progressSlider.accessibilityLabel = String(localized: "播放进度")
        progressSlider.addAction(UIAction { [weak self] _ in self?.scrubEnded() },
                                 for: [.touchUpInside, .touchUpOutside])
        for label in [elapsedLabel, remainingLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            label.textColor = .secondaryLabel
        }
        remainingLabel.textAlignment = .right
        let times = UIStackView(arrangedSubviews: [elapsedLabel, remainingLabel])
        times.axis = .horizontal
        times.distribution = .fillEqually
        let stack = UIStackView(arrangedSubviews: [progressSlider, times])
        stack.axis = .vertical
        stack.spacing = 2
        surface.contentView.addPinnedSubview(stack, insets: UIEdgeInsets(top: 10, left: 16, bottom: 12, right: 16))
        progressSlider.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return surface
    }

    private func makeControlRow() -> UIView {
        let previous = squareButton(symbol: "backward.fill", label: "上一首") { [weak self] in
            self?.player.previous()
        }
        let next = squareButton(symbol: "forward.fill", label: "下一首") { [weak self] in
            self?.player.next()
        }
        playButton.backgroundColor = Self.accent
        playButton.tintColor = .white
        playButton.layer.cornerRadius = 42
        playButton.layer.cornerCurve = .continuous
        playButton.layer.shadowColor = Self.accent.cgColor
        playButton.layer.shadowOpacity = 0.45
        playButton.layer.shadowRadius = 18
        playButton.layer.shadowOffset = CGSize(width: 0, height: 6)
        playButton.accessibilityLabel = String(localized: "播放或暂停")
        playButton.addAction(UIAction { [weak self] _ in self?.player.togglePlayPause() },
                             for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [previous, playButton, next])
        row.axis = .horizontal
        row.alignment = .center
        row.distribution = .equalSpacing
        NSLayoutConstraint.activate([
            playButton.widthAnchor.constraint(equalToConstant: 84),
            playButton.heightAnchor.constraint(equalToConstant: 84),
        ])
        let container = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
            row.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            row.widthAnchor.constraint(lessThanOrEqualToConstant: 330),
            row.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 24),
            row.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -24),
        ])
        return container
    }

    private func squareButton(symbol: String, label: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        var config = GlassStyle.buttonConfiguration()
        config.image = UIImage(systemName: symbol,
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold))
        config.baseForegroundColor = .label
        config.cornerStyle = .large
        button.configuration = config
        button.accessibilityLabel = String(localized: String.LocalizationValue(label))
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 76),
            button.heightAnchor.constraint(equalToConstant: 64),
        ])
        return button
    }

    private func makeTileRow() -> UIView {
        listTile.onTap = { [weak self] in self?.presentQueue() }
        likeTile.onTap = { [weak self] in
            guard let id = self?.player.currentTrack?.id else { return }
            Task { await AccountStore.shared.toggleLike(trackID: id) }
        }
        similarTile.onTap = { [weak self] in self?.playSimilar() }
        timerTile.menu = NowPlayingTrackMenu.sleepTimerMenu()
        timerTile.showsMenuAsPrimaryAction = true
        orderTile.onTap = { [weak self] in self?.cycleOrder() }
        let row = UIStackView(arrangedSubviews: [listTile, likeTile, similarTile, timerTile, orderTile])
        row.axis = .horizontal
        row.spacing = 10
        row.distribution = .fillEqually
        row.heightAnchor.constraint(equalToConstant: 72).isActive = true
        return row
    }

    private func makeEffectCard() -> UIView {
        let surface = card()
        let title = sectionTitle(symbol: "slider.vertical.3", text: "专业音乐音效")
        presetBadge.font = .systemFont(ofSize: 12, weight: .bold)
        presetBadge.textColor = .white
        presetBadge.backgroundColor = Self.accent
        presetBadge.textAlignment = .center
        presetBadge.layer.cornerRadius = 11
        presetBadge.layer.cornerCurve = .continuous
        presetBadge.clipsToBounds = true
        let chevron = UIButton(type: .system)
        chevron.setImage(UIImage(systemName: "chevron.up",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)),
                         for: .normal)
        chevron.tintColor = .secondaryLabel
        chevron.accessibilityLabel = String(localized: "折叠或展开音效")
        chevron.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let collapse = !self.effectBody.isHidden
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25) {
                self.effectBody.isHidden = collapse
                chevron.transform = collapse ? CGAffineTransform(rotationAngle: .pi) : .identity
            }
        }, for: .touchUpInside)
        proSwitch.onTintColor = Self.accent
        proSwitch.accessibilityLabel = String(localized: "专业音效总开关")
        proSwitch.addAction(UIAction { [weak self] _ in
            self?.settings.proSoundEnabled = self?.proSwitch.isOn ?? true
        }, for: .valueChanged)
        let header = UIStackView(arrangedSubviews: [title, presetBadge, UIView(), chevron, proSwitch])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 8

        effectBody.axis = .vertical
        effectBody.spacing = 10
        var rowButtons: [UIButton] = []
        for preset in presets {
            let button = presetButton(preset)
            presetButtons[preset] = button
            rowButtons.append(button)
            if rowButtons.count == 3 {
                effectBody.addArrangedSubview(gridRow(rowButtons))
                rowButtons = []
            }
        }
        if !rowButtons.isEmpty {
            while rowButtons.count < 3 { rowButtons.append(UIButton()) }
            effectBody.addArrangedSubview(gridRow(rowButtons))
        }

        carButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.settings.carSoundOptimize.toggle()
        }, for: .touchUpInside)
        let eqButton = UIButton(type: .system)
        var eqConfig = GlassStyle.buttonConfiguration()
        eqConfig.title = String(localized: "详细 EQ")
        eqConfig.baseForegroundColor = .label
        eqConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var attributes = $0
            attributes.font = .systemFont(ofSize: 14, weight: .semibold)
            return attributes
        }
        eqButton.configuration = eqConfig
        eqButton.addAction(UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(
                SoundEffectsViewController(initialSection: .equalizer), animated: true)
        }, for: .touchUpInside)
        let carRow = UIStackView(arrangedSubviews: [carButton, eqButton])
        carRow.axis = .horizontal
        carRow.spacing = 10
        carButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
        effectBody.addArrangedSubview(carRow)
        carRow.heightAnchor.constraint(equalToConstant: 48).isActive = true

        let stack = UIStackView(arrangedSubviews: [header, effectBody])
        stack.axis = .vertical
        stack.spacing = 14
        surface.contentView.addPinnedSubview(stack, insets: UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
        presetBadge.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return surface
    }

    private func makeAdjustCard() -> UIView {
        let surface = card()
        let title = sectionTitle(symbol: "wrench.and.screwdriver.fill", text: "专业音乐调节")
        adjustBadge.font = .systemFont(ofSize: 12, weight: .semibold)
        adjustBadge.textColor = .secondaryLabel
        adjustBadge.backgroundColor = UIColor.label.withAlphaComponent(0.08)
        adjustBadge.textAlignment = .center
        adjustBadge.layer.cornerRadius = 11
        adjustBadge.layer.cornerCurve = .continuous
        adjustBadge.clipsToBounds = true
        let header = UIStackView(arrangedSubviews: [title, adjustBadge, UIView()])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 8

        let note = UILabel()
        note.text = String(localized: "升降调与变速实时生效，互不影响")
        note.font = .systemFont(ofSize: 13)
        note.textColor = .secondaryLabel
        let reset = UIButton(type: .system)
        var resetConfig = GlassStyle.buttonConfiguration()
        resetConfig.title = String(localized: "一键恢复默认")
        resetConfig.baseForegroundColor = .label
        reset.configuration = resetConfig
        reset.addAction(UIAction { [weak self] _ in
            self?.settings.pitchSemitones = 0
            self?.player.setPlaybackRate(1)
            self?.refreshAdjust()
        }, for: .touchUpInside)
        let noteRow = UIStackView(arrangedSubviews: [note, reset])
        noteRow.axis = .horizontal
        noteRow.alignment = .center
        noteRow.spacing = 10

        let pitchTitle = adjustTitle("升降调（变调不变速）", value: pitchValueLabel)
        let pitchRow = sliderRow(slider: pitchSlider, minus: { [weak self] in self?.stepPitch(-1) },
                                 plus: { [weak self] in self?.stepPitch(1) })
        pitchSlider.minimumValue = -6
        pitchSlider.maximumValue = 6
        pitchSlider.accessibilityLabel = String(localized: "升降调")
        pitchSlider.addAction(UIAction { [weak self] _ in
            self?.settings.pitchSemitones = (self?.pitchSlider.value ?? 0).rounded()
            self?.refreshAdjust()
        }, for: .valueChanged)
        let quickRow = UIStackView()
        quickRow.axis = .horizontal
        quickRow.spacing = 10
        quickRow.distribution = .fillEqually
        for (value, text) in [(Float(0), "原调 0"), (Float(-2), "降 2 键"), (Float(2), "升 2 键")] {
            let button = UIButton(type: .system)
            button.setTitle(String(localized: String.LocalizationValue(text)), for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
            button.layer.cornerRadius = 14
            button.layer.cornerCurve = .continuous
            button.addAction(UIAction { [weak self] _ in
                self?.settings.pitchSemitones = value
                self?.refreshAdjust()
            }, for: .touchUpInside)
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            pitchQuickButtons.append((value, button))
            quickRow.addArrangedSubview(button)
        }

        let rateTitle = adjustTitle("播放速度（变速不变调）", value: rateValueLabel)
        let rateRow = sliderRow(slider: rateSlider, minus: { [weak self] in self?.stepRate(-0.1) },
                                plus: { [weak self] in self?.stepRate(0.1) })
        rateSlider.minimumValue = 0.5
        rateSlider.maximumValue = 2
        rateSlider.accessibilityLabel = String(localized: "播放速度")
        rateSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.player.setPlaybackRate((self.rateSlider.value * 20).rounded() / 20)
            self.refreshAdjust()
        }, for: .valueChanged)

        let stack = UIStackView(arrangedSubviews: [
            header, noteRow, pitchTitle, pitchRow, quickRow, rateTitle, rateRow,
        ])
        stack.axis = .vertical
        stack.spacing = 12
        surface.contentView.addPinnedSubview(stack, insets: UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
        adjustBadge.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return surface
    }

    // MARK: Pieces

    private func sectionTitle(symbol: String, text: String) -> UIView {
        let icon = UIImageView(image: UIImage(systemName: symbol,
                                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)))
        icon.tintColor = Self.accent
        let label = UILabel()
        label.text = String(localized: String.LocalizationValue(text))
        label.font = .systemFont(ofSize: 17, weight: .bold)
        label.textColor = .label
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 6
        return row
    }

    private func adjustTitle(_ text: String, value: UILabel) -> UIView {
        let label = UILabel()
        label.text = String(localized: String.LocalizationValue(text))
        label.font = .systemFont(ofSize: 15, weight: .bold)
        label.textColor = .label
        value.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        value.textColor = Self.accent
        value.textAlignment = .right
        let row = UIStackView(arrangedSubviews: [label, value])
        row.axis = .horizontal
        row.alignment = .center
        return row
    }

    private func sliderRow(slider: UISlider, minus: @escaping () -> Void,
                           plus: @escaping () -> Void) -> UIView {
        slider.minimumTrackTintColor = Self.accent
        slider.maximumTrackTintColor = UIColor.label.withAlphaComponent(0.16)
        slider.setThumbImage(Self.thumbImage(diameter: 26, wide: true), for: .normal)
        func stepButton(_ symbol: String, _ action: @escaping () -> Void) -> UIButton {
            let button = UIButton(type: .system)
            var config = GlassStyle.buttonConfiguration()
            config.image = UIImage(systemName: symbol,
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold))
            config.baseForegroundColor = .label
            config.cornerStyle = .large
            button.configuration = config
            button.addAction(UIAction { _ in action() }, for: .touchUpInside)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 48),
                button.heightAnchor.constraint(equalToConstant: 44),
            ])
            return button
        }
        let row = UIStackView(arrangedSubviews: [stepButton("minus", minus), slider, stepButton("plus", plus)])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        return row
    }

    private func gridRow(_ buttons: [UIButton]) -> UIStackView {
        let row = UIStackView(arrangedSubviews: buttons)
        row.axis = .horizontal
        row.spacing = 10
        row.distribution = .fillEqually
        row.heightAnchor.constraint(equalToConstant: 50).isActive = true
        return row
    }

    private func presetButton(_ preset: SoundEffectPreset) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(preset.displayName, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .semibold)
        button.titleLabel?.numberOfLines = 2
        button.titleLabel?.textAlignment = .center
        button.layer.cornerRadius = 16
        button.layer.cornerCurve = .continuous
        button.accessibilityLabel = preset.displayName
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if !self.settings.proSoundEnabled { self.settings.proSoundEnabled = true }
            self.settings.selectSoundEffect(preset)
        }, for: .touchUpInside)
        return button
    }

    private static func thumbImage(diameter: CGFloat, wide: Bool = false) -> UIImage {
        let size = CGSize(width: wide ? diameter * 1.5 : diameter, height: diameter)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill()
            context.cgContext.setShadow(offset: CGSize(width: 0, height: 1), blur: 3,
                                        color: UIColor.black.withAlphaComponent(0.25).cgColor)
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size),
                         cornerRadius: diameter / 2).fill()
        }
    }

    // MARK: Actions

    private func scrubEnded() {
        guard player.duration > 0 else { return }
        player.seek(to: TimeInterval(progressSlider.value) * player.duration)
    }

    private func cycleOrder() {
        player.cyclePlaybackMode()
        refreshTiles()
    }

    private func presentQueue() {
        let sheet = NowPlayingQueueSheetController(colors: .fallback)
        if let detent = sheet.sheetPresentationController {
            detent.detents = [.medium(), .large()]
            detent.prefersGrabberVisible = true
        }
        present(sheet, animated: true)
    }

    private func playSimilar() {
        guard let track = player.currentTrack else { return }
        similarTile.isEnabled = false
        Task { @MainActor [weak self] in
            defer { self?.similarTile.isEnabled = true }
            do {
                let similar = try await MusicAPI.similarSongs(id: track.id)
                guard !similar.isEmpty else {
                    ToastCenter.shared.show(String(localized: "没有找到相似歌曲"))
                    return
                }
                self?.player.play(tracks: similar, source: .none, startAt: similar.first)
                ToastCenter.shared.show(String(localized: "已播放相似歌曲"))
            } catch {
                ToastCenter.shared.show(String(localized: "相似歌曲加载失败"))
            }
        }
    }

    private func stepPitch(_ delta: Float) {
        settings.pitchSemitones = min(max(settings.pitchSemitones + delta, -6), 6)
        refreshAdjust()
    }

    private func stepRate(_ delta: Float) {
        player.setPlaybackRate(min(max(player.playbackRate + delta, 0.5), 2))
        refreshAdjust()
    }

    // MARK: Refresh

    private func observe() {
        player.$currentTrack.sinkOnMain { [weak self] _ in
            DispatchQueue.main.async { self?.refreshAll() }
        }.store(in: &bag)
        player.$isPlaying.sinkDistinctOnMain { [weak self] _ in
            DispatchQueue.main.async { self?.refreshPlay() }
        }.store(in: &bag)
        Publishers.CombineLatest3(settings.$soundEffectPreset, settings.$proSoundEnabled,
                                  settings.$carSoundOptimize)
            .sinkOnMain { [weak self] _, _, _ in
                DispatchQueue.main.async { self?.refreshEffects() }
            }.store(in: &bag)
        Publishers.CombineLatest(player.$currentTrack.map { $0?.id }, AccountStore.shared.$likedTrackIDs)
            .sinkOnMain { [weak self] _, _ in
                DispatchQueue.main.async { self?.refreshTiles() }
            }.store(in: &bag)
    }

    private func refreshAll() {
        let track = player.currentTrack
        songTitle.text = track?.name ?? String(localized: "未在播放")
        songArtist.text = track?.artistNames ?? ""
        artwork.setURL(track?.album.picUrl?.resizedImageURL(256))
        refreshPlay()
        refreshProgress()
        refreshTiles()
        refreshEffects()
        refreshAdjust()
    }

    private func refreshPlay() {
        playButton.setImage(
            UIImage(systemName: player.isPlaying ? "pause.fill" : "play.fill",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .bold)),
            for: .normal)
    }

    private func refreshProgress() {
        guard !progressSlider.isTracking else { return }
        let duration = player.duration
        let progress = player.progress
        progressSlider.value = duration > 0 ? Float(min(max(progress / duration, 0), 1)) : 0
        elapsedLabel.text = Formatters.duration(progress)
        remainingLabel.text = "-" + Formatters.duration(max(duration - progress, 0))
    }

    private func refreshTiles() {
        let count = player.queue.count
        listTile.setTitle(count > 0 ? "列表 \(count)" : "列表")
        let liked = player.currentTrack.map { AccountStore.shared.likedTrackIDs.contains($0.id) } ?? false
        likeTile.setSymbol(liked ? "heart.fill" : "heart", active: liked)
        let orderText: String
        if player.shuffleEnabled {
            orderText = "随机"
            orderTile.setSymbol("shuffle", active: true)
        } else {
            switch player.repeatMode {
            case .off: orderText = "顺序"; orderTile.setSymbol("repeat", active: false)
            case .all: orderText = "循环"; orderTile.setSymbol("repeat", active: true)
            case .one: orderText = "单曲"; orderTile.setSymbol("repeat.1", active: true)
            }
        }
        orderTile.setTitle(orderText)
        timerTile.setSymbol(player.sleepTimer.state.isActive ? "moon.zzz.fill" : "moon.zzz",
                            active: player.sleepTimer.state.isActive)
    }

    private func refreshEffects() {
        proSwitch.setOn(settings.proSoundEnabled, animated: false)
        let current = settings.soundEffectPreset
        presetBadge.text = "  \(current.displayName)  "
        for (preset, button) in presetButtons {
            let selected = preset == current && settings.proSoundEnabled
            button.backgroundColor = selected
                ? Self.accent
                : UIColor.label.withAlphaComponent(0.07)
            button.setTitleColor(selected ? .white : .label, for: .normal)
            button.layer.borderWidth = selected ? 0 : 0.5
            button.layer.borderColor = UIColor.label.withAlphaComponent(0.1).cgColor
            button.alpha = settings.proSoundEnabled ? 1 : 0.55
        }
        var config = GlassStyle.buttonConfiguration()
        config.image = UIImage(systemName: "car.fill",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        config.title = String(localized: "车载音响优化")
        config.subtitle = settings.carSoundOptimize
            ? String(localized: "开启") : String(localized: "关闭")
        config.baseForegroundColor = settings.carSoundOptimize ? Self.accent : .label
        config.imagePadding = 8
        carButton.configuration = config
        carButton.contentHorizontalAlignment = .leading
    }

    private func refreshAdjust() {
        let pitch = settings.pitchSemitones
        pitchSlider.value = pitch
        pitchValueLabel.text = pitch == 0
            ? String(localized: "原调")
            : (pitch > 0 ? "+\(Int(pitch)) 半音" : "\(Int(pitch)) 半音")
        for (value, button) in pitchQuickButtons {
            let selected = value == pitch
            button.backgroundColor = selected ? Self.accent : UIColor.label.withAlphaComponent(0.07)
            button.setTitleColor(selected ? .white : .label, for: .normal)
        }
        let rate = player.playbackRate
        rateSlider.value = rate
        rateValueLabel.text = String(format: "%.2gx", rate)
        let pitchText = pitch == 0 ? String(localized: "原调") : "\(pitch > 0 ? "+" : "")\(Int(pitch)) 半音"
        adjustBadge.text = "  \(pitchText) · \(String(format: "%.2gx", rate))  "
    }
}

/// 五功能方块：玻璃底 + 图标 + 中文标签。
private final class TileButton: UIButton {
    private let iconView = UIImageView()
    private let titleLabelView = UILabel()
    var onTap: (() -> Void)?

    init(symbol: String, title: String) {
        super.init(frame: .zero)
        backgroundColor = UIColor.label.withAlphaComponent(0.06)
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.label.withAlphaComponent(0.1).cgColor
        iconView.contentMode = .center
        iconView.tintColor = .label
        titleLabelView.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabelView.textColor = .label
        titleLabelView.textAlignment = .center
        titleLabelView.numberOfLines = 1
        titleLabelView.adjustsFontSizeToFitWidth = true
        titleLabelView.minimumScaleFactor = 0.8
        let stack = UIStackView(arrangedSubviews: [iconView, titleLabelView])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 5
        stack.isUserInteractionEnabled = false
        addPinnedSubview(stack, insets: UIEdgeInsets(top: 10, left: 4, bottom: 10, right: 4))
        setSymbol(symbol, active: false)
        setTitle(title)
        addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setSymbol(_ symbol: String, active: Bool) {
        iconView.image = UIImage(systemName: symbol,
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold))
        iconView.tintColor = active
            ? UIColor(red: 224 / 255, green: 32 / 255, blue: 44 / 255, alpha: 1)
            : .label
    }

    func setTitle(_ title: String) {
        titleLabelView.text = String(localized: String.LocalizationValue(title))
        accessibilityLabel = titleLabelView.text
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.7 : 1 }
    }
}
#endif
