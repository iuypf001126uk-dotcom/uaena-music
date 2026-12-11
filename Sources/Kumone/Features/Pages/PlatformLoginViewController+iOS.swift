#if os(iOS)
import UIKit

/// Per-platform login sheet: QQ 扫码二维码（真实生成+轮询）, 酷狗/汽水/波点
/// 手机号+验证码, plus Cookie paste for every platform. Credentials go
/// only to the platform's official endpoints and the local Keychain.
@MainActor
final class PlatformLoginViewController: UIViewController {
    private let platform: MusicPlatform
    private let qrImageView = UIImageView()
    private let statusLabel = UILabel()
    private let phoneField = UITextField()
    private let codeField = UITextField()
    private let cookieView = UITextView()
    private var pollTask: Task<Void, Never>?
    private var countdown = 0

    init(platform: MusicPlatform) {
        self.platform = platform
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "\(platform.displayName)登录")
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close, target: self, action: #selector(close))

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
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
            let logout = makeButton(String(localized: "退出登录"), destructive: true) { [weak self] in
                guard let self else { return }
                PlatformCredentialStore.clear(self.platform)
                PlatformAccountStore.shared.refreshLoginState()
                self.close()
            }
            stack.addArrangedSubview(logout)
            return
        }

        if platform == .qq {
            qrImageView.contentMode = .scaleAspectFit
            qrImageView.translatesAutoresizingMaskIntoConstraints = false
            qrImageView.heightAnchor.constraint(equalToConstant: 220).isActive = true
            qrImageView.accessibilityLabel = String(localized: "QQ登录二维码")
            stack.addArrangedSubview(qrImageView)
            statusLabel.text = String(localized: "正在获取二维码…")
            stack.addArrangedSubview(statusLabel)
            stack.addArrangedSubview(makeButton(String(localized: "刷新二维码")) { [weak self] in
                self?.startQQQR()
            })
            startQQQR()
        } else {
            phoneField.placeholder = String(localized: "手机号")
            phoneField.keyboardType = .phonePad
            phoneField.textContentType = .telephoneNumber
            phoneField.borderStyle = .roundedRect
            codeField.placeholder = String(localized: "验证码")
            codeField.keyboardType = .numberPad
            codeField.textContentType = .oneTimeCode
            codeField.borderStyle = .roundedRect
            stack.addArrangedSubview(phoneField)
            let codeRow = UIStackView(arrangedSubviews: [codeField])
            codeRow.spacing = 12
            let send = makeButton(String(localized: "发送验证码")) { [weak self] in
                self?.sendCode()
            }
            codeRow.addArrangedSubview(send)
            stack.addArrangedSubview(codeRow)
            stack.addArrangedSubview(makeButton(String(localized: "登录")) { [weak self] in
                self?.loginWithCode()
            })
            statusLabel.text = String(localized: "验证码由\(platform.displayName)官方接口发送，凭据只保存在本机。")
            stack.addArrangedSubview(statusLabel)
        }

        let cookieTitle = UILabel()
        cookieTitle.text = String(localized: "或粘贴 Cookie 登录")
        cookieTitle.font = .preferredFont(forTextStyle: .headline)
        stack.addArrangedSubview(cookieTitle)
        cookieView.layer.borderWidth = 0.5
        cookieView.layer.borderColor = UIColor.separator.cgColor
        cookieView.layer.cornerRadius = 10
        cookieView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        cookieView.translatesAutoresizingMaskIntoConstraints = false
        cookieView.heightAnchor.constraint(equalToConstant: 80).isActive = true
        stack.addArrangedSubview(cookieView)
        stack.addArrangedSubview(makeButton(String(localized: "用 Cookie 登录")) { [weak self] in
            self?.loginWithCookie()
        })
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTask?.cancel()
    }

    @objc private func close() { dismiss(animated: true) }

    private func makeButton(_ title: String, destructive: Bool = false,
                            action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title
        if destructive { config.baseBackgroundColor = .systemRed }
        let button = UIButton(configuration: config)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private func finish(_ credential: PlatformCredential) {
        PlatformCredentialStore.save(credential, for: platform)
        PlatformAccountStore.shared.refreshLoginState()
        ToastCenter.shared.show(String(localized: "\(platform.displayName)已登录：\(credential.nickname)"))
        close()
    }

    private func showError(_ error: Error) {
        statusLabel.text = error.localizedDescription
        statusLabel.textColor = .systemRed
    }

    // MARK: QQ QR

    private func startQQQR() {
        pollTask?.cancel()
        statusLabel.textColor = .secondaryLabel
        statusLabel.text = String(localized: "正在获取二维码…")
        pollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let session = try await PlatformLoginService.qqQRSession()
                self.qrImageView.image = UIImage(data: session.imageData)
                self.statusLabel.text = String(localized: "请用手机 QQ 扫码登录")
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(2))
                    switch try await PlatformLoginService.qqQRPoll(session) {
                    case .waiting:
                        continue
                    case .scanned:
                        self.statusLabel.text = String(localized: "已扫码，请在手机上确认")
                    case .expired:
                        self.statusLabel.text = String(localized: "二维码已失效，请点刷新二维码")
                        return
                    case .success(let credential):
                        self.finish(credential)
                        return
                    }
                }
            } catch {
                if !Task.isCancelled { self.showError(error) }
            }
        }
    }

    // MARK: Phone code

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
                default: break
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
                default: throw PlatformLoginError.message(String(localized: "该平台请用扫码或 Cookie 登录"))
                }
                self.finish(credential)
            } catch {
                self.showError(error)
            }
        }
    }

    private func loginWithCookie() {
        do {
            let credential = try PlatformLoginService.credential(
                fromCookieText: cookieView.text ?? "", platform: platform)
            finish(credential)
        } catch {
            showError(error)
        }
    }
}
#endif
