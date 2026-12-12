#if os(iOS)
import Combine
import Network
import UIKit

/// 音源优选（音质选择页）：当前歌曲的来源/音质、音源模式、Wi-Fi/蜂窝
/// 双期望音质、优先全景声，以及按音源分组的档位查询与切换。
///
/// 查询都是真查：网易云走 `MusicAPI.songURL(level:)`（含 sky 全景声 /
/// jymaster 母带档位，实际返回档位以接口 `level` 为准）；其余官方平台
/// 的现有取流接口（`PlatformAdapter.songURL`）不带音质参数，只查标准档，
/// 更高档位如实显示「当前音乐平台暂不支持此功能」；自定义源走
/// `CustomSourceStore.unblockProviders(quality:)` 的竞速 provider 真实
/// 取链，脚本未声明的档位不查、未标注的实际音质不假标。查到的地址再
/// 用 Range 请求探测格式/大小/吞吐，估算码率与预计加载时间。
///
/// 切换播放的限制（现有 `PlayerService` 没有公开的指定 URL/指定音源
/// 切源接口，本页不改它）：点选后以该档位临时设置 `audioQuality` 并
/// `playTrack` 重新取流，再 seek 回原进度附近——非无缝切换，进度尽量
/// 保留；实际走的源以顶部「当前来源」实测显示为准（官方优先、官方无
/// 地址或仅试听时已启用自定义源竞速，与现有播放链路一致）。临时档位
/// 只影响当前歌曲，切换后恢复，不改 Wi-Fi/蜂窝期望。
final class SourcePreferenceViewController: UIViewController {

    // MARK: - 档位与分组模型

    /// 分组列表里的音质条目（顺序即展示顺序）。
    private enum EntryTier: String, CaseIterable {
        case master, atmos, hires, lossless, exhigh, standard

        var displayName: String {
            switch self {
            case .master: return String(localized: "母带")
            case .atmos: return String(localized: "全景声")
            case .hires: return "Hi-Res"
            case .lossless: return String(localized: "无损")
            case .exhigh: return String(localized: "极高")
            case .standard: return String(localized: "标准")
            }
        }

        /// 排名分（越大越好）；优先全景声时全景声排到母带之上。
        func rank(preferAtmos: Bool) -> Double {
            switch self {
            case .master: return preferAtmos ? 58 : 60
            case .atmos: return preferAtmos ? 62 : 55
            case .hires: return 50
            case .lossless: return 40
            case .exhigh: return 30
            case .standard: return 10
            }
        }

        /// 现有播放链路能表达的档位（母带/全景声落到 Hi-Res 请求，
        /// 自定义源再由 LXQuality 落到 master 最高档竞速）。
        var audioQuality: AudioQuality {
            switch self {
            case .master, .atmos, .hires: return .hires
            case .lossless: return .lossless
            case .exhigh: return .exhigh
            case .standard: return .standard
            }
        }

        /// 网易云 `songURL` 的 level 参数。
        var neteaseLevel: String {
            switch self {
            case .master: return "jymaster"
            case .atmos: return "sky"
            case .hires: return "hires"
            case .lossless: return "lossless"
            case .exhigh: return "exhigh"
            case .standard: return "standard"
            }
        }

        /// 自定义源（LX）声明里对应的 quality key。
        var lxKeys: Set<String> {
            switch self {
            case .master: return ["master"]
            case .atmos: return ["atmos", "atmos_plus"]
            case .hires: return ["hires", "flac24bit"]
            case .lossless: return ["flac", "flac24bit"]
            case .exhigh: return ["320k"]
            case .standard: return ["128k"]
            }
        }

        /// 网易云实际返回 level 对应的条目档位（higher 介于极高与标准之间）。
        static func fromNeteaseLevel(_ level: String) -> (tier: EntryTier, rank: Double)? {
            switch level {
            case "jymaster": return (.master, 60)
            case "sky": return (.atmos, 55)
            case "hires": return (.hires, 50)
            case "lossless": return (.lossless, 40)
            case "exhigh": return (.exhigh, 30)
            case "higher": return (.exhigh, 20)
            case "standard": return (.standard, 10)
            default: return nil
            }
        }

        static func displayName(forNeteaseLevel level: String) -> String {
            switch level {
            case "jymaster": return String(localized: "母带")
            case "sky": return String(localized: "全景声")
            case "hires": return "Hi-Res"
            case "lossless": return String(localized: "无损")
            case "exhigh": return String(localized: "极高")
            case "higher": return String(localized: "较高")
            case "standard": return String(localized: "标准")
            default: return level
            }
        }
    }

    private enum GroupKind {
        case official(MusicPlatform)
        case custom(CustomSourceItem)

        var isCustom: Bool {
            if case .custom = self { return true }
            return false
        }
    }

    private struct SourceGroup {
        let id: String
        let title: String
        let note: String
        let isEnabled: Bool
        let kind: GroupKind
    }

    private struct EntryResult {
        let detail: String
        /// 排名分：网易云按实际返回档位，其余按查询档位（未标注实际音质）。
        let rank: Double
        /// 文件头探针实测低于标称档位：详情红字标出，排名按实测降。
        var isMismatch: Bool = false
    }

    private enum EntryState {
        case notQueried
        case querying
        case available(EntryResult)
        case unsupported(String)
        case failed(String)
    }

    // MARK: - 状态

    private let settings = SettingsManager.shared
    private let player = PlayerService.shared
    private var cancellables: Set<AnyCancellable> = []
    private var groups: [SourceGroup] = []
    private var states: [String: EntryState] = [:]
    private var queriedTrackID: Int?
    private var isSwitching = false

    private enum NetworkKind: Equatable {
        case wifi, cellular, wired, offline, unknown

        var displayName: String {
            switch self {
            case .wifi: return "Wi-Fi"
            case .cellular: return String(localized: "蜂窝网络")
            case .wired: return String(localized: "有线网络")
            case .offline: return String(localized: "无网络")
            case .unknown: return String(localized: "未知")
            }
        }

        /// 期望音质按 Wi-Fi / 蜂窝两份存：非蜂窝都归 Wi-Fi 那份。
        var isCellular: Bool { self == .cellular }
    }

    private var networkKind: NetworkKind = .unknown
    private let pathMonitor = NWPathMonitor()

    // MARK: - 界面元素

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let songLabel = UILabel()
    private let artistLabel = UILabel()
    private let currentSourceLabel = UILabel()
    private let modePicker = UISegmentedControl(
        items: SourceMode.allCases.map(\.displayName))
    private let modeDescriptionLabel = UILabel()
    private let networkLabel = UILabel()
    private let wifiSlider = UISlider()
    private let cellularSlider = UISlider()
    private let wifiValueLabel = UILabel()
    private let cellularValueLabel = UILabel()
    private let wifiTitleLabel = UILabel()
    private let cellularTitleLabel = UILabel()
    private let atmosSwitch = UISwitch()
    private let bestButton = UIButton(type: .system)
    private let groupsStack = UIStackView()

    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { pathMonitor.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "音源优选")
        navigationItem.largeTitleDisplayMode = .never
        let done = UIBarButtonItem(
            title: String(localized: "完成"),
            primaryAction: UIAction { [weak self] _ in self?.finish() })
        done.tintColor = .systemRed
        let queryAll = UIBarButtonItem(
            image: UIImage(systemName: "magnifyingglass"),
            primaryAction: UIAction { [weak self] _ in self?.queryAllEntries() })
        queryAll.tintColor = .systemRed
        queryAll.accessibilityLabel = String(localized: "查询全部音源")
        navigationItem.rightBarButtonItems = [done, queryAll]
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        installGlassBackdrop(inNavigationBar: true) // 柔和渐变底，卡片半透明玻璃
        view.tintColor = .label
        view.accessibilityIdentifier = "sourcePreferencePage"

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 20),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -20),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -32),
        ])

        contentStack.spacing = 22
        contentStack.addArrangedSubview(makeModeCard())
        contentStack.addArrangedSubview(makeComprehensiveCard())
        contentStack.addArrangedSubview(makeQualityCard())
        contentStack.addArrangedSubview(makeBestButton())
        groupsStack.axis = .vertical
        groupsStack.spacing = 16
        contentStack.addArrangedSubview(groupsStack)
        contentStack.addArrangedSubview(makeFootnote())

        startNetworkMonitor()
        observeState()
        refreshAll()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshAll()
    }

    private func finish() {
        if let navigation = navigationController,
           navigation.viewControllers.first !== self {
            navigation.popViewController(animated: true)
        } else {
            dismiss(animated: true)
        }
    }

    private func observeState() {
        player.$currentTrack
            .sink { [weak self] _ in DispatchQueue.main.async { self?.refreshAll() } }
            .store(in: &cancellables)
        player.$servedQuality
            .sink { [weak self] _ in DispatchQueue.main.async { self?.refreshHeader() } }
            .store(in: &cancellables)
        player.$unblockSource
            .sink { [weak self] _ in DispatchQueue.main.async { self?.refreshHeader() } }
            .store(in: &cancellables)
        CustomSourceStore.shared.$items
            .sink { [weak self] _ in DispatchQueue.main.async { self?.refreshGroups() } }
            .store(in: &cancellables)
        settings.$preferAtmos
            .sink { [weak self] _ in DispatchQueue.main.async { self?.refreshGroups() } }
            .store(in: &cancellables)
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let kind: NetworkKind
            if path.status != .satisfied {
                kind = .offline
            } else if path.usesInterfaceType(.cellular) {
                kind = .cellular
            } else if path.usesInterfaceType(.wifi) {
                kind = .wifi
            } else if path.usesInterfaceType(.wiredEthernet) {
                kind = .wired
            } else {
                kind = .unknown
            }
            DispatchQueue.main.async {
                guard let self, self.networkKind != kind else { return }
                self.networkKind = kind
                self.refreshNetworkLabels()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "source-preference.network"))
    }
}

// MARK: - 界面构建

extension SourcePreferenceViewController {

    /// 高透明玻璃卡片：半透明底 + 细描边，透明度跟随全局玻璃设置。
    private func makeCard() -> (card: UIView, stack: UIStackView) {
        let card = UIView()
        let alpha = 1 - settings.glassTransparency * 0.94
        card.backgroundColor = UIColor.systemBackground.withAlphaComponent(min(alpha + 0.25, 0.92))
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.5
        card.layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
        ])
        return (card, stack)
    }

    private func makeLabel(_ text: String, style: UIFont.TextStyle,
                           color: UIColor = .label, weight: UIFont.Weight = .regular) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: style)
        if weight != .regular {
            label.font = UIFont.systemFont(
                ofSize: label.font.pointSize, weight: weight)
        }
        label.textColor = color
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        return label
    }

    /// 视频结构：小节标题在卡片外（灰字），卡片内只放控件。
    private func makeSection(title: String, card: UIView) -> UIView {
        let header = makeLabel(title, style: .footnote, color: .secondaryLabel)
        let column = UIStackView(arrangedSubviews: [header, card])
        column.axis = .vertical
        column.spacing = 6
        return column
    }

    private func makeModeCard() -> UIView {
        let (card, stack) = makeCard()
        // 当前歌曲一行小字，不再单独大卡堆文字。
        songLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        songLabel.numberOfLines = 1
        songLabel.lineBreakMode = .byTruncatingTail
        artistLabel.font = .preferredFont(forTextStyle: .footnote)
        artistLabel.textColor = .secondaryLabel
        artistLabel.numberOfLines = 1
        currentSourceLabel.font = .preferredFont(forTextStyle: .footnote)
        currentSourceLabel.textColor = .secondaryLabel
        currentSourceLabel.numberOfLines = 1
        currentSourceLabel.lineBreakMode = .byTruncatingTail
        stack.addArrangedSubview(songLabel)
        stack.addArrangedSubview(artistLabel)
        stack.addArrangedSubview(currentSourceLabel)
        modePicker.selectedSegmentIndex = SourceMode.allCases
            .firstIndex(of: settings.sourceMode) ?? 0
        modePicker.accessibilityIdentifier = "sourceModePicker"
        modePicker.addAction(UIAction { [weak self] _ in
            guard let self,
                  SourceMode.allCases.indices.contains(self.modePicker.selectedSegmentIndex)
            else { return }
            self.settings.sourceMode = SourceMode.allCases[self.modePicker.selectedSegmentIndex]
            self.refreshModeDescription()
            self.refreshGroups()
        }, for: .valueChanged)
        stack.addArrangedSubview(modePicker)
        modeDescriptionLabel.font = .preferredFont(forTextStyle: .footnote)
        modeDescriptionLabel.textColor = .secondaryLabel
        modeDescriptionLabel.numberOfLines = 0
        stack.addArrangedSubview(modeDescriptionLabel)
        return makeSection(title: String(localized: "音源"), card: card)
    }

    /// 综合搜索固定音源：可选一个已启用 LX 音源固定用于综合
    /// 搜索取链，可取消恢复优质音源竞速。综合搜索不用官方。
    private func makeComprehensiveCard() -> UIView {
        let (card, stack) = makeCard()
        let title = makeLabel(String(localized: "综合搜索固定音源"),
                              style: .subheadline, weight: .semibold)
        let detail = makeLabel("", style: .footnote, color: .secondaryLabel)
        detail.numberOfLines = 0
        let button = UIButton(type: .system)
        button.tintColor = .systemRed
        button.contentHorizontalAlignment = .leading
        func refresh() {
            let items = CustomSourceStore.shared.items.filter(\.isEnabled)
            if let fixedID = settings.comprehensiveFixedSourceID,
               let fixed = items.first(where: { $0.id == fixedID }) {
                button.setTitle(String(localized: "已固定：\(fixed.metadata.name)（点按更换）"), for: .normal)
                detail.text = String(localized: "综合搜索点播优先走该音源，失败明示并回退优质音源竞速；不用官方取链。")
            } else {
                button.setTitle(String(localized: "自动（优质音源竞速）· 点按固定一个"), for: .normal)
                detail.text = items.isEmpty
                    ? String(localized: "暂无已启用音源：先在设置里启用 LX 音源，综合搜索才能取链。")
                    : String(localized: "未固定时用测速验活筛选出的优质音源竞速锁定；不用官方取链。")
            }
            var actions: [UIAction] = [
                UIAction(title: String(localized: "自动（优质音源竞速）"),
                         state: settings.comprehensiveFixedSourceID == nil ? .on : .off) { [weak self] _ in
                    self?.settings.comprehensiveFixedSourceID = nil
                    refresh()
                },
            ]
            for item in items {
                actions.append(UIAction(
                    title: item.metadata.name,
                    state: settings.comprehensiveFixedSourceID == item.id ? .on : .off) { [weak self] _ in
                    self?.settings.comprehensiveFixedSourceID = item.id
                    refresh()
                })
            }
            button.menu = UIMenu(children: actions)
            button.showsMenuAsPrimaryAction = true
        }
        refresh()
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(button)
        stack.addArrangedSubview(detail)
        return makeSection(title: String(localized: "综合搜索"), card: card)
    }

    private func makeQualityCard() -> UIView {
        let (card, stack) = makeCard()
        stack.spacing = 14
        stack.addArrangedSubview(makeSliderRow(
            title: wifiTitleLabel, slider: wifiSlider, value: wifiValueLabel,
            isWiFi: true))
        stack.addArrangedSubview(makeSliderRow(
            title: cellularTitleLabel, slider: cellularSlider,
            value: cellularValueLabel, isWiFi: false))
        // 优先全景声与期望音质同卡（视频结构），红色开关。
        let atmosIcon = UIImageView(image: UIImage(systemName: "headphones"))
        atmosIcon.tintColor = .systemRed
        atmosIcon.setContentHuggingPriority(.required, for: .horizontal)
        let atmosTitle = makeLabel(String(localized: "优先全景声"), style: .subheadline, weight: .semibold)
        atmosSwitch.isOn = settings.preferAtmos
        atmosSwitch.onTintColor = .systemRed
        atmosSwitch.accessibilityIdentifier = "preferAtmosSwitch"
        atmosSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.settings.preferAtmos = self.atmosSwitch.isOn
            self.refreshGroups()
        }, for: .valueChanged)
        let atmosRow = UIStackView(arrangedSubviews: [atmosIcon, atmosTitle, atmosSwitch])
        atmosRow.spacing = 10
        atmosRow.alignment = .center
        stack.addArrangedSubview(atmosRow)
        networkLabel.font = .preferredFont(forTextStyle: .footnote)
        networkLabel.textColor = .secondaryLabel
        stack.addArrangedSubview(networkLabel)
        return makeSection(title: String(localized: "期望音质"), card: card)
    }

    private func makeSliderRow(title: UILabel, slider: UISlider,
                               value: UILabel, isWiFi: Bool) -> UIView {
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        value.font = .preferredFont(forTextStyle: .subheadline)
        value.textColor = .secondaryLabel
        slider.minimumTrackTintColor = .systemRed
        slider.maximumTrackTintColor = UIColor.label.withAlphaComponent(0.18)
        value.textAlignment = .right
        value.setContentHuggingPriority(.required, for: .horizontal)
        let icon = UIImageView(image: UIImage(systemName: isWiFi ? "wifi" : "antenna.radiowaves.left.and.right"))
        icon.tintColor = .systemRed
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [icon, title, value])
        header.spacing = 8
        header.alignment = .center
        slider.minimumValue = 0
        slider.maximumValue = Float(SourceQualityPreference.allCases.count - 1)
        slider.isContinuous = true
        slider.accessibilityIdentifier = isWiFi ? "wifiQualitySlider" : "cellularQualitySlider"
        slider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let slider = isWiFi ? self.wifiSlider : self.cellularSlider
            // 分段吸附：拖动中实时吸附到最近档位并持久化。
            let index = Int(slider.value.rounded())
            let clamped = min(max(index, 0), SourceQualityPreference.allCases.count - 1)
            slider.setValue(Float(clamped), animated: false)
            let preference = SourceQualityPreference.allCases[clamped]
            if isWiFi {
                if self.settings.wifiQuality != preference {
                    self.settings.wifiQuality = preference
                }
            } else if self.settings.cellularQuality != preference {
                self.settings.cellularQuality = preference
            }
            self.refreshSliderLabels()
        }, for: .valueChanged)
        let ticks = UIStackView(arrangedSubviews: SourceQualityPreference.allCases.map {
            let label = UILabel()
            label.text = $0.displayName
            label.font = .systemFont(ofSize: 10)
            label.textColor = .secondaryLabel
            label.textAlignment = .center
            return label
        })
        ticks.distribution = .fillEqually
        let column = UIStackView(arrangedSubviews: [header, slider, ticks])
        column.axis = .vertical
        column.spacing = 4
        return column
    }

    private func makeBestButton() -> UIView {
        bestButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        bestButton.titleLabel?.numberOfLines = 0
        bestButton.titleLabel?.textAlignment = .center
        bestButton.layer.cornerRadius = 20
        bestButton.layer.cornerCurve = .continuous
        bestButton.layer.borderWidth = 0.5
        bestButton.layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        bestButton.contentEdgeInsets = UIEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        bestButton.accessibilityIdentifier = "switchToBestSourceButton"
        bestButton.addAction(UIAction { [weak self] _ in self?.switchToBest() },
                             for: .touchUpInside)
        bestButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        return bestButton
    }

    private func makeFootnote() -> UIView {
        makeLabel(
            String(localized: "点按已查到的条目切换音源（非无缝，只影响当前歌曲）；实际来源以顶部为准。"),
            style: .footnote, color: .secondaryLabel)
    }
}

// MARK: - 刷新与分组列表

extension SourcePreferenceViewController {

    private func refreshAll() {
        if queriedTrackID != player.currentTrack?.id {
            queriedTrackID = player.currentTrack?.id
            states.removeAll()
        }
        refreshHeader()
        modePicker.selectedSegmentIndex = SourceMode.allCases
            .firstIndex(of: settings.sourceMode) ?? 0
        refreshModeDescription()
        wifiSlider.setValue(
            Float(SourceQualityPreference.allCases.firstIndex(of: settings.wifiQuality) ?? 0),
            animated: false)
        cellularSlider.setValue(
            Float(SourceQualityPreference.allCases.firstIndex(of: settings.cellularQuality) ?? 0),
            animated: false)
        atmosSwitch.isOn = settings.preferAtmos
        refreshNetworkLabels()
        refreshGroups()
    }

    private func refreshHeader() {
        guard let track = player.currentTrack else {
            songLabel.text = String(localized: "未在播放")
            artistLabel.text = String(localized: "先播放一首歌曲，再查询各音源的音质")
            currentSourceLabel.text = String(localized: "当前来源：未知")
            return
        }
        songLabel.text = track.name
        artistLabel.text = track.artistNames.isEmpty
            ? String(localized: "未知歌手") : track.artistNames
        var parts: [String] = []
        if let platformSong = PlatformTrackRegistry.song(forTrackID: track.id) {
            parts.append(String(localized: "歌曲来自\(platformSong.platform.displayName)"))
        }
        if let unblock = player.unblockSource {
            parts.append(String(localized: "当前来源：\(unblock)（第三方/自定义源）"))
            if let served = player.servedQuality {
                parts.append(String(localized: "音质：\(EntryTier.displayName(forNeteaseLevel: served))"))
            } else {
                parts.append(String(localized: "音质：未知（音源未标注）"))
            }
        } else if let served = player.servedQuality {
            parts.append(String(localized: "当前来源音质：\(EntryTier.displayName(forNeteaseLevel: served))"))
        } else {
            parts.append(String(localized: "当前来源音质：未知"))
        }
        currentSourceLabel.text = parts.joined(separator: " · ")
    }

    private func refreshModeDescription() {
        switch settings.sourceMode {
        case .auto:
            modeDescriptionLabel.text = String(localized:
                "同时查询官方平台与自定义音源，最先返回且满足期望音质者播放。")
        case .official:
            modeDescriptionLabel.text = String(localized:
                "只查询已启用官方平台，最先返回且满足期望音质者播放。")
        case .custom:
            modeDescriptionLabel.text = String(localized:
                "优先自定义音源竞速，最先返回且满足期望音质者播放。")
        }
    }

    private func refreshNetworkLabels() {
        networkLabel.text = String(localized: "当前网络：\(networkKind.displayName)")
        refreshSliderLabels()
    }

    private func refreshSliderLabels() {
        let wifiCurrent = !networkKind.isCellular && networkKind != .offline
        wifiTitleLabel.text = "Wi-Fi" + (wifiCurrent ? String(localized: " · 当前网络") : "")
        cellularTitleLabel.text = String(localized: "蜂窝网络")
            + (networkKind.isCellular ? String(localized: " · 当前网络") : "")
        wifiValueLabel.text = settings.wifiQuality.displayName
        cellularValueLabel.text = settings.cellularQuality.displayName
    }

    private func buildGroups() -> [SourceGroup] {
        // 官方平台组：五平台全列，未启用的标注且不可查询。
        let officialOrder: [MusicPlatform] = [.netease, .qq, .kugou, .qishui, .bodian]
        var result = officialOrder.map { platform in
            let enabled = PlatformAccountStore.shared.isEnabled(platform)
            return SourceGroup(
                id: "official:\(platform.rawValue)",
                title: platform.displayName,
                note: enabled
                    ? String(localized: "官方平台")
                    : String(localized: "官方平台 · 未启用"),
                isEnabled: enabled,
                kind: .official(platform))
        }
        // 每个已启用自定义源一组。
        for item in CustomSourceStore.shared.items where item.isEnabled {
            result.append(SourceGroup(
                id: "custom:\(item.id)",
                title: item.metadata.name,
                note: String(localized: "自定义源 · 已启用"),
                isEnabled: true,
                kind: .custom(item)))
        }
        return result
    }

    private func stateKey(group: SourceGroup, tier: EntryTier) -> String {
        "\(group.id)|\(tier.rawValue)"
    }

    /// 当前模式下已查到的最佳条目（按钮与红标共用）。
    private func bestEntry() -> (group: SourceGroup, tier: EntryTier, result: EntryResult)? {
        var best: (SourceGroup, EntryTier, EntryResult)?
        for group in groups {
            switch settings.sourceMode {
            case .auto: break
            case .official where group.kind.isCustom: continue
            case .custom where !group.kind.isCustom: continue
            default: break
            }
            for tier in EntryTier.allCases {
                guard case .available(let result) = states[stateKey(group: group, tier: tier)]
                else { continue }
                if best == nil || result.rank > best!.2.rank {
                    best = (group, tier, result)
                }
            }
        }
        return best
    }

    private func refreshGroups() {
        groups = buildGroups()
        for view in groupsStack.arrangedSubviews {
            groupsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let best = bestEntry()
        let hasTrack = player.currentTrack != nil
        for group in groups {
            groupsStack.addArrangedSubview(
                makeGroupCard(group: group, best: best, hasTrack: hasTrack))
        }
        if groups.allSatisfy({ !$0.kind.isCustom }) {
            groupsStack.addArrangedSubview(makeLabel(
                String(localized: "暂无已启用的自定义源；在自定义音源管理中启用后，这里会按源分组显示。"),
                style: .footnote, color: .secondaryLabel))
        }
        refreshBestButton(best: best)
    }

    private func refreshBestButton(
        best: (group: SourceGroup, tier: EntryTier, result: EntryResult)?
    ) {
        if let best {
            bestButton.isEnabled = !isSwitching
            bestButton.setTitle(
                String(localized: "切换到最佳音源（\(best.group.title) · \(best.tier.displayName)）"),
                for: .normal)
            bestButton.setTitleColor(.white, for: .normal)
            bestButton.backgroundColor = UIColor.systemRed.withAlphaComponent(0.75)
        } else {
            bestButton.isEnabled = false
            bestButton.setTitle(String(localized: "没有可用音源"), for: .normal)
            bestButton.setTitleColor(.secondaryLabel, for: .disabled)
            bestButton.backgroundColor = UIColor.systemBackground.withAlphaComponent(
                1 - settings.glassTransparency * 0.94)
        }
    }

    private func makeGroupCard(
        group: SourceGroup,
        best: (group: SourceGroup, tier: EntryTier, result: EntryResult)?,
        hasTrack: Bool
    ) -> UIView {
        let (card, stack) = makeCard()
        stack.spacing = 0
        for tier in EntryTier.allCases {
            let state = states[stateKey(group: group, tier: tier)] ?? .notQueried
            let isBest = best?.group.id == group.id && best?.tier == tier
            let row = EntryRowView()
            row.configure(
                tierName: "\(group.title) · \(tier.displayName)",
                detail: detailText(state: state, group: group, hasTrack: hasTrack),
                isMismatch: { if case .available(let r) = state { return r.isMismatch }; return false }(),
                isBest: isBest,
                isQuerying: { if case .querying = state { return true }; return false }(),
                isEnabled: group.isEnabled && hasTrack && !isSwitching)
            row.addAction(UIAction { [weak self] _ in
                self?.tapEntry(group: group, tier: tier)
            }, for: .touchUpInside)
            stack.addArrangedSubview(row)
            if tier != EntryTier.allCases.last {
                let hairline = UIView()
                hairline.backgroundColor = UIColor.label.withAlphaComponent(0.08)
                hairline.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                stack.addArrangedSubview(hairline)
            }
        }
        return makeSection(title: group.note == String(localized: "官方平台") || group.note.hasPrefix(String(localized: "官方平台"))
            ? group.title : "\(group.title) · \(group.note)", card: card)
    }

    private func detailText(state: EntryState, group: SourceGroup, hasTrack: Bool) -> String {
        if !group.isEnabled {
            return String(localized: "未启用 · 在平台账号中启用后可查询")
        }
        if !hasTrack {
            return String(localized: "未查询 · 先播放一首歌曲")
        }
        switch state {
        case .notQueried:
            return String(localized: "未查询 · 点按查询")
        case .querying:
            return String(localized: "查询中…")
        case .available(let result):
            return result.detail + String(localized: "\n点按切换到此音源（只影响当前歌曲）")
        case .unsupported(let reason):
            return reason
        case .failed(let reason):
            return String(localized: "查询失败：\(reason) · 点按重试")
        }
    }
}

/// 分组内的一条音质条目：档位名 + 详情 + 最佳红标/红勾。
private final class EntryRowView: UIControl {
    private let tierLabel = UILabel()
    private let detailLabel = UILabel()
    private let bestBadge = UILabel()
    private let checkView = UIImageView()
    private let chevron = UIImageView(image: UIImage(
        systemName: "chevron.right",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
    private let spinner = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        tierLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        chevron.tintColor = .tertiaryLabel
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        tierLabel.setContentHuggingPriority(.required, for: .horizontal)
        detailLabel.font = .preferredFont(forTextStyle: .footnote)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 0
        bestBadge.text = String(localized: "最佳")
        bestBadge.font = .systemFont(ofSize: 11, weight: .bold)
        bestBadge.textColor = .white
        bestBadge.backgroundColor = .systemRed
        bestBadge.textAlignment = .center
        bestBadge.layer.cornerRadius = 6
        bestBadge.layer.masksToBounds = true
        bestBadge.setContentHuggingPriority(.required, for: .horizontal)
        checkView.image = UIImage(
            systemName: "checkmark",
            withConfiguration: UIImage.SymbolConfiguration(weight: .bold))
        checkView.tintColor = .systemRed
        checkView.setContentHuggingPriority(.required, for: .horizontal)
        let labels = UIStackView(arrangedSubviews: [tierLabel, detailLabel])
        labels.axis = .vertical
        labels.spacing = 2
        let row = UIStackView(arrangedSubviews: [labels, bestBadge, checkView, spinner, chevron])
        row.spacing = 8
        row.alignment = .center
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            bestBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
            bestBadge.heightAnchor.constraint(equalToConstant: 20),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(tierName: String, detail: String, isMismatch: Bool = false,
                   isBest: Bool, isQuerying: Bool, isEnabled: Bool) {
        tierLabel.text = tierName
        detailLabel.text = detail
        // 标称不符红字（实测低于标称档位），其余保持次级灰。
        detailLabel.textColor = isMismatch ? .systemRed : .secondaryLabel
        bestBadge.isHidden = !isBest
        checkView.isHidden = !isBest
        if isQuerying { spinner.startAnimating() } else { spinner.stopAnimating() }
        spinner.isHidden = !isQuerying
        self.isEnabled = isEnabled
        alpha = isEnabled ? 1 : 0.55
        accessibilityLabel = "\(tierName)，\(detail)"
            + (isBest ? String(localized: "，最佳") : "")
    }
}

// MARK: - 查询与切换

extension SourcePreferenceViewController {

    /// 导航栏放大镜：一键查询全部可用条目（视频同位置按钮）。
    private func queryAllEntries() {
        guard player.currentTrack != nil, !isSwitching else { return }
        for group in groups where group.isEnabled {
            for tier in EntryTier.allCases {
                switch states[stateKey(group: group, tier: tier)] ?? .notQueried {
                case .notQueried, .failed: query(group: group, tier: tier)
                case .querying, .available, .unsupported: break
                }
            }
        }
    }

    private func tapEntry(group: SourceGroup, tier: EntryTier) {
        guard group.isEnabled, player.currentTrack != nil, !isSwitching else { return }
        switch states[stateKey(group: group, tier: tier)] ?? .notQueried {
        case .querying, .unsupported:
            return
        case .available:
            switchTo(group: group, tier: tier)
        case .notQueried, .failed:
            query(group: group, tier: tier)
        }
    }

    private func query(group: SourceGroup, tier: EntryTier) {
        guard let track = player.currentTrack else { return }
        let key = stateKey(group: group, tier: tier)
        states[key] = .querying
        refreshGroups()
        Task { [weak self] in
            guard let self else { return }
            let state = await self.performQuery(group: group, tier: tier, track: track)
            // 歌曲已切走时丢弃旧结果，避免把上一首的结果标到这一首上。
            guard self.player.currentTrack?.id == track.id else { return }
            self.states[key] = state
            self.refreshGroups()
        }
    }

    private func performQuery(group: SourceGroup, tier: EntryTier, track: Track) async -> EntryState {
        do {
            switch group.kind {
            case .official(.netease):
                return try await queryNetease(tier: tier, track: track)
            case .official(let platform):
                return try await queryOfficial(platform: platform, tier: tier, track: track)
            case .custom(let item):
                return try await queryCustom(item: item, tier: tier, track: track)
            }
        } catch is CancellationError {
            return .failed(String(localized: "查询超时"))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// 网易云：按档位真查 songURL，实际档位/格式/码率/大小以接口返回为准。
    private func queryNetease(tier: EntryTier, track: Track) async throws -> EntryState {
        guard let songID = try await neteaseSongID(for: track) else {
            return .failed(String(localized: "未在网易云找到同名歌曲"))
        }
        let data = try await withTimeout(seconds: 15) {
            try await MusicAPI.songURL(ids: [songID], level: tier.neteaseLevel).first
        }
        guard let data, let rawURL = data.url,
              let url = URL(string: rawURL.replacingOccurrences(of: "http://", with: "https://"))
        else {
            let code = data?.code.map { String(localized: "（代码 \($0)）") } ?? ""
            return .failed(String(localized: "网易云未返回此档位地址，可能需会员或受版权限制") + code)
        }
        let probe = await StreamProbe.probe(url)
        var detail = Self.describe(
            format: data.type?.uppercased() ?? probe.format,
            bitrateKbps: data.br > 0 ? (data.br > 10_000 ? data.br / 1_000 : data.br)
                : probe.bitrateKbps(duration: track.duration),
            sizeBytes: data.size > 0 ? Int64(data.size) : probe.sizeBytes,
            estimatedLoadSeconds: probe.estimatedLoadSeconds(
                sizeBytes: data.size > 0 ? Int64(data.size) : probe.sizeBytes),
            responseMilliseconds: probe.responseMilliseconds)
        var rank = tier.rank(preferAtmos: settings.preferAtmos)
        if let level = data.level, level != tier.neteaseLevel {
            detail += String(localized: "\n实际返回：\(EntryTier.displayName(forNeteaseLevel: level))")
            if let actual = EntryTier.fromNeteaseLevel(level) {
                rank = actual.tier == .atmos && settings.preferAtmos ? 62 : actual.rank
            }
        }
        if data.freeTrialInfo != nil {
            detail += String(localized: "\n仅试听片段")
        }
        let verdict = Self.probeVerdict(probe: probe, claimed: tier)
        if let line = verdict.line { detail += "\n" + line }
        if verdict.mismatch, let actualRank = verdict.actualRank {
            rank = min(rank, actualRank)
        }
        return .available(EntryResult(detail: detail, rank: rank,
                                      isMismatch: verdict.mismatch))
    }

    /// 当前歌曲在网易云的 id：网易云歌曲直接用自身 id；其他平台歌曲
    /// 先按歌名/歌手/时长在网易云搜索匹配。
    private func neteaseSongID(for track: Track) async throws -> Int? {
        if let platformSong = PlatformTrackRegistry.song(forTrackID: track.id) {
            if platformSong.platform == .netease {
                return Int(platformSong.platformID)
            }
        } else if track.id > 0 {
            return track.id
        }
        let keyword = "\(track.name) \(track.artists.first?.name ?? "")"
        let result = try await withTimeout(seconds: 15) {
            try await MusicAPI.search(keyword, type: .songs, limit: 10)
        }
        return (result.songs ?? []).first {
            Self.matches(track: track, title: $0.name,
                         artist: $0.artistNames, duration: $0.duration)
        }?.id
    }

    /// 其余官方平台：现有取流接口不带音质参数，只真查标准档；
    /// 更高档位如实报不支持，不拿标准档地址冒充。
    private func queryOfficial(platform: MusicPlatform, tier: EntryTier,
                               track: Track) async throws -> EntryState {
        guard tier == .standard else {
            return .unsupported(String(localized: "当前音乐平台暂不支持此功能"))
        }
        let song: PlatformSong
        if let registered = PlatformTrackRegistry.song(forTrackID: track.id),
           registered.platform == platform {
            song = registered
        } else {
            let keyword = "\(track.name) \(track.artists.first?.name ?? "")"
            let adapter = PlatformAdapters.adapter(for: platform)
            let candidates = try await withTimeout(seconds: 15) {
                try await adapter.searchSongs(keyword, limit: 10)
            }
            guard let matched = candidates.first(where: {
                Self.matches(track: track, title: $0.title, artist: $0.artist,
                             duration: TimeInterval($0.durationSeconds))
            }) else {
                return .failed(String(localized: "未在\(platform.displayName)找到同名歌曲"))
            }
            song = matched
        }
        let adapter = PlatformAdapters.adapter(for: platform)
        let url = try await withTimeout(seconds: 15) {
            try await adapter.songURL(for: song)
        }
        let probe = await StreamProbe.probe(url)
        var detail = Self.describe(
            format: probe.format,
            bitrateKbps: probe.bitrateKbps(duration: track.duration),
            sizeBytes: probe.sizeBytes,
            estimatedLoadSeconds: probe.estimatedLoadSeconds(sizeBytes: probe.sizeBytes),
            responseMilliseconds: probe.responseMilliseconds)
        detail += String(localized: "\n平台未标注实际音质，按标准档查询")
        let verdict = Self.probeVerdict(probe: probe, claimed: tier)
        if let line = verdict.line { detail += "\n" + line }
        return .available(EntryResult(detail: detail, rank: tier.rank(preferAtmos: settings.preferAtmos),
                                      isMismatch: verdict.mismatch))
    }

    /// 自定义源：用竞速 provider 按档位真实取链。脚本声明里没有的档位
    /// 不查（provider 会降档返回，标上去就是假标）；脚本未标注实际
    /// 音质，详情里明说。
    private func queryCustom(item: CustomSourceItem, tier: EntryTier,
                             track: Track) async throws -> EntryState {
        let declared = Set(item.qualitysBySource.values.flatMap { $0 })
        if !declared.isEmpty, declared.intersection(tier.lxKeys).isEmpty {
            return .unsupported(String(localized: "该自定义源未声明支持此档位"))
        }
        let providers = CustomSourceStore.shared.unblockProviders(quality: tier.audioQuality)
        guard let provider = providers.first(where: { $0.id == item.sourceID }) else {
            return .failed(String(localized: "该音源不在当前竞速名单中"))
        }
        let resolved = try await withTimeout(seconds: 20) {
            try await provider.resolve(track: track)
        }
        guard let resolved else {
            return .failed(String(localized: "音源未返回播放地址"))
        }
        let probe = await StreamProbe.probe(resolved.url)
        var detail = Self.describe(
            format: probe.format,
            bitrateKbps: probe.bitrateKbps(duration: track.duration),
            sizeBytes: probe.sizeBytes,
            estimatedLoadSeconds: probe.estimatedLoadSeconds(sizeBytes: probe.sizeBytes),
            responseMilliseconds: probe.responseMilliseconds)
        detail += String(localized: "\n脚本未标注实际音质，按\(tier.displayName)档位请求")
        let verdict = Self.probeVerdict(probe: probe, claimed: tier)
        if let line = verdict.line { detail += "\n" + line }
        var rank = tier.rank(preferAtmos: settings.preferAtmos)
        if verdict.mismatch, let actualRank = verdict.actualRank {
            rank = min(rank, actualRank)
        }
        return .available(EntryResult(detail: detail, rank: rank,
                                      isMismatch: verdict.mismatch))
    }

    private func switchToBest() {
        guard let best = bestEntry() else { return }
        switchTo(group: best.group, tier: best.tier)
    }

    /// 切换到某条已查到的音源/档位：临时档位重新取流 + seek 回原进度。
    /// 只影响当前歌曲，期望设置不变；非无缝，实际来源以顶部实测为准。
    private func switchTo(group: SourceGroup, tier: EntryTier) {
        guard let track = player.currentTrack, !isSwitching else { return }
        isSwitching = true
        refreshGroups()
        let savedProgress = max(player.progress, player.livePlaybackTime)
        let wasPlaying = player.isPlaying
        let originalQuality = settings.audioQuality
        settings.setTemporaryAudioQuality(tier.audioQuality)
        player.playTrack(track)
        ToastCenter.shared.show(String(localized:
            "正在切换到\(group.title) · \(tier.displayName)，尽量保留进度（非无缝切换）"))
        Task { [weak self] in
            // 等新流开始播放（进度走动或来源已标注）再 seek 回原位置；
            // 最多等约 30 秒，超时也恢复临时档位与播放状态。
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self else { return }
                guard self.player.currentTrack?.id == track.id else { break }
                let started = self.player.progress > 0.25
                    || self.player.servedQuality != nil
                    || self.player.unblockSource != nil
                if started {
                    if savedProgress > 2, self.player.progress < savedProgress - 1 {
                        let target = self.player.duration > 1
                            ? min(savedProgress, self.player.duration - 1)
                            : savedProgress
                        self.player.seek(to: target)
                    }
                    break
                }
            }
            guard let self else { return }
            if self.player.currentTrack?.id == track.id, !wasPlaying {
                self.player.pause()
            }
            // 只恢复自己设的临时档位，不覆盖用户期间的新设置。
            if self.settings.audioQuality == tier.audioQuality {
                self.settings.setTemporaryAudioQuality(originalQuality)
            }
            self.isSwitching = false
            self.refreshAll()
        }
    }

    // MARK: - 小工具

    private func withTimeout<T: Sendable>(
        seconds: Double, _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw CancellationError()
            }
            guard let result = try await group.next() else { throw CancellationError() }
            group.cancelAll()
            return result
        }
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                      locale: .current)
            .unicodeScalars
            .filter(CharacterSet.alphanumerics.contains)
            .map { String($0) }
            .joined()
    }

    /// 跨平台同名匹配：歌名相等或互含、歌手有交集、时长差在 6 秒内
    /// （任一时长未知时不卡时长）。
    private static func matches(track: Track, title: String,
                                artist: String, duration: TimeInterval) -> Bool {
        let wantedTitle = normalized(track.name)
        let candidateTitle = normalized(title)
        guard !wantedTitle.isEmpty, !candidateTitle.isEmpty,
              wantedTitle == candidateTitle
                || wantedTitle.contains(candidateTitle)
                || candidateTitle.contains(wantedTitle)
        else { return false }
        let candidateArtist = normalized(artist)
        let artistMatches = track.artists.contains {
            let name = normalized($0.name)
            return !name.isEmpty && (candidateArtist.contains(name) || name.contains(candidateArtist))
        }
        guard artistMatches || candidateArtist.isEmpty else { return false }
        if track.duration > 0, duration > 0 {
            return abs(track.duration - duration) <= 6
        }
        return true
    }

    /// 文件头探针结论拼进详情，并判定标称不符：实测档位低于
    /// 标称档位（容忍一档内的估算误差不算不符，差两档才标红）。
    private static func probeVerdict(
        probe: StreamProbe, claimed: EntryTier
    ) -> (line: String?, mismatch: Bool, actualRank: Double?) {
        guard let header = probe.header, let actual = header.estimatedQuality else {
            return (nil, false, nil)
        }
        let claimedRank = claimed.rank(preferAtmos: false)
        let actualRank: Double
        switch actual {
        case .hires: actualRank = 50
        case .lossless: actualRank = 40
        case .exhigh: actualRank = 30
        case .higher: actualRank = 20
        case .standard: actualRank = 10
        }
        let mismatch = claimedRank - actualRank >= 20
        var line = String(localized: "实测：\(header.detailText ?? actual.displayName)")
        if mismatch {
            line += String(localized: "（低于标称\(claimed.displayName)，按实测排名）")
        }
        return (line, mismatch, actualRank)
    }

    private static func describe(format: String?, bitrateKbps: Int?,
                                 sizeBytes: Int64?,
                                 estimatedLoadSeconds: Double?,
                                 responseMilliseconds: Int? = nil) -> String {
        let formatText = format ?? String(localized: "格式未知")
        let bitrateText = bitrateKbps.map { "\($0) kbps" } ?? String(localized: "码率未知")
        let sizeText = sizeBytes.map {
            String(format: "%.1f MB", Double($0) / 1_048_576)
        } ?? String(localized: "大小未知")
        let loadText: String
        if let seconds = estimatedLoadSeconds {
            loadText = seconds < 1
                ? String(localized: "预计加载约 1 秒内")
                : String(localized: "预计加载约 \(Int(seconds.rounded())) 秒")
        } else {
            loadText = String(localized: "预计加载未知")
        }
        var text = "\(formatText) · \(bitrateText) · \(sizeText) · \(loadText)"
        if let responseMilliseconds {
            text += String(localized: " · 响应 \(responseMilliseconds) ms")
        }
        return text
    }
}

/// 对查到的播放地址做一次 Range 探测（只读前 8 KB 文件头就断开）：
/// 拿总大小、格式与实测吞吐，估算码率和预计加载时间。探测失败
/// 返回全未知，不编造数字。
private struct StreamProbe {
    var format: String?
    var sizeBytes: Int64?
    var throughputBytesPerSecond: Double?
    /// 文件头探针实测（前 8 KB 解析）。
    var header: AudioHeaderProbe?
    /// 首字节响应时间（毫秒）。
    var responseMilliseconds: Int?

    func bitrateKbps(duration: TimeInterval) -> Int? {
        guard let sizeBytes, duration > 0 else { return nil }
        return Int((Double(sizeBytes) * 8 / duration / 1_000).rounded())
    }

    func estimatedLoadSeconds(sizeBytes: Int64?) -> Double? {
        guard let sizeBytes, let throughput = throughputBytesPerSecond, throughput > 0
        else { return nil }
        return Double(sizeBytes) / throughput
    }

    static func probe(_ url: URL) async -> StreamProbe {
        await withCheckedContinuation { continuation in
            let delegate = ProbeDelegate(url: url) { continuation.resume(returning: $0) }
            delegate.start()
        }
    }
}

private final class ProbeDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL
    private let completion: (StreamProbe) -> Void
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var received = 0
    private var headData = Data()
    private var startedAt = Date()
    private var finished = false
    private var probe = StreamProbe()

    init(url: URL, completion: @escaping (StreamProbe) -> Void) {
        self.url = url
        self.completion = completion
    }

    func start() {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("bytes=0-8191", forHTTPHeaderField: "Range")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        startedAt = Date()
        let task = session.dataTask(with: request)
        self.task = task
        task.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if let http = response as? HTTPURLResponse {
            if let range = http.value(forHTTPHeaderField: "Content-Range"),
               let total = range.split(separator: "/").last,
               let size = Int64(total) {
                probe.sizeBytes = size
            } else if http.statusCode == 200, http.expectedContentLength > 0 {
                probe.sizeBytes = http.expectedContentLength
            }
        }
        let ext = url.pathExtension.uppercased()
        let known = ["MP3", "FLAC", "M4A", "AAC", "OGG", "WAV", "APE", "DTS", "EAC3", "AC3"]
        if known.contains(ext) {
            probe.format = ext
        } else if let mime = response.mimeType, mime.hasPrefix("audio/") {
            probe.format = String(mime.dropFirst("audio/".count)).uppercased()
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive data: Data) {
        if probe.responseMilliseconds == nil {
            probe.responseMilliseconds = Int(
                Date().timeIntervalSince(startedAt) * 1_000)
        }
        received += data.count
        if headData.count < 8_192 {
            headData.append(data.prefix(8_192 - headData.count))
        }
        if received >= 8_192 {
            dataTask.cancel() // 只探文件头，不把整首歌下下来
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard !finished else { return }
        finished = true
        let elapsed = Date().timeIntervalSince(startedAt)
        if received > 0, elapsed > 0.01 {
            probe.throughputBytesPerSecond = Double(received) / elapsed
        }
        if received == 0, error != nil {
            probe = StreamProbe()
        }
        if !headData.isEmpty {
            probe.header = AudioHeaderProbe.parse(headData)
            if probe.format == nil { probe.format = probe.header?.format }
        }
        session.finishTasksAndInvalidate()
        completion(probe)
    }
}
#endif
