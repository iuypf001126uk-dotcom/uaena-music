import Combine
import Foundation

/// 远程更新通道（小改动免重装 IPA）：
/// App 启动时拉取用户自己仓库的远程配置 JSON，可下发：公告文案、
/// 功能开关、音源订阅仓库列表、推荐关键词。原生代码/界面结构等
/// 大改动仍走 IPA。远程源只限用户自己的仓库（startpage 公开仓，
/// 内容可审计），设置里可关闭；不执行任何远程代码。
@MainActor
final class RemoteConfigStore: ObservableObject {
    static let shared = RemoteConfigStore()

    struct Config: Codable {
        var version: Int = 1
        var notice: String?
        var featureFlags: [String: Bool] = [:]
        var sourceSubscriptions: [String] = []
        var recommendedKeywords: [String] = []
    }

    @Published private(set) var config = Config()
    @Published private(set) var lastCheckedAt: Date?
    @Published private(set) var lastError: String?

    private static let enabledKey = "uaena.remoteConfigEnabled"
    private static let cacheKey = "uaena.remoteConfigCache"
    /// 用户自己的仓库（公开、可审计）；私有仓 raw 需令牌，不内嵌凭据。
    static let configURL = URL(string:
        "https://raw.githubusercontent.com/iuypf001126uk-dotcom/startpage/main/assets/uaena-remote-config.json")!

    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey); objectWillChange.send() }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode(Config.self, from: data) {
            config = cached
        }
    }

    func flag(_ name: String, default fallback: Bool = false) -> Bool {
        config.featureFlags[name] ?? fallback
    }

    /// 启动检查（开关关闭时直接跳过）。拉到新配置后应用：
    /// 音源订阅列表补齐（不删用户已有的），其余字段供界面读取。
    func refresh() async {
        guard isEnabled else { return }
        do {
            var request = URLRequest(url: Self.configURL, timeoutInterval: 15)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let decoded = try JSONDecoder().decode(Config.self, from: data)
            config = decoded
            lastCheckedAt = Date()
            lastError = nil
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
            for repo in decoded.sourceSubscriptions {
                SourceSubscriptionStore.shared.add(repo: repo)
            }
        } catch {
            lastError = error.localizedDescription
        }
    }
}
