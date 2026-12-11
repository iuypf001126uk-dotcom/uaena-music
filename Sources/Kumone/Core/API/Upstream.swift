import Foundation
import os

/// Request endpoints. Uaena Music ships with the service's public hosts
/// preconfigured; there is no first-launch gate.
enum Upstream {

    /// Stored endpoint configuration.
    struct Hosts: Codable, Equatable, Sendable {
        /// Web, login and the encrypted API: `music.<api>.com`.
        let api: Int
        /// Signed audio and images: `*.music.<cdn>.net`.
        let cdn: Int
    }

    private static let defaultsKey = "upstream.hosts"
    private static let state = OSAllocatedUnfairLock<Hosts?>(initialState: load())

    /// The service's public hosts, used unless a stored configuration
    /// (from an older build) overrides them.
    static let defaultHosts = Hosts(api: 163, cdn: 126)

    private static func load() -> Hosts? {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let stored = try? JSONDecoder().decode(Hosts.self, from: data) else {
            return defaultHosts
        }
        return stored
    }

    static var hosts: Hosts? { state.withLock { $0 } }
    static var isConfigured: Bool { hosts != nil }

    /// Stores the answers. Pass `persist: false` from tests.
    static func configure(_ hosts: Hosts, persist: Bool = true) {
        state.withLock { $0 = hosts }
        if persist, let data = try? JSONEncoder().encode(hosts) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func reset() {
        state.withLock { $0 = nil }
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static let didChange = Notification.Name("Upstream.didChange")

    // MARK: - Hosts

    static var webHost: String? { hosts.map { "music.\($0.api).com" } }
    static var interfaceHost: String? { hosts.map { "interface.music.\($0.api).com" } }
    /// Suffix every audio CDN host ends with, leading dot included.
    static var cdnSuffix: String? { hosts.map { ".music.\($0.cdn).net" } }

    /// Host of the short links the service's share sheet hands out (#160).
    static var shortLinkHost: String? { hosts.map { "\($0.api)cn.tv" } }

    static func webURL(_ pathAndQuery: String) -> URL? {
        webHost.flatMap { URL(string: "https://\($0)\(pathAndQuery)") }
    }

    static func songPageURL(id: Int) -> URL? { webURL("/#/song?id=\(id)") }

    // MARK: - Protocol identifiers

    /// Source identifier used in request headers, cache keys, offline records
    /// and account scopes.
    static let tag = unshift("ofufbtf")

    private static func unshift(_ shifted: String) -> String {
        String(String.UnicodeScalarView(shifted.unicodeScalars.compactMap { Unicode.Scalar($0.value - 1) }))
    }

    /// Client name for the User-Agent.
    static var clientName: String { tag.prefix(1).uppercased() + tag.dropFirst() + "Music" }

    /// The scope offline downloads and sync records carry for an account.
    static func accountScope(userID: Int) -> String { "\(tag):\(userID)" }
}
