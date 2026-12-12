#if os(iOS)
// Plugins+iOS.swift — Uaena Music 插件系统页（iOS / UIKit）。
//
// 形态借鉴 Twilight-Echo-plugins 一类插件生态的组织方式（已安装列表 +
// 文件/网址安装 + 插件源订阅仓库拉清单点选安装），仅借鉴思路，代码为
// 本项目自实现，未引入其代码。
//
// 入口：PluginManagerViewController() 无参构造，可直接 push。
// 宿主集成（可选）：搜索/播放时调用
//   UaenaPluginStore.shared.dispatchSearch(keyword:)
//   UaenaPluginStore.shared.dispatchPlay(track: ["id":…, "title":…, "artist":…, "album":…])
// 即可把事件分发给所有已启用插件注册的钩子。
//
// 插件格式（二选一）：
//  1. JSON 清单：{"id","name","version","author","description","script"}
//     其中 script 为 JS 源码字符串，id 可省略（按名称+作者派生）。
//  2. 纯 JS 脚本：文件头注释声明元信息，例如
//       // @name 我的插件
//       // @version 1.0.0
//       // @author 作者名
//       // @description 一句话说明
//       // @id com.example.my-plugin   （可省略）
// 插件源订阅仓库：一个返回 JSON 的 URL，内容为插件清单数组，或
//  {"name": "仓库名", "plugins": [清单…]}；清单条目可内嵌 script，
//  或用 "url"/"downloadUrl" 指向插件文件（.js/.json）由宿主下载。
//
// 沙箱边界：插件脚本在独立 JavaScriptCore 上下文中运行，宿主只注入
// 全局对象 uaena，含且仅含 uaena.log(msg)、uaena.version、
// uaena.onSearch(fn)、uaena.onPlay(fn) 四个成员。JavaScriptCore 默认
// 不提供 fetch/XHR/文件系统，宿主也不注入任何凭据、Keychain、文件或
// 网络接口，因此插件无法访问账号凭据、钥匙串、本地文件，也不能自行
// 联网；所有网络请求（下载插件、拉取订阅清单）都由宿主在用户操作后
// 完成。启用插件时才执行脚本，禁用/删除即丢弃其 JSContext 与钩子。
//
// 持久化：Application Support/UaenaMusic/plugins/ 下的 plugins.json 与
// subscriptions.json（原子写入），覆盖安装（升级 App）不丢失。
import Compression
import CryptoKit
import JavaScriptCore
import UIKit
import UniformTypeIdentifiers

// MARK: - 数据模型

/// 一个已安装插件。script 为 JS 源码原文，随清单一同持久化。
struct UaenaPlugin: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var version: String
    var author: String
    var description: String
    var script: String
    /// 来源说明：本地文件名、下载 URL 或订阅仓库 URL，安装前向用户明示。
    var source: String
    var isEnabled: Bool
    var installedAt: Date
}

/// 一个插件源订阅仓库。
struct UaenaPluginSubscription: Codable, Identifiable, Equatable {
    var url: String
    var name: String?
    var addedAt: Date
    var id: String { url }
}

/// 订阅清单中的一个条目：可内嵌 script，或给出下载地址。
private struct UaenaRemotePluginEntry: Decodable {
    var id: String?
    var name: String?
    var version: String?
    var author: String?
    var description: String?
    var script: String?
    var sha256: String?
    var url: String?
    var downloadUrl: String?

    var downloadURLString: String? { downloadUrl ?? url }
    var displayName: String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名插件" : trimmed
    }
    /// 与已安装插件比对用的 id：条目自带 id 优先，否则按名称+作者派生，
    /// 与纯 JS 脚本无 @id 时的派生规则一致。
    var resolvedID: String {
        if let id, !id.trimmingCharacters(in: .whitespaces).isEmpty {
            return UaenaPluginParser.sanitizedID(id)
        }
        return UaenaPluginParser.derivedID(name: displayName, author: author ?? "")
    }
}

private struct UaenaRemotePluginIndex: Decodable {
    var name: String?
    var plugins: [UaenaRemotePluginEntry]
}

enum UaenaPluginError: LocalizedError {
    case emptyScript
    case scriptTooLarge
    case unrecognizedFormat
    case invalidURL
    case downloadFailed(String)
    case indexUnrecognized

    var errorDescription: String? {
        switch self {
        case .emptyScript: return "插件脚本为空，无法安装。"
        case .scriptTooLarge: return "插件文件过大（上限 2 MB），无法安装。"
        case .unrecognizedFormat: return "无法识别这个插件文件：需要 JSON 清单（含 script 字段）或带 @name 注释头的 JS 脚本。"
        case .invalidURL: return "网址无效，请输入完整的 http/https 链接。"
        case .downloadFailed(let detail): return "下载失败：\(detail)"
        case .indexUnrecognized: return "订阅仓库返回的内容不是插件清单（需要 JSON 数组，或含 plugins 数组的对象）。"
        }
    }
}

// MARK: - 插件文件解析

enum UaenaPluginParser {
    /// 单个插件文件大小上限，防止异常文件占满存储/内存。
    static let maxPluginBytes = 2 * 1024 * 1024
    /// 订阅清单大小上限。
    static let maxIndexBytes = 4 * 1024 * 1024

    private struct Manifest: Decodable {
        var id: String?
        var name: String?
        var version: String?
        var author: String?
        var description: String?
        var script: String?
    }

    /// 解析插件文件数据（JSON 清单或纯 JS）。source 为来源说明，
    /// fallbackName 为文件名（无 @name 时用作插件名）。
    static func parse(data: Data, source: String, fallbackName: String) throws -> UaenaPlugin {
        guard data.count <= maxPluginBytes else { throw UaenaPluginError.scriptTooLarge }
        guard let text = String(data: data, encoding: .utf8) else {
            throw UaenaPluginError.unrecognizedFormat
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw UaenaPluginError.emptyScript }

        // JSON 清单：以 { 开头且能解出非空 script 才算清单，
        // 否则落到纯 JS 解析（脚本本身也可能以 { 开头）。
        if trimmed.hasPrefix("{"),
           let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
           let script = manifest.script?.trimmingCharacters(in: .whitespacesAndNewlines),
           !script.isEmpty {
            let name = nonEmpty(manifest.name) ?? fallbackName
            let author = nonEmpty(manifest.author) ?? "未知作者"
            return UaenaPlugin(
                id: manifest.id.map(sanitizedID) ?? derivedID(name: name, author: author),
                name: name,
                version: nonEmpty(manifest.version) ?? "1.0.0",
                author: author,
                description: nonEmpty(manifest.description) ?? "",
                script: manifest.script ?? script,
                source: source,
                isEnabled: true,
                installedAt: Date()
            )
        }

        // 纯 JS：解析头部注释元信息，整文件即脚本。
        let meta = headerMetadata(in: text)
        let name = meta["name"] ?? fallbackName
        let author = meta["author"] ?? "未知作者"
        return UaenaPlugin(
            id: meta["id"].map(sanitizedID) ?? derivedID(name: name, author: author),
            name: name,
            version: meta["version"] ?? "1.0.0",
            author: author,
            description: meta["description"] ?? meta["desc"] ?? "",
            script: text,
            source: source,
            isEnabled: true,
            installedAt: Date()
        )
    }

    /// 订阅条目内嵌 script 时直接组装插件；无 script 返回 nil（需下载）。
    fileprivate static func plugin(from entry: UaenaRemotePluginEntry, source: String) -> UaenaPlugin? {
        guard let script = entry.script?.trimmingCharacters(in: .whitespacesAndNewlines),
              !script.isEmpty else { return nil }
        return UaenaPlugin(
            id: entry.resolvedID,
            name: entry.displayName,
            version: nonEmpty(entry.version) ?? "1.0.0",
            author: nonEmpty(entry.author) ?? "未知作者",
            description: nonEmpty(entry.description) ?? "",
            script: entry.script ?? script,
            source: source,
            isEnabled: true,
            installedAt: Date()
        )
    }

    /// 解析订阅仓库清单：数组，或 {"name","plugins":[…]}。
    fileprivate static func parseIndex(data: Data) throws -> (name: String?, entries: [UaenaRemotePluginEntry]) {
        guard data.count <= maxIndexBytes else { throw UaenaPluginError.scriptTooLarge }
        let decoder = JSONDecoder()
        if let entries = try? decoder.decode([UaenaRemotePluginEntry].self, from: data) {
            return (nil, entries)
        }
        if let index = try? decoder.decode(UaenaRemotePluginIndex.self, from: data) {
            return (index.name, index.plugins)
        }
        throw UaenaPluginError.indexUnrecognized
    }

    /// 解析 JS 头部注释：扫描前 80 行，兼容 `// @name X` 与块注释 `* @name X`。
    private static func headerMetadata(in script: String) -> [String: String] {
        var meta: [String: String] = [:]
        let keys: Set<String> = ["name", "version", "author", "description", "desc", "id"]
        for rawLine in script.components(separatedBy: .newlines).prefix(80) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("//") { line = String(line.dropFirst(2)) }
            else if line.hasPrefix("/*") { line = String(line.dropFirst(2)) }
            else if line.hasPrefix("*") { line = String(line.dropFirst()) }
            line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("@") else { continue }
            let body = String(line.dropFirst())
            guard let space = body.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == ":" }) else { continue }
            let key = String(body[..<space]).lowercased()
            guard keys.contains(key), meta[key] == nil else { continue }
            var value = String(body[body.index(after: space)...])
            if value.hasPrefix(":") { value = String(value.dropFirst()) }
            value = value.trimmingCharacters(in: .whitespaces)
            if value.hasSuffix("*/") { value = String(value.dropLast(2)).trimmingCharacters(in: .whitespaces) }
            if !value.isEmpty { meta[key] = value }
        }
        return meta
    }

    static func sanitizedID(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = raw.unicodeScalars
            .map { allowed.contains($0) ? Character($0) : "-" }
        let result = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return result.isEmpty ? derivedID(name: raw, author: "") : result
    }

    /// 无显式 id 时按名称+作者派生稳定 id（FNV-1a），同名同作者的
    /// 新版本安装会覆盖旧版，而不是产生重复条目。
    static func derivedID(name: String, author: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in "\(name)|\(author)".utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return "plugin-" + String(hash, radix: 16)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

// MARK: - 沙箱运行时

/// 单个已启用插件的 JavaScriptCore 沙箱。只注入 uaena 对象（log /
/// version / onSearch / onPlay），不注入凭据、文件、网络等任何宿主能力。
/// 禁用或删除插件时 stop() 丢弃钩子与整个 JSContext。
@MainActor
final class UaenaPluginRuntime {
    let pluginID: String
    private(set) var logs: [String] = []
    private(set) var lastError: String?
    private var context: JSContext?
    private var searchHooks: [JSValue] = []
    private var playHooks: [JSValue] = []

    var searchHookCount: Int { searchHooks.count }
    var playHookCount: Int { playHooks.count }
    var isRunning: Bool { context != nil }

    init(plugin: UaenaPlugin) {
        pluginID = plugin.id
        start(script: plugin.script)
    }

    private func start(script: String) {
        guard let context = JSContext() else {
            lastError = "JavaScriptCore 不可用"
            return
        }
        self.context = context
        context.exceptionHandler = { [weak self] _, exception in
            // 脚本只在主线程执行，异常回调亦然。
            let message = exception?.toString() ?? "未知脚本错误"
            MainActor.assumeIsolated { self?.recordError(message) }
        }

        let uaena = JSValue(newObjectIn: context)
        let logBlock: @convention(block) (JSValue) -> Void = { [weak self] value in
            // 脚本与宿主同在主线程执行，此处直接记录；任意类型转字符串。
            let message = value.toString() ?? ""
            MainActor.assumeIsolated { self?.appendLog(message) }
        }
        let onSearchBlock: @convention(block) (JSValue) -> Void = { [weak self] hook in
            MainActor.assumeIsolated {
                guard let self, hook.isObject else { return }
                self.searchHooks.append(hook)
            }
        }
        let onPlayBlock: @convention(block) (JSValue) -> Void = { [weak self] hook in
            MainActor.assumeIsolated {
                guard let self, hook.isObject else { return }
                self.playHooks.append(hook)
            }
        }
        uaena?.setObject(logBlock, forKeyedSubscript: "log" as NSString)
        uaena?.setObject(AppVersionInfo.version, forKeyedSubscript: "version" as NSString)
        uaena?.setObject(onSearchBlock, forKeyedSubscript: "onSearch" as NSString)
        uaena?.setObject(onPlayBlock, forKeyedSubscript: "onPlay" as NSString)
        context.setObject(uaena, forKeyedSubscript: "uaena" as NSString)
        // 冻结 uaena，防止插件篡改宿主 API 面。
        context.evaluateScript("Object.freeze(uaena);")

        context.evaluateScript(script)
        if let exception = context.exception {
            recordError(exception.toString() ?? "脚本执行出错")
            context.exception = nil
        }
    }

    /// 丢弃钩子与上下文；之后脚本的任何状态都不再存在。
    func stop() {
        searchHooks.removeAll()
        playHooks.removeAll()
        context?.exceptionHandler = nil
        context = nil
    }

    func dispatchSearch(keyword: String) {
        for hook in searchHooks {
            hook.call(withArguments: [keyword])
            captureException()
        }
    }

    func dispatchPlay(track: [String: String]) {
        for hook in playHooks {
            hook.call(withArguments: [track])
            captureException()
        }
    }

    private func captureException() {
        guard let context, let exception = context.exception else { return }
        recordError(exception.toString() ?? "钩子执行出错")
        context.exception = nil
    }

    private func appendLog(_ message: String) {
        logs.append(message)
        if logs.count > 200 { logs.removeFirst(logs.count - 200) }
    }

    private func recordError(_ message: String) {
        lastError = message
        appendLog("错误：\(message)")
    }
}

// MARK: - 插件库（持久化 + 运行时管理）

extension Notification.Name {
    static let uaenaPluginsDidChange = Notification.Name("UaenaPluginsDidChange")
}

/// 插件与订阅的存储和运行时总管。数据落在
/// Application Support/UaenaMusic/plugins/，覆盖安装不丢失；
/// 已启用插件在首次访问时恢复运行。
@MainActor
final class UaenaPluginStore {
    static let shared = UaenaPluginStore()

    private(set) var plugins: [UaenaPlugin] = []
    private(set) var subscriptions: [UaenaPluginSubscription] = []
    private var runtimes: [String: UaenaPluginRuntime] = [:]

    /// 预置插件订阅源（用户 2026-12-11 点选加进 App 自动更新）；
    /// 可关（自动更新开关）可删（删后不自动加回）可加其他源。
    static let presetSubscriptionURL =
        "https://cdn.jsdelivr.net/gh/GJY1026/coda-plugins@main/index.json"
    static var autoUpdateEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "uaena.pluginAutoUpdate") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "uaena.pluginAutoUpdate") }
    }

    private init() {
        load()
        if !subscriptions.contains(where: { $0.url == Self.presetSubscriptionURL }),
           !UserDefaults.standard.bool(forKey: "uaena.presetPluginSourceRemoved") {
            subscriptions.insert(UaenaPluginSubscription(
                url: Self.presetSubscriptionURL, name: "常用音乐插件源", addedAt: Date()), at: 0)
            save()
        }
        if Self.autoUpdateEnabled {
            Task { await CodaPluginAutoUpdater.check(subscriptions: subscriptions) }
        }
        for plugin in plugins where plugin.isEnabled {
            runtimes[plugin.id] = UaenaPluginRuntime(plugin: plugin)
        }
    }

    // MARK: 路径

    private var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("UaenaMusic/plugins", isDirectory: true)
    }
    private var pluginsFile: URL { directory.appendingPathComponent("plugins.json") }
    private var subscriptionsFile: URL { directory.appendingPathComponent("subscriptions.json") }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: pluginsFile),
           let decoded = try? decoder.decode([UaenaPlugin].self, from: data) {
            plugins = decoded
        }
        if let data = try? Data(contentsOf: subscriptionsFile),
           let decoded = try? decoder.decode([UaenaPluginSubscription].self, from: data) {
            subscriptions = decoded
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? encoder.encode(plugins) {
            try? data.write(to: pluginsFile, options: .atomic)
        }
        if let data = try? encoder.encode(subscriptions) {
            try? data.write(to: subscriptionsFile, options: .atomic)
        }
        NotificationCenter.default.post(name: .uaenaPluginsDidChange, object: self)
    }

    // MARK: 查询

    func plugin(id: String) -> UaenaPlugin? { plugins.first { $0.id == id } }
    func runtime(id: String) -> UaenaPluginRuntime? { runtimes[id] }

    func statusText(for plugin: UaenaPlugin) -> String {
        guard plugin.isEnabled else { return "已停用" }
        guard let runtime = runtimes[plugin.id] else { return "已启用" }
        if let error = runtime.lastError { return "脚本错误：\(error)" }
        return "运行中 · 搜索钩子 \(runtime.searchHookCount) · 播放钩子 \(runtime.playHookCount)"
    }

    // MARK: 变更

    /// 安装或覆盖同 id 插件。覆盖时保留原启用状态；启用则立即运行新脚本。
    func install(_ plugin: UaenaPlugin) {
        var plugin = plugin
        if let index = plugins.firstIndex(where: { $0.id == plugin.id }) {
            plugin.isEnabled = plugins[index].isEnabled
            plugins[index] = plugin
        } else {
            plugins.append(plugin)
        }
        restartRuntime(for: plugin)
        save()
    }

    func remove(id: String) {
        runtimes[id]?.stop()
        runtimes[id] = nil
        plugins.removeAll { $0.id == id }
        save()
    }

    func setEnabled(_ enabled: Bool, id: String) {
        guard let index = plugins.firstIndex(where: { $0.id == id }) else { return }
        plugins[index].isEnabled = enabled
        restartRuntime(for: plugins[index])
        save()
    }

    private func restartRuntime(for plugin: UaenaPlugin) {
        runtimes[plugin.id]?.stop()
        runtimes[plugin.id] = nil
        if plugin.isEnabled {
            runtimes[plugin.id] = UaenaPluginRuntime(plugin: plugin)
        }
    }

    func addSubscription(url: String, name: String?) {
        if let index = subscriptions.firstIndex(where: { $0.url == url }) {
            if let name { subscriptions[index].name = name }
        } else {
            subscriptions.append(UaenaPluginSubscription(url: url, name: name, addedAt: Date()))
        }
        save()
    }

    func removeSubscription(url: String) {
        if url == Self.presetSubscriptionURL {
            UserDefaults.standard.set(true, forKey: "uaena.presetPluginSourceRemoved")
        }
        subscriptions.removeAll { $0.url == url }
        save()
    }

    // MARK: 宿主事件分发

    /// 宿主搜索时调用：把关键词发给所有已启用插件的 onSearch 钩子。
    func dispatchSearch(keyword: String) {
        for plugin in plugins where plugin.isEnabled {
            runtimes[plugin.id]?.dispatchSearch(keyword: keyword)
        }
    }

    /// 宿主开始播放时调用：track 建议含 id/title/artist/album 字段。
    func dispatchPlay(track: [String: String]) {
        for plugin in plugins where plugin.isEnabled {
            runtimes[plugin.id]?.dispatchPlay(track: track)
        }
    }
}

// MARK: - 宿主网络与安装确认

/// 所有网络请求都由宿主完成（插件自身无网络能力）：仅 http/https，
/// 带超时与大小上限。
@MainActor
private enum PluginHostNetwork {
    static func download(urlString: String, maxBytes: Int) async throws -> Data {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host != nil else {
            throw UaenaPluginError.invalidURL
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("UaenaMusic/\(AppVersionInfo.version)", forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw UaenaPluginError.downloadFailed(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UaenaPluginError.downloadFailed("服务器返回 HTTP \(http.statusCode)")
        }
        guard data.count <= maxBytes else { throw UaenaPluginError.scriptTooLarge }
        return data
    }
}

/// 安装前确认：明示来源与权限边界，用户点「安装」才真正写入并运行。
@MainActor
private enum PluginInstallFlow {
    static func confirmAndInstall(_ plugin: UaenaPlugin, from presenter: UIViewController,
                                  completion: @escaping (Bool) -> Void = { _ in }) {
        let store = UaenaPluginStore.shared
        let replacing = store.plugin(id: plugin.id) != nil
        var lines = [
            "名称：\(plugin.name)（\(plugin.version)）",
            "作者：\(plugin.author)",
        ]
        if !plugin.description.isEmpty { lines.append("说明：\(plugin.description)") }
        lines.append("来源：\(plugin.source)")
        if replacing { lines.append("注意：将覆盖已安装的同名插件。") }
        lines.append("")
        lines.append("权限说明：插件在沙箱中运行，只能使用 uaena.log / uaena.version / uaena.onSearch / uaena.onPlay；无法访问账号凭据、钥匙串与本地文件，也不能自行联网。")
        let alert = UIAlertController(title: "安装插件？", message: lines.joined(separator: "\n"),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completion(false) })
        alert.addAction(UIAlertAction(title: "安装", style: .default) { _ in
            store.install(plugin)
            completion(true)
        })
        presenter.present(alert, animated: true)
    }
}

@MainActor
private func pluginShowError(_ error: Error, from presenter: UIViewController) {
    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    let alert = UIAlertController(title: "出错了", message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .default))
    presenter.present(alert, animated: true)
}

@MainActor
private func pluginShowToast(_ text: String, in view: UIView) {
    let label = UILabel()
    label.text = text
    label.font = .preferredFont(forTextStyle: .subheadline)
    label.textColor = .label
    label.textAlignment = .center
    label.numberOfLines = 0
    let card = PluginGlassCardView()
    card.contentView.addSubview(label)
    label.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        label.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 10),
        label.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -10),
        label.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
        label.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
    ])
    card.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(card)
    NSLayoutConstraint.activate([
        card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        card.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
        card.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
        card.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
    ])
    card.alpha = 0
    UIView.animate(withDuration: 0.25, animations: { card.alpha = 1 }) { _ in
        UIView.animate(withDuration: 0.35, delay: 1.6, options: []) {
            card.alpha = 0
        } completion: { _ in
            card.removeFromSuperview()
        }
    }
}

// MARK: - 高透明玻璃风格组件

/// 柔和渐变背景，深浅色自适应，不使用纯黑/纯白实心底。
private final class PluginGradientView: UIView {
    private let gradient = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(gradient)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = bounds
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyColors()
        }
    }

    private func applyColors() {
        if traitCollection.userInterfaceStyle == .dark {
            gradient.colors = [
                UIColor(red: 0.17, green: 0.13, blue: 0.29, alpha: 1).cgColor,
                UIColor(red: 0.10, green: 0.18, blue: 0.31, alpha: 1).cgColor,
                UIColor(red: 0.25, green: 0.12, blue: 0.23, alpha: 1).cgColor,
            ]
        } else {
            gradient.colors = [
                UIColor(red: 0.98, green: 0.90, blue: 0.94, alpha: 1).cgColor,
                UIColor(red: 0.88, green: 0.93, blue: 1.00, alpha: 1).cgColor,
                UIColor(red: 0.92, green: 0.96, blue: 0.90, alpha: 1).cgColor,
            ]
        }
    }
}

/// 半透明毛玻璃卡片：超薄材质 + 高透明白叠加 + 细亮边，内容加到 contentView。
private final class PluginGlassCardView: UIView {
    let contentView = UIView()
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 20
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        clipsToBounds = true
        backgroundColor = UIColor.white.withAlphaComponent(0.12)
        blur.translatesAutoresizingMaskIntoConstraints = false
        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)
        addSubview(contentView)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentView.topAnchor.constraint(equalTo: topAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

private func pluginMakeLabel(_ style: UIFont.TextStyle, color: UIColor = .label,
                             weight: UIFont.Weight? = nil, lines: Int = 0) -> UILabel {
    let label = UILabel()
    if let weight {
        let base = UIFont.preferredFont(forTextStyle: style)
        label.font = UIFont.systemFont(ofSize: base.pointSize, weight: weight)
    } else {
        label.font = .preferredFont(forTextStyle: style)
    }
    label.adjustsFontForContentSizeCategory = true
    label.textColor = color
    label.numberOfLines = lines
    // 文字可压缩换行/截断，不许把右侧开关挤出屏幕（装机截图）。
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    label.setContentHuggingPriority(.defaultLow, for: .horizontal)
    label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    return label
}

// MARK: - 列表卡片单元格

/// 卡片式单元格基类：透明底 + 内缩玻璃卡片。
private class PluginCardCell: UITableViewCell {
    let card = PluginGlassCardView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// 已安装插件卡片：名称/版本/作者/描述/状态 + 启用开关 + 删除按钮。
private final class PluginInstalledCell: PluginCardCell {
    private let nameLabel = pluginMakeLabel(.headline, weight: .semibold, lines: 1)
    private let metaLabel = pluginMakeLabel(.subheadline, color: .secondaryLabel, lines: 1)
    private let descriptionLabel = pluginMakeLabel(.subheadline, color: .secondaryLabel, lines: 2)
    private let statusLabel = pluginMakeLabel(.caption1, color: .tertiaryLabel, lines: 1)
    private let toggle = UISwitch()
    private let deleteButton = UIButton(type: .system)
    var onToggle: ((Bool) -> Void)?
    var onDelete: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let icon = UIImageView(image: UIImage(systemName: "puzzlepiece.extension.fill"))
        icon.tintColor = .systemPurple
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 30).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 30).isActive = true

        deleteButton.setImage(UIImage(systemName: "trash"), for: .normal)
        deleteButton.tintColor = .systemRed
        deleteButton.accessibilityLabel = "删除插件"
        deleteButton.addAction(UIAction { [weak self] _ in self?.onDelete?() }, for: .touchUpInside)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        toggle.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onToggle?(self.toggle.isOn)
        }, for: .valueChanged)

        let textStack = UIStackView(arrangedSubviews: [nameLabel, metaLabel, descriptionLabel, statusLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        let row = UIStackView(arrangedSubviews: [icon, textStack, toggle, deleteButton])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -14),
            row.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(plugin: UaenaPlugin, status: String) {
        nameLabel.text = plugin.name
        metaLabel.text = "版本 \(plugin.version) · \(plugin.author)"
        descriptionLabel.text = plugin.description.isEmpty ? "（无说明）" : plugin.description
        statusLabel.text = status
        statusLabel.textColor = status.hasPrefix("脚本错误") ? .systemRed : .tertiaryLabel
        toggle.isOn = plugin.isEnabled
        toggle.accessibilityLabel = "启用 \(plugin.name)"
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onToggle = nil
        onDelete = nil
    }
}

/// 内置平台插件（.codaplugin）卡片：名称/版本/作者/能力数/说明/状态
/// + 启用开关；点按整行运行自检。无删除按钮（随 App 内置）。
private final class PluginPlatformCell: PluginCardCell {
    private let nameLabel = pluginMakeLabel(.headline, weight: .semibold, lines: 1)
    private let metaLabel = pluginMakeLabel(.subheadline, color: .secondaryLabel, lines: 1)
    private let descriptionLabel = pluginMakeLabel(.subheadline, color: .secondaryLabel, lines: 0)
    private let statusLabel = pluginMakeLabel(.caption1, color: .tertiaryLabel, lines: 2)
    private let toggle = UISwitch()
    var onToggle: ((Bool) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let icon = UIImageView(image: UIImage(systemName: "music.note.list"))
        icon.tintColor = .systemPurple
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 30).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 30).isActive = true
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        toggle.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onToggle?(self.toggle.isOn)
        }, for: .valueChanged)
        let textStack = UIStackView(arrangedSubviews: [nameLabel, metaLabel, descriptionLabel, statusLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        let row = UIStackView(arrangedSubviews: [icon, textStack, toggle])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -14),
            row.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(manifest: CodaPluginManifest, isEnabled: Bool, status: String) {
        nameLabel.text = manifest.name
        metaLabel.text = "版本 \(manifest.version) · \(manifest.author) · \(manifest.declaredCapabilities.count) 项能力"
        if manifest.id == "qishui" {
            descriptionLabel.text = "第三方签名服务已按你的决定放行（仅汽水插件、仅该地址端口），签名请求含 Cookie 请求头明文发往该服务，运行日志记录去向。"
        } else {
            descriptionLabel.text = manifest.description.isEmpty ? "内置平台插件，点按运行自检。" : manifest.description
        }
        statusLabel.text = status
        statusLabel.textColor = status.contains("失败") ? .systemRed : .tertiaryLabel
        toggle.isOn = isEnabled
        toggle.accessibilityLabel = "启用 \(manifest.name)"
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onToggle = nil
    }
}

/// 通用动作/订阅行卡片：图标 + 标题 + 副标题 + 右侧箭头或按钮文案。
private final class PluginActionCell: PluginCardCell {
    private let iconView = UIImageView()
    private let titleLabel = pluginMakeLabel(.body, lines: 1)
    private let subtitleLabel = pluginMakeLabel(.caption1, color: .secondaryLabel, lines: 2)
    private let trailingLabel = pluginMakeLabel(.subheadline, color: .systemBlue, lines: 1)
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .systemPurple
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 26).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 26).isActive = true
        chevron.tintColor = .tertiaryLabel
        chevron.contentMode = .scaleAspectFit
        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        let row = UIStackView(arrangedSubviews: [iconView, textStack, trailingLabel, chevron])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 13),
            row.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -13),
            row.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(icon: String, title: String, subtitle: String,
                   trailing: String? = nil, showChevron: Bool = true) {
        iconView.image = UIImage(systemName: icon)
        titleLabel.text = title
        subtitleLabel.text = subtitle
        subtitleLabel.isHidden = subtitle.isEmpty
        trailingLabel.text = trailing
        trailingLabel.isHidden = trailing == nil
        chevron.isHidden = !showChevron
    }
}

/// 空状态玻璃卡片：说明插件是什么、怎么装，而不是留大片空白。
private final class PluginEmptyCell: PluginCardCell {
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let icon = UIImageView(image: UIImage(systemName: "puzzlepiece.extension"))
        icon.tintColor = .systemPurple
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 44).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 44).isActive = true

        let title = pluginMakeLabel(.headline, weight: .semibold)
        title.text = "还没有安装插件"
        title.textAlignment = .center
        let body = pluginMakeLabel(.subheadline, color: .secondaryLabel)
        body.textAlignment = .center
        body.text = "插件是运行在沙箱里的小脚本，可以监听搜索与播放事件（uaena.onSearch / uaena.onPlay），但拿不到你的账号、文件，也不能自行联网。\n\n从下方选择「从文件安装」导入 .js / .json 插件，或「从网址安装」，也可以添加插件源订阅仓库，浏览清单后点选安装。"
        let example = pluginMakeLabel(.caption1, color: .tertiaryLabel)
        example.textAlignment = .center
        example.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        example.text = "// @name 我的插件\n// @version 1.0.0\nuaena.onPlay(function (track) {\n  uaena.log('正在播放：' + track.title);\n});"

        let stack = UIStackView(arrangedSubviews: [icon, title, body, example])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -22),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// 纯说明文字卡片（权限边界等）。
private final class PluginInfoCell: PluginCardCell {
    private let label = pluginMakeLabel(.footnote, color: .secondaryLabel)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        label.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 14),
            label.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -14),
            label.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(text: String) { label.text = text }
}

// MARK: - 插件管理页

/// 插件系统页：内置平台插件（.codaplugin，启用开关/自检）、已安装列表（启用开关/删除）、从文件安装、从网址安装、
/// 插件源订阅（添加仓库、拉清单、点选安装）。无参构造，可直接 push。
@MainActor
final class PluginManagerViewController: UIViewController {
    private let store = UaenaPluginStore.shared
    private let platformPlugins = CodaPluginManager.shared
    private let tableView = UITableView(frame: .zero, style: .grouped)
    private let headerTitleLabel = pluginMakeLabel(.title2, weight: .bold)
    private let headerSubtitleLabel = pluginMakeLabel(.subheadline, color: .secondaryLabel)
    private let loadingOverlay = PluginGlassCardView()
    private var busyCount = 0

    private enum Section: Int, CaseIterable {
        case platformPlugins, installed, install, subscriptions, about
    }

    init() {
        super.init(nibName: nil, bundle: nil)
        title = "插件"
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        let background = PluginGradientView()
        background.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(background)
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: view.topAnchor),
            background.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            background.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 96
        tableView.sectionHeaderHeight = UITableView.automaticDimension
        tableView.estimatedSectionHeaderHeight = 36
        tableView.sectionFooterHeight = 6
        tableView.register(PluginPlatformCell.self, forCellReuseIdentifier: "platform")
        tableView.register(PluginInstalledCell.self, forCellReuseIdentifier: "installed")
        tableView.register(PluginActionCell.self, forCellReuseIdentifier: "action")
        tableView.register(PluginEmptyCell.self, forCellReuseIdentifier: "empty")
        tableView.register(PluginInfoCell.self, forCellReuseIdentifier: "info")
        tableView.contentInset.bottom = 16
        tableView.verticalScrollIndicatorInsets.bottom = tableView.contentInset.bottom
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        tableView.tableHeaderView = makeHeaderView()

        let menu = UIMenu(children: [
            UIAction(title: "从文件安装", image: UIImage(systemName: "doc.badge.plus")) { [weak self] _ in
                self?.installFromFile()
            },
            UIAction(title: "从网址安装", image: UIImage(systemName: "link.badge.plus")) { [weak self] _ in
                self?.installFromURL()
            },
            UIAction(title: "添加订阅仓库", image: UIImage(systemName: "square.stack.3d.up.badge.plus")) { [weak self] _ in
                self?.addSubscription()
            },
        ])
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "plus"), menu: menu)
        navigationItem.rightBarButtonItem?.accessibilityLabel = "添加插件"

        // 加载指示：玻璃小卡片 + 转圈，网络操作期间显示。
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        let loadingLabel = pluginMakeLabel(.subheadline, lines: 1)
        loadingLabel.text = "处理中…"
        let loadingRow = UIStackView(arrangedSubviews: [spinner, loadingLabel])
        loadingRow.axis = .horizontal
        loadingRow.alignment = .center
        loadingRow.spacing = 10
        loadingRow.translatesAutoresizingMaskIntoConstraints = false
        loadingOverlay.contentView.addSubview(loadingRow)
        NSLayoutConstraint.activate([
            loadingRow.topAnchor.constraint(equalTo: loadingOverlay.contentView.topAnchor, constant: 12),
            loadingRow.bottomAnchor.constraint(equalTo: loadingOverlay.contentView.bottomAnchor, constant: -12),
            loadingRow.leadingAnchor.constraint(equalTo: loadingOverlay.contentView.leadingAnchor, constant: 18),
            loadingRow.trailingAnchor.constraint(equalTo: loadingOverlay.contentView.trailingAnchor, constant: -18),
        ])
        loadingOverlay.translatesAutoresizingMaskIntoConstraints = false
        loadingOverlay.isHidden = true
        view.addSubview(loadingOverlay)
        NSLayoutConstraint.activate([
            loadingOverlay.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingOverlay.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])

        NotificationCenter.default.addObserver(
            self, selector: #selector(pluginsDidChange),
            name: .uaenaPluginsDidChange, object: nil)
        refreshHeader()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
        refreshHeader()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 表头高度随宽度自适应（旋转/分屏时重算）。
        if let header = tableView.tableHeaderView {
            let width = tableView.bounds.width
            let height = header.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel).height
            if abs(header.frame.height - height) > 0.5 {
                header.frame.size = CGSize(width: width, height: height)
                tableView.tableHeaderView = header
            }
        }
    }

    @objc private func pluginsDidChange() {
        tableView.reloadData()
        refreshHeader()
    }

    private func refreshHeader() {
        let total = store.plugins.count
        let enabled = store.plugins.filter(\.isEnabled).count
        headerTitleLabel.text = "插件"
        headerSubtitleLabel.text = total == 0
            ? "内置平台插件 \(platformPlugins.manifests.count) 个 · 用沙箱脚本扩展搜索与播放，安全边界见页末说明。"
            : "内置平台插件 \(platformPlugins.manifests.count) 个 · 已安装 \(total) 个 · 已启用 \(enabled) 个 · 订阅仓库 \(store.subscriptions.count) 个"
    }

    private func makeHeaderView() -> UIView {
        let card = PluginGlassCardView()
        let icon = UIImageView(image: UIImage(systemName: "puzzlepiece.extension.fill"))
        icon.tintColor = .systemPurple
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 40).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 40).isActive = true
        let textStack = UIStackView(arrangedSubviews: [headerTitleLabel, headerSubtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 3
        let row = UIStackView(arrangedSubviews: [icon, textStack])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 18),
            row.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -18),
            row.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -18),
        ])
        let container = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            card.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
            card.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
        ])
        return container
    }

    private func setBusy(_ busy: Bool) {
        busyCount = max(0, busyCount + (busy ? 1 : -1))
        loadingOverlay.isHidden = busyCount == 0
        view.isUserInteractionEnabled = busyCount == 0
    }

    // MARK: 安装入口

    private func installFromFile() {
        let types = [UTType(filenameExtension: "js"), UTType(filenameExtension: "json")]
            .compactMap { $0 }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    private func installFromURL() {
        promptForURL(title: "从网址安装", message: "输入插件文件（.js / .json）的完整链接，下载后会先让你确认来源与权限。",
                     placeholder: "https://example.com/plugin.js") { [weak self] urlString in
            guard let self else { return }
            self.setBusy(true)
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.setBusy(false) }
                do {
                    let data = try await PluginHostNetwork.download(
                        urlString: urlString, maxBytes: UaenaPluginParser.maxPluginBytes)
                    let fallback = URL(string: urlString)?.deletingPathExtension().lastPathComponent
                    let plugin = try UaenaPluginParser.parse(
                        data: data, source: urlString,
                        fallbackName: (fallback?.isEmpty == false ? fallback! : "未命名插件"))
                    PluginInstallFlow.confirmAndInstall(plugin, from: self) { [weak self] installed in
                        if installed, let self {
                            pluginShowToast("已安装「\(plugin.name)」", in: self.view)
                        }
                    }
                } catch {
                    pluginShowError(error, from: self)
                }
            }
        }
    }

    private func addSubscription() {
        promptForURL(title: "添加订阅仓库",
                     message: "输入插件源清单 JSON 的链接。添加后点开仓库即可浏览并安装其中的插件；清单只由宿主拉取，插件本身不能联网。",
                     placeholder: "https://example.com/plugins.json") { [weak self] urlString in
            guard let self else { return }
            self.setBusy(true)
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.setBusy(false) }
                do {
                    // 先拉一次清单验证仓库可用，再保存订阅并打开清单页。
                    let data = try await PluginHostNetwork.download(
                        urlString: urlString, maxBytes: UaenaPluginParser.maxIndexBytes)
                    let index = try UaenaPluginParser.parseIndex(data: data)
                    self.store.addSubscription(url: urlString, name: index.name)
                    let list = PluginSourcePluginsViewController(
                        subscriptionURL: urlString, repoName: index.name, entries: index.entries)
                    self.navigationController?.pushViewController(list, animated: true)
                } catch {
                    pluginShowError(error, from: self)
                }
            }
        }
    }

    private func openSubscription(_ subscription: UaenaPluginSubscription) {
        setBusy(true)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.setBusy(false) }
            do {
                let data = try await PluginHostNetwork.download(
                    urlString: subscription.url, maxBytes: UaenaPluginParser.maxIndexBytes)
                let index = try UaenaPluginParser.parseIndex(data: data)
                if let name = index.name, name != subscription.name {
                    self.store.addSubscription(url: subscription.url, name: name)
                }
                let list = PluginSourcePluginsViewController(
                    subscriptionURL: subscription.url,
                    repoName: index.name ?? subscription.name, entries: index.entries)
                self.navigationController?.pushViewController(list, animated: true)
            } catch {
                pluginShowError(error, from: self)
            }
        }
    }

    private func promptForURL(title: String, message: String, placeholder: String,
                              completion: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = placeholder
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "继续", style: .default) { _ in
            let text = alert.textFields?.first?.text?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { return }
            completion(text)
        })
        present(alert, animated: true)
    }

    private func confirmDelete(_ plugin: UaenaPlugin) {
        let alert = UIAlertController(
            title: "删除插件？",
            message: "将删除「\(plugin.name)」及其脚本，正在运行的钩子会立即停止。此操作无法撤销。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            self?.store.remove(id: plugin.id)
        })
        present(alert, animated: true)
    }
}

// MARK: - 文件选择

extension PluginManagerViewController: UIDocumentPickerDelegate {
    /// 平台插件启用前权限确认（最高层弹窗，取消则保持停用）。
    private func confirmPlatformPluginPermissions(_ manifest: CodaPluginManifest) {
        var lines = ["版本 \(manifest.version) · \(manifest.author)", ""]
        lines.append("该插件申请以下权限：")
        if manifest.permissions.isEmpty {
            lines.append("· 未声明权限（宿主不授予网络/存储/凭据能力）")
        } else {
            for permission in manifest.permissions {
                lines.append("· \(permission)：\(CodaPluginManifest.permissionDescription(permission))")
            }
        }
        lines.append("")
        lines.append("可访问域名（白名单，重定向逐跳校验）：")
        lines.append(manifest.hosts.isEmpty ? "无" : manifest.hosts.joined(separator: "、"))
        if manifest.id == "qishui" {
            lines.append("")
            lines.append("注意：汽水签名请求会把含 Cookie 的请求头明文发往第三方签名服务 103.236.75.83:8899（仅此地址端口，你此前已放行）。")
        }
        if !manifest.unsupportedCapabilities.isEmpty {
            lines.append("")
            lines.append("宿主暂不支持的能力将降级跳过：\(manifest.unsupportedCapabilities.joined(separator: "、"))")
        }
        let alert = UIAlertController(
            title: "启用「\(manifest.name)」？",
            message: lines.joined(separator: "\n"),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
            self?.tableView.reloadData()
        })
        alert.addAction(UIAlertAction(title: "确认启用", style: .default) { [weak self] _ in
            guard let self else { return }
            self.platformPlugins.confirmPermissions(id: manifest.id)
            self.platformPlugins.setEnabled(true, id: manifest.id)
            self.tableView.reloadData()
            self.refreshHeader()
        })
        present(alert, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        setBusy(true)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.setBusy(false) }
            do {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                let plugin = try UaenaPluginParser.parse(
                    data: data, source: "本地文件：\(url.lastPathComponent)",
                    fallbackName: url.deletingPathExtension().lastPathComponent)
                PluginInstallFlow.confirmAndInstall(plugin, from: self) { [weak self] installed in
                    if installed, let self {
                        pluginShowToast("已安装「\(plugin.name)」", in: self.view)
                    }
                }
            } catch {
                pluginShowError(error, from: self)
            }
        }
    }
}

// MARK: - 表格数据源

extension PluginManagerViewController: UITableViewDataSource, UITableViewDelegate {
    func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        6
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .platformPlugins: return max(platformPlugins.manifests.count, 1)
        case .installed: return max(store.plugins.count, 1) // 空状态占一行
        case .install: return 2
        case .subscriptions: return store.subscriptions.count + 2 // 首行自动更新开关，末行添加
        case .about: return 1
        case nil: return 0
        }
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let titles = ["平台插件", "已安装插件", "安装插件", "插件源订阅", "权限与沙箱"]
        guard titles.indices.contains(section) else { return nil }
        let label = pluginMakeLabel(.subheadline, color: .secondaryLabel, weight: .semibold, lines: 1)
        label.text = titles[section]
        let container = UIView()
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch Section(rawValue: indexPath.section) {
        case .platformPlugins:
            if platformPlugins.manifests.isEmpty {
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: "info", for: indexPath) as! PluginInfoCell
                cell.configure(text: "内置平台插件资源未找到，请重新安装 App。")
                return cell
            }
            let manifest = platformPlugins.manifests[indexPath.row]
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "platform", for: indexPath) as! PluginPlatformCell
            let enabled = platformPlugins.isEnabled(id: manifest.id)
            let status = platformPlugins.lastCheckText[manifest.id]
                ?? (enabled ? "已启用 · 点按运行自检" : "已停用 · 点按运行自检")
            cell.configure(manifest: manifest, isEnabled: enabled, status: status)
            cell.onToggle = { [weak self] isOn in
                guard let self else { return }
                // 启用前权限确认：版本/权限/hosts 变化后重新确认，
                // 列明权限与白名单，用户确认后才真正启用。
                if isOn, !self.platformPlugins.permissionsConfirmed(id: manifest.id) {
                    self.confirmPlatformPluginPermissions(manifest)
                    return
                }
                self.platformPlugins.setEnabled(isOn, id: manifest.id)
                self.tableView.reloadData()
                self.refreshHeader()
            }
            return cell
        case .installed:
            if store.plugins.isEmpty {
                return tableView.dequeueReusableCell(withIdentifier: "empty", for: indexPath)
            }
            let plugin = store.plugins[indexPath.row]
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "installed", for: indexPath) as! PluginInstalledCell
            cell.configure(plugin: plugin, status: store.statusText(for: plugin))
            cell.onToggle = { [weak self] isOn in
                self?.store.setEnabled(isOn, id: plugin.id)
            }
            cell.onDelete = { [weak self] in self?.confirmDelete(plugin) }
            return cell
        case .install:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "action", for: indexPath) as! PluginActionCell
            if indexPath.row == 0 {
                cell.configure(icon: "doc.badge.plus", title: "从文件安装",
                               subtitle: "选择 .js 脚本或 .json 清单文件")
            } else {
                cell.configure(icon: "link.badge.plus", title: "从网址安装",
                               subtitle: "输入插件文件链接，由宿主下载")
            }
            return cell
        case .subscriptions:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "action", for: indexPath) as! PluginActionCell
            if indexPath.row == 0 {
                cell.configure(icon: "arrow.triangle.2.circlepath",
                               title: "自动更新平台插件",
                               subtitle: UaenaPluginStore.autoUpdateEnabled
                                   ? "已开：启动时检查订阅源，哈希校验+审计后更新（点按关闭）"
                                   : "已关：不自动检查（点按开启）")
            } else if indexPath.row - 1 < store.subscriptions.count {
                let subscription = store.subscriptions[indexPath.row - 1]
                let host = URL(string: subscription.url)?.host ?? subscription.url
                cell.configure(icon: "square.stack.3d.up.fill",
                               title: subscription.name ?? host,
                               subtitle: subscription.url)
            } else {
                cell.configure(icon: "plus.circle.fill", title: "添加订阅仓库",
                               subtitle: "输入插件源清单 JSON 链接")
            }
            return cell
        case .about, nil:
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "info", for: indexPath) as! PluginInfoCell
            cell.configure(text: "上方「平台插件」为随 App 内置的 .codaplugin，在 JavaScriptCore 沙箱中运行，只能通过宿主 coda 接口访问各平台官方域名（白名单强制校验，重定向逐跳校验）；汽水音乐的第三方签名服务已按你的决定精确放行（仅汽水插件、仅该地址端口），含 Cookie 的请求头会明文发往该服务，运行日志记录去向。其存储与凭据按插件隔离（UserDefaults / Keychain）。下方自行安装的插件同样在沙箱中运行，宿主只提供 uaena.log、uaena.version、uaena.onSearch、uaena.onPlay，无法访问账号凭据、钥匙串、本地文件，也不能自行联网；下载插件与拉取订阅清单都由宿主在你操作后完成。禁用或删除插件会立即丢弃其脚本上下文与钩子。")
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .platformPlugins:
            guard platformPlugins.manifests.indices.contains(indexPath.row) else { return }
            let manifest = platformPlugins.manifests[indexPath.row]
            let result = platformPlugins.runSelfCheck(id: manifest.id)
            tableView.reloadData()
            let alert = UIAlertController(
                title: result.success ? "自检通过" : "自检失败",
                message: result.text, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
        case .installed:
            guard store.plugins.indices.contains(indexPath.row) else { return }
            let detail = PluginDetailViewController(pluginID: store.plugins[indexPath.row].id)
            navigationController?.pushViewController(detail, animated: true)
        case .install:
            if indexPath.row == 0 { installFromFile() } else { installFromURL() }
        case .subscriptions:
            if indexPath.row == 0 {
                UaenaPluginStore.autoUpdateEnabled.toggle()
                tableView.reloadData()
                if UaenaPluginStore.autoUpdateEnabled {
                    Task { await CodaPluginAutoUpdater.check(subscriptions: store.subscriptions) }
                }
            } else if indexPath.row - 1 < store.subscriptions.count {
                openSubscription(store.subscriptions[indexPath.row - 1])
            } else {
                addSubscription()
            }
        case .about, nil:
            break
        }
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        switch Section(rawValue: indexPath.section) {
        case .installed:
            guard store.plugins.indices.contains(indexPath.row) else { return nil }
            let plugin = store.plugins[indexPath.row]
            let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
                self?.confirmDelete(plugin)
                done(true)
            }
            return UISwipeActionsConfiguration(actions: [delete])
        case .subscriptions:
            guard store.subscriptions.indices.contains(indexPath.row - 1) else { return nil }
            let subscription = store.subscriptions[indexPath.row - 1]
            let delete = UIContextualAction(style: .destructive, title: "移除订阅") { [weak self] _, _, done in
                self?.store.removeSubscription(url: subscription.url)
                done(true)
            }
            return UISwipeActionsConfiguration(actions: [delete])
        default:
            return nil
        }
    }
}

// MARK: - 订阅仓库插件清单页

/// 打开某个订阅仓库后展示的清单：点选条目即走安装确认
/// （内嵌 script 直接确认；只有下载地址的先由宿主下载再确认）。
@MainActor
private final class PluginSourcePluginsViewController: UIViewController {
    private let subscriptionURL: String
    private let entries: [UaenaRemotePluginEntry]
    private let store = UaenaPluginStore.shared
    private let tableView = UITableView(frame: .zero, style: .grouped)
    private var installingIDs: Set<String> = []

    init(subscriptionURL: String, repoName: String?, entries: [UaenaRemotePluginEntry]) {
        self.subscriptionURL = subscriptionURL
        self.entries = entries
        super.init(nibName: nil, bundle: nil)
        title = repoName ?? URL(string: subscriptionURL)?.host ?? "插件源"
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        let background = PluginGradientView()
        background.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(background)
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: view.topAnchor),
            background.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            background.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 88
        tableView.register(PluginActionCell.self, forCellReuseIdentifier: "action")
        tableView.register(PluginInfoCell.self, forCellReuseIdentifier: "info")
        tableView.contentInset.bottom = 16
        tableView.verticalScrollIndicatorInsets.bottom = tableView.contentInset.bottom
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        NotificationCenter.default.addObserver(
            self, selector: #selector(pluginsDidChange),
            name: .uaenaPluginsDidChange, object: nil)
    }

    @objc private func pluginsDidChange() { tableView.reloadData() }

    private func install(_ entry: UaenaRemotePluginEntry) {
        let entryID = entry.resolvedID
        guard !installingIDs.contains(entryID) else { return }
        // 内嵌脚本：直接进入安装确认。
        if let plugin = UaenaPluginParser.plugin(from: entry, source: "订阅仓库：\(subscriptionURL)") {
            PluginInstallFlow.confirmAndInstall(plugin, from: self) { [weak self] installed in
                if installed, let self {
                    pluginShowToast("已安装「\(plugin.name)」", in: self.view)
                }
            }
            return
        }
        guard let downloadURL = entry.downloadURLString else {
            pluginShowError(UaenaPluginError.unrecognizedFormat, from: self)
            return
        }
        installingIDs.insert(entryID)
        tableView.reloadData()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.installingIDs.remove(entryID)
                self.tableView.reloadData()
            }
            do {
                let data = try await PluginHostNetwork.download(
                    urlString: downloadURL, maxBytes: UaenaPluginParser.maxPluginBytes)
                var plugin = try UaenaPluginParser.parse(
                    data: data, source: downloadURL, fallbackName: entry.displayName)
                // 清单条目声明的元信息优先于脚本头，id 以清单为准以便更新覆盖。
                plugin.id = entryID
                if let version = entry.version, !version.isEmpty { plugin.version = version }
                if let author = entry.author, !author.isEmpty { plugin.author = author }
                if let description = entry.description, !description.isEmpty {
                    plugin.description = description
                }
                PluginInstallFlow.confirmAndInstall(plugin, from: self) { [weak self] installed in
                    if installed, let self {
                        pluginShowToast("已安装「\(plugin.name)」", in: self.view)
                    }
                }
            } catch {
                pluginShowError(error, from: self)
            }
        }
    }
}

extension PluginSourcePluginsViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(entries.count, 1)
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let label = pluginMakeLabel(.subheadline, color: .secondaryLabel, weight: .semibold, lines: 1)
        label.text = entries.isEmpty ? "清单为空" : "共 \(entries.count) 个插件 · 点选安装"
        let container = UIView()
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if entries.isEmpty {
            let cell = tableView.dequeueReusableCell(
                withIdentifier: "info", for: indexPath) as! PluginInfoCell
            cell.configure(text: "这个订阅仓库的清单里还没有插件。仓库地址：\(subscriptionURL)")
            return cell
        }
        let entry = entries[indexPath.row]
        let cell = tableView.dequeueReusableCell(
            withIdentifier: "action", for: indexPath) as! PluginActionCell
        var subtitleParts: [String] = []
        if let version = entry.version, !version.isEmpty { subtitleParts.append("版本 \(version)") }
        if let author = entry.author, !author.isEmpty { subtitleParts.append(author) }
        if let description = entry.description, !description.isEmpty { subtitleParts.append(description) }
        let installed = store.plugin(id: entry.resolvedID)
        let trailing: String
        if installingIDs.contains(entry.resolvedID) {
            trailing = "下载中…"
        } else if let installed {
            trailing = installed.version == (entry.version ?? installed.version) ? "已安装" : "可更新"
        } else {
            trailing = "安装"
        }
        cell.configure(icon: "puzzlepiece.extension.fill", title: entry.displayName,
                       subtitle: subtitleParts.joined(separator: " · "),
                       trailing: trailing, showChevron: false)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard entries.indices.contains(indexPath.row) else { return }
        install(entries[indexPath.row])
    }
}

// MARK: - 插件详情页（信息 / 状态 / 日志 / 删除）

@MainActor
private final class PluginDetailViewController: UIViewController {
    private let pluginID: String
    private let store = UaenaPluginStore.shared
    private let scrollView = UIScrollView()
    private let stack = UIStackView()

    init(pluginID: String) {
        self.pluginID = pluginID
        super.init(nibName: nil, bundle: nil)
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        let background = PluginGradientView()
        background.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(background)
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: view.topAnchor),
            background.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            background.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            background.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        scrollView.contentInset.bottom = 16
        scrollView.verticalScrollIndicatorInsets.bottom = scrollView.contentInset.bottom
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
        ])
        NotificationCenter.default.addObserver(
            self, selector: #selector(pluginsDidChange),
            name: .uaenaPluginsDidChange, object: nil)
        rebuild()
    }

    @objc private func pluginsDidChange() { rebuild() }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        rebuild()
    }

    private func rebuild() {
        let pluginID = self.pluginID
        guard let plugin = store.plugin(id: pluginID) else {
            // 已被删除：离开详情页。
            if navigationController?.topViewController === self {
                navigationController?.popViewController(animated: true)
            }
            return
        }
        title = plugin.name
        for subview in stack.arrangedSubviews {
            stack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        stack.addArrangedSubview(infoCard(lines: [
            ("名称", plugin.name),
            ("版本", plugin.version),
            ("作者", plugin.author),
            ("说明", plugin.description.isEmpty ? "（无）" : plugin.description),
            ("来源", plugin.source),
            ("安装时间", plugin.installedAt.formatted(date: .abbreviated, time: .shortened)),
            ("状态", store.statusText(for: plugin)),
        ]))

        // 启用开关卡片
        let toggleCard = PluginGlassCardView()
        let toggleLabel = pluginMakeLabel(.body, lines: 1)
        toggleLabel.text = "启用插件"
        let toggle = UISwitch()
        toggle.isOn = plugin.isEnabled
        toggle.accessibilityLabel = "启用 \(plugin.name)"
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        toggle.addAction(UIAction { [weak self] _ in
            self?.store.setEnabled(toggle.isOn, id: pluginID)
        }, for: .valueChanged)
        let toggleRow = UIStackView(arrangedSubviews: [toggleLabel, toggle])
        toggleRow.axis = .horizontal
        toggleRow.alignment = .center
        toggleRow.spacing = 12
        toggleRow.translatesAutoresizingMaskIntoConstraints = false
        toggleCard.contentView.addSubview(toggleRow)
        NSLayoutConstraint.activate([
            toggleRow.topAnchor.constraint(equalTo: toggleCard.contentView.topAnchor, constant: 14),
            toggleRow.bottomAnchor.constraint(equalTo: toggleCard.contentView.bottomAnchor, constant: -14),
            toggleRow.leadingAnchor.constraint(equalTo: toggleCard.contentView.leadingAnchor, constant: 16),
            toggleRow.trailingAnchor.constraint(equalTo: toggleCard.contentView.trailingAnchor, constant: -16),
        ])
        stack.addArrangedSubview(toggleCard)

        // 日志卡片（uaena.log 输出；停用时上下文已丢弃，日志随之清空）
        let logs = store.runtime(id: pluginID)?.logs ?? []
        let logTitle = pluginMakeLabel(.headline, weight: .semibold, lines: 1)
        logTitle.text = "运行日志"
        let logBody = pluginMakeLabel(.footnote, color: .secondaryLabel)
        logBody.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        logBody.text = plugin.isEnabled
            ? (logs.isEmpty ? "暂无日志。插件调用 uaena.log 后会显示在这里。" : logs.suffix(50).joined(separator: "\n"))
            : "插件已停用，脚本上下文与日志已丢弃；重新启用后将重新执行脚本。"
        stack.addArrangedSubview(cardWrapping(UIStackView(arrangedSubviews: [logTitle, logBody]),
                                              axis: .vertical, spacing: 8))

        // 删除按钮卡片
        let deleteCard = PluginGlassCardView()
        let deleteButton = UIButton(type: .system)
        deleteButton.setTitle("删除插件", for: .normal)
        deleteButton.setTitleColor(.systemRed, for: .normal)
        deleteButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        deleteButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let alert = UIAlertController(
                title: "删除插件？",
                message: "将删除「\(plugin.name)」及其脚本，正在运行的钩子会立即停止。此操作无法撤销。",
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
                self?.store.remove(id: pluginID)
            })
            self.present(alert, animated: true)
        }, for: .touchUpInside)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteCard.contentView.addSubview(deleteButton)
        NSLayoutConstraint.activate([
            deleteButton.topAnchor.constraint(equalTo: deleteCard.contentView.topAnchor, constant: 6),
            deleteButton.bottomAnchor.constraint(equalTo: deleteCard.contentView.bottomAnchor, constant: -6),
            deleteButton.leadingAnchor.constraint(equalTo: deleteCard.contentView.leadingAnchor, constant: 16),
            deleteButton.trailingAnchor.constraint(equalTo: deleteCard.contentView.trailingAnchor, constant: -16),
            deleteButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
        ])
        stack.addArrangedSubview(deleteCard)
    }

    private func cardWrapping(_ inner: UIStackView, axis: NSLayoutConstraint.Axis,
                              spacing: CGFloat) -> PluginGlassCardView {
        inner.axis = axis
        inner.spacing = spacing
        inner.translatesAutoresizingMaskIntoConstraints = false
        let card = PluginGlassCardView()
        card.contentView.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 16),
            inner.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -16),
            inner.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
            inner.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
        ])
        return card
    }

    private func infoCard(lines: [(String, String)]) -> PluginGlassCardView {
        let rows: [UIView] = lines.map { key, value in
            let keyLabel = pluginMakeLabel(.subheadline, color: .secondaryLabel, lines: 1)
            keyLabel.text = key
            keyLabel.setContentHuggingPriority(.required, for: .horizontal)
            let valueLabel = pluginMakeLabel(.subheadline)
            valueLabel.text = value
            valueLabel.textAlignment = .right
            let row = UIStackView(arrangedSubviews: [keyLabel, valueLabel])
            row.axis = .horizontal
            row.alignment = .firstBaseline
            row.spacing = 16
            return row
        }
        return cardWrapping(UIStackView(arrangedSubviews: rows), axis: .vertical, spacing: 10)
    }
}
#endif

// MARK: - 平台插件订阅自动更新

/// 启动时检查订阅源五插件更新：版本变化才下载，SHA-256 哈希校验，
/// 更新前审计（plugin.json 新增 hosts 域名即拒绝并记日志，脚本
/// 大小上限），通过后落盘覆盖内置版并重载。可关可删可加源。
@MainActor
enum CodaPluginAutoUpdater {
    static func check(subscriptions: [UaenaPluginSubscription]) async {
        for subscription in subscriptions {
            guard let data = try? await PluginHostNetwork.download(
                urlString: subscription.url, maxBytes: UaenaPluginParser.maxIndexBytes),
                  let index = try? UaenaPluginParser.parseIndex(data: data) else { continue }
            for entry in index.entries {
                await updateIfNeeded(entry)
            }
        }
    }

    private static func updateIfNeeded(_ entry: UaenaRemotePluginEntry) async {
        let manager = CodaPluginManager.shared
        guard let installed = manager.manifest(id: entry.resolvedID),
              let version = entry.version, version != installed.version,
              let url = entry.downloadURLString,
              let data = try? await PluginHostNetwork.download(
                  urlString: url, maxBytes: 8 * 1024 * 1024) else { return }
        if let expected = entry.sha256?.lowercased() {
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == expected else {
                RunLog.warning(.plugin, "\(installed.name) 更新哈希校验失败，已拒绝")
                return
            }
        }
        guard let files = ZipReader.extract(data),
              let manifestData = files["plugin.json"],
              let script = files["index.js"], script.count <= 2 * 1024 * 1024,
              let object = (try? JSONSerialization.jsonObject(with: manifestData)) as? [String: Any],
              (object["id"] as? String) == installed.id else {
            RunLog.warning(.plugin, "\(installed.name) 更新包格式异常，已拒绝")
            return
        }
        // 审计：新版声明的 hosts 不得超出旧版（汽水签名放行不变）。
        let newHosts = Set((object["hosts"] as? [String]) ?? [])
        let added = newHosts.subtracting(installed.hosts)
        guard added.isEmpty else {
            RunLog.warning(.plugin, "\(installed.name) 新版新增域名 \(added.sorted().joined(separator: ","))，审计未通过已拒绝更新")
            return
        }
        // 审计：新版权限不得超出旧版；能力版本须在宿主支持范围内，
        // 否则拒绝自动更新，保留旧版等用户手动确认。
        let newPermissions = Set((object["permissions"] as? [String]) ?? [])
        let addedPermissions = newPermissions.subtracting(installed.permissions)
        guard addedPermissions.isEmpty else {
            RunLog.warning(.plugin, "\(installed.name) 新版新增权限 \(addedPermissions.sorted().joined(separator: ","))，审计未通过已拒绝自动更新")
            return
        }
        var newCapabilities: [String] = []
        if let sources = object["sources"] as? [[String: Any]],
           let requires = sources.first?["requires"] as? [String] {
            newCapabilities = requires
        }
        let unsupported = newCapabilities.filter { raw in
            let parsed = CodaPluginManifest.parseCapability(raw)
            guard let supported = CodaPluginManifest.supportedCapabilities[parsed.name]
            else { return true }
            return parsed.version > supported
        }
        guard unsupported.isEmpty else {
            RunLog.warning(.plugin, "\(installed.name) 新版要求宿主不支持的能力 \(unsupported.joined(separator: ","))，已拒绝自动更新")
            return
        }
        let directory = CodaPluginManager.updatesDirectory.appendingPathComponent(installed.id)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try manifestData.write(to: directory.appendingPathComponent("plugin.json"), options: .atomic)
            try script.write(to: directory.appendingPathComponent("index.js"), options: .atomic)
            manager.reloadManifests()
            RunLog.info(.plugin, "\(installed.name) 已自动更新到 \(version)（哈希校验+审计通过）")
        } catch {
            RunLog.warning(.plugin, "\(installed.name) 更新落盘失败：\(error.localizedDescription)")
        }
    }
}

/// 最小 ZIP 读取（stored/deflate），只取 plugin.json 与 index.js。
enum ZipReader {
    static func extract(_ data: Data) -> [String: Data]? {
        var files: [String: Data] = [:]
        var offset = 0
        func u16(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        while offset + 30 <= data.count, u32(offset) == 0x0403_4b50 {
            let method = u16(offset + 8)
            let compressedSize = u32(offset + 18)
            let nameLength = u16(offset + 26)
            let extraLength = u16(offset + 28)
            let nameStart = offset + 30
            let bodyStart = nameStart + nameLength + extraLength
            guard bodyStart + compressedSize <= data.count,
                  let name = String(data: data[nameStart..<(nameStart + nameLength)], encoding: .utf8)
            else { return nil }
            let body = data[bodyStart..<(bodyStart + compressedSize)]
            let base = (name as NSString).lastPathComponent
            if base == "plugin.json" || base == "index.js" {
                if method == 0 {
                    files[base] = Data(body)
                } else if method == 8, let inflated = inflate(Data(body)) {
                    files[base] = inflated
                } else { return nil }
            }
            offset = bodyStart + compressedSize
        }
        return files.isEmpty ? nil : files
    }

    private static func inflate(_ data: Data) -> Data? {
        var output = Data()
        let chunk = 1 << 18
        var buffer = [UInt8](repeating: 0, count: chunk)
        var stream = compression_stream(dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!,
                                        dst_size: 0,
                                        src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
                                        src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
        else { return nil }
        defer { compression_stream_destroy(&stream) }
        return data.withUnsafeBytes { raw -> Data? in
            stream.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress!
            stream.src_size = data.count
            while true {
                let status: compression_status = buffer.withUnsafeMutableBufferPointer { pointer in
                    stream.dst_ptr = pointer.baseAddress!
                    stream.dst_size = chunk
                    return compression_stream_process(&stream, 0)
                }
                output.append(buffer, count: chunk - stream.dst_size)
                if status == COMPRESSION_STATUS_END { return output }
                guard status == COMPRESSION_STATUS_OK else { return nil }
            }
        }
    }
}
