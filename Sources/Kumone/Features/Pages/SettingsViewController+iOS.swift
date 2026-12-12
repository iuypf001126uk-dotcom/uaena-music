#if os(iOS)
import Combine
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// The iOS Settings sheet: a navigation stack (large 设置 title on iPhone,
/// inline on iPad) with a 完成 button around `SettingsViewController`.
/// Presented from the app's root, so tab updates never re-host it and pushed
/// pages (音效, 存储空间, a custom source) keep their place.
final class SettingsSheetController: UINavigationController {
    var onDismiss: (() -> Void)?

    init() {
        let root = SettingsViewController()
        super.init(rootViewController: root)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        navigationBar.prefersLargeTitles = !isPad
        root.navigationItem.largeTitleDisplayMode = isPad ? .never : .automatic
        modalPresentationStyle = isPad ? .formSheet : .pageSheet
        navigationBar.tintColor = NativeTheme.accent
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.tintColor = NativeTheme.accent
        view.backgroundColor = .clear
        // 导航栏高透明玻璃：无深色洗、无分隔线，丁香渐变透出来。
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
        appearance.backgroundColor = .clear
        appearance.shadowColor = .clear
        navigationBar.standardAppearance = appearance
        navigationBar.compactAppearance = appearance
        navigationBar.scrollEdgeAppearance = appearance
        navigationBar.compactScrollEdgeAppearance = appearance
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            onDismiss?()
            onDismiss = nil
        }
    }
}

final class SettingsViewController: SettingsListController, UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
    private let settings = SettingsManager.shared
    private let account = AccountStore.shared
    private let sync = SyncService.shared
    private let sources = CustomSourceStore.shared
    private var syncConnectionError: String?
    private var pickingSyncFolder = false

    override func viewDidLoad() {
        title = String(localized: "设置")
        super.viewDidLoad()
        // A plain 完成 in the accent colour, as the SwiftUI toolbar button
        // (not the system's prominent blue Done).
        let done = UIBarButtonItem(title: String(localized: "完成"), style: .plain, target: self, action: #selector(done))
        done.tintColor = NativeTheme.accent
        navigationItem.rightBarButtonItem = done
        coalescedChanges(of: settings, account, sync, sources) { [weak self] in self?.setNeedsRowsUpdate() }
            .store(in: &bag)
    }

    @objc private func done() {
        dismiss(animated: true)
    }

    // MARK: Sections

    override func makeSections() -> [SettingsSection] {
        var sections = [playbackSection()]
        sections += automixSections()
        sections.append(sourcesSection())
        sections.append(appearanceSection())
        sections.append(tabBarSection())
        sections.append(SettingsSection(id: "storage", header: String(localized: "存储"), rows: [
            {
                var row = SettingsRow(id: "storage", title: String(localized: "存储空间"),
                                      kind: .navigation(value: nil) { [weak self] in self?.openStorage() })
                row.image = "internaldrive"
                return row
            }(),
        ]))
        sections.append(syncSection())
        sections.append(extraFeaturesSection())
        sections.append(accountSection())
        sections.append(versionSection())
        return sections
    }

    private func caption(_ id: String, _ text: String, color: UIColor = .secondaryLabel) -> SettingsRow {
        SettingsRow(id: id, title: text, kind: .caption(color: color))
    }

    private func toggle(_ id: String, _ title: String, subtitle: String? = nil, _ isOn: Bool,
                        _ action: @escaping (Bool) -> Void) -> SettingsRow {
        SettingsRow(id: id, title: title, subtitle: subtitle, kind: .toggle(isOn: isOn, action: action))
    }

    private func menu<T: Equatable>(_ id: String, _ title: String, _ options: [T], selected: T,
                                    name: (T) -> String, set: @escaping (T) -> Void) -> SettingsRow {
        SettingsRow(id: id, title: title, kind: .menu(
            value: name(selected),
            options: options.map { option in
                SettingsMenuOption(title: name(option), isSelected: option == selected) { set(option) }
            }))
    }

    private func playbackSection() -> SettingsSection {
        let settings = settings
        var soundEffects = SettingsRow(id: "soundEffects", title: String(localized: "音效"),
                                       kind: .navigation(value: settings.soundEffectPreset.displayName) { [weak self] in
                                           self?.openSoundEffects()
                                       })
        soundEffects.accessibilityIdentifier = "settingsSoundEffectsButton"
        soundEffects.accessibilityValue = settings.soundEffectPreset.displayName
        return SettingsSection(id: "playback", header: String(localized: "播放"), rows: [
            menu("quality", String(localized: "音质"), AudioQuality.allCases, selected: settings.audioQuality,
                 name: \.displayName) { settings.audioQuality = $0 },
            caption("qualityCaption", String(localized: "无损与 Hi-Res 需要黑胶 VIP，未开通时自动回落到可用音质")),
            soundEffects,
            toggle("unblock", String(localized: "内置解析源（pyncmd）"), settings.enableUnblock) { settings.enableUnblock = $0 },
            caption("unblockCaption", String(localized: "默认关闭。开启后，网易云灰色歌曲会走第三方解析接口（pyncmd）查找可播放地址，请求会发到该解析服务；自定义音源在下方单独管理。")),
        ])
    }

    /// AutoMix on iOS (#222): the master switch picks the engine backend;
    /// smart order is macOS-only, so it isn't offered here.
    private func automixSections() -> [SettingsSection] {
        let settings = settings
        var rows: [SettingsRow] = [
            toggle("automix", "AutoMix", settings.automixEnabled) { settings.automixEnabled = $0 },
            caption("automixCaption", String(localized: "让歌曲丝滑衔接，让听感更流畅")),
        ]
        if settings.automixEnabled {
            rows.append(toggle("automixTransitions", String(localized: "自动过渡"),
                               settings.automixTransitionsEnabled) { settings.automixTransitionsEnabled = $0 })
            rows.append(toggle("loudness", String(localized: "响度均衡"),
                               settings.loudnessCompensationEnabled) { settings.loudnessCompensationEnabled = $0 })
            rows.append(toggle("automixTempo", String(localized: "速度匹配"),
                               settings.automixTempoMatch) { settings.automixTempoMatch = $0 })
            rows.append(menu("automixBars", String(localized: "过渡长度"), [4, 8, 16],
                             selected: settings.automixTransitionBars,
                             name: { "\($0) 小节" }) { settings.automixTransitionBars = $0 })
            rows.append(menu("automixConfidence", String(localized: "最低分析置信度"), [0.4, 0.6, 0.8],
                             selected: settings.automixConfidence,
                             name: { String(format: "%.0f%%", $0 * 100) }) { settings.automixConfidence = $0 })
            rows.append(menu("automixMaxRate", String(localized: "最大速度调整"), [0.02, 0.04, 0.06],
                             selected: settings.automixMaxRate,
                             name: { String(format: "±%.0f%%", $0 * 100) }) { settings.automixMaxRate = $0 })
            rows.append(caption("automixNote", String(localized: "混音方式为智能混音；提前结束、跳过安静开头由分析结果自动决定，不单独设置")))
        }
        return [SettingsSection(id: "automix", header: "AutoMix", rows: rows)]
    }

    // MARK: 音源 (#82)

    private func sourcesSection() -> SettingsSection {
        let items = Dictionary(uniqueKeysWithValues: sources.items.map { ($0.sourceID, $0) })
        var rows: [SettingsRow] = sources.sources.map { entry in
            var row = toggle("source:\(entry.id.rawValue)", entry.displayName, entry.isEnabled) { [weak self] isOn in
                self?.sources.setSourceEnabled(isOn, for: entry.id)
            }
            row.reorderable = true
            if let item = items[entry.id] {
                row.subtitle = item.listSubtitle
                row.subtitleColor = item.status.isFailure ? .systemRed : .secondaryLabel
                row.tapAction = { [weak self] in self?.openCustomSource(item.id) }
                row.deleteAction = { [weak self] in self?.confirmDelete(item) }
            }
            return row
        }
        rows.append(SettingsRow(id: "sourceImport", title: CustomSourceImport.importTitle, kind: .custom(
            reuseKey: "import",
            make: { [weak self] in self?.makeImportButton() ?? UIView() },
            update: { _ in })))
        // GitHub 音源仓库订阅（预置 pdone/lx-music-source，可关闭/删除）
        let subs = SourceSubscriptionStore.shared
        for sub in subs.subscriptions {
            var row = toggle("sub:\(sub.repo)", sub.repo, sub.isEnabled) { isOn in
                SourceSubscriptionStore.shared.setEnabled(isOn, repo: sub.repo)
            }
            row.subtitle = sub.lastCheckedAt.map {
                String(localized: "上次更新 \($0.formatted(date: .abbreviated, time: .shortened)) · \(sub.lastUpdatedCount) 项变化")
            } ?? String(localized: "尚未更新")
            row.deleteAction = { SourceSubscriptionStore.shared.remove(repo: sub.repo) }
            rows.append(row)
        }
        var updateRow = SettingsRow(id: "subUpdate", title: String(localized: "立即更新音源订阅"),
                                    kind: .button(destructive: false, busy: subs.isUpdating) {
            Task { @MainActor in
                for sub in SourceSubscriptionStore.shared.subscriptions where sub.isEnabled {
                    await SourceSubscriptionStore.shared.update(repo: sub.repo)
                }
                if let message = SourceSubscriptionStore.shared.lastMessage {
                    ToastCenter.shared.show(message)
                }
            }
        })
        updateRow.image = "arrow.triangle.2.circlepath"
        rows.append(updateRow)
        var addRow = SettingsRow(id: "subAdd", title: String(localized: "添加 GitHub 音源仓库"),
                                 kind: .button(destructive: false, busy: false) { [weak self] in
            self?.promptAddSubscription()
        })
        addRow.image = "plus.circle"
        rows.append(addRow)
        var speedRow = SettingsRow(id: "sourceSpeedTest", title: String(localized: "一键测速全部音源并按延迟排序"),
                                   kind: .button(destructive: false, busy: false) { [weak self] in
            self?.speedTestAllSources()
        })
        speedRow.image = "gauge.with.dots.needle.67percent"
        rows.append(speedRow)
        var sortRow = SettingsRow(id: "sourceSmartSort", title: String(localized: "按成功率与速度智能排序"),
                                  kind: .button(destructive: false, busy: false) { [weak self] in
            self?.smartSortSources()
        })
        sortRow.image = "arrow.up.arrow.down"
        rows.append(sortRow)
        // 远程更新：小改动（公告/开关/订阅列表/推荐词）远程下发免重装，
        // 只拉用户自己仓库的配置，不执行远程代码，可关闭。
        let remote = RemoteConfigStore.shared
        var remoteRow = toggle("remoteConfig", String(localized: "远程更新（小改动免重装）"),
                               remote.isEnabled) { RemoteConfigStore.shared.isEnabled = $0 }
        remoteRow.subtitle = remote.lastCheckedAt.map {
            String(localized: "上次检查 \($0.formatted(date: .abbreviated, time: .shortened))")
                + (remote.config.notice.map { " · \($0)" } ?? "")
        } ?? String(localized: "尚未检查 · 来源：自己的 GitHub 仓库配置")
        rows.append(remoteRow)
        var remoteCheckRow = SettingsRow(id: "remoteConfigCheck", title: String(localized: "立即检查远程更新"),
                                         kind: .button(destructive: false, busy: false) {
            Task { @MainActor in
                await RemoteConfigStore.shared.refresh()
                if let error = RemoteConfigStore.shared.lastError {
                    ToastCenter.shared.show(String(localized: "远程更新检查失败：\(error)"))
                } else {
                    ToastCenter.shared.show(RemoteConfigStore.shared.config.notice
                        ?? String(localized: "远程配置已是最新"))
                }
            }
        })
        remoteCheckRow.image = "cloud.arrow.down"
        rows.append(remoteCheckRow)
        return SettingsSection(id: "sources", header: String(localized: "音源"),
                               footer: CustomSourceImport.footer, rows: rows)
    }

    override func didReorder(section: String, from: Int, to: Int) {
        guard section == "sources" else { return }
        // Offsets in the section are offsets in `sources.sources` (the
        // import row is last and does not move).
        sources.moveSources(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
    }

    private func makeImportButton() -> UIView {
        var configuration = UIButton.Configuration.plain()
        configuration.title = CustomSourceImport.importTitle
        configuration.image = UIImage(systemName: "plus.circle")
        configuration.imagePadding = 8
        configuration.baseForegroundColor = NativeTheme.accent
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        let button = UIButton(configuration: configuration)
        button.contentHorizontalAlignment = .leading
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children: [
            UIAction(title: CustomSourceImport.fromFileTitle, image: UIImage(systemName: "doc")) { [weak self] _ in
                self?.importFromFile()
            },
            UIAction(title: CustomSourceImport.fromURLTitle, image: UIImage(systemName: "link")) { [weak self] _ in
                self?.importFromURL()
            },
            UIAction(title: CustomSourceImport.fromTextTitle, image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in
                self?.importFromText()
            },
        ])
        button.accessibilityIdentifier = "settingsImportSource"
        return button
    }

    private func importFromFile() {
        var types: [UTType] = [.plainText, .sourceCode, .data]
        if let javaScript = UTType("com.netscape.javascript-source") { types.insert(javaScript, at: 0) }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        pickingSyncFolder = false
        present(picker, animated: true)
    }

    private func importFromURL() {
        let alert = UIAlertController(title: CustomSourceImport.fromURLTitle.replacingOccurrences(of: "…", with: ""),
                                      message: String(localized: "输入自定义源脚本的 http(s) 链接"),
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "https://"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        let confirm = UIAlertAction(title: String(localized: "导入"), style: .default) { [weak alert] _ in
            guard let url = CustomSourceImport.url(from: alert?.textFields?.first?.text ?? "") else {
                ToastCenter.shared.show(CustomSourceError.unsupportedURL.localizedDescription)
                return
            }
            CustomSourceImport.run { try await CustomSourceStore.shared.import(from: url) }
        }
        alert.addAction(confirm)
        alert.preferredAction = confirm
        present(alert, animated: true)
    }

    private func importFromText() {
        navigationController?.pushViewController(CustomSourceScriptEditorController(), animated: true)
    }

    private func confirmDelete(_ item: CustomSourceItem) {
        CustomSourceDetailController.confirmDelete(item, from: self) {}
    }

    private func openCustomSource(_ id: String) {
        navigationController?.pushViewController(CustomSourceDetailController(sourceID: id), animated: true)
    }

    private func promptAddSubscription() {
        let alert = UIAlertController(title: String(localized: "添加 GitHub 音源仓库"),
                                      message: String(localized: "输入 owner/repo，例如 pdone/lx-music-source"),
                                      preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "owner/repo" }
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "添加"), style: .default) { [weak alert] _ in
            if let text = alert?.textFields?.first?.text {
                SourceSubscriptionStore.shared.add(repo: text)
            }
        })
        present(alert, animated: true)
    }

    /// 一键测速：全部已启用音源并行启动计时，延迟 ms/成功率持久保存，
    /// 测完按延迟排序，列表每项直接显示数字。
    private func speedTestAllSources() {
        let targets = sources.items.filter(\.isEnabled)
        guard !targets.isEmpty else {
            ToastCenter.shared.show(String(localized: "没有已启用的音源"))
            return
        }
        ToastCenter.shared.show(String(localized: "正在测速 \(targets.count) 个音源…"))
        Task { @MainActor [weak self] in
            await withTaskGroup(of: Void.self) { group in
                for item in targets {
                    group.addTask { _ = await CustomSourceStore.shared.verify(id: item.id) }
                }
            }
            self?.sources.applySmartSort()
            self?.setNeedsRowsUpdate()
            ToastCenter.shared.show(String(localized: "测速完成，已按延迟从快到慢排序"))
        }
    }

    /// 智能排序：最近测速延迟升序、失败/未测垫后（store 一次性写入
    /// 持久顺序），随后强制刷新列表，顺序肉眼可见变化。
    private func smartSortSources() {
        sources.applySmartSort()
        setNeedsRowsUpdate()
        ToastCenter.shared.show(String(localized: "已按延迟从快到慢排序"))
    }

    // MARK: 外观

    private func appearanceSection() -> SettingsSection {
        let settings = settings
        var rows: [SettingsRow] = [
            menu("appearance", String(localized: "主题"), AppAppearance.allCases, selected: settings.appearance,
                 name: \.displayName) { settings.appearance = $0 },
            menu("nowPlayingMode", String(localized: "播放页模式"), NowPlayingMode.allCases,
                 selected: settings.nowPlayingMode, name: \.displayName) { settings.nowPlayingMode = $0 },
            menu("landscapeStyle", String(localized: "横屏播放页样式"), LandscapeNowPlayingStyle.allCases,
                 selected: settings.landscapeNowPlayingStyle, name: \.displayName) { settings.landscapeNowPlayingStyle = $0 },
            caption("landscapeCaption", String(localized: "iPhone 横放或 iPad 打开播放页时使用；竖屏仍按上面的「播放页模式」")),
            toggle("openAlbum", String(localized: "点击封面打开专辑"), settings.openAlbumOnArtworkClick) {
                settings.openAlbumOnArtworkClick = $0
            },
            toggle("swipeComments", String(localized: "左滑歌词查看评论"), settings.swipeToComments) {
                settings.swipeToComments = $0
            },
            caption("swipeCaption", String(localized: "关闭后仍可在播放页菜单中「查看评论」")),
            toggle("haptics", String(localized: "触感反馈"), settings.hapticsEnabled) {
                settings.hapticsEnabled = $0
            },
            toggle("translation", String(localized: "显示歌词翻译"), settings.showLyricsTranslation) {
                settings.showLyricsTranslation = $0
            },
            toggle("verbatim", String(localized: "逐字歌词（卡拉OK）"), settings.verbatimLyrics) {
                settings.verbatimLyrics = $0
            },
            menu("annotation", String(localized: "日文歌词读音"), LyricsAnnotation.allCases,
                 selected: settings.lyricsAnnotation, name: \.displayName) { settings.lyricsAnnotation = $0 },
            caption("annotationCaption",
                    String(localized: "罗马音在歌词上方另起一行，汉字读音把假名标在汉字正上方；缺少官方罗马音时自动生成读音")),
            lyricsFontRow(),
            SettingsRow(id: "lyricsOffset", title: String(localized: "歌词偏移微调"),
                        kind: .value(String(format: "%+.1f 秒", settings.lyricsOffsetSeconds))),
            SettingsRow(id: "lyricsOffsetEarlier", title: String(localized: "歌词提前 0.1 秒"),
                        kind: .button(destructive: false, busy: false) {
                            settings.lyricsOffsetSeconds = min(2, settings.lyricsOffsetSeconds + 0.1)
                        }),
            SettingsRow(id: "lyricsOffsetLater", title: String(localized: "歌词延后 0.1 秒"),
                        kind: .button(destructive: false, busy: false) {
                            settings.lyricsOffsetSeconds = max(-2, settings.lyricsOffsetSeconds - 0.1)
                        }),
            caption("lyricsOffsetCaption", String(localized: "歌词比音乐慢时选「提前」，快时选「延后」")),
            toggle("hotSearch", String(localized: "显示热搜"), settings.showHotSearch) { settings.showHotSearch = $0 },
            caption("hotSearchCaption", String(localized: "在搜索页显示热搜榜")),
            toggle("glassRipple", String(localized: "液态玻璃水面涟漪"), settings.glassRippleEnabled) {
                settings.glassRippleEnabled = $0
            },
            glassTransparencyRow(),
            caption("glassTransparencyCaption",
                    String(localized: "控制全 App 液态玻璃的透明程度：底栏、悬浮播放条、设置卡片等同步变化；越透底下内容越清晰，描边高光会同步增强保证可读")),
            SettingsRow(id: "glassTransparencyReset", title: String(localized: "恢复默认透明度（96%）"),
                        kind: .button(destructive: false, busy: false) {
                            settings.glassTransparency = SettingsManager.defaultGlassTransparency
                        }),
            SettingsRow(id: "customBackgroundPick",
                        title: String(localized: settings.customBackgroundEnabled ? "更换自定义背景图" : "自定义背景图（从相册选择）"),
                        kind: .button(destructive: false, busy: false) { [weak self] in
                            self?.pickBackgroundImage()
                        }),
            caption("customBackgroundCaption",
                    String(localized: "选一张图片作全 App 背景，只存本机不上报；下面三条滑杆实时预览，不满意可移除恢复默认渐变")),
            backgroundSliderRow(.backgroundOpacity),
            backgroundSliderRow(.backgroundBlur),
            backgroundSliderRow(.backgroundDim),
            SettingsRow(id: "customBackgroundRemove", title: String(localized: "移除自定义背景图"),
                        kind: .button(destructive: true, busy: false) {
                            CustomBackgroundStore.remove()
                            SettingsManager.shared.customBackgroundEnabled = false
                        }),
            toggle("toastEnabled", String(localized: "顶部提示弹窗"), settings.toastEnabled) {
                settings.toastEnabled = $0
            },
            caption("toastEnabledCaption",
                    String(localized: "音源切换等提示以液态玻璃胶囊显示在顶部；关掉后不再弹出")),
            toggle("lockScreenLyrics", String(localized: "锁屏与灵动岛显示歌词"), settings.lockScreenLyrics) {
                settings.lockScreenLyrics = $0
            },
            toggle("notificationLyrics", String(localized: "通知栏显示当前歌词"), settings.notificationLyrics) {
                settings.notificationLyrics = $0
            },
            caption("lockScreenLyricsCaption",
                    String(localized: "系统播放：当前歌词行显示在锁屏、灵动岛与通知栏播放卡片的专辑位置，随播放逐行更新（iOS 无专用歌词位）")),
            menu("accentColor", String(localized: "强调色"),
                 ["red", "teal", "green", "purple", "amber"], selected: settings.accentColor,
                 name: { ["red": "应援红", "teal": "极光青", "green": "翡翠绿", "purple": "星空紫", "amber": "琥珀金"][$0] ?? $0 }) {
                settings.accentColor = $0
            },
            caption("icloudCaption",
                    String(localized: "iCloud 同步：自签安装无 iCloud 容器权限，暂不可用；设置与歌单只存本机")),
            toggle("bottomBarCollapse", String(localized: "底栏滚动收缩"), settings.bottomBarCollapseEnabled) {
                settings.bottomBarCollapseEnabled = $0
            },
            caption("bottomBarCollapseCaption",
                    String(localized: "向下滚动时底栏收缩为左侧主页钮、中间迷你播放胶囊与右侧搜索钮，停滚或向上滚动时展开；胶囊左右滑动可切歌")),
            toggle("bottomBarMarquee", String(localized: "收缩态歌名跑马灯"), settings.bottomBarMarqueeEnabled) {
                settings.bottomBarMarqueeEnabled = $0
            },
            appIconRow(),
            caption("appIconCaption", String(localized: "点选即切换桌面图标，默认红底白应援棒；另有深色、粉色、黑金、清透、紫色五款")),
            toggle("ambient", String(localized: "主界面环境色"), settings.showMainWindowAmbientBackground) {
                settings.showMainWindowAmbientBackground = $0
            },
        ]
        if settings.showMainWindowAmbientBackground {
            rows.append(ambientIntensityRow())
        }
        return SettingsSection(id: "appearance", header: String(localized: "外观"), rows: rows)
    }

    /// App 图标切换：定版红底白应援棒为默认，五款备用 alternate icon。
    private func appIconRow() -> SettingsRow {
        let options: [(String?, String)] = [
            (nil, String(localized: "红底白应援棒（默认）")),
            ("AppIconDark", String(localized: "深色版")),
            ("AppIconPink", String(localized: "粉色版")),
            ("AppIconBlackGold", String(localized: "黑金版")),
            ("AppIconGlass", String(localized: "清透版")),
            ("AppIconPurple", String(localized: "紫色版")),
        ]
        let current = UIApplication.shared.alternateIconName
        let currentTitle = options.first { $0.0 == current }?.1 ?? options[0].1
        return SettingsRow(
            id: "appIcon", title: String(localized: "App 图标"),
            kind: .menu(value: currentTitle, options: options.map { name, title in
                SettingsMenuOption(title: title, isSelected: name == current) { [weak self] in
                    UIApplication.shared.setAlternateIconName(name) { _ in
                        DispatchQueue.main.async { self?.setNeedsRowsUpdate() }
                    }
                }
            }))
    }

    /// 歌词字号 (#187): a slider with the percentage and a live preview line.
    private func lyricsFontRow() -> SettingsRow {
        let scale = settings.lyricsFontScale
        var row = SettingsRow(id: "lyricsFont", title: String(localized: "歌词字号"), kind: .custom(
            reuseKey: "lyricsFont",
            make: { SettingsSliderView(kind: .lyricsFont) },
            update: { ($0 as? SettingsSliderView)?.update() }))
        row.extraSignature = "\(scale)"
        return row
    }

    /// 全局透明度滑杆（复用 SettingsSliderView 机制）。
    private func glassTransparencyRow() -> SettingsRow {
        var row = SettingsRow(id: "glassTransparency", title: String(localized: "全局透明度"), kind: .custom(
            reuseKey: "glassTransparency",
            make: { SettingsSliderView(kind: .glassTransparency) },
            update: { ($0 as? SettingsSliderView)?.update() }))
        row.extraSignature = "\(settings.glassTransparency)"
        return row
    }

    private func backgroundSliderRow(_ kind: SettingsSliderView.Kind) -> SettingsRow {
        let id: String
        switch kind {
        case .backgroundOpacity: id = "backgroundOpacity"
        case .backgroundBlur: id = "backgroundBlur"
        case .backgroundDim: id = "backgroundDim"
        default: id = "background"
        }
        var row = SettingsRow(id: id, title: kind.title, kind: .custom(
            reuseKey: id,
            make: { SettingsSliderView(kind: kind) },
            update: { ($0 as? SettingsSliderView)?.update() }))
        row.extraSignature = "\(settings.customBackgroundOpacity)-\(settings.customBackgroundBlur)-\(settings.customBackgroundDim)"
        return row
    }

    private func pickBackgroundImage() {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
              provider.canLoadObject(ofClass: UIImage.self) else { return }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let image = object as? UIImage else { return }
            DispatchQueue.main.async {
                CustomBackgroundStore.save(image)
                SettingsManager.shared.customBackgroundEnabled = true
                self?.setNeedsRowsUpdate()
            }
        }
    }

    private func ambientIntensityRow() -> SettingsRow {
        var row = SettingsRow(id: "ambientIntensity", title: String(localized: "背景色强度"), kind: .custom(
            reuseKey: "ambient",
            make: { SettingsSliderView(kind: .ambientIntensity) },
            update: { ($0 as? SettingsSliderView)?.update() }))
        row.extraSignature = "\(settings.mainWindowAmbientBackgroundIntensity)"
        return row
    }

    // MARK: 标签栏 (#110)

    private func tabBarSection() -> SettingsSection {
        let settings = settings
        return SettingsSection(id: "tabs", header: String(localized: "标签栏"), rows: [
            toggle("tabExplore", IOSTab.explore.title, settings.showExploreTab) { settings.showExploreTab = $0 },
            toggle("tabFM", IOSTab.fm.title, settings.showFMTab) { settings.showFMTab = $0 },
            toggle("tabSearch", IOSTab.search.title, settings.showSearchTab) { settings.showSearchTab = $0 },
            caption("tabSearchCaption", String(localized: "关闭「搜索」后，可点「推荐」右上角的放大镜搜索")),
        ])
    }

    // MARK: iCloud

    private var syncError: String? { syncConnectionError ?? sync.errorMessage }

    private func syncSection() -> SettingsSection {
        let sync = sync
        var rows: [SettingsRow] = [
            toggle("sync", String(localized: "同步"), subtitle: String(localized: "在设备间接续播放，同步设置"),
                   sync.enabled) { [weak self] enabled in self?.setSyncEnabled(enabled) },
        ]
        if sync.enabled {
            rows.append(toggle("loginSync", String(localized: "登录同步"), sync.loginEnabled) { [weak self] enabled in
                self?.setLoginSyncEnabled(enabled)
            })
            rows.append(caption("loginSyncCaption", String(localized: "允许已连接的设备登录此账号，登录信息以同步密码加密")))
            if sync.loginEnabled, sync.connected {
                switch sync.loginKeyState {
                case .unset:
                    rows.append(passphraseButton("setPassphrase", String(localized: "设置同步密码"), .create))
                case .locked:
                    rows.append(passphraseButton("enterPassphrase", String(localized: "输入同步密码"), .unlock))
                    // A forgotten passphrase is replaced, not recovered.
                    rows.append(passphraseButton("resetPassphrase", String(localized: "重设同步密码"), .create))
                case .unlocked:
                    rows.append(passphraseButton("changePassphrase", String(localized: "更改同步密码"), .create))
                }
            }
        }
        if !sync.connected, sync.enabled || syncError != nil {
            rows.append(SettingsRow(id: "reconnect", title: String(localized: "重新连接"),
                                    kind: .button(destructive: false, busy: false) { [weak self] in self?.pickSyncFolder() }))
        }
        if let error = syncError {
            rows.append(caption("syncError", error, color: .systemRed))
        }
        return SettingsSection(id: "sync", header: "iCloud", rows: rows)
    }

    private func passphraseButton(_ id: String, _ title: String, _ mode: LoginPassphraseMode) -> SettingsRow {
        SettingsRow(id: id, title: title, kind: .button(destructive: false, busy: false) { [weak self] in
            self?.askPassphrase(mode)
        })
    }

    private func setSyncEnabled(_ enabled: Bool) {
        Task {
            syncConnectionError = nil
            setNeedsRowsUpdate()
            if enabled {
                do {
                    if try await !sync.enable() { pickSyncFolder() }
                } catch is CancellationError {
                    return
                } catch {
                    syncConnectionError = error.localizedDescription
                }
            } else {
                _ = await sync.disable()
            }
            setNeedsRowsUpdate()
        }
    }

    private func setLoginSyncEnabled(_ enabled: Bool) {
        // Nothing is shared until this device holds the folder's key.
        if enabled, sync.loginKeyState != .unlocked {
            askPassphrase(sync.loginKeyState == .unset ? .create : .unlock)
        } else {
            Task { await sync.setLoginEnabled(enabled) }
        }
    }

    private func askPassphrase(_ mode: LoginPassphraseMode) {
        LoginPassphrasePrompt.present(mode, from: self) { [weak self] passphrase, confirmation in
            guard let self else { return }
            Task {
                self.syncConnectionError = nil
                do {
                    switch mode {
                    case .create: try await self.sync.createLoginKey(passphrase: passphrase, confirmation: confirmation)
                    case .unlock: try await self.sync.unlockLogin(passphrase: passphrase)
                    }
                    if !self.sync.loginEnabled { await self.sync.setLoginEnabled(true) }
                } catch is CancellationError {
                } catch { self.syncConnectionError = error.localizedDescription }
                self.setNeedsRowsUpdate()
            }
        }
    }

    private func pickSyncFolder() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        pickingSyncFolder = true
        topmostPresented.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        if pickingSyncFolder {
            pickingSyncFolder = false
            syncConnectionError = nil
            Task { await sync.connect(to: url) }
        } else {
            CustomSourceImport.run { try await CustomSourceStore.shared.import(from: url) }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        pickingSyncFolder = false
    }

    // MARK: 账号 / 更新 / version

    /// 听歌统计 / 听歌识曲 / 本地 K 歌 / 喜马拉雅相声入口。
    private func extraFeaturesSection() -> SettingsSection {
        // 打开设置页即确保运行日志钩子已安装（幂等，主程在启动处
        // 调用 RunLog.bootstrap() 后此处为无操作）。
        RunLog.bootstrap()
        func row(_ id: String, _ title: String, _ image: String,
                 _ make: @escaping () -> UIViewController) -> SettingsRow {
            var row = SettingsRow(id: id, title: title,
                                  kind: .navigation(value: nil) { [weak self] in
                                      self?.navigationController?.pushViewController(make(), animated: true)
                                  })
            row.image = image
            return row
        }
        return SettingsSection(id: "extraFeatures", header: String(localized: "更多功能"), rows: [
            toggle("showHomeShazam", String(localized: "首页显示听歌识曲"), settings.showHomeShazam) {
                SettingsManager.shared.showHomeShazam = $0
            },
            toggle("showHomeStats", String(localized: "首页显示听歌统计"), settings.showHomeStats) {
                SettingsManager.shared.showHomeStats = $0
            },
            toggle("showXimalayaLoadMore", String(localized: "相声页显示「加载更多」按钮"), settings.showXimalayaLoadMoreButton) {
                SettingsManager.shared.showXimalayaLoadMoreButton = $0
            },
            row("listeningStats", String(localized: "听歌统计"), "chart.bar.fill") {
                ListeningStatsViewController()
            },
            row("shazam", String(localized: "听歌识曲"), "waveform.badge.magnifyingglass") {
                ShazamRecognizeViewController()
            },
            row("karaoke", String(localized: "K 歌房（本地跟唱）"), "mic.fill") {
                KaraokeViewController()
            },
            row("ximalaya", String(localized: "喜马拉雅相声"), "waveform.and.mic") {
                XimalayaCrosstalkViewController()
            },
            row("plugins", String(localized: "插件"), "puzzlepiece.extension.fill") {
                PluginManagerViewController()
            },
            row("runLog", String(localized: "运行日志"), "doc.text.magnifyingglass") {
                RunLogViewController()
            },
        ])
    }

    private func accountSection() -> SettingsSection {
        var platformRow = SettingsRow(id: "platformAccounts",
                                      title: String(localized: "账号管理（六平台）"),
                                      kind: .navigation(value: nil) { [weak self] in
                                          self?.navigationController?.pushViewController(
                                              PlatformAccountsViewController(), animated: true)
                                      })
        platformRow.image = "person.2.fill"
        var rows: [SettingsRow] = [platformRow]
        if let profile = account.profile {
            rows += [
                SettingsRow(id: "currentAccount", title: String(localized: "当前账号"), kind: .value(profile.nickname)),
                SettingsRow(id: "logout", title: String(localized: "退出登录"), kind: .button(destructive: true, busy: false) {
                    Task {
                        do { try await AccountStore.shared.logout() }
                        catch { ToastCenter.shared.show(error.localizedDescription) }
                    }
                }),
            ]
        } else {
            var row = SettingsRow(id: "signedOut", title: String(localized: "未登录"), kind: .value(""))
            row.titleColor = .secondaryLabel
            rows.append(row)
        }
        return SettingsSection(id: "account", header: String(localized: "账号"), rows: rows)
    }

    private func versionSection() -> SettingsSection {
        var row = SettingsRow(id: "version", title: "Uaena Music", kind: .custom(
            reuseKey: "version",
            make: {
                let name = UILabel()
                name.text = "Uaena Music"
                name.font = .preferredFont(forTextStyle: .headline)
                name.adjustsFontForContentSizeCategory = true
                name.textColor = .secondaryLabel
                let version = UILabel()
                version.text = "版本 " + AppVersionInfo.versionAndBuild
                let caption2 = UIFont.preferredFont(forTextStyle: .caption2)
                version.font = .monospacedDigitSystemFont(ofSize: caption2.pointSize + 3, weight: .semibold)
                version.textColor = .secondaryLabel
                let stack = UIStackView(arrangedSubviews: [name, version])
                stack.axis = .vertical
                stack.alignment = .center
                stack.spacing = 2
                let container = UIView()
                container.addPinnedSubview(stack, insets: UIEdgeInsets(top: 24, left: 0, bottom: 32, right: 0))
                container.isAccessibilityElement = true
                container.accessibilityLabel = AppVersionInfo.accessibilityLabel
                return container
            },
            update: { _ in }))
        row.plainBackground = true
        return SettingsSection(id: "version", rows: [row])
    }

    // MARK: Navigation

    private func openSoundEffects() {
        navigationController?.pushViewController(SoundEffectsViewController(initialSection: .effects), animated: true)
    }

    private func openStorage() {
        let storage = StorageSpaceViewController { [weak self] in
            // Shows once the sheet is gone.
            self?.dismiss(animated: true) { AppRouter.shared.open(.downloaded) }
        }
        navigationController?.pushViewController(storage, animated: true)
    }
}

/// The slider rows: 歌词字号 with a live preview line (#187), and the ambient
/// background 背景色强度 (50%–150%, step 10%).
final class SettingsSliderView: UIView {
    enum Kind {
        case lyricsFont, ambientIntensity, glassTransparency
        case backgroundOpacity, backgroundBlur, backgroundDim
        var title: String {
            switch self {
            case .lyricsFont: return String(localized: "歌词字号")
            case .ambientIntensity: return String(localized: "背景色强度")
            case .glassTransparency: return String(localized: "全局透明度")
            case .backgroundOpacity: return String(localized: "背景图透明度")
            case .backgroundBlur: return String(localized: "背景图模糊")
            case .backgroundDim: return String(localized: "背景图暗化")
            }
        }
    }

    private let kind: Kind
    private let settings = SettingsManager.shared
    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let slider = UISlider()
    private let preview = UILabel()

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        valueLabel.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
        valueLabel.textColor = .secondaryLabel
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [titleLabel, valueLabel])
        header.spacing = 8
        slider.minimumTrackTintColor = NativeTheme.accent
        slider.addAction(UIAction { [weak self] _ in self?.sliderChanged() }, for: .valueChanged)

        let stack = UIStackView(arrangedSubviews: [header, slider])
        stack.axis = .vertical
        stack.spacing = 6
        switch kind {
        case .lyricsFont:
            titleLabel.text = String(localized: "歌词字号")
            let range = SettingsManager.lyricsFontScaleRange
            slider.minimumValue = Float(range.lowerBound)
            slider.maximumValue = Float(range.upperBound)
            slider.accessibilityLabel = String(localized: "歌词字号")
            preview.text = String(localized: "这是一行歌词预览")
            preview.textAlignment = .center
            preview.adjustsFontSizeToFitWidth = true
            preview.minimumScaleFactor = 0.5
            preview.isAccessibilityElement = false
            let previewBox = UIView()
            previewBox.backgroundColor = GlassStyle.cardFill()
            previewBox.layer.cornerRadius = 10
            previewBox.layer.cornerCurve = .continuous
            previewBox.addPinnedSubview(preview, insets: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
            stack.addArrangedSubview(previewBox)
            stack.setCustomSpacing(10, after: slider)
        case .glassTransparency:
            titleLabel.text = String(localized: "全局透明度")
            let range = SettingsManager.glassTransparencyRange
            slider.minimumValue = Float(range.lowerBound)
            slider.maximumValue = Float(range.upperBound)
            slider.accessibilityLabel = String(localized: "全局透明度")
            let low = UILabel(), high = UILabel()
            low.text = String(localized: "0% 更实")
            high.text = String(localized: "100% 更透")
            for label in [low, high] {
                label.font = .preferredFont(forTextStyle: .caption1)
                label.textColor = .secondaryLabel
            }
            let ends = UIStackView(arrangedSubviews: [low, UIView(), high])
            stack.addArrangedSubview(ends)
        case .backgroundOpacity, .backgroundBlur, .backgroundDim:
            titleLabel.text = kind.title
            slider.minimumValue = 0
            slider.maximumValue = 1
            slider.accessibilityLabel = kind.title
            let low = UILabel(), high = UILabel()
            low.text = "0%"
            high.text = "100%"
            for label in [low, high] {
                label.font = .preferredFont(forTextStyle: .caption1)
                label.textColor = .secondaryLabel
            }
            stack.addArrangedSubview(UIStackView(arrangedSubviews: [low, UIView(), high]))
        case .ambientIntensity:
            titleLabel.text = String(localized: "背景色强度")
            let range = SettingsManager.mainWindowAmbientBackgroundIntensityRange
            slider.minimumValue = Float(range.lowerBound)
            slider.maximumValue = Float(range.upperBound)
            slider.accessibilityLabel = String(localized: "背景色强度")
            let low = UILabel(), high = UILabel()
            low.text = "50%"
            high.text = "150%"
            for label in [low, high] {
                label.font = .preferredFont(forTextStyle: .caption1)
                label.textColor = .secondaryLabel
            }
            let ends = UIStackView(arrangedSubviews: [low, UIView(), high])
            stack.addArrangedSubview(ends)
        }
        addPinnedSubview(stack, insets: UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0))
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var value: Double {
        switch kind {
        case .lyricsFont: return settings.lyricsFontScale
        case .ambientIntensity: return settings.mainWindowAmbientBackgroundIntensity
        case .glassTransparency: return settings.glassTransparency
        case .backgroundOpacity: return settings.customBackgroundOpacity
        case .backgroundBlur: return settings.customBackgroundBlur
        case .backgroundDim: return settings.customBackgroundDim
        }
    }

    func update() {
        let value = value
        if !slider.isTracking { slider.value = Float(value) }
        valueLabel.text = "\(Int((value * 100).rounded()))%"
        slider.accessibilityValue = valueLabel.text
        if kind == .lyricsFont {
            // The active line of the now-playing lyrics: 26pt bold.
            preview.font = .systemFont(ofSize: 26 * value, weight: .bold)
        }
    }

    private func sliderChanged() {
        switch kind {
        case .lyricsFont:
            // 5% steps.
            settings.lyricsFontScale = (Double(slider.value) * 20).rounded() / 20
        case .ambientIntensity:
            settings.mainWindowAmbientBackgroundIntensity = (Double(slider.value) * 10).rounded() / 10
        case .glassTransparency:
            // 2% 步进（范围放宽到极透端可细调），拖动时全 App 玻璃实时跟随。
            settings.glassTransparency = (Double(slider.value) * 50).rounded() / 50
        case .backgroundOpacity:
            settings.customBackgroundOpacity = (Double(slider.value) * 20).rounded() / 20
        case .backgroundBlur:
            settings.customBackgroundBlur = (Double(slider.value) * 20).rounded() / 20
        case .backgroundDim:
            settings.customBackgroundDim = (Double(slider.value) * 20).rounded() / 20
        }
        update()
    }
}
#endif
