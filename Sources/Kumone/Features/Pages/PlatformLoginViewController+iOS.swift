#if os(iOS)
import CoreImage
import Photos
import UIKit
import WebKit

/// Per-platform login sheet. Priority fixed by the user: QR scan first
/// (default), phone + SMS code second, no Cookie paste entry.
/// QQ / 汽水 / 酷狗 / 波点 all have real QR channels; credentials go only
/// to the platform's official endpoints and the local Keychain.
@MainActor
final class PlatformLoginViewController: UIViewController {
    private var platform: MusicPlatform
    private let qrImageView = UIImageView()
    private let statusLabel = UILabel()
    private let phoneField = UITextField()
    private let codeField = UITextField()
    private let segment = UISegmentedControl(items: [
        String(localized: "扫码登录"), String(localized: "手机号登录"),
    ])
    private let qrStack = UIStackView()
    private let phoneStack = UIStackView()
    private var pollTask: Task<Void, Never>?
    /// 当前二维码的一次状态查询（「我已扫码」按钮立即查，不用干等轮询）。
    private var manualPoll: (() async throws -> PlatformLoginService.QRLoginState)?
    private var platformButtons: [MusicPlatform: UIButton] = [:]
    private let qqChannel = UISegmentedControl(items: ["QQ", String(localized: "微信"), String(localized: "QQ音乐")])
    private let spinner = UIActivityIndicatorView(style: .large)

    init(platform: MusicPlatform) {
        self.platform = platform
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "登录账号")
        installGlassBackdrop(inNavigationBar: true)
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close, target: self, action: #selector(close))

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 18
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
        ])

        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textColor = .secondaryLabel

        if let credential = PlatformCredentialStore.load(platform) {
            statusLabel.text = String(localized: "已登录：\(credential.nickname)")
            stack.addArrangedSubview(statusLabel)
            stack.addArrangedSubview(makeButton(String(localized: "退出登录"), destructive: true) { [weak self] in
                guard let self else { return }
                PlatformCredentialStore.clear(self.platform)
                PlatformAccountStore.shared.refreshLoginState()
                self.close()
            })
            return
        }

        GlassStyle.styleSegmented(segment)
        segment.selectedSegmentIndex = 0
        // QQ 无手机号登录通道：去掉假标签只留扫码（2026-12-11
        // 装机反馈填完才报「请用扫码登录」）。网易云走独立登录页。
        // 波点手机号接口实测 404 为假入口，同 QQ 只留扫码。
        if platform == .qq || platform == .bodian {
            segment.isHidden = true
        }
        segment.addAction(UIAction { [weak self] _ in self?.segmentChanged() }, for: .valueChanged)
        // 五平台图标排（视频形式）：点选切换并自动获取该平台二维码，
        // 选中红色高亮；喜马拉雅在账号管理第六入口。
        let platformRow = UIStackView()
        platformRow.axis = .horizontal
        platformRow.distribution = .fillEqually
        platformRow.spacing = 8
        for item in [MusicPlatform.netease, .qq, .kugou, .qishui, .bodian] {
            var config = UIButton.Configuration.tinted()
            config.title = item.shortName
            config.cornerStyle = .capsule
            config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 4, bottom: 10, trailing: 4)
            let button = UIButton(configuration: config)
            button.addAction(UIAction { [weak self] _ in self?.switchPlatform(item) }, for: .touchUpInside)
            platformButtons[item] = button
            platformRow.addArrangedSubview(button)
        }
        stack.addArrangedSubview(platformRow)
        stack.addArrangedSubview(segment)
        GlassStyle.styleSegmented(qqChannel)
        qqChannel.selectedSegmentIndex = 0
        qqChannel.isHidden = platform != .qq
        qqChannel.addAction(UIAction { [weak self] _ in self?.updateQQChannelHint() }, for: .valueChanged)
        stack.addArrangedSubview(qqChannel)

        // QR first (default).
        qrStack.axis = .vertical
        qrStack.spacing = 14
        qrStack.alignment = .center
        qrImageView.contentMode = .scaleAspectFit
        qrImageView.backgroundColor = UIColor.white.withAlphaComponent(0.92)
        qrImageView.layer.cornerRadius = 20
        qrImageView.layer.cornerCurve = .continuous
        qrImageView.clipsToBounds = true
        qrImageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            qrImageView.widthAnchor.constraint(equalToConstant: 260),
            qrImageView.heightAnchor.constraint(equalToConstant: 260),
        ])
        qrImageView.accessibilityLabel = String(localized: "\(platform.displayName)登录二维码")
        qrStack.addArrangedSubview(qrImageView)
        qrStack.addArrangedSubview(makeButton(String(localized: "我已扫码，检查登录状态")) { [weak self] in
            self?.checkLoginNow()
        })
        spinner.color = .systemRed
        spinner.translatesAutoresizingMaskIntoConstraints = false
        qrImageView.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: qrImageView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: qrImageView.centerYAnchor),
        ])
        qrStack.addArrangedSubview(makeButton(String(localized: "刷新二维码"), primary: true) { [weak self] in
            self?.startQR()
        })
        qrStack.addArrangedSubview(makeButton(String(localized: "取消")) { [weak self] in
            self?.close()
        })
        qrStack.addArrangedSubview(makeButton(String(localized: "保存二维码到相册")) { [weak self] in
            self?.saveQRToAlbum()
        })
        qrStack.addArrangedSubview(makeButton(String(localized: "转平台官方登录（网页）")) { [weak self] in
            self?.openOfficialWebLogin()
        })
        let guide = UILabel()
        guide.numberOfLines = 0
        guide.textAlignment = .center
        guide.font = .preferredFont(forTextStyle: .footnote)
        guide.textColor = .secondaryLabel
        guide.text = String(localized: "同一台手机扫码：先保存二维码，再打开对应 App 的扫一扫从相册选图。二维码到期前会自动刷新，不用手动点。")
        qrStack.addArrangedSubview(guide)
        stack.addArrangedSubview(qrStack)

        // Phone second.
        phoneStack.axis = .vertical
        phoneStack.spacing = 14
        phoneStack.alignment = .fill
        phoneStack.isHidden = true
        phoneField.placeholder = String(localized: "手机号")
        phoneField.keyboardType = .phonePad
        phoneField.textContentType = .telephoneNumber
        styleGlassField(phoneField)
        codeField.placeholder = String(localized: "验证码")
        codeField.keyboardType = .numberPad
        codeField.textContentType = .oneTimeCode
        styleGlassField(codeField)
        phoneStack.addArrangedSubview(phoneField)
        let codeRow = UIStackView(arrangedSubviews: [codeField])
        codeRow.spacing = 12
        codeRow.addArrangedSubview(makeButton(String(localized: "发送验证码")) { [weak self] in
            self?.sendCode()
        })
        phoneStack.addArrangedSubview(codeRow)
        phoneStack.addArrangedSubview(makeButton(String(localized: "登录")) { [weak self] in
            self?.loginWithCode()
        })
        phoneStack.addArrangedSubview(makeButton(String(localized: "转平台官方登录（网页）")) { [weak self] in
            self?.openOfficialWebLogin()
        })
        stack.addArrangedSubview(phoneStack)

        statusLabel.text = String(localized: "正在获取二维码…")
        stack.addArrangedSubview(statusLabel)
        startQR()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTask?.cancel()
    }

    @objc private func close() { dismiss(animated: true) }

    /// 转平台官方登录：App 内打开平台官方网页登录页，用户在官方
    /// 页面完成登录/二次验证，会话 Cookie 同步回账号管理核实。
    /// 扫码/手机号保留作备选。QQ/汽水优先此路线绕开轮询卡点。
    private func openOfficialWebLogin() {
        // 汽水网页入口实测跳抖音宣传落地页（sso.douyin.com 裸域名
        // 无 aid/next 参数被导流下载页），下线假入口，改手机号。
        if platform == .qishui {
            segment.selectedSegmentIndex = 1
            segmentChanged()
            statusLabel.text = String(localized: "汽水网页登录会跳到抖音宣传页，已下线该入口；请用手机号验证码登录，或扫码后按提示完成二次验证")
            return
        }
        pollTask?.cancel()
        let web = OfficialWebLoginViewController(platform: platform) { [weak self] credential in
            self?.finish(credential)
        }
        let nav = UINavigationController(rootViewController: web)
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: true)
    }

    private func segmentChanged() {
        let qr = segment.selectedSegmentIndex == 0
        qrStack.isHidden = !qr
        phoneStack.isHidden = qr
        if qr {
            view.endEditing(true)  // 切扫码收键盘，不遮挡二维码
            startQR()
        } else {
            pollTask?.cancel()
            statusLabel.textColor = .secondaryLabel
            statusLabel.text = String(localized: "验证码由\(platform.displayName)官方接口发送，凭据只保存在本机。")
        }
    }

    /// 玻璃输入框：极低不透明填充 + 细亮描边，背板色彩透得出来，
    /// 不要实心白 roundedRect。
    private func styleGlassField(_ field: UITextField) {
        field.borderStyle = .none
        field.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.10)
                : UIColor.white.withAlphaComponent(0.22)
        }
        field.layer.cornerRadius = 14
        field.layer.cornerCurve = .continuous
        field.layer.borderWidth = 0.7
        field.layer.borderColor = UIColor.white.withAlphaComponent(0.55).cgColor
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        field.leftViewMode = .always
        field.heightAnchor.constraint(equalToConstant: 48).isActive = true
    }

    private func makeButton(_ title: String, destructive: Bool = false, primary: Bool = false,
                            action: @escaping () -> Void) -> UIButton {
        // 玻璃按钮：iOS 26 用系统 glass configuration，旧系统半透明
        // tinted，不要实心蓝大按钮。
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) {
            config = destructive ? .prominentGlass() : .glass()
        } else {
            config = .tinted()
            config.baseBackgroundColor = destructive
                ? UIColor.systemRed.withAlphaComponent(0.35)
                : UIColor.systemBlue.withAlphaComponent(0.28)
        }
        if primary {
            config = .filled()
            config.baseBackgroundColor = .systemRed
            config.baseForegroundColor = .white
        }
        config.title = title
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20)
        let button = UIButton(configuration: config)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private func finish(_ credential: PlatformCredential) {
        qqRetryRound = 0
        pollTask?.cancel()
        PlatformCredentialStore.save(credential, for: platform)
        PlatformAccountStore.shared.refreshLoginState()
        ToastCenter.shared.show(String(localized: "\(platform.displayName)已登录：\(credential.nickname)"))
        close()
    }

    private func showError(_ error: Error) {
        statusLabel.text = error.localizedDescription
        statusLabel.textColor = .systemRed
    }

    private func scanHint() -> String {
        switch platform {
        case .qq: return String(localized: "请用手机 QQ 扫码登录")
        case .qishui: return String(localized: "请用抖音或汽水音乐 App 扫码登录")
        case .kugou: return String(localized: "请用酷狗音乐 App 扫码登录")
        case .bodian: return String(localized: "请用波点音乐 App 扫码登录")
        case .netease: return String(localized: "请用网易云音乐 App 扫码登录")
        }
    }

    // MARK: QR login (all platforms)

    private func switchPlatform(_ item: MusicPlatform) {
        guard item != platform else { return }
        platform = item
        title = String(localized: "登录账号")
        segment.isHidden = platform == .qq || platform == .bodian
        qqChannel.isHidden = platform != .qq
        segment.selectedSegmentIndex = 0
        qrStack.isHidden = false
        phoneStack.isHidden = true
        startQR()
    }

    private func updateQQChannelHint() {
        let names = ["QQ", String(localized: "微信"), String(localized: "QQ音乐")]
        let name = names[max(0, min(qqChannel.selectedSegmentIndex, 2))]
        statusLabel.text = qqChannel.selectedSegmentIndex == 1
            ? String(localized: "请使用微信扫描二维码并确认登录（微信可能不支持相册识别，需另一台设备扫码）")
            : String(localized: "请使用\(name)扫描二维码并确认登录")
    }

    private func refreshPlatformSelection() {
        for (item, button) in platformButtons {
            var config = button.configuration
            config?.baseBackgroundColor = item == platform
                ? UIColor.systemRed.withAlphaComponent(0.85)
                : UIColor.systemBlue.withAlphaComponent(0.16)
            config?.baseForegroundColor = item == platform ? .white : .label
            button.configuration = config
        }
    }

    /// QQ 原生扫码连续失败轮数：换新码重试，不自动跳官方页
    /// （官方页移动 UA 下二维码直接失效破图，2026-12-12 截图）。
    private var qqRetryRound = 0

    private func startQR() {
        pollTask?.cancel()
        refreshPlatformSelection()
        spinner.startAnimating()
        qrImageView.image = nil
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = String(localized: "正在获取二维码…")
        pollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                switch self.platform {
                case .qq:
                    let session = try await PlatformLoginService.qqQRSession()
                    self.manualPoll = {
                        switch try await PlatformLoginService.qqQRPoll(session) {
                        case .waiting: return .waiting
                        case .scanned: return .scanned
                        case .expired: return .expired
                        case .success(let credential): return .success(credential)
                        }
                    }
                    self.qrImageView.image = UIImage(data: session.imageData)
                    self.spinner.stopAnimating()
                    self.statusLabel.text = self.scanHint()
                    var failures = 0
                    var elapsed = 0
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(2))
                        elapsed += 2
                        if elapsed >= 100 {
                            self.statusLabel.text = String(localized: "二维码即将到期，正在自动刷新…")
                            self.startQR()
                            return
                        }
                        let state: PlatformLoginService.QQQRState
                        do {
                            state = try await PlatformLoginService.qqQRPoll(session)
                            failures = 0
                        } catch {
                            failures += 1
                            RunLog.warning(.login, "\(platform.shortName) 扫码状态查询失败（第 \(failures) 次）：\(error.localizedDescription)")
                            // 状态查询被拒（多为 qrsig/login_sig
                            // 会话失效）：换一张全新二维码重试，
                            // 不自动跳官方页（移动 UA 官方页二维码
                            // 直接失效破图）；官方页保留手动入口。
                            if failures >= 2 {
                                self.qqRetryRound += 1
                                if self.qqRetryRound <= 3 {
                                    RunLog.warning(.login, "QQ 状态查询连续失败，换新码重试第 \(self.qqRetryRound) 轮")
                                    self.statusLabel.text = String(localized: "状态查询被平台拒绝，正在换一张新二维码重试（第 \(self.qqRetryRound)/3 轮）…")
                                    self.startQR()
                                } else {
                                    self.qqRetryRound = 0
                                    self.statusLabel.textColor = .systemRed
                                    self.statusLabel.text = String(localized: "QQ 状态查询多次被拒绝（\(error.localizedDescription)）。请点「刷新二维码」重试，或点「转平台官方登录（网页）」")
                                }
                                return
                            }
                            self.statusLabel.text = String(localized: "状态查询重试中（\(failures)/2）：\(error.localizedDescription)")
                            continue
                        }
                        switch state {
                        case .waiting: continue
                        case .scanned:
                            self.statusLabel.text = String(localized: "已扫码，请在手机上确认")
                        case .expired:
                            RunLog.warning(.login, "\(platform.shortName) 二维码失效，自动刷新")
                            statusLabel.text = String(localized: "二维码已失效，正在自动刷新…")
                            self.startQR()
                            return
                        case .success(let credential):
                            self.finish(credential)
                            return
                        }
                    }
                case .qishui:
                    let session = try await PlatformLoginService.qishuiQRSession()
                    self.manualPoll = { try await PlatformLoginService.qishuiQRPoll(session) }
                    self.qrImageView.image = UIImage(data: session.imageData)
                    self.spinner.stopAnimating()
                    self.statusLabel.text = self.scanHint()
                    try await self.pollLoop { try await PlatformLoginService.qishuiQRPoll(session) }
                case .kugou:
                    let session = try await PlatformLoginService.kugouQRSession()
                    self.manualPoll = { try await PlatformLoginService.kugouQRPoll(session) }
                    self.qrImageView.image = UIImage(data: session.imageData)
                    self.spinner.stopAnimating()
                    self.statusLabel.text = self.scanHint()
                    try await self.pollLoop { try await PlatformLoginService.kugouQRPoll(session) }
                case .bodian:
                    let session = try await PlatformLoginService.bodianQRSession()
                    self.manualPoll = { try await PlatformLoginService.bodianQRPoll(session) }
                    self.qrImageView.image = Self.qrImage(content: session.qrContent)
                    self.spinner.stopAnimating()
                    self.statusLabel.text = self.scanHint()
                    try await self.pollLoop { try await PlatformLoginService.bodianQRPoll(session) }
                case .netease:
                    let unikey = try await MusicAPI.qrKey()
                    let poll: () async throws -> PlatformLoginService.QRLoginState = {
                        let check = try await MusicAPI.qrCheck(unikey: unikey)
                        switch check.code {
                        case 800: return .expired
                        case 802: return .scanned
                        case 803:
                            return .success(PlatformCredential(
                                nickname: check.nickname ?? String(localized: "网易云用户"),
                                cookies: [:], token: nil, userID: nil))
                        default: return .waiting
                        }
                    }
                    self.manualPoll = poll
                    self.qrImageView.image = Self.qrImage(
                        content: MusicAPI.qrLoginURL(unikey: unikey) ?? unikey)
                    self.spinner.stopAnimating()
                    self.statusLabel.text = self.scanHint()
                    try await self.pollLoop(poll)
                }
            } catch {
                if !Task.isCancelled { self.showError(error) }
            }
        }
    }

    /// 「我已扫码，检查登录状态」：立即查一次并明说结果，不让用户干等。
    private func checkLoginNow() {
        guard let manualPoll else {
            statusLabel.text = String(localized: "二维码还没生成，请稍等几秒再点")
            return
        }
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = String(localized: "正在检查登录状态…")
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                switch try await manualPoll() {
                case .waiting:
                    self.statusLabel.text = String(localized: "还没扫码：请先用对应 App 扫码（或保存到相册后从相册选图），扫完再点检查")
                case .scanned:
                    self.statusLabel.text = String(localized: "已扫码，请在手机上点确认登录，然后再点一次检查")
                case .expired:
                    self.statusLabel.text = String(localized: "二维码已失效，正在自动刷新，请扫新码")
                    self.startQR()
                case .secondVerification(let url):
                    self.statusLabel.text = String(localized: "需要完成二次验证，正在打开官方验证页…")
                    if let manualPoll = self.manualPoll {
                        self.openSecondVerification(url: url, resume: manualPoll)
                    }
                case .success(let credential):
                    self.finish(credential)
                }
            } catch {
                self.statusLabel.textColor = .systemRed
                self.statusLabel.text = String(localized: "检查失败：\(error.localizedDescription)。可再点一次检查，或刷新二维码重试")
            }
        }
    }

    /// Poll with retry: transient status-query failures back off and retry
    /// instead of killing the login; the QR auto-refreshes before expiry.
    private func pollLoop(_ poll: @escaping () async throws -> PlatformLoginService.QRLoginState) async throws {
        var failures = 0
        var elapsed = 0
        while !Task.isCancelled {
            try await Task.sleep(for: .seconds(2))
            elapsed += 2
            if elapsed >= 100 {
                statusLabel.text = String(localized: "二维码即将到期，正在自动刷新…")
                startQR()
                return
            }
            let state: PlatformLoginService.QRLoginState
            do {
                state = try await poll()
                failures = 0
            } catch {
                failures += 1
                RunLog.warning(.login, "\(platform.shortName) 扫码状态查询失败（第 \(failures) 次）：\(error.localizedDescription)")
                if error.localizedDescription.contains("二次验证") {
                    statusLabel.textColor = .systemRed
                    statusLabel.text = String(localized: "汽水需要二次验证：点「转平台官方登录（网页）」在官方页面完成验证，或切手机号登录")
                    return
                }
                if failures >= 6 { throw error }
                statusLabel.text = String(localized: "状态查询重试中（\(failures)/6）：\(error.localizedDescription)")
                try await Task.sleep(for: .seconds(min(2 * failures, 8)))
                continue
            }
            switch state {
            case .waiting:
                statusLabel.textColor = .secondaryLabel
                statusLabel.text = String(localized: "等待扫码…（二维码 \(max(100 - elapsed, 0)) 秒后自动刷新，也可点「我已扫码」立即检查）")
            case .scanned:
                statusLabel.text = String(localized: "已扫码，请在手机上确认登录")
            case .expired:
                statusLabel.text = String(localized: "二维码已失效，正在自动刷新…")
                startQR()
                return
            case .secondVerification(let url):
                statusLabel.text = String(localized: "已扫码确认，需要完成二次验证，正在打开官方验证页…")
                RunLog.info(.login, "\(platform.shortName) 扫码需二次验证（2046），打开官方验证页 \(url.host ?? "")")
                openSecondVerification(url: url, resume: poll)
                return
            case .success(let credential):
                finish(credential)
                return
            }
        }
    }

    /// 打开服务端给出的官方二次验证页，关闭后恢复轮询同一二维码。
    private func openSecondVerification(url: URL, resume poll: @escaping () async throws -> PlatformLoginService.QRLoginState) {
        let web = OfficialWebLoginViewController(platform: platform, customURL: url) { [weak self] credential in
            self?.finish(credential)
        }
        web.onClose = { [weak self] in
            guard let self else { return }
            self.statusLabel.text = String(localized: "验证完成，正在确认登录状态…")
            self.pollTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do { try await self.pollLoop(poll) }
                catch { if !Task.isCancelled { self.showError(error) } }
            }
        }
        let nav = UINavigationController(rootViewController: web)
        nav.modalPresentationStyle = .pageSheet
        present(nav, animated: true)
    }

    private static func qrImage(content: String) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(content.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func saveQRToAlbum() {
        guard let image = qrImageView.image else {
            statusLabel.text = String(localized: "二维码还没生成，请稍等")
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            DispatchQueue.main.async {
                guard let self else { return }
                guard status == .authorized || status == .limited else {
                    self.statusLabel.text = String(localized: "没有相册权限，请在系统设置里允许保存图片")
                    self.statusLabel.textColor = .systemRed
                    return
                }
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                }) { success, _ in
                    DispatchQueue.main.async {
                        self.statusLabel.textColor = .secondaryLabel
                        self.statusLabel.text = success
                            ? String(localized: "已保存到相册，去对应 App 扫一扫从相册选图登录")
                            : String(localized: "保存失败，请重试")
                    }
                }
            }
        }
    }

    // MARK: Phone code (second choice)

    private func sendCode() {
        let phone = phoneField.text?.trimmingCharacters(in: .whitespaces) ?? ""
        guard phone.count >= 11 else {
            statusLabel.text = String(localized: "请输入正确的手机号")
            statusLabel.textColor = .systemRed
            return
        }
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = String(localized: "正在发送验证码…")
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                switch self.platform {
                case .kugou: try await PlatformLoginService.kugouSendCode(phone: phone)
                case .qishui: try await PlatformLoginService.qishuiSendCode(phone: phone)
                case .bodian: try await PlatformLoginService.bodianSendCode(phone: phone)
                default:
                    throw PlatformLoginError.message(String(localized: "该平台请用扫码登录"))
                }
                self.statusLabel.text = String(localized: "验证码已发送，请查收短信")
            } catch {
                self.showError(error)
            }
        }
    }

    private func loginWithCode() {
        let phone = phoneField.text?.trimmingCharacters(in: .whitespaces) ?? ""
        let code = codeField.text?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !phone.isEmpty, !code.isEmpty else {
            statusLabel.text = String(localized: "请输入手机号和验证码")
            statusLabel.textColor = .systemRed
            return
        }
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = String(localized: "正在登录…")
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let credential: PlatformCredential
                switch self.platform {
                case .kugou: credential = try await PlatformLoginService.kugouLogin(phone: phone, code: code)
                case .qishui: credential = try await PlatformLoginService.qishuiLogin(phone: phone, code: code)
                case .bodian: credential = try await PlatformLoginService.bodianLogin(phone: phone, code: code)
                default:
                    throw PlatformLoginError.message(String(localized: "该平台请用扫码登录"))
                }
                self.finish(credential)
            } catch {
                self.showError(error)
            }
        }
    }
}

/// 转平台官方登录：App 内 WKWebView 打开平台官方网页登录页，
/// 用户在官方页面完成登录/二次验证；轮询 WebKit Cookie 存储，
/// 命中平台登录 Cookie 即同步回账号管理并核实（昵称占位，
/// 会话 Cookie 只存本机 Keychain）。扫码/手机号保留作备选。
@MainActor
final class OfficialWebLoginViewController: UIViewController, WKNavigationDelegate {
    private let platform: MusicPlatform
    private let onSuccess: (PlatformCredential) -> Void
    private let webView: WKWebView
    private let statusLabel = UILabel()
    private var timer: Timer?
    private var finished = false
    private let customURL: URL?
    var onClose: (() -> Void)?

    init(platform: MusicPlatform, customURL: URL? = nil,
         onSuccess: @escaping (PlatformCredential) -> Void) {
        self.platform = platform
        self.customURL = customURL
        self.onSuccess = onSuccess
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 官方真登录页（2026-12-12 逐个 HTTP 探测标题核实）：
    /// QQ = xui.ptlogin2 官方 xlogin（扫码/账号/二次验证）；
    /// 汽水与抖音同账号体系，www.qishui.com 只是宣传落地页，
    /// 真登录页是抖音 SSO（sso.douyin.com，标题「登录抖音」）；
    /// 酷狗 = login-user.kugou.com 统一登录页；
    /// 波点无独立网页登录页（bodian.kuwo.cn/login 404、
    /// passport.kuwo.cn 502），开酷我官网点右上角登录，
    /// 扫码仍是主通道；网易云 = music.163.com/login。
    /// 喜马拉雅走独立页 m.ximalaya.com/login（已实测）。
    private var loginURL: URL {
        if let customURL { return customURL }
        switch platform {
        case .qq: return URL(string: "https://xui.ptlogin2.qq.com/cgi-bin/xlogin?appid=716027609&daid=383&pt_3rd_aid=100497308&s_url=https%3A%2F%2Fy.qq.com%2F")!
        case .qishui: return URL(string: "https://sso.douyin.com/")!
        case .kugou: return URL(string: "https://login-user.kugou.com/login/")!
        case .bodian: return URL(string: "https://www.kuwo.cn/")!
        case .netease: return URL(string: "https://music.163.com/login")!
        }
    }

    private var desktopUserAgent: String? {
        switch platform {
        case .kugou, .netease:
            return "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
                + "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
        case .qq:
            // QQ 必须桌面 UA：移动 UA 下 ptlogin 快捷登录页二维码
            // 打开即失效且图片破图（2026-12-12 截图）；桌面版
            // 缩小问题用 pageZoom 放大解决（见 viewDidLoad）。
            return PlatformLoginService.qqDesktopUA
        case .qishui, .bodian:
            return nil
        }
    }

    /// 平台登录 Cookie 判定：域名过滤 + 关键 Cookie 齐全才算登录。
    private func credential(from cookies: [HTTPCookie]) -> PlatformCredential? {
        let domains: [String]
        switch platform {
        case .qq: domains = ["qq.com"]
        case .qishui: domains = ["qishui.com", "douyin.com", "bytedance.com"]
        case .kugou: domains = ["kugou.com"]
        case .bodian: domains = ["kuwo.cn"]
        case .netease: domains = ["163.com", "126.net"]
        }
        var jar: [String: String] = [:]
        for cookie in cookies where domains.contains(where: { cookie.domain.contains($0) }) {
            jar[cookie.name] = cookie.value
        }
        let loggedIn: Bool
        switch platform {
        case .qq: loggedIn = jar["uin"] != nil && (jar["qm_keyst"] != nil || jar["p_skey"] != nil || jar["skey"] != nil)
        case .qishui: loggedIn = jar["sessionid"] != nil || jar["sessionid_ss"] != nil || jar["sid_tt"] != nil
        case .kugou: loggedIn = jar["KuGoo"] != nil || jar["KugooID"] != nil || jar["userid"] != nil
        case .bodian: loggedIn = jar["userid"] != nil && jar["token"] != nil
        case .netease: loggedIn = jar["MUSIC_U"] != nil
        }
        guard loggedIn else { return nil }
        let uin = (jar["uin"] ?? "").replacingOccurrences(of: "o", with: "")
        return PlatformCredential(
            nickname: String(localized: "\(platform.shortName)用户\(uin.isEmpty ? "" : " \(uin)")"),
            cookies: jar,
            token: jar["sessionid"] ?? jar["MUSIC_U"] ?? jar["token"],
            userID: jar["uid"] ?? jar["user_id"] ?? jar["userid"] ?? (uin.isEmpty ? nil : uin))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "\(platform.displayName)官方登录")
        view.backgroundColor = .systemBackground
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 2
        statusLabel.textAlignment = .center
        statusLabel.text = String(localized: "在\(platform.displayName)官方页面登录（含二次验证），登录成功自动同步回账号管理")
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusLabel.topAnchor.constraint(equalTo: webView.bottomAnchor, constant: 10),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            statusLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true) { self?.onClose?() }
            })
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .refresh,
            primaryAction: UIAction { [weak self] _ in self?.webView.reload() })
        webView.customUserAgent = desktopUserAgent
        if platform == .qq {
            // 桌面版 ptlogin 在手机上缩小渲染：整页放大，
            // 二维码回到可扫尺寸。
            webView.pageZoom = 1.7
        }
        RunLog.info(.login, "\(platform.shortName) 打开官方登录页 \(loginURL.host ?? "")")
        webView.load(URLRequest(url: loginURL))
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkCookies() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate()
        timer = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        // -999 是跳转取消旧请求，不是失败，不误报（QQ 登录页实测）。
        if (error as NSError).code == NSURLErrorCancelled { return }
        statusLabel.text = String(localized: "官方登录页打不开：\(error.localizedDescription)，检查网络后重开")
        RunLog.warning(.login, "\(platform.shortName) 官方登录页加载失败：\(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        statusLabel.text = String(localized: "官方登录页加载中断：\(error.localizedDescription)")
    }

    private var qqQRRefreshRounds = 0

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 脱敏记录最终域名，下次跳转异常可定位（不记参数/凭据）。
        RunLog.info(.login, "\(platform.shortName) 官方页已加载 \(webView.url?.host ?? "?")")
        Task { @MainActor in await checkCookies() }
        if platform == .qq { scheduleQQQRCheck() }
    }

    /// 官方页二维码失效/破图自动刷新：检测「二维码失效」文案或
    /// ptqrshow 图片加载失败，自动点刷新区/换新图，不让用户手动碰运气。
    private func scheduleQQQRCheck() {
        guard qqQRRefreshRounds < 5 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.view.window != nil else { return }
            let script = """
            (function(){
              var text = document.body ? document.body.innerText : '';
              var img = document.querySelector('img[src*="ptqrshow"]');
              var broken = img && img.complete && img.naturalWidth === 0;
              if (text.indexOf('二维码失效') >= 0 || broken) {
                if (img) {
                  var src = img.src.split('&t=')[0];
                  img.src = src + '&t=' + Date.now();
                  if (img.parentElement) img.parentElement.click();
                } else {
                  var els = document.querySelectorAll('*');
                  for (var i=0;i<els.length;i++){
                    if (els[i].children.length===0 && els[i].textContent.indexOf('二维码失效')>=0){
                      els[i].click(); break;
                    }
                  }
                }
                return 'refreshed';
              }
              return img ? 'ok' : 'noimg';
            })()
            """
            self.webView.evaluateJavaScript(script) { [weak self] result, _ in
                guard let self else { return }
                if (result as? String) == "refreshed" {
                    self.qqQRRefreshRounds += 1
                    RunLog.warning(.login, "QQ 官方页二维码失效，已自动刷新第 \(self.qqQRRefreshRounds) 次")
                    self.statusLabel.text = String(localized: "二维码已自动刷新，请用手机 QQ 扫码登录")
                    self.scheduleQQQRCheck()
                }
            }
        }
    }

    private var qishuiSyncHopDone = false

    private func checkCookies() async {
        guard !finished else { return }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard let credential = credential(from: cookies) else { return }
        // 汽水：抖音 SSO 登录后先跳一次 api.qishui.com，让汽水域
        // 会话 Cookie 落盘再收集（同账号体系，sessionid 通用）。
        if platform == .qishui && !qishuiSyncHopDone {
            qishuiSyncHopDone = true
            statusLabel.text = String(localized: "抖音账号已登录，正在同步汽水音乐会话…")
            RunLog.info(.login, "汽水 SSO 登录命中，跳 api.qishui.com 同步会话")
            webView.load(URLRequest(url: URL(string: "https://api.qishui.com/")!))
            return
        }
        finished = true
        timer?.invalidate()
        RunLog.info(.login, "\(platform.shortName) 官方网页登录成功，会话已同步（Cookie 字段：\(credential.cookies.keys.sorted().joined(separator: ","))）")
        dismiss(animated: true) { [onSuccess] in onSuccess(credential) }
    }
}
#endif
