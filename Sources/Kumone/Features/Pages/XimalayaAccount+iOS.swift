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
    private static let avatarKey = "ximalaya.accountAvatarURL"
    private static let enabledKey = "ximalaya.accountEnabled"
    private static let lastReportKey = "ximalaya.lastDurationReport"

    static var nickname: String? {
        get { UserDefaults.standard.string(forKey: nicknameKey) }
        set { UserDefaults.standard.set(newValue, forKey: nicknameKey) }
    }

    static var avatarURL: String? {
        get { UserDefaults.standard.string(forKey: avatarKey) }
        set { UserDefaults.standard.set(newValue, forKey: avatarKey) }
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

    /// 一次登录检测的结果：昵称非空即已登录，detail 给界面实时文案。
    struct LoginCheck {
        var nickname: String?
        var detail: String
    }

    /// 三重登录检测（2026-12-11 用户装机反馈：官方页已登录跳回首页，
    /// App 仍提示未检测到）。此前唯一路线是 URLSession 手工拼 Cookie
    /// 头打 www/m 接口——URLSession 默认 httpShouldSetCookies 会用自己
    /// 的 Cookie 存储覆盖手工 Cookie 头，会话根本没带上，接口恒回
    /// 401。现三路任一通过即判定登录：
    /// 1) WebView 内同源 JS fetch 用户信息接口（浏览器自己带 Cookie）；
    /// 2) URLSession 临时会话关 Cookie 管理后手工带 WebKit Cookie；
    /// 3) WebKit Cookie 存储里存在喜马拉雅登录 Cookie（token 类）。
    static func checkLogin(webView: WKWebView?) async -> LoginCheck {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
            .filter { $0.domain.contains("ximalaya.com") }
        let loginCookie = cookies.first { cookie in
            let name = cookie.name.lowercased()
            let isToken = name.contains("token") || name.contains("remember")
            let alive = cookie.expiresDate.map { $0 > Date() } ?? true
            return isToken && !cookie.value.isEmpty && alive
        }
        // 路线 1：WebView 内同源 fetch。
        if let webView, let name = await verifyInWebView(webView) {
            return LoginCheck(nickname: name, detail: "页面接口核实通过")
        }
        // 路线 2：URLSession 手工带 Cookie（关默认 Cookie 管理防覆盖）。
        if !cookies.isEmpty {
            for host in ["m.ximalaya.com", "www.ximalaya.com"] {
                if let name = await verifyLogin(host: host, cookies: cookies) {
                    return LoginCheck(nickname: name, detail: "会话接口核实通过")
                }
            }
        }
        // 路线 3：登录 Cookie 存在即已登录（昵称接口解析不到时先用占位，
        // 后续轮询接口通了会自动补上真昵称头像）。
        if loginCookie != nil {
            let name = (nickname?.isEmpty == false && nickname != "喜马拉雅用户")
                ? nickname! : "喜马拉雅用户"
            nickname = name
            RunLog.info(.network, "喜马拉雅登录检测：登录 Cookie 存在，判定已登录")
            return LoginCheck(nickname: name, detail: "登录凭证已保存")
        }
        return LoginCheck(nickname: nil,
                          detail: cookies.isEmpty
                              ? "未发现喜马拉雅会话"
                              : "会话存在但无登录凭证（接口未通过）")
    }

    static func verifyLogin() async -> String? {
        await checkLogin(webView: nil).nickname
    }

    /// 在登录 WebView 里同源 fetch 用户信息：浏览器自动带会话 Cookie，
    /// 不受 App 侧 Cookie 拼接影响。相对路径与 m 域绝对地址都试。
    private static func verifyInWebView(_ webView: WKWebView) async -> String? {
        guard let host = webView.url?.host, host.contains("ximalaya.com") else { return nil }
        let script = """
        const urls = ['/revision/my/getCurrentUserInfo',
                      'https://m.ximalaya.com/revision/my/getCurrentUserInfo',
                      'https://www.ximalaya.com/revision/my/getCurrentUserInfo'];
        for (const u of urls) {
          try {
            const r = await fetch(u, {credentials: 'include',
                                      headers: {'Accept': 'application/json'}});
            const t = await r.text();
            if (t && t.includes('nickname')) return t;
          } catch (e) {}
        }
        return '';
        """
        do {
            let result = try await webView.callAsyncJavaScript(
                script, arguments: [:], in: nil, in: .page)
            guard let text = result as? String, !text.isEmpty,
                  let data = text.data(using: .utf8) else { return nil }
            return parseUserInfo(data)
        } catch {
            RunLog.info(.network, "喜马拉雅页面内登录核实失败：\(error.localizedDescription)")
            return nil
        }
    }

    private static func verifyLogin(host: String, cookies: [HTTPCookie]) async -> String? {
        guard let url = URL(string: "https://\(host)/revision/my/getCurrentUserInfo")
        else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://m.ximalaya.com/", forHTTPHeaderField: "Referer")
        request.setValue(cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "),
                         forHTTPHeaderField: "Cookie")
        // 关键修复：临时会话 + 关 Cookie 管理，否则 URLSession 用自己
        // 的空 Cookie 存储覆盖上面手工设置的 Cookie 头，接口恒 401。
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, _) = try await session.data(for: request)
            return parseUserInfo(data)
        } catch {
            RunLog.info(.network, "喜马拉雅登录核实失败（\(host)）：\(error.localizedDescription)")
            return nil
        }
    }

    /// 解析用户信息 JSON：昵称/头像在任意层级递归找，401 明确未登录
    /// （不再顺手清掉已保存昵称，避免一时接口不通把登录态抹掉）。
    private static func parseUserInfo(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let dict = root as? [String: Any],
           let ret = dict["ret"] as? NSNumber, ret.intValue == 401 {
            return nil
        }
        guard let name = findString(in: root,
                                    keys: ["nickname", "nickName", "userName", "name"]),
              !name.isEmpty else { return nil }
        nickname = name
        if let avatar = findString(in: root,
                                   keys: ["avatarUrl", "avatarURL", "avatar",
                                          "profileImage", "smallLogo", "logoPic"]),
           avatar.hasPrefix("http") {
            avatarURL = avatar
        }
        return name
    }

    private static func findString(in object: Any, keys: [String]) -> String? {
        if let dict = object as? [String: Any] {
            for key in keys {
                if let value = dict[key] as? String, !value.isEmpty { return value }
            }
            for value in dict.values {
                if let found = findString(in: value, keys: keys) { return found }
            }
        } else if let array = object as? [Any] {
            for value in array {
                if let found = findString(in: value, keys: keys) { return found }
            }
        }
        return nil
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
        avatarURL = nil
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
    private var checking = false
    private var pendingManualCheck = false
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
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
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
        // 路线 3 触发点：页面跳离登录页（官方登录成功跳回首页）
        // 即立刻核实，不等轮询。
        guard let url = webView.url, let host = url.host,
              host.contains("ximalaya.com") else { return }
        let onLoginPage = url.path.contains("login")
        if !onLoginPage {
            statusLabel.text = "已离开登录页，正在核实登录状态…"
        }
        Task { @MainActor in await self.checkLogin(manual: false) }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func checkLogin(manual: Bool) async {
        guard !finished else { return }
        if checking {
            // 手动点按不吞：正在检测时排队，当前轮结束立刻再查并反馈。
            if manual {
                pendingManualCheck = true
                statusLabel.text = "正在检测登录状态…"
            }
            return
        }
        checking = true
        if manual { statusLabel.text = "正在检测登录状态…" }
        let result = await XimalayaAccountStore.checkLogin(webView: webView)
        checking = false
        if let nickname = result.nickname {
            finished = true
            statusLabel.text = "登录成功：\(nickname)（\(result.detail)）"
            onLoginFinished?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.dismiss(animated: true)
            }
            return
        }
        if manual || pendingManualCheck {
            pendingManualCheck = false
            statusLabel.text = "还没检测到登录（\(result.detail)）：确认上方官方页面已登录成功后，再点检查；页面异常可重新加载或切 PC 备选"
        } else if webView.url?.path.contains("login") == false {
            statusLabel.text = "等待登录完成…（\(result.detail)）"
        }
    }
}
#endif
