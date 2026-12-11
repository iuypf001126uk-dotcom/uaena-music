#if os(iOS)
import UIKit
import WebKit

/// 喜马拉雅第 6 个账户（2026-12-11 用户要求）：优先手机登录——
/// App 内 WKWebView 打开喜马拉雅官方移动登录页（m.ximalaya.com/login
/// 重定向 passport.ximalaya.com/page/m/login，手机 UA，手机号验证码
/// 直接在本机完成；2026-12-11 本机实测 200 可达）。PC 网页登录
/// （passport.ximalaya.com/page/web/login，桌面 UA 扫码）作备选切换；
/// 此前只有 PC 页，桌面排版挤在手机屏且扫码需另一台设备，是
/// 用户「无法登录」的主因。用户在官方页面自己登录，凭据不经 App
/// 代码；会话只存 WebKit 本地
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
            return "\(nickname) · 手机登录 · 时长上报接口未开放（本地统计）"
        }
        return "未登录 · 点按打开喜马拉雅手机登录页"
    }

    /// 用 WebKit 会话 Cookie 调官方用户信息接口核实登录状态。
    /// 返回昵称表示已登录；nil 表示未登录或接口不通（原因记日志）。
    static func verifyLogin() async -> String? {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            .filter { $0.domain.contains("ximalaya.com") }
        guard !cookies.isEmpty else { return nil }
        // 手机登录会话与 PC 会话同为 .ximalaya.com 域 Cookie；
        // www 与 m 两个用户信息接口都试（未登录实测均 401）。
        for host in ["www.ximalaya.com", "m.ximalaya.com"] {
            if let name = await verifyLogin(host: host, cookies: cookies) { return name }
        }
        return nil
    }

    private static func verifyLogin(host: String, cookies: [HTTPCookie]) async -> String? {
        guard let url = URL(string: "https://\(host)/revision/my/getCurrentUserInfo")
        else { return nil }
        var request = URLRequest(url: url)
        request.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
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

    static let mobileUA =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/17.0 Safari/605.1.15"
}

/// 喜马拉雅登录页：默认手机登录（官方移动登录页，手机号验证码
/// 本机完成），可切换 PC 网页扫码备选。自动轮询核实，
/// 「检查登录状态」立即查，成功自动关闭并刷新账号状态；
/// 页面加载失败中文写明卡在哪步并可重试。
@MainActor
final class XimalayaLoginViewController: UIViewController, WKNavigationDelegate {
    private let webView: WKWebView
    private let statusLabel = UILabel()
    private let modeControl = UISegmentedControl(items: ["手机登录", "PC 扫码备选"])
    private var pollTimer: Timer?
    private var finished = false
    var onLoginFinished: (() -> Void)?

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "喜马拉雅登录"
        view.backgroundColor = .systemBackground
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.translatesAutoresizingMaskIntoConstraints = false

        modeControl.selectedSegmentIndex = 0
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.addAction(UIAction { [weak self] _ in self?.loadLoginPage() },
                              for: .valueChanged)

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

        var reloadConfig = checkConfig
        reloadConfig.title = "重新加载登录页"
        let reloadButton = UIButton(configuration: reloadConfig)
        reloadButton.translatesAutoresizingMaskIntoConstraints = false
        reloadButton.addAction(UIAction { [weak self] _ in self?.loadLoginPage() },
                               for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [modeControl, statusLabel, checkButton, reloadButton])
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
            systemItem: .close,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        loadLoginPage()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkLogin(manual: false) }
        }
    }

    /// 手机登录走官方移动页（手机 UA、手机号验证码）；PC 备选走
    /// 桌面页扫码（桌面 UA）。切换即换 UA 重新加载。
    private func loadLoginPage() {
        if modeControl.selectedSegmentIndex == 0 {
            webView.customUserAgent = XimalayaAccountStore.mobileUA
            statusLabel.text = "在喜马拉雅官方手机登录页用手机号验证码登录，登录后自动检测"
            if let url = URL(string: "https://m.ximalaya.com/login") {
                webView.load(URLRequest(url: url))
            }
        } else {
            webView.customUserAgent = XimalayaAccountStore.desktopUA
            statusLabel.text = "PC 备选：用喜马拉雅 App 扫上方二维码，或切回手机登录"
            if let url = URL(string: "https://passport.ximalaya.com/page/web/login") {
                webView.load(URLRequest(url: url))
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!,
                 withError error: Error) {
        statusLabel.text = "登录页加载失败：\(error.localizedDescription)，点「重新加载登录页」重试"
        RunLog.info(.network, "喜马拉雅登录页加载失败：\(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        statusLabel.text = "登录页打不开：\(error.localizedDescription)，检查网络后点「重新加载登录页」"
        RunLog.info(.network, "喜马拉雅登录页 provisional 失败：\(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 登录成功后官方页通常跳回 m.ximalaya.com 首页，立刻核实一次。
        if let host = webView.url?.host, host == "m.ximalaya.com" || host == "www.ximalaya.com" {
            Task { @MainActor in await self.checkLogin(manual: false) }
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
            statusLabel.text = "还没检测到登录：先在上方官方页面完成手机号验证码登录，再点检查；页面异常可重新加载或切 PC 备选"
        }
    }
}
#endif
