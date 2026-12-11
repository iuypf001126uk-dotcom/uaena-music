#if os(iOS)
import UIKit
import WebKit

/// 喜马拉雅第 6 个账户（2026-12-11 用户要求；手机端接口登录不通，
/// 按用户指示走 PC 端）：App 内 WKWebView 打开喜马拉雅官方 PC 登录页
/// （passport.ximalaya.com/page/web/login，桌面 UA），用户在官方页面
/// 自己扫码/手机号登录，凭据不经 App 代码；会话只存 WebKit 本地
/// 数据存储。登录状态用官方网页接口
/// www.ximalaya.com/revision/my/getCurrentUserInfo 核实（未登录实测
/// 返回 {"ret":401,"msg":"need login!"}，2026-12-11 本机验证）。
/// 订阅/收藏列表与收听时长上报的网页接口未找到可用端点（多条候选
/// 实测 404），不假装同步：界面如实标注，听相声只做本地统计，
/// 上报尝试结果记运行日志。
@MainActor
enum XimalayaAccountStore {
    private static let nicknameKey = "ximalaya.accountNickname"
    private static let enabledKey = "ximalaya.accountEnabled"
    private static let lastReportKey = "ximalaya.lastDurationReport"

    static var nickname: String? {
        get { UserDefaults.standard.string(forKey: nicknameKey) }
        set { UserDefaults.standard.set(newValue, forKey: nicknameKey) }
    }

    static var isLoggedIn: Bool { !(nickname ?? "").isEmpty }

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var lastDurationReport: String? {
        get { UserDefaults.standard.string(forKey: lastReportKey) }
        set { UserDefaults.standard.set(newValue, forKey: lastReportKey) }
    }

    static var stateText: String {
        if let nickname, !nickname.isEmpty {
            return "\(nickname) · PC 网页登录 · 时长上报接口未开放（本地统计）"
        }
        return "未登录 · 点按打开喜马拉雅 PC 登录页扫码"
    }

    /// 用 WebKit 会话 Cookie 调官方用户信息接口核实登录状态。
    /// 返回昵称表示已登录；nil 表示未登录或接口不通（原因记日志）。
    static func verifyLogin() async -> String? {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            .filter { $0.domain.contains("ximalaya.com") }
        guard !cookies.isEmpty,
              let url = URL(string: "https://www.ximalaya.com/revision/my/getCurrentUserInfo")
        else { return nil }
        var request = URLRequest(url: url)
        request.setValue(Self.desktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue(cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "),
                         forHTTPHeaderField: "Cookie")
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            if let ret = root["ret"] as? NSNumber, ret.intValue == 401 {
                nickname = nil
                return nil
            }
            let dataObject = (root["data"] as? [String: Any]) ?? root
            let name = (dataObject["nickname"] as? String)
                ?? (dataObject["nickName"] as? String)
                ?? (dataObject["name"] as? String)
            if let name, !name.isEmpty {
                nickname = name
                return name
            }
            RunLog.info(.network, "喜马拉雅登录核实：接口已响应但未解析到昵称")
            return nil
        } catch {
            RunLog.info(.network, "喜马拉雅登录核实失败：\(error.localizedDescription)")
            return nil
        }
    }

    /// 收听时长上报尝试：官方网页端未找到可用上报端点（候选实测
    /// 404），这里只记录本地统计并如实标注，不假装已给账号加时长。
    static func noteListening(trackTitle: String, seconds: Int) {
        let text = isLoggedIn
            ? "已登录，本地统计 +\(seconds) 秒；官方时长上报接口未开放，未给账号加时长"
            : "未登录，本地统计 +\(seconds) 秒"
        lastDurationReport = text
        RunLog.info(.network, "喜马拉雅相声收听：\(trackTitle) \(text)")
    }

    static func logout() async {
        nickname = nil
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let targets = records.filter { $0.displayName.contains("ximalaya") }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: targets)
    }

    static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.0 Safari/605.1.15"
}

/// 喜马拉雅 PC 网页登录页：官方页面扫码/手机号登录，自动轮询核实，
/// 「检查登录状态」立即查，成功自动关闭并刷新账号状态。
@MainActor
final class XimalayaLoginViewController: UIViewController, WKNavigationDelegate {
    private let webView: WKWebView
    private let statusLabel = UILabel()
    private var pollTimer: Timer?
    private var finished = false
    var onLoginFinished: (() -> Void)?

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "喜马拉雅登录（PC 网页）"
        view.backgroundColor = .systemBackground
        webView.customUserAgent = XimalayaAccountStore.desktopUA
        webView.navigationDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.text = "在喜马拉雅官方页面扫码或手机号登录，登录后自动检测"
        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 2
        statusLabel.textAlignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        var checkConfig: UIButton.Configuration
        if #available(iOS 26.0, *) {
            checkConfig = .glass()
        } else {
            checkConfig = .tinted()
            checkConfig.baseBackgroundColor = UIColor.systemBlue.withAlphaComponent(0.28)
        }
        checkConfig.title = "我已登录，检查登录状态"
        checkConfig.cornerStyle = .capsule
        checkConfig.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20)
        let checkButton = UIButton(configuration: checkConfig)
        checkButton.translatesAutoresizingMaskIntoConstraints = false
        checkButton.addAction(UIAction { [weak self] _ in
            Task { @MainActor in await self?.checkLogin(manual: true) }
        }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [statusLabel, checkButton])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: webView.bottomAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        if let url = URL(string: "https://passport.ximalaya.com/page/web/login") {
            webView.load(URLRequest(url: url))
        }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkLogin(manual: false) }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func checkLogin(manual: Bool) async {
        guard !finished else { return }
        if let nickname = await XimalayaAccountStore.verifyLogin() {
            finished = true
            statusLabel.text = "登录成功：\(nickname)"
            onLoginFinished?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.dismiss(animated: true)
            }
        } else if manual {
            statusLabel.text = "还没检测到登录：先在上方官方页面完成扫码/手机号登录，再点检查"
        }
    }
}
#endif
