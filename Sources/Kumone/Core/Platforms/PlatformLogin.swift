import CryptoKit
import Foundation
import Security

/// Platform login credentials, stored only on this device in the Keychain.
/// Nothing is sent anywhere except the platform's own official endpoints.
/// Protocol references (self-implemented): QQ ptlogin QR (Rain120/qq-music-api,
/// Beans-Music), KuGou QR + signed mobile login (MakcRe/KuGouMusicApi),
/// Qishui passport QR/SMS (guowenye/qishui-api, CharlesPikachu/musicdl),
/// Bodian/Kuwo QR + SMS (ldm0715/bowen_music, bodian-music-api).
/// Login priority everywhere: QR scan first, phone code second, no Cookie
/// paste entry in the login UI.
struct PlatformCredential: Codable, Sendable {
    var nickname: String
    var cookies: [String: String]
    var token: String?
    var userID: String?
    /// 真实账号资料缓存（2026-12-12 切换账号后头部须换真实头像）：
    /// 登录/拉取资料时写入，旧凭证缺字段按 nil 解码兼容。
    var avatarURL: String?
    var signature: String?
    var isVIP: Bool?
}

enum PlatformCredentialStore {
    private static func query(_ platform: MusicPlatform) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.uaena.music.platform-login",
         kSecAttrAccount as String: platform.rawValue]
    }

    static func load(_ platform: MusicPlatform) -> PlatformCredential? {
        var q = query(platform)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        guard var credential = try? JSONDecoder().decode(PlatformCredential.self, from: data)
        else { return nil }
        // 已缓存的脏昵称（原始 JSON 等）读出即清洗，绝不带到界面。
        credential.nickname = PlatformLoginService.cleanProfileText(credential.nickname, maxLength: 60)
            ?? String(localized: "\(platform.displayName)用户")
        credential.signature = PlatformLoginService.cleanProfileText(credential.signature, maxLength: 200)
        return credential
    }

    static func save(_ credential: PlatformCredential, for platform: MusicPlatform) {
        var credential = credential
        credential.nickname = PlatformLoginService.cleanProfileText(credential.nickname, maxLength: 60)
            ?? String(localized: "\(platform.displayName)用户")
        credential.signature = PlatformLoginService.cleanProfileText(credential.signature, maxLength: 200)
        guard let data = try? JSONEncoder().encode(credential) else { return }
        SecItemDelete(query(platform) as CFDictionary)
        var q = query(platform)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    static func clear(_ platform: MusicPlatform) {
        SecItemDelete(query(platform) as CFDictionary)
    }
}

enum PlatformLoginError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

enum PlatformLoginService {
    /// 手工带 Cookie 的请求必须关 URLSession 默认 Cookie 管理，
    /// 否则手工 Cookie 头被自己的空存储覆盖（QQ 状态查询失败、
    /// 喜马拉雅核实恒 401 同根因，2026-12-11 装机反馈）。
    static func dataKeepingCookieHeader(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }

    // MARK: QQ QR login (ptlogin2, verified live 2026-12-11: PNG + qrsig)

    struct QQQRSession {
        let imageData: Data
        let qrsig: String
        var loginSig: String = ""
        var extraCookies: String = ""
    }

    /// ptlogin 对裸「Mozilla/5.0」UA 回 403（2026-12-11 装机实测
    /// 状态查询 HTTP 403）；开源实现（Rain120/qq-music-api、
    /// Frees-Ling/qq-farm-bot 文档）均用完整桌面 Chrome UA +
    /// xlogin 页 Referer，并先打开 xlogin 取 login_sig。
    static let qqDesktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
        + "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
    static let qqXLoginReferer = "https://xui.ptlogin2.qq.com/cgi-bin/xlogin"
        + "?appid=716027609&daid=383&pt_3rd_aid=100497308&s_url=https%3A%2F%2Fy.qq.com%2F"

    static func qqQRSession() async throws -> QQQRSession {
        // 原生扫码握手（参考同源 Antunes 的协议流程自行实现）：
        // ptqrshow 出码 -> ptqrlogin 轮询 -> check_sig 跳转链逐跳
        // 收集 Cookie（禁自动重定向）-> graph 授权换 code ->
        // musicu QQLogin 换 QQ 音乐凭证。官方网页仅二次验证兜底。
        let t = String(format: "%.6f", Double.random(in: 0...1))
        let url = URL(string: "https://ssl.ptlogin2.qq.com/ptqrshow?appid=716027609&e=2&l=M&s=3&d=72&v=4&t=\(t)&daid=383&pt_3rd_aid=100497308")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(qqDesktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await dataKeepingCookieHeader(request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else {
            throw PlatformLoginError.message(String(localized: "二维码获取失败，请重试"))
        }
        var qrsig = ""
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: http.allHeaderFields as? [String: String] ?? [:], for: url)
        where cookie.name == "qrsig" { qrsig = cookie.value }
        if qrsig.isEmpty, let header = http.value(forHTTPHeaderField: "Set-Cookie"),
           let range = header.range(of: "qrsig=") {
            qrsig = String(header[range.upperBound...].split(separator: ";").first ?? "")
        }
        guard !qrsig.isEmpty else {
            throw PlatformLoginError.message(String(localized: "二维码会话获取失败，请重试"))
        }
        return QQQRSession(imageData: data, qrsig: qrsig)
    }

    enum QQQRState {
        case waiting, scanned, expired
        case success(PlatformCredential)
    }

    private static func hash33(_ text: String) -> Int {
        var hash = 0
        for scalar in text.unicodeScalars {
            hash = (hash << 5) &+ hash &+ Int(scalar.value)
        }
        return hash & 0x7fff_ffff
    }

    static func qqQRPoll(_ session: QQQRSession) async throws -> QQQRState {
        let token = hash33(session.qrsig)
        let action = "0-0-\(Int(Date().timeIntervalSince1970 * 1000))"
        let url = URL(string: "https://ssl.ptlogin2.qq.com/ptqrlogin?u1=https%3A%2F%2Fgraph.qq.com%2Foauth2.0%2Flogin_jump&ptqrtoken=\(token)&ptredirect=0&h=1&t=1&g=1&from_ui=1&ptlang=2052&action=\(action)&js_ver=22080914&js_type=1&login_sig=&pt_uistyle=40&aid=716027609&daid=383&pt_3rd_aid=100497308&o1vId=49283d5cbb01a744d46314da4608d929")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(qqDesktopUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("qrsig=\(session.qrsig)", forHTTPHeaderField: "Cookie")
        let (data, response) = try await dataKeepingCookieHeader(request)
        let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? -1
        // ptlogin 返回 GBK 编码，UTF-8 解码整串失败是「状态查询
        // 失败重试」的根因；按 GB18030 解，失败再退 Latin-1 保字段。
        let gb18030 = String.Encoding(rawValue:
            CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(0x0632)))
        let text = String(data: data, encoding: gb18030)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
        // ptuiCB('66','0','','0','二维码未失效。','')
        let fields = text.components(separatedBy: "'").enumerated()
            .filter { $0.offset % 2 == 1 }.map(\.element)
        guard let code = fields.first, !code.isEmpty, code.count <= 4 else {
            // 具体原因不再笼统：空响应/非 ptuiCB 格式分别明说，
            // 细节（HTTP 状态、字节数、脱敏片段）由 UI 记运行日志。
            throw PlatformLoginError.message(data.isEmpty
                ? String(localized: "QQ 状态查询无响应（HTTP \(httpStatus)），将自动打开官方登录页")
                : String(localized: "QQ 状态查询被拒绝（HTTP \(httpStatus)，\(data.count) 字节），将自动打开官方登录页"))
        }
        #if os(iOS)
        RunLog.info(.login, "QQ 扫码轮询 HTTP \(httpStatus) 状态码 \(code)")
        #endif
        switch code {
        case "66": return .waiting
        case "67": return .scanned
        case "65": return .expired
        case "0":
            guard fields.count > 2, let redirect = URL(string: fields[2]) else {
                throw PlatformLoginError.message(String(localized: "登录成功但凭据获取失败"))
            }
            let cookies = try await qqCompleteHandshake(redirect: redirect, qrsig: session.qrsig)
            let uin = (cookies["uin"] ?? cookies["musicid"] ?? "")
                .replacingOccurrences(of: "o", with: "")
            let nickname = cleanProfileText(cookies["nick"], maxLength: 60)
                ?? cleanProfileText(fields.count > 5 ? fields[5] : nil, maxLength: 60)
                ?? String(localized: "QQ用户 \(uin)")
            return .success(PlatformCredential(nickname: nickname, cookies: cookies,
                                               token: cookies["musickey"] ?? cookies["qm_keyst"],
                                               userID: uin.isEmpty ? nil : uin,
                                               avatarURL: uin.isEmpty ? nil
                                                   : "https://q1.qlogo.cn/g?b=qq&nk=\(uin)&s=140"))
        case "68":
            throw PlatformLoginError.message(String(localized: "QQ 二维码已失效或被拒绝（68），请刷新二维码或转平台官方登录"))
        default:
            throw PlatformLoginError.message(fields.count > 4 && !fields[4].isEmpty
                ? String(localized: "QQ 登录状态 \(code)：\(fields[4])")
                : String(localized: "QQ 登录失败（状态码 \(code)），可转平台官方登录"))
        }
    }


    // MARK: QQ 原生扫码握手（check_sig -> graph 授权 -> musicu 换凭证）

    private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func hash5381(_ text: String) -> Int {
        var hash = 5381
        for scalar in text.unicodeScalars {
            hash = (hash << 5) &+ hash &+ Int(scalar.value)
        }
        return hash & 0x7fff_ffff
    }

    private static func qqCompleteHandshake(redirect: URL, qrsig: String) async throws -> [String: String] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        let delegate = NoRedirectDelegate()
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var jar: [HTTPCookie] = []

        func collect(_ response: URLResponse) {
            guard let http = response as? HTTPURLResponse, let url = http.url else { return }
            for cookie in HTTPCookie.cookies(
                withResponseHeaderFields: http.allHeaderFields as? [String: String] ?? [:],
                for: url) where !cookie.name.isEmpty {
                jar.removeAll { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }
                if let expires = cookie.expiresDate, expires <= Date() { continue }
                jar.append(cookie)
            }
        }
        func cookieHeader(for url: URL, includeQRSig: Bool = false) -> String {
            guard let host = url.host?.lowercased() else { return "" }
            var pairs = jar.filter { cookie in
                let domain = cookie.domain.lowercased()
                let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
                return host == bare || (domain.hasPrefix(".") && host.hasSuffix("." + bare))
            }.filter { !includeQRSig || $0.name != "qrsig" }
                .map { "\($0.name)=\($0.value)" }
            if includeQRSig { pairs.append("qrsig=\(qrsig)") }
            return pairs.joined(separator: "; ")
        }
        func isQQHost(_ url: URL) -> Bool {
            guard url.scheme == "https", let host = url.host?.lowercased() else { return false }
            return host == "qq.com" || host.hasSuffix(".qq.com")
        }

        // 1) check_sig 跳转链逐跳收集 Cookie。
        var current = redirect
        for _ in 0..<6 {
            guard isQQHost(current) else {
                throw PlatformLoginError.message(String(localized: "QQ 登录跳转地址无效，请重新扫码"))
            }
            var request = URLRequest(url: current, timeoutInterval: 15)
            request.setValue(qqDesktopUA, forHTTPHeaderField: "User-Agent")
            request.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
            request.setValue(cookieHeader(for: current, includeQRSig: current.path == "/check_sig"),
                             forHTTPHeaderField: "Cookie")
            let (_, response) = try await session.data(for: request)
            collect(response)
            guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
                throw PlatformLoginError.message(String(localized: "QQ 扫码已确认，但登录会话建立失败，请重新扫码"))
            }
            guard (300...399).contains(http.statusCode),
                  let location = http.value(forHTTPHeaderField: "Location"),
                  let next = URL(string: location, relativeTo: current)?.absoluteURL else { break }
            current = next
        }

        // 2) graph.qq.com 授权换 code。
        let authURL = URL(string: "https://graph.qq.com/oauth2.0/authorize")!
        let graphKey = jar.first(where: { $0.name == "p_skey" })?.value
            ?? jar.first(where: { $0.name == "skey" })?.value ?? ""
        guard !graphKey.isEmpty else {
            throw PlatformLoginError.message(String(localized: "QQ 扫码已确认，但未取得授权会话，请重新扫码"))
        }
        let fields: [String: String] = [
            "response_type": "code", "client_id": "100497308",
            "redirect_uri": "https://y.qq.com/portal/wx_redirect.html?login_type=1&surl=https://y.qq.com/",
            "scope": "all", "state": "state", "switch": "", "from_ptlogin": "1",
            "src": "1", "update_auth": "1", "openapi": "80901010_1030",
            "g_tk": "\(hash5381(graphKey))",
            "auth_time": "\(Int(Date().timeIntervalSince1970 * 1000))",
            "ui": "DFEC5395-9E69-4D3E-96A6-300BB770874D",
        ]
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var authRequest = URLRequest(url: authURL, timeoutInterval: 15)
        authRequest.httpMethod = "POST"
        authRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        authRequest.setValue(qqDesktopUA, forHTTPHeaderField: "User-Agent")
        authRequest.setValue("https://graph.qq.com/", forHTTPHeaderField: "Referer")
        authRequest.setValue(cookieHeader(for: authURL), forHTTPHeaderField: "Cookie")
        authRequest.httpBody = fields.keys.sorted().map {
            "\($0)=\((fields[$0] ?? "").addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&").data(using: .utf8)
        let (_, authResponse) = try await session.data(for: authRequest)
        collect(authResponse)
        guard let authHTTP = authResponse as? HTTPURLResponse,
              (300...399).contains(authHTTP.statusCode),
              let location = authHTTP.value(forHTTPHeaderField: "Location"),
              let callback = URL(string: location, relativeTo: authURL)?.absoluteURL,
              isQQHost(callback),
              let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw PlatformLoginError.message(String(localized: "QQ 授权未返回凭证，请重新扫码"))
        }

        // 3) musicu QQLogin 换 QQ 音乐凭证（musickey 等）。
        let loginURL = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!
        var loginRequest = URLRequest(url: loginURL, timeoutInterval: 15)
        loginRequest.httpMethod = "POST"
        loginRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        loginRequest.setValue(qqDesktopUA, forHTTPHeaderField: "User-Agent")
        loginRequest.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        loginRequest.setValue(cookieHeader(for: loginURL), forHTTPHeaderField: "Cookie")
        loginRequest.httpBody = try JSONSerialization.data(withJSONObject: [
            "comm": ["g_tk": 5381, "platform": "yqq", "ct": 24, "cv": 0],
            "req": ["module": "QQConnectLogin.LoginServer", "method": "QQLogin",
                    "param": ["code": code]],
        ])
        let (loginData, loginResponse) = try await session.data(for: loginRequest)
        collect(loginResponse)
        let json = (try? JSONSerialization.jsonObject(with: loginData)) as? [String: Any]
        let req = json?["req"] as? [String: Any]
        if let ret = (req?["code"] as? NSNumber)?.intValue, ret != 0 {
            throw PlatformLoginError.message(String(localized: "QQ 音乐凭证换取失败（\(ret)），请重新扫码"))
        }
        var merged: [String: String] = [:]
        for cookie in jar { merged[cookie.name] = cookie.value }
        if let data = req?["data"] as? [String: Any] {
            for (key, value) in data {
                if let text = value as? String, !text.isEmpty { merged[key] = text }
                else if let number = value as? NSNumber { merged[key] = number.stringValue }
            }
        }
        guard merged["musickey"] != nil || merged["qm_keyst"] != nil || merged["p_skey"] != nil else {
            throw PlatformLoginError.message(String(localized: "QQ 授权已完成，但未取得音乐凭证，请重新扫码"))
        }
        return merged
    }

    // MARK: KuGou phone login (signed gateway, MakcRe/KuGouMusicApi)

    private static func kugouSigned(_ path: String, _ extra: [String: String]) async throws -> [String: Any] {
        var params: [String: String] = [
            "appid": "1005", "srcappid": "2919", "clientver": "20489",
            "clienttime": String(Int(Date().timeIntervalSince1970)),
            "mid": "0123456789abcdef0123456789abcdef",
            "uuid": "0123456789abcdef0123456789abcdef",
            "dfid": "-", "plat": "4",
        ]
        for (key, value) in extra { params[key] = value }
        let secret = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt"
        let base = secret + params.keys.sorted().map { "\($0)=\(params[$0]!)" }.joined() + secret
        params["signature"] = Insecure.MD5.hash(data: Data(base.utf8))
            .map { String(format: "%02x", $0) }.joined()
        var components = URLComponents(string: "https://login-user.kugou.com/\(path)")!
        components.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw PlatformLoginError.message("URL 错误") }
        let (data, _) = try await URLSession.shared.data(from: url)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlatformLoginError.message(String(localized: "酷狗接口返回异常"))
        }
        return object
    }

    static func kugouSendCode(phone: String) async throws {
        let object = try await kugouSigned("v7/send_mobile_code", ["mobile": phone])
        if (object["status"] as? NSNumber)?.intValue == 1 { return }
        let code = (object["error_code"] as? NSNumber)?.intValue ?? -1
        throw PlatformLoginError.message(String(localized: "验证码发送失败（酷狗错误码 \(code)，可能需要图形验证或稍后再试）"))
    }

    static func kugouLogin(phone: String, code: String) async throws -> PlatformCredential {
        let object = try await kugouSigned("v7/login_by_mobile",
                                           ["mobile": phone, "code": code])
        guard (object["status"] as? NSNumber)?.intValue == 1,
              let data = object["data"] as? [String: Any] else {
            let codeValue = (object["error_code"] as? NSNumber)?.intValue ?? -1
            throw PlatformLoginError.message(String(localized: "登录失败（酷狗错误码 \(codeValue)，请确认验证码）"))
        }
        let nickname = cleanProfileText(data["nickname"] as? String, maxLength: 60) ?? String(localized: "酷狗用户")
        let token = data["token"] as? String
        let userID = (data["userid"] as? NSNumber)?.stringValue ?? data["userid"] as? String
        return PlatformCredential(nickname: nickname, cookies: [:], token: token, userID: userID)
    }

    // MARK: Qishui QR login (ByteDance passport, guowenye/qishui-api;
    // verified live 2026-12-11: get_qrcode returns base64 PNG + token,
    // check_qrconnect returns status "new" while waiting)

    struct QishuiQRSession {
        let imageData: Data
        let token: String
        let cookieHeader: String
    }

    private static let qishuiUA = "LunaPC/3.7.0(408871041)"
    // 版本口径对齐当前官方 PC 版 3.7.0（2026-12-11 装机反馈扫码
    // 报「当前应用版本过低」：二维码端点此前没带 app/version/device
    // 参数，服务端按旧版本判定）。所有 passport 端点统一带全。
    private static let qishuiPassportQuery =
        "passport_jssdk_version=2.4.13&passport_jssdk_type=normal&is_from_ttaccountsdk=1&aid=386088"
        + "&app_name=luna_pc&version_code=30070000&version_name=3.7.0"
        + "&device_platform=windows&os=windows&device_type=PC"

    private static func cookieHeader(from response: URLResponse) -> String {
        guard let http = response as? HTTPURLResponse, let url = http.url else { return "" }
        return HTTPCookie.cookies(
            withResponseHeaderFields: http.allHeaderFields as? [String: String] ?? [:],
            for: url).map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    private static func cookies(from response: URLResponse) -> [String: String] {
        guard let http = response as? HTTPURLResponse, let url = http.url else { return [:] }
        var result: [String: String] = [:]
        for cookie in HTTPCookie.cookies(
            withResponseHeaderFields: http.allHeaderFields as? [String: String] ?? [:],
            for: url) {
            result[cookie.name] = cookie.value
        }
        return result
    }

    static func qishuiQRSession() async throws -> QishuiQRSession {
        let url = URL(string: "https://api.qishui.com/passport/web/get_qrcode/?\(qishuiPassportQuery)&next=https%3A%2F%2Fapi.qishui.com&need_logo=false&need_short_url=false&is_new_login=1")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(qishuiUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://api.qishui.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await URLSession.shared.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let object, (object["message"] as? String) == "success",
              let payload = object["data"] as? [String: Any],
              let token = payload["token"] as? String, !token.isEmpty else {
            let desc = (object?["data"] as? [String: Any])?["description"] as? String
            throw PlatformLoginError.message(desc ?? String(localized: "二维码获取失败，请重试"))
        }
        var imageData = Data()
        if let qrcode = payload["qrcode"] as? String,
           let comma = qrcode.firstIndex(of: ",") {
            imageData = Data(base64Encoded: String(qrcode[qrcode.index(after: comma)...])) ?? Data()
        }
        guard !imageData.isEmpty else {
            throw PlatformLoginError.message(String(localized: "二维码图片获取失败，请重试"))
        }
        return QishuiQRSession(imageData: imageData, token: token,
                               cookieHeader: cookieHeader(from: response))
    }

    enum QRLoginState {
        case waiting, scanned, expired
        /// 2046 二次验证：服务端给出官方验证页 URL，打开完成后再轮询
        /// （2026-12-12 用户抓包确认：status new 后返回 2046 +
        /// verify_ways + url，此前只抛错导致一直等待）。
        case secondVerification(URL)
        case success(PlatformCredential)
    }

    static func qishuiQRPoll(_ session: QishuiQRSession) async throws -> QRLoginState {
        let url = URL(string: "https://api.qishui.com/passport/web/check_qrconnect/?\(qishuiPassportQuery)&iid=27960026095955")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue(qishuiUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://api.qishui.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        if !session.cookieHeader.isEmpty {
            request.setValue(session.cookieHeader, forHTTPHeaderField: "Cookie")
        }
        request.httpBody = "need_logo=false&need_short_url=false&is_frontier=true&token=\(session.token)&is_new_login=1&next=https%3A%2F%2Fapi.qishui.com"
            .data(using: .utf8)
        let (data, response) = try await dataKeepingCookieHeader(request)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = object["data"] as? [String: Any] else {
            throw PlatformLoginError.message(String(localized: "登录状态查询失败"))
        }
        let errorCode = (payload["error_code"] as? NSNumber)?.intValue ?? 0
        if errorCode == 2046, let urlText = payload["url"] as? String,
           let url = URL(string: urlText) {
            return .secondVerification(url)
        }
        switch payload["status"] as? String ?? "" {
        case "new", "waiting", "":
            if errorCode != 0 {
                let desc = payload["description"] as? String
                throw PlatformLoginError.message(desc ?? String(localized: "登录失败"))
            }
            return .waiting
        case "scanned":
            return .scanned
        case "expired":
            return .expired
        case "confirmed":
            var jar = cookies(from: response)
            for pair in session.cookieHeader.split(separator: ";") {
                let parts = pair.split(separator: "=", maxSplits: 1)
                if parts.count == 2 {
                    jar[String(parts[0]).trimmingCharacters(in: .whitespaces)] =
                        String(parts[1]).trimmingCharacters(in: .whitespaces)
                }
            }
            let nickname = await qishuiNickname(cookieHeader: jar.map { "\($0.key)=\($0.value)" }
                .joined(separator: "; "))
            return .success(PlatformCredential(
                nickname: nickname ?? String(localized: "汽水用户"),
                cookies: jar, token: jar["sessionid"], userID: jar["uid"] ?? jar["user_id"]))
        default:
            return .waiting
        }
    }

    private static func qishuiNickname(cookieHeader: String) async -> String? {
        guard !cookieHeader.isEmpty,
              let url = URL(string: "https://api.qishui.com/luna/pc/me?aid=386088&app_name=luna_pc&version_code=30070000&version_name=3.7.0&device_platform=windows") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue(qishuiUA, forHTTPHeaderField: "User-Agent")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        guard let (data, _) = try? await dataKeepingCookieHeader(request),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        func findName(_ value: Any) -> String? {
            if let dict = value as? [String: Any] {
                for key in ["nickname", "screen_name", "name"] {
                    if let name = cleanProfileText(dict[key] as? String, maxLength: 60) { return name }
                }
                for child in dict.values {
                    if let name = findName(child) { return name }
                }
            } else if let array = value as? [Any] {
                for child in array {
                    if let name = findName(child) { return name }
                }
            }
            return nil
        }
        return findName(object)
    }

    // MARK: KuGou QR login (MakcRe/KuGouMusicApi login_qr_*;
    // verified live 2026-12-11: /v2/qrcode returns key + base64 PNG)

    struct KuGouQRSession {
        let imageData: Data
        let key: String
    }

    static func kugouQRSession() async throws -> KuGouQRSession {
        let object = try await kugouSigned("v2/qrcode", [
            "appid": "1001", "type": "1",
            "qrcode_txt": "https://h5.kugou.com/apps/loginQRCode/html/index.html?appid=1005&",
        ])
        guard let data = object["data"] as? [String: Any],
              let key = data["qrcode"] as? String, !key.isEmpty else {
            throw PlatformLoginError.message(String(localized: "二维码获取失败，请重试"))
        }
        var imageData = Data()
        if let img = data["qrcode_img"] as? String, let comma = img.firstIndex(of: ",") {
            imageData = Data(base64Encoded: String(img[img.index(after: comma)...])) ?? Data()
        }
        guard !imageData.isEmpty else {
            throw PlatformLoginError.message(String(localized: "二维码图片获取失败，请重试"))
        }
        return KuGouQRSession(imageData: imageData, key: key)
    }

    static func kugouQRPoll(_ session: KuGouQRSession) async throws -> QRLoginState {
        let object = try await kugouSigned("v2/get_userinfo_qrcode",
                                           ["qrcode": session.key])
        guard let data = object["data"] as? [String: Any] else { return .waiting }
        // 0 expired, 1 waiting, 2 scanned awaiting confirm, 4 success.
        switch (data["status"] as? NSNumber)?.intValue ?? 1 {
        case 0:
            return .expired
        case 2:
            return .scanned
        case 4:
            let nickname = cleanProfileText(data["nickname"] as? String, maxLength: 60) ?? String(localized: "酷狗用户")
            let userID = (data["userid"] as? NSNumber)?.stringValue ?? data["userid"] as? String
            return .success(PlatformCredential(nickname: nickname, cookies: [:],
                                               token: data["token"] as? String,
                                               userID: userID))
        default:
            return .waiting
        }
    }

    // MARK: Bodian QR login (ldm0715/bowen_music BodianLogin;
    // verified live 2026-12-11: ucenter/login/qrCode returns qrCode key)

    struct BodianQRSession {
        let key: String
        /// Text the QR code encodes; rendered locally by the login UI.
        var qrContent: String {
            "https://bodian-oia.kuwo.cn/bodian/download.html?pageName=login_pc&pt=3&id=\(key)"
        }
    }

    private static func bodianRequest(_ path: String, query: [String: String] = [:],
                                      jsonBody: String? = nil,
                                      uid: String = "-1", token: String = "") async throws -> [String: Any] {
        var pairs: [(String, String)] = query.sorted { $0.key < $1.key }
        pairs.append(("uid", uid))
        pairs.append(("token", token))
        pairs.append(("timestamp", String(Int(Date().timeIntervalSince1970 * 1000))))
        pairs.append(("sign", ""))
        func encode(_ pairs: [(String, String)]) -> String {
            pairs.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0.1)" }
                .joined(separator: "&")
        }
        let seedQuery = encode(pairs)
        var seed = "kuwotest" + String(seedQuery.filter { $0.isLetter || $0.isNumber }.sorted())
        if let jsonBody, !jsonBody.isEmpty {
            seed += Insecure.MD5.hash(data: Data((jsonBody + "kuwotest").utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        let sign = Insecure.MD5.hash(data: Data((seed + path).utf8))
            .map { String(format: "%02x", $0) }.joined()
        pairs[pairs.count - 1] = ("sign", sign)
        let url = URL(string: "https://bd-api.kuwo.cn/api/\(path)?\(encode(pairs))")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Dart/3.3 (dart:io)", forHTTPHeaderField: "User-Agent")
        request.setValue("win", forHTTPHeaderField: "plat")
        request.setValue("W1", forHTTPHeaderField: "channel")
        request.setValue("1.1.7", forHTTPHeaderField: "ver")
        request.setValue("13", forHTTPHeaderField: "svrver")
        request.setValue("application/json", forHTTPHeaderField: "api-ver")
        request.setValue("Windows", forHTTPHeaderField: "brand")
        request.setValue("wifi", forHTTPHeaderField: "net")
        let device = "uaena-\(UUID().uuidString.lowercased())"
        request.setValue(device, forHTTPHeaderField: "devid")
        request.setValue(device, forHTTPHeaderField: "qimei36")
        if let jsonBody {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = jsonBody.data(using: .utf8)
        }
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlatformLoginError.message(String(localized: "波点接口返回异常"))
        }
        return object
    }

    static func bodianQRSession() async throws -> BodianQRSession {
        let object = try await bodianRequest("ucenter/login/qrCode")
        guard (object["code"] as? NSNumber)?.intValue == 200,
              let data = object["data"] as? [String: Any],
              let key = data["qrCode"] as? String, !key.isEmpty else {
            let message = object["msg"] as? String
            throw PlatformLoginError.message(message ?? String(localized: "二维码获取失败，请重试"))
        }
        return BodianQRSession(key: key)
    }

    static func bodianQRPoll(_ session: BodianQRSession) async throws -> QRLoginState {
        let object = try await bodianRequest("ucenter/login/qrCodeStatus",
                                             query: ["qrCode": session.key])
        let code = (object["code"] as? NSNumber)?.intValue ?? -1
        if code == 11027 { return .scanned }
        guard code == 200, let data = object["data"] as? [String: Any] else {
            return .waiting
        }
        // 1 waiting, 2 expired, 3 confirmed.
        switch (data["status"] as? NSNumber)?.intValue ?? 1 {
        case 2:
            return .expired
        case 3:
            let body = "{\"qrCode\":\"\(session.key)\"}"
            let login = try await bodianRequest("ucenter/users/login", jsonBody: body)
            if (login["code"] as? NSNumber)?.intValue == 11027 { return .scanned }
            guard (login["code"] as? NSNumber)?.intValue == 200,
                  let info = login["data"] as? [String: Any] else {
                let message = login["msg"] as? String
                throw PlatformLoginError.message(message ?? String(localized: "登录失败，请重试"))
            }
            return .success(PlatformCredential(
                nickname: cleanProfileText(info["nickname"] as? String, maxLength: 60) ?? String(localized: "波点用户"),
                cookies: [:], token: info["token"] as? String,
                userID: (info["uid"] as? NSNumber)?.stringValue ?? info["uid"] as? String))
        default:
            return .waiting
        }
    }

    // MARK: Qishui / Bodian phone login (second choice after QR)

    private static func passportPost(_ url: String, _ body: [String: String],
                                     userAgent: String) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://api.qishui.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body.map {
            "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0.value)"
        }.joined(separator: "&").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let httpStatus = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            #if os(iOS)
            RunLog.warning(.login, "passport 接口返回异常 HTTP \(httpStatus) \(data.count) 字节")
            #endif
            throw PlatformLoginError.message(String(localized: "接口返回异常（HTTP \(httpStatus)）"))
        }
        let business = (object["error_code"] as? NSNumber)?.stringValue
            ?? (object["code"] as? NSNumber)?.stringValue ?? "-"
        let desc = (object["data"] as? [String: Any])?["description"] as? String ?? ""
        #if os(iOS)
        RunLog.info(.login, "passport 接口 HTTP \(httpStatus) 业务码 \(business) \(desc)")
        #endif
        return object
    }

    // The passport_jssdk parameters are what lifts the 4031
    // "当前版本过低，需要 2.8.8 及以上版本" gate: verified live 2026-12-11,
    // without them send_code returns 4031 at any version_code, with them it
    // reaches the real rate-limit/business layer.
    private static var qishuiSMSURL: String {
        "https://api.qishui.com/passport/web/send_code/?\(qishuiPassportQuery)"
    }
    private static var qishuiSMSLoginURL: String {
        "https://api.qishui.com/passport/web/sms_login/?\(qishuiPassportQuery)"
    }

    static func qishuiSendCode(phone: String) async throws {
        let object = try await passportPost(
            qishuiSMSURL,
            ["mobile": phone, "type": "3731", "aid": "386088", "app_name": "luna_pc"],
            userAgent: qishuiUA)
        if (object["message"] as? String) == "success" { return }
        let desc = (object["data"] as? [String: Any])?["description"] as? String
        throw PlatformLoginError.message(desc ?? String(localized: "验证码发送失败"))
    }

    static func qishuiLogin(phone: String, code: String) async throws -> PlatformCredential {
        let object = try await passportPost(
            qishuiSMSLoginURL,
            ["mobile": phone, "code": code, "aid": "386088", "app_name": "luna_pc"],
            userAgent: qishuiUA)
        guard (object["message"] as? String) == "success",
              let data = object["data"] as? [String: Any] else {
            let desc = (object["data"] as? [String: Any])?["description"] as? String
            throw PlatformLoginError.message(desc ?? String(localized: "登录失败，请确认验证码"))
        }
        let nickname = cleanProfileText(data["nickname"] as? String, maxLength: 60)
            ?? cleanProfileText(data["name"] as? String, maxLength: 60)
            ?? String(localized: "汽水用户")
        return PlatformCredential(nickname: nickname, cookies: [:],
                                  token: data["session_key"] as? String,
                                  userID: (data["user_id"] as? NSNumber)?.stringValue)
    }

    static func bodianSendCode(phone: String) async throws {
        let object = try await passportPost(
            "https://bd-api.kuwo.cn/api/user/sendSmsCode",
            ["phone": phone, "uid": "-1", "token": ""],
            userAgent: "Dart/3.3 (dart:io)")
        if (object["code"] as? NSNumber)?.intValue == 200 { return }
        let message = object["msg"] as? String ?? object["message"] as? String
        throw PlatformLoginError.message(message
            ?? String(localized: "验证码发送失败，请稍后再试或用扫码登录"))
    }

    static func bodianLogin(phone: String, code: String) async throws -> PlatformCredential {
        let object = try await passportPost(
            "https://bd-api.kuwo.cn/api/user/loginBySmsCode",
            ["phone": phone, "code": code, "uid": "-1", "token": ""],
            userAgent: "Dart/3.3 (dart:io)")
        guard (object["code"] as? NSNumber)?.intValue == 200,
              let data = object["data"] as? [String: Any] else {
            let message = object["msg"] as? String ?? object["message"] as? String
            throw PlatformLoginError.message(message
                ?? String(localized: "登录失败，请确认验证码或用扫码登录"))
        }
        return PlatformCredential(
            nickname: cleanProfileText(data["nickname"] as? String, maxLength: 60) ?? String(localized: "波点用户"),
            cookies: [:], token: data["token"] as? String,
            userID: (data["uid"] as? NSNumber)?.stringValue ?? data["uid"] as? String)
    }


    // MARK: 真实账号资料拉取（切换账号后头部显示用）

    /// 清洗资料文本：原始 JSON 字符串、超长串、控制字符一律判脏返回 nil，
    /// 调用方回退缓存昵称或平台名，绝不把 JSON 显示到界面
    /// （2026-12-12 QQ 昵称显示 {"int10":"2","str1":"lz",...}）。
    static func cleanProfileText(_ raw: String?, maxLength: Int) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        if text.contains("%"), let decoded = text.removingPercentEncoding { text = decoded }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let scalars = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        text = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maxLength else { return nil }
        if text.hasPrefix("{") || text.hasPrefix("[") || text.contains("{\"") { return nil }
        return text
    }

    /// 从各平台返回 JSON 里递归提取昵称/头像/签名/VIP。键名带优先级
    /// （nick/nickname 优先于通用 name）、浅层优先、每值过清洗，
    /// 避免 QQ 主页返回里无关嵌套字段的 JSON 字符串被当昵称。
    static func profileFields(from value: Any) -> (nickname: String?, avatar: String?, signature: String?, vip: Bool?) {
        var nickname: (score: Int, value: String)?
        var avatar: (score: Int, value: String)?
        var signature: (score: Int, value: String)?
        var vip: Bool?
        func offer(_ slot: inout (score: Int, value: String)?, score: Int, _ text: String?) {
            guard let text, slot == nil || score < slot!.score else { return }
            slot = (score, text)
        }
        func walk(_ v: Any, depth: Int) {
            if let dict = v as? [String: Any] {
                for key in dict.keys.sorted() {
                    guard let child = dict[key] else { continue }
                    let k = key.lowercased()
                    let nickRank: Int? = switch k {
                    case "nick_name", "nickname", "nick": 0
                    case "screen_name", "username": 1
                    case "name": 2
                    default: nil
                    }
                    if let nickRank {
                        offer(&nickname, score: nickRank * 100 + depth,
                              cleanProfileText(child as? String, maxLength: 60))
                    }
                    let avatarRank: Int? = switch k {
                    case "headpic", "head_pic", "avatarurl", "avatar_url", "avatar", "headimgurl", "head_url": 0
                    case "pic", "picture", "icon", "face": 1
                    default: nil
                    }
                    if let avatarRank, let t = child as? String, t.hasPrefix("http"),
                       cleanProfileText(t, maxLength: 500) != nil {
                        offer(&avatar, score: avatarRank * 100 + depth, t)
                    }
                    let signRank: Int? = switch k {
                    case "signature": 0
                    case "sign", "desc", "description", "intro": 1
                    default: nil
                    }
                    if let signRank {
                        offer(&signature, score: signRank * 100 + depth,
                              cleanProfileText(child as? String, maxLength: 200))
                    }
                    if vip == nil, k.contains("vip") {
                        if let n = child as? NSNumber { vip = n.intValue > 0 }
                        else if let b = child as? Bool { vip = b }
                    }
                    walk(child, depth: depth + 1)
                }
            } else if let array = v as? [Any] {
                for child in array { walk(child, depth: depth + 1) }
            }
        }
        walk(value, depth: 0)
        return (nickname?.value, avatar?.value, signature?.value, vip)
    }

    /// 拉取所切账号真实资料并回填凭证缓存；失败保留已有缓存，
    /// QQ 头像按 uin 官方头像地址兜底（真实头像）。
    static func refreshedCredential(_ credential: PlatformCredential,
                                    platform: MusicPlatform) async -> PlatformCredential {
        var result = credential
        result.nickname = cleanProfileText(result.nickname, maxLength: 60)
            ?? String(localized: "\(platform.displayName)用户")
        result.signature = cleanProfileText(result.signature, maxLength: 200)
        func apply(_ object: Any) {
            let f = profileFields(from: object)
            if let n = f.nickname { result.nickname = n }
            if let a = f.avatar { result.avatarURL = a }
            if let sig = f.signature { result.signature = sig }
            if let v = f.vip { result.isVIP = v }
        }
        switch platform {
        case .netease:
            break
        case .qq:
            if let uin = credential.userID, !uin.isEmpty, result.avatarURL == nil {
                result.avatarURL = "https://q1.qlogo.cn/g?b=qq&nk=\(uin)&s=140"
            }
            if let uin = credential.userID, !uin.isEmpty,
               let url = URL(string: "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?cid=205360838&userid=\(uin)&reqfrom=1&reqtype=0&format=json") {
                var request = URLRequest(url: url, timeoutInterval: 10)
                request.setValue(qqDesktopUA, forHTTPHeaderField: "User-Agent")
                request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
                let header = credential.cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
                if !header.isEmpty { request.setValue(header, forHTTPHeaderField: "Cookie") }
                if let (data, _) = try? await dataKeepingCookieHeader(request),
                   let object = try? JSONSerialization.jsonObject(with: data) {
                    apply(object)
                    if result.avatarURL == nil {
                        result.avatarURL = "https://q1.qlogo.cn/g?b=qq&nk=\(uin)&s=140"
                    }
                }
            }
        case .qishui:
            let header = credential.cookies.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
            if !header.isEmpty,
               let url = URL(string: "https://api.qishui.com/luna/pc/me?aid=386088&app_name=luna_pc&version_code=30070000&version_name=3.7.0&device_platform=windows") {
                var request = URLRequest(url: url, timeoutInterval: 10)
                request.setValue(qishuiUA, forHTTPHeaderField: "User-Agent")
                request.setValue(header, forHTTPHeaderField: "Cookie")
                if let (data, _) = try? await dataKeepingCookieHeader(request),
                   let object = try? JSONSerialization.jsonObject(with: data) { apply(object) }
            }
        case .kugou:
            if let token = credential.token, let uid = credential.userID,
               let object = try? await kugouSigned("v7/get_userinfo",
                                                   ["token": token, "userid": uid]) {
                apply(object)
            }
        case .bodian:
            if let token = credential.token, let uid = credential.userID,
               let object = try? await bodianRequest("ucenter/users/info", uid: uid, token: token) {
                apply(object)
            }
        }
        return result
    }

    /// Cookie paste login (all platforms): "name=value; name2=value2".
    static func credential(fromCookieText text: String, platform: MusicPlatform) throws -> PlatformCredential {
        var cookies: [String: String] = [:]
        for pair in text.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            cookies[String(parts[0]).trimmingCharacters(in: .whitespaces)] =
                String(parts[1]).trimmingCharacters(in: .whitespaces)
        }
        guard !cookies.isEmpty else {
            throw PlatformLoginError.message(String(localized: "没有解析到 Cookie，请粘贴完整的 Cookie 字符串"))
        }
        return PlatformCredential(
            nickname: String(localized: "\(platform.displayName)用户"),
            cookies: cookies, token: nil, userID: cookies["uin"] ?? cookies["uid"])
    }
}
