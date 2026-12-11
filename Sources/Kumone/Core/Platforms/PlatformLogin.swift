import CryptoKit
import Foundation
import Security

/// Platform login credentials, stored only on this device in the Keychain.
/// Nothing is sent anywhere except the platform's own official endpoints.
/// Protocol references (self-implemented): QQ ptlogin QR (Rain120/qq-music-api,
/// Beans-Music), KuGou signed mobile login (MakcRe/KuGouMusicApi), Qishui
/// passport (guowenye/qishui-api), Bodian/Kuwo (bodian-music-api).
struct PlatformCredential: Codable, Sendable {
    var nickname: String
    var cookies: [String: String]
    var token: String?
    var userID: String?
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
        return try? JSONDecoder().decode(PlatformCredential.self, from: data)
    }

    static func save(_ credential: PlatformCredential, for platform: MusicPlatform) {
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
    // MARK: QQ QR login (ptlogin2, verified live 2026-12-11: PNG + qrsig)

    struct QQQRSession {
        let imageData: Data
        let qrsig: String
    }

    static func qqQRSession() async throws -> QQQRSession {
        let stamp = String(Date().timeIntervalSince1970)
        let url = URL(string: "https://ssl.ptlogin2.qq.com/ptqrshow?appid=716027609&e=2&l=M&s=3&d=72&v=4&t=\(stamp)&daid=383&pt_3rd_aid=100497308")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await URLSession.shared.data(for: request)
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
        let url = URL(string: "https://ssl.ptlogin2.qq.com/ptqrlogin?u1=https%3A%2F%2Fy.qq.com%2F&ptqrtoken=\(token)&ptredirect=0&h=1&t=1&g=1&from_ui=1&ptlang=2052&action=\(action)&js_ver=20102616&js_type=1&login_sig=&pt_uistyle=40&aid=716027609&daid=383&pt_3rd_aid=100497308&has_onekey=1")!
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("https://xui.ptlogin2.qq.com/", forHTTPHeaderField: "Referer")
        request.setValue("qrsig=\(session.qrsig)", forHTTPHeaderField: "Cookie")
        let (data, _) = try await URLSession.shared.data(for: request)
        let text = String(data: data, encoding: .utf8) ?? ""
        // ptuiCB('66','0','','0','二维码未失效。','')
        let fields = text.components(separatedBy: "'").enumerated()
            .filter { $0.offset % 2 == 1 }.map(\.element)
        guard let code = fields.first else {
            throw PlatformLoginError.message(String(localized: "登录状态查询失败"))
        }
        switch code {
        case "66": return .waiting
        case "67": return .scanned
        case "65": return .expired
        case "0":
            // fields[2] is the check_sig redirect URL; follow it to collect
            // the y.qq.com cookies (uin/skey/p_skey…).
            guard fields.count > 2, let redirect = URL(string: fields[2]) else {
                throw PlatformLoginError.message(String(localized: "登录成功但凭据获取失败"))
            }
            var follow = URLRequest(url: redirect, timeoutInterval: 15)
            follow.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            let (_, response) = try await URLSession.shared.data(for: follow)
            var cookies: [String: String] = [:]
            if let http = response as? HTTPURLResponse, let finalURL = http.url {
                for cookie in HTTPCookie.cookies(
                    withResponseHeaderFields: http.allHeaderFields as? [String: String] ?? [:],
                    for: finalURL) {
                    cookies[cookie.name] = cookie.value
                }
            }
            for cookie in HTTPCookieStorage.shared.cookies ?? []
            where cookie.domain.contains("qq.com") {
                cookies[cookie.name] = cookie.value
            }
            let uin = (cookies["uin"] ?? cookies["o_cookie"] ?? "")
                .replacingOccurrences(of: "o", with: "")
            let nickname = fields.count > 5 && !fields[5].isEmpty
                ? fields[5] : String(localized: "QQ用户 \(uin)")
            return .success(PlatformCredential(nickname: nickname, cookies: cookies,
                                               token: nil, userID: uin.isEmpty ? nil : uin))
        default:
            throw PlatformLoginError.message(fields.count > 4 && !fields[4].isEmpty
                ? fields[4] : String(localized: "登录失败（\(code)）"))
        }
    }

    // MARK: KuGou phone login (signed gateway, MakcRe/KuGouMusicApi)

    private static func kugouSigned(_ path: String, _ extra: [String: String]) async throws -> [String: Any] {
        var params: [String: String] = [
            "appid": "1005", "srcappid": "2919", "clientver": "10540",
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
        let nickname = data["nickname"] as? String ?? String(localized: "酷狗用户")
        let token = data["token"] as? String
        let userID = (data["userid"] as? NSNumber)?.stringValue ?? data["userid"] as? String
        return PlatformCredential(nickname: nickname, cookies: [:], token: token, userID: userID)
    }

    // MARK: Qishui / Bodian phone login (official passport endpoints;
    // region/version gating surfaces as the real server error)

    private static func passportPost(_ url: String, _ body: [String: String],
                                     userAgent: String) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body.map {
            "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0.value)"
        }.joined(separator: "&").data(using: .utf8)
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlatformLoginError.message(String(localized: "接口返回异常"))
        }
        return object
    }

    static func qishuiSendCode(phone: String) async throws {
        let object = try await passportPost(
            "https://api.qishui.com/passport/web/send_code/?aid=386088&app_name=luna_pc&version_code=30040000&version_name=3.4.0&device_platform=windows",
            ["mobile": phone, "type": "3731", "aid": "386088", "app_name": "luna_pc"],
            userAgent: "LunaPC/3.4.0(388267242)")
        if (object["message"] as? String) == "success" { return }
        let desc = (object["data"] as? [String: Any])?["description"] as? String
        throw PlatformLoginError.message(desc ?? String(localized: "验证码发送失败"))
    }

    static func qishuiLogin(phone: String, code: String) async throws -> PlatformCredential {
        let object = try await passportPost(
            "https://api.qishui.com/passport/web/sms_login/?aid=386088&app_name=luna_pc&version_code=30040000&version_name=3.4.0&device_platform=windows",
            ["mobile": phone, "code": code, "aid": "386088", "app_name": "luna_pc"],
            userAgent: "LunaPC/3.4.0(388267242)")
        guard (object["message"] as? String) == "success",
              let data = object["data"] as? [String: Any] else {
            let desc = (object["data"] as? [String: Any])?["description"] as? String
            throw PlatformLoginError.message(desc ?? String(localized: "登录失败，请确认验证码"))
        }
        let nickname = data["name"] as? String ?? data["nickname"] as? String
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
            ?? String(localized: "验证码发送失败（波点接口未返回成功，可改用 Cookie 登录）"))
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
                ?? String(localized: "登录失败（可改用 Cookie 登录）"))
        }
        return PlatformCredential(
            nickname: data["nickname"] as? String ?? String(localized: "波点用户"),
            cookies: [:], token: data["token"] as? String,
            userID: (data["uid"] as? NSNumber)?.stringValue ?? data["uid"] as? String)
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
