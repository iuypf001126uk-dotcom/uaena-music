#if os(iOS)
import Combine
import UIKit

/// 账号管理 — the five platform account cards (Uaena Music, layout after the
/// reference video): coloured card per platform with login state, an
/// enable switch, drag-to-reorder priority, and login-data export/import
/// through the clipboard. Only NetEase login is connected so far; KuGou
/// search is connected without login; QQ / 汽水 / 波点 are framework cards
/// that say 待接入 rather than pretending.
@MainActor
final class PlatformAccountsViewController: UITableViewController {
    private let store = PlatformAccountStore.shared
    private let account = AccountStore.shared
    private var bag = CancellableBag()

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "账号管理")
        navigationItem.largeTitleDisplayMode = .never
        // 高透明底：丁香渐变背板（深色低饱和深紫灰，不纯黑），行半透明。
        tableView.backgroundView = GlassBackdropView()
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        navigationItem.rightBarButtonItem = editButtonItem
        installGlassBackdrop(inNavigationBar: true)
        tableView.register(PlatformCardCell.self, forCellReuseIdentifier: PlatformCardCell.reuseIdentifier)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "action")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 76
        // 表头/表尾高度显式按文字计算（见 heightForHeader/Footer）：
        // automaticDimension + estimated 在真机上把两行说明压成
        // 一行高，文字溢出与首行/迷你条重叠（2026-12-12 截图）。
        tableView.estimatedSectionHeaderHeight = 64
        tableView.estimatedSectionFooterHeight = 120
        // 悬浮播放条 + 标签栏会盖住列表底部（截图反馈）：按新尺寸
        // （播放条 68 + 间距 10 + 底栏 80）留足安全间距，滚到底最后一行完整露出。
        tableView.contentInset.bottom = 16
        tableView.verticalScrollIndicatorInsets.bottom = 16
        coalescedChanges(of: store, account) { [weak self] in self?.tableView.reloadData() }
            .store(in: &bag)
        // 全局透明度变化时行填充同步（延后一拍读新值）。
        SettingsManager.shared.$glassTransparency
            .sinkDistinctOnMain { [weak self] _ in
                DispatchQueue.main.async { self?.tableView.reloadData() }
            }
            .store(in: &bag)
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        tableView.setEditing(editing, animated: animated)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 底部避让兜底：壳层 additionalSafeAreaInsets 若没传到本页，
        // adjustedContentInset 不足迷你条+底栏高度时补齐差额，
        // 保证滚到底「导出登录数据」完整露出、不被底栏截断；
        // 已传到时不重复叠加（此前双重计算叠加约 350pt）。
        let chrome = Theme.Layout.FloatingChrome.fullChromeClearance
        let deficit = chrome - tableView.adjustedContentInset.bottom
        if deficit > 1 {
            tableView.contentInset.bottom += deficit
            tableView.verticalScrollIndicatorInsets.bottom = tableView.contentInset.bottom
        }
    }

    private func headerText(_ section: Int) -> String {
        section == 0
            ? String(localized: "六个账户（音乐平台可拖动排序，喜马拉雅为相声账户）· 排最上面的启用账号决定推荐页来源")
            : String(localized: "登录数据")
    }

    private func footerText(_ section: Int) -> String {
        section == 0
            ? String(localized: "五音乐平台搜索全部免登录接入（探索页可切换/聚合），登录只用于账号歌单与会员音质，关闭的平台不参与聚合搜索。喜马拉雅走手机登录（官方移动登录页手机号验证码，PC 扫码备选），官方未开放时长上报，听相声只做本地统计。")
            : String(localized: "导出内容包含网易云登录凭据，请勿分享给他人。")
    }

    /// 按可用宽度实测文字高度，表头/表尾不再靠估算。
    private func textHeight(_ text: String, top: CGFloat, bottom: CGFloat) -> CGFloat {
        let width = max(tableView.bounds.width - 56, 200)
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: UIFont.preferredFont(forTextStyle: .footnote)],
            context: nil)
        return ceil(rect.height) + top + bottom
    }

    // MARK: Table

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? store.order.count + 1 : 2
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        // Explicit header view with its own height: the system title header
        // overlapped the first row （汽水音乐） when its height was estimated.
        let header = UIView()
        let label = UILabel()
        label.text = headerText(section)
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 36),
            label.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -20),
            label.topAnchor.constraint(equalTo: header.topAnchor, constant: 18),
            label.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -8),
        ])
        return header
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        textHeight(headerText(section), top: 18, bottom: 8)
    }

    override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        let footer = UIView()
        let label = UILabel()
        label.text = footerText(section)
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 36),
            label.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -20),
            label.topAnchor.constraint(equalTo: footer.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: footer.bottomAnchor, constant: -14),
        ])
        return footer
    }

    override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        textHeight(footerText(section), top: 8, bottom: 14)
    }

    override func tableView(_ tableView: UITableView,
                            cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 1 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "action", for: indexPath)
            var content = cell.defaultContentConfiguration()
            content.text = indexPath.row == 0
                ? String(localized: "导出登录数据到剪贴板")
                : String(localized: "从剪贴板导入登录数据")
            content.image = UIImage(systemName: indexPath.row == 0 ? "doc.on.clipboard" : "clipboard")
            cell.contentConfiguration = content
            cell.accessoryType = .none
            cell.backgroundColor = GlassStyle.cardFill()
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: PlatformCardCell.reuseIdentifier,
                                                 for: indexPath) as! PlatformCardCell
        if indexPath.row == store.order.count {
            // 第 6 个账户：喜马拉雅（手机登录优先，PC 扫码备选，不参与音乐聚合搜索）。
            cell.configure(name: String(localized: "喜马拉雅"),
                           tileText: "喜",
                           brand: UIColor(red: 0.98, green: 0.38, blue: 0.16, alpha: 1),
                           stateText: XimalayaAccountStore.stateText,
                           isLoggedIn: XimalayaAccountStore.isLoggedIn,
                           isEnabled: XimalayaAccountStore.isEnabled) { isOn in
                XimalayaAccountStore.isEnabled = isOn
            }
            return cell
        }
        let platform = store.order[indexPath.row]
        cell.configure(platform: platform,
                       stateText: store.loginStateText(for: platform),
                       isLoggedIn: store.isLoggedIn(platform),
                       isEnabled: store.isEnabled(platform)) { [weak self] isOn in
            self?.store.setEnabled(isOn, for: platform)
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 1 {
            if indexPath.row == 0 { exportLoginData() } else { importLoginData() }
            return
        }
        if indexPath.row == store.order.count {
            if XimalayaAccountStore.isLoggedIn {
                let alert = UIAlertController(
                    title: String(localized: "喜马拉雅已登录"),
                    message: XimalayaAccountStore.stateText, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: String(localized: "退出登录"), style: .destructive) { [weak self] _ in
                    Task { @MainActor in
                        await XimalayaAccountStore.logout()
                        self?.tableView.reloadData()
                    }
                })
                alert.addAction(UIAlertAction(title: String(localized: "好"), style: .cancel))
                present(alert, animated: true)
            } else {
                let login = XimalayaLoginViewController()
                login.onLoginFinished = { [weak self] in self?.tableView.reloadData() }
                let nav = UINavigationController(rootViewController: login)
                nav.modalPresentationStyle = .pageSheet
                present(nav, animated: true)
            }
            return
        }
        let platform = store.order[indexPath.row]
        switch platform {
        case .netease:
            if account.isLoggedIn {
                showMessage(String(localized: "网易云音乐已登录：\(account.profile?.nickname ?? "")"))
            } else {
                AppRouter.shared.openLogin()
            }
        case .kugou, .qishui, .qq, .bodian:
            let login = PlatformLoginViewController(platform: platform)
            let nav = UINavigationController(rootViewController: login)
            nav.modalPresentationStyle = .pageSheet
            present(nav, animated: true)
        }
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        // 喜马拉雅行固定在最后，不参与音乐平台优先级排序。
        indexPath.section == 0 && indexPath.row < store.order.count
    }

    override func tableView(_ tableView: UITableView,
                            moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
        guard sourceIndexPath.section == 0, destinationIndexPath.section == 0 else {
            tableView.reloadData()
            return
        }
        store.move(fromOffsets: IndexSet(integer: sourceIndexPath.row),
                   toOffset: destinationIndexPath.row > sourceIndexPath.row
                       ? destinationIndexPath.row + 1 : destinationIndexPath.row)
    }

    override func tableView(_ tableView: UITableView,
                            targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath,
                            toProposedIndexPath proposedDestinationIndexPath: IndexPath) -> IndexPath {
        proposedDestinationIndexPath.section == 0
            ? proposedDestinationIndexPath
            : IndexPath(row: store.order.count - 1, section: 0)
    }

    override func tableView(_ tableView: UITableView,
                            editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
        .none
    }

    override func tableView(_ tableView: UITableView,
                            shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }

    // MARK: Login data clipboard

    private struct LoginDataExport: Codable {
        var version: Int = 1
        var platformOrder: [String]
        var platformEnabled: [String]
        /// NetEase cookies, when logged in. Sensitive: the export warning
        /// in the footer says so, and nothing leaves the device except
        /// through the user's own clipboard action.
        var neteaseCookies: [String: String]?
        /// QQ/酷狗/汽水/波点登录凭据（Keychain 本地存储，导出随剪贴板走）。
        var platformCredentials: [String: PlatformCredential]?
    }

    private func exportLoginData() {
        let payload = LoginDataExport(
            platformOrder: store.order.map(\.rawValue),
            platformEnabled: store.enabled.map(\.rawValue).sorted(),
            neteaseCookies: account.hasAuthCookie ? MusicClient.shared.authenticationCookies() : nil,
            platformCredentials: Dictionary(uniqueKeysWithValues: MusicPlatform.allCases.compactMap { platform in
                PlatformCredentialStore.load(platform).map { (platform.rawValue, $0) }
            }))
        guard let data = try? JSONEncoder().encode(payload),
              let text = String(data: data, encoding: .utf8) else {
            showMessage(String(localized: "导出失败"))
            return
        }
        UIPasteboard.general.string = text
        ToastCenter.shared.show(String(localized: "登录数据已复制到剪贴板"))
    }

    private func importLoginData() {
        guard let text = UIPasteboard.general.string,
              let data = text.data(using: .utf8),
              let payload = try? JSONDecoder().decode(LoginDataExport.self, from: data) else {
            showMessage(String(localized: "剪贴板中没有可导入的登录数据"))
            return
        }
        for raw in payload.platformEnabled {
            if let platform = MusicPlatform(rawValue: raw) { store.setEnabled(true, for: platform) }
        }
        for platform in MusicPlatform.allCases where !payload.platformEnabled.contains(platform.rawValue) {
            store.setEnabled(false, for: platform)
        }
        let wanted = payload.platformOrder.compactMap(MusicPlatform.init(rawValue:))
        for (index, platform) in wanted.enumerated() {
            if let current = store.order.firstIndex(of: platform), current != index {
                store.move(fromOffsets: IndexSet(integer: current),
                           toOffset: index > current ? index + 1 : index)
            }
        }
        for (raw, credential) in payload.platformCredentials ?? [:] {
            if let platform = MusicPlatform(rawValue: raw) {
                PlatformCredentialStore.save(credential, for: platform)
            }
        }
        store.refreshLoginState()
        if let cookies = payload.neteaseCookies, let musicU = cookies["MUSIC_U"], !musicU.isEmpty {
            Task {
                do {
                    try await account.importCookieLogin("MUSIC_U=\(musicU)") { true }
                    await account.bootstrap()
                    ToastCenter.shared.show(String(localized: "登录数据已导入"))
                } catch {
                    showMessage(String(localized: "网易云登录导入失败：\(error.localizedDescription)"))
                }
            }
        } else {
            ToastCenter.shared.show(String(localized: "平台设置已导入"))
        }
    }

    private func showMessage(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "好"), style: .default))
        present(alert, animated: true)
    }
}

/// One coloured platform card: brand-tinted icon tile, name, login state,
/// enable switch.
private final class PlatformCardCell: UITableViewCell {
    static let reuseIdentifier = "PlatformCardCell"

    private let tile = UIView()
    private let tileLabel = UILabel()
    private let nameLabel = UILabel()
    private let stateLabel = UILabel()
    private let enableLabel = UILabel()
    private let toggle = UISwitch()
    private var onToggle: ((Bool) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        tile.layer.cornerRadius = 10
        tile.layer.cornerCurve = .continuous
        tileLabel.textColor = .white
        tileLabel.font = .systemFont(ofSize: 15, weight: .bold)
        tileLabel.textAlignment = .center
        nameLabel.font = .preferredFont(forTextStyle: .headline)
        nameLabel.numberOfLines = 1
        nameLabel.lineBreakMode = .byClipping
        nameLabel.adjustsFontSizeToFitWidth = true
        nameLabel.minimumScaleFactor = 0.85
        // 平台名完整显示不截断：抗压缩最高，宁可副标题换行。
        nameLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        nameLabel.setContentHuggingPriority(.required, for: .horizontal)
        stateLabel.font = .preferredFont(forTextStyle: .subheadline)
        stateLabel.textColor = .secondaryLabel
        // 副标题完整显示：允许换行，绝不截断成「免登录搜索·账…」。
        stateLabel.numberOfLines = 2
        stateLabel.lineBreakMode = .byTruncatingTail
        stateLabel.font = .preferredFont(forTextStyle: .footnote)
        stateLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let labels = UIStackView(arrangedSubviews: [nameLabel, stateLabel])
        labels.axis = .vertical
        labels.spacing = 2
        labels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        // 「启用」与开关横排：标签固定不换行、不被挤压，开关不挤压名称。
        enableLabel.text = String(localized: "启用")
        enableLabel.font = .preferredFont(forTextStyle: .footnote)
        enableLabel.textColor = .secondaryLabel
        enableLabel.numberOfLines = 1
        enableLabel.lineBreakMode = .byClipping
        enableLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        enableLabel.setContentHuggingPriority(.required, for: .horizontal)
        let enableStack = UIStackView(arrangedSubviews: [enableLabel, toggle])
        enableStack.axis = .horizontal
        enableStack.alignment = .center
        enableStack.spacing = 6
        enableStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        enableStack.setContentHuggingPriority(.required, for: .horizontal)
        let stack = UIStackView(arrangedSubviews: [tile, labels, enableStack])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        tile.addSubview(tileLabel)
        tileLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: 44),
            tile.heightAnchor.constraint(equalToConstant: 44),
            tileLabel.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            tileLabel.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
        ])
        toggle.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onToggle?(self.toggle.isOn)
        }, for: .valueChanged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(platform: MusicPlatform, stateText: String, isLoggedIn: Bool,
                   isEnabled: Bool, onToggle: @escaping (Bool) -> Void) {
        configure(name: platform.displayName,
                  tileText: String(platform.shortName.prefix(1)),
                  brand: Self.brandColor(platform),
                  stateText: stateText, isLoggedIn: isLoggedIn,
                  isEnabled: isEnabled, onToggle: onToggle)
    }

    func configure(name: String, tileText: String, brand: UIColor, stateText: String,
                   isLoggedIn: Bool, isEnabled: Bool, onToggle: @escaping (Bool) -> Void) {
        self.onToggle = onToggle
        // 单行高透玻璃卡：清玻璃填充 + 细高光描边 + 圆角，保留单行
        // 列表层次感，背景图透过卡片看得见，不要生硬白框。
        backgroundColor = GlassStyle.cardFill()
        layer.borderWidth = 0.5
        layer.borderColor = GlassStyle.cardStroke().resolvedColor(with: traitCollection).cgColor
        layer.cornerRadius = 16
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.08
        layer.shadowRadius = 6
        layer.shadowOffset = CGSize(width: 0, height: 2)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        clipsToBounds = true
        tile.backgroundColor = brand.withAlphaComponent(isEnabled ? 0.38 : 0.16)
        tile.layer.borderWidth = 0.5
        tile.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        tileLabel.text = tileText
        nameLabel.text = name
        nameLabel.textColor = isEnabled ? .label : .secondaryLabel
        stateLabel.text = (isLoggedIn ? "● " : "○ ") + stateText
        toggle.isOn = isEnabled
        toggle.onTintColor = brand
        accessoryType = .none
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.72,
                       initialSpringVelocity: 0.4) {
            self.transform = highlighted ? CGAffineTransform(scaleX: 0.98, y: 0.98) : .identity
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            layer.borderColor = GlassStyle.cardStroke().resolvedColor(with: traitCollection).cgColor
        }
    }

    private static func brandColor(_ platform: MusicPlatform) -> UIColor {
        switch platform {
        case .qishui: return UIColor(red: 0.98, green: 0.45, blue: 0.20, alpha: 1)
        case .qq: return UIColor(red: 0.19, green: 0.76, blue: 0.35, alpha: 1)
        case .netease: return UIColor(red: 0.92, green: 0.20, blue: 0.20, alpha: 1)
        case .kugou: return UIColor(red: 0.10, green: 0.55, blue: 0.95, alpha: 1)
        case .bodian: return UIColor(red: 0.55, green: 0.35, blue: 0.95, alpha: 1)
        }
    }
}
#endif
