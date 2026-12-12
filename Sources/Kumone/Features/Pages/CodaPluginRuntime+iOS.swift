#if os(iOS)
// CodaPluginRuntime+iOS.swift — .codaplugin 平台插件宿主（iOS）。
//
// 内置插件位于 Sources/Kumone/CodaPlugins/<id>/{plugin.json,index.js}，
// 随 KumoneCore 资源打包。每个插件在独立 JavaScriptCore 上下文中运行，
// 入口为脚本导出的 module.exports.activate(coda)；宿主只注入 coda 对象
// （net / storage / secrets / crypto / codec / log / device / files /
// decrypt / sources）以及 JavaScriptCore 缺失的 URL / URLSearchParams /
// setTimeout / console 等基础全局，不注入文件系统、Keychain 原始访问或
// 任意网络能力。
//
// 网络边界（硬规则）：coda.net.fetch / upload 只允许访问 plugin.json
// hosts 白名单（*.domain 通配，同时匹配 domain 本身与任意子域）加上
// 宿主补充的官方域名；重定向同样逐跳校验。唯一例外：汽水插件会把含
// Cookie 的完整请求头 POST 到第三方签名服务 103.236.75.83:8899（明文
// HTTP），用户 2026-12-11 知情后明确决定放行。放行范围精确限定为
// 汽水插件 + 该 IP + 8899 端口 + http，其余插件、其余端口、其余 IP
// 一律仍拦截；每次签名请求在运行日志里记录去向（脱敏，不记凭据）。
import CommonCrypto
import Compression
import CryptoKit
import Foundation
import JavaScriptCore
import Security

// MARK: - 清单

/// 一个内置 .codaplugin 的 plugin.json 解析结果。
struct CodaPluginManifest: Identifiable {
    var id: String
    var name: String
    var version: String
    var author: String
    var description: String
    /// plugin.json 声明的 hosts（原文，含可能被宿主拒绝的条目）。
    var hosts: [String]
    /// plugin.json 声明的权限（net/storage/secrets/ui.web/files.pick）。
    var permissions: [String] = []
    /// plugin.json sources[0].requires 声明的能力名（name@version 形式）。
    var declaredCapabilities: [String]

    /// 宿主支持的能力版本表：能力名 -> 支持的最高版本。
    /// 插件声明的版本高于宿主时降级协商：该能力不可用，其余照常，
    /// 不因一项新能力整插件加载失败（兼容现有五插件的 @1 声明）。
    static let supportedCapabilities: [String: Int] = [
        "search": 1, "songs": 1, "playback.audio": 1, "reports": 1,
        "lyrics": 1, "auth": 1, "library": 1, "catalog": 1,
        "recommendations": 1, "explore": 1, "mutations": 1,
        "coda.home": 1, "coda.charts": 1, "coda.browse": 1,
        "coda.comments": 1, "coda.cloud": 1, "coda.stats": 1,
    ]

    /// 解析 "search@1" 形式的能力声明；无版本按 @1。
    static func parseCapability(_ raw: String) -> (name: String, version: Int) {
        let parts = raw.split(separator: "@", maxSplits: 1)
        guard parts.count == 2, let version = Int(parts[1]) else {
            return (raw, 1)
        }
        return (String(parts[0]), version)
    }

    /// 协商后不可用的能力（宿主未支持或版本过高），其余降级可用。
    var unsupportedCapabilities: [String] {
        declaredCapabilities.filter { raw in
            let parsed = Self.parseCapability(raw)
            guard let supported = Self.supportedCapabilities[parsed.name] else {
                return true
            }
            return parsed.version > supported
        }
    }

    var supportedDeclaredCapabilities: [String] {
        declaredCapabilities.filter { !unsupportedCapabilities.contains($0) }
    }

    func hasPermission(_ permission: String) -> Bool {
        permissions.contains(permission)
    }

    /// 权限的中文说明（确认 UI 与自检共用）。
    static func permissionDescription(_ permission: String) -> String {
        switch permission {
        case "net": return "访问其声明的官方域名（白名单强制校验）"
        case "storage": return "在隔离存储中保存自己的设置"
        case "secrets": return "在钥匙串隔离区保存自己的登录凭据"
        case "ui.web": return "打开官方网页完成登录验证"
        case "files.pick": return "读取你亲自选择的文件（宿主句柄）"
        default: return "未知权限（宿主不授予）"
        }
    }

    /// 权限确认指纹：版本/权限/hosts 任一变化都要重新确认。
    var permissionFingerprint: String {
        ([version] + permissions.sorted() + hosts.sorted()).joined(separator: "|")
    }
    var directoryURL: URL
    var scriptURL: URL { directoryURL.appendingPathComponent("index.js") }
}

enum CodaPluginHostError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

/// 自检结果：是否注册成功 + 给用户看的中文说明。
struct CodaPluginSelfCheckResult {
    var success: Bool
    var text: String
}

// MARK: - 插件管理（清单发现 / 启用状态 / 运行时持有）

@MainActor
final class CodaPluginManager {
    static let shared = CodaPluginManager()

    /// 内置插件固定展示顺序。
    private static let order = ["bodian", "kugou", "netease", "qishui", "qq"]

    private(set) var manifests: [CodaPluginManifest] = []
    private var runtimes: [String: CodaPluginRuntime] = [:]
    /// 最近一次自检/加载的结果文案，按插件 id 保存供列表展示。
    private(set) var lastCheckText: [String: String] = [:]

    /// 宿主登记的文件句柄（files.describe / net.upload 用）。插件只能
    /// 使用宿主发出的句柄，无法凭路径读取任意文件。
    private var fileHandles: [String: URL] = [:]

    private init() {
        manifests = Self.discoverManifests()
    }

    func manifest(id: String) -> CodaPluginManifest? {
        manifests.first { $0.id == id }
    }

    // MARK: 启用状态（UserDefaults 持久化，默认启用）

    func isEnabled(id: String) -> Bool {
        let key = "codaPlugin.enabled.\(id)"
        if UserDefaults.standard.object(forKey: key) == nil { return true }
        return UserDefaults.standard.bool(forKey: key)
    }

    /// 该插件当前版本/权限/hosts 是否已被用户确认过。
    func permissionsConfirmed(id: String) -> Bool {
        guard let manifest = manifest(id: id) else { return false }
        return UserDefaults.standard.string(
            forKey: "codaPlugin.permissionsConfirmed.\(id)")
            == manifest.permissionFingerprint
    }

    func confirmPermissions(id: String) {
        guard let manifest = manifest(id: id) else { return }
        UserDefaults.standard.set(manifest.permissionFingerprint,
            forKey: "codaPlugin.permissionsConfirmed.\(id)")
    }

    func setEnabled(_ enabled: Bool, id: String) {
        UserDefaults.standard.set(enabled, forKey: "codaPlugin.enabled.\(id)")
        if enabled {
            _ = loadRuntime(id: id)
        } else {
            runtimes[id]?.stop()
            runtimes[id] = nil
            lastCheckText[id] = "已停用"
        }
    }

    func runtime(id: String) -> CodaPluginRuntime? { runtimes[id] }

    // MARK: 加载与自检

    /// 加载（或复用已加载的）运行时；失败时返回 nil 并记录原因。
    @discardableResult
    func loadRuntime(id: String) -> CodaPluginRuntime? {
        if let existing = runtimes[id], existing.isRegistered { return existing }
        guard let manifest = manifest(id: id) else {
            lastCheckText[id] = "未找到内置插件 \(id)"
            return nil
        }
        let runtime = CodaPluginRuntime(manifest: manifest, manager: self)
        if runtime.isRegistered {
            runtimes[id] = runtime
            lastCheckText[id] = "已注册 \(runtime.registeredID ?? id) · \(runtime.capabilities.count) 项能力"
            return runtime
        }
        lastCheckText[id] = "加载失败：\(runtime.lastError ?? "未知错误")"
        return nil
    }

    /// 点按自检：重新加载脚本，报告注册结果与 capabilities 列表。
    /// 不发任何网络请求；汽水额外核对签名服务精确放行状态。
    func runSelfCheck(id: String) -> CodaPluginSelfCheckResult {
        guard let manifest = manifest(id: id) else {
            return CodaPluginSelfCheckResult(success: false, text: "未找到内置插件 \(id)。")
        }
        // 自检用全新运行时验证脚本能完整激活；启用中的插件以新运行时替换旧的。
        runtimes[id]?.stop()
        runtimes[id] = nil
        let runtime = CodaPluginRuntime(manifest: manifest, manager: self)
        guard runtime.isRegistered else {
            let text = "「\(manifest.name)」加载失败：\(runtime.lastError ?? "未知错误")"
            lastCheckText[id] = text
            return CodaPluginSelfCheckResult(success: false, text: text)
        }
        if isEnabled(id: id) {
            runtimes[id] = runtime
        } else {
            runtime.stop()
        }
        var lines = [
            "「\(manifest.name)」注册成功（id：\(runtime.registeredID ?? manifest.id)）。",
            "能力（\(runtime.capabilities.count) 项）：\(runtime.capabilities.joined(separator: "、"))",
            "权限：\(manifest.permissions.isEmpty ? "未声明" : manifest.permissions.joined(separator: "、"))",
            "网络白名单：\(runtime.allowedHostPatterns.joined(separator: "、"))",
        ]
        if !manifest.unsupportedCapabilities.isEmpty {
            lines.append("宿主暂不支持的能力（已降级跳过）：\(manifest.unsupportedCapabilities.joined(separator: "、"))")
        }
        if manifest.id == "qishui" {
            let signerURL = URL(string: "http://103.236.75.83:8899/sign")!
            let allowed = CodaPluginRuntime.urlAllowed(
                signerURL, pluginID: manifest.id, patterns: runtime.allowedHostPatterns)
            lines.append(allowed
                ? "第三方签名服务 103.236.75.83:8899 已按你的决定放行（仅汽水插件、仅该地址端口），签名请求会把含 Cookie 的请求头明文发往该服务，运行日志会记录去向。"
                : "警告：签名服务未按预期放行，汽水需要签名的接口将不可用。")
        }
        if !isEnabled(id: id) {
            lines.append("插件当前处于停用状态，自检后已释放运行时。")
        }
        let text = lines.joined(separator: "\n")
        lastCheckText[id] = "自检通过 · \(runtime.capabilities.count) 项能力"
        return CodaPluginSelfCheckResult(success: true, text: text)
    }

    // MARK: 文件句柄

    /// 宿主（文件选择器等）登记一个可供插件描述/上传的文件，返回句柄。
    func registerFileHandle(url: URL) -> String {
        let handle = UUID().uuidString
        fileHandles[handle] = url
        return handle
    }

    func fileURL(forHandle handle: String) -> URL? { fileHandles[handle] }

    // MARK: 清单发现

    /// 订阅自动更新落盘目录（覆盖内置同 id 插件）。
    static var updatesDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("UaenaMusic/coda-plugin-updates", isDirectory: true)
    }

    /// 更新安装后重扫清单并停旧运行时，下次使用加载新版。
    func reloadManifests() {
        for runtime in runtimes.values { runtime.stop() }
        runtimes = [:]
        manifests = Self.discoverManifests()
    }

    private static func discoverManifests() -> [CodaPluginManifest] {
        var roots: [URL] = [updatesDirectory]
        if let url = Bundle.module.url(forResource: "CodaPlugins", withExtension: nil) {
            roots.append(url)
        }
        if let resourcePath = Bundle.main.resourcePath {
            roots.append(URL(fileURLWithPath: resourcePath).appendingPathComponent("CodaPlugins"))
        }
        var found: [String: CodaPluginManifest] = [:]
        for root in roots {
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil)) ?? []
            for entry in entries {
                let manifestURL = entry.appendingPathComponent("plugin.json")
                guard let data = try? Data(contentsOf: manifestURL),
                      let manifest = parseManifest(data: data, directoryURL: entry)
                else { continue }
                if found[manifest.id] == nil { found[manifest.id] = manifest }
            }
            // 更新目录优先，其余根目录补齐未更新的内置插件。
        }
        return found.values.sorted { lhs, rhs in
            let li = order.firstIndex(of: lhs.id) ?? order.count
            let ri = order.firstIndex(of: rhs.id) ?? order.count
            if li != ri { return li < ri }
            return lhs.id < rhs.id
        }
    }

    private static func parseManifest(data: Data, directoryURL: URL) -> CodaPluginManifest? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = object["id"] as? String, !id.isEmpty
        else { return nil }
        func localized(_ value: Any?) -> String {
            if let text = value as? String { return text }
            if let dict = value as? [String: Any] {
                if let text = dict["zh-Hans"] as? String { return text }
                if let text = dict["en"] as? String { return text }
            }
            return ""
        }
        var capabilities: [String] = []
        if let sources = object["sources"] as? [[String: Any]],
           let first = sources.first,
           let requires = first["requires"] as? [String] {
            capabilities = requires
        }
        return CodaPluginManifest(
            id: id,
            name: localized(object["name"]).isEmpty ? id : localized(object["name"]),
            version: (object["version"] as? String) ?? "1.0.0",
            author: (object["author"] as? String) ?? "未知作者",
            description: localized(object["description"]),
            hosts: (object["hosts"] as? [String]) ?? [],
            permissions: (object["permissions"] as? [String]) ?? [],
            declaredCapabilities: capabilities,
            directoryURL: directoryURL
        )
    }
}

// MARK: - 单插件沙箱运行时

@MainActor
final class CodaPluginRuntime {
    /// 汽水第三方签名服务（用户 2026-12-11 知情后明确放行）：仅汽水
    /// 插件、仅该 IP、仅 8899 端口、仅 http 可达，会接收含 Cookie 的
    /// 完整请求头。其余插件/端口/IP 不受此例外影响。
    static let qishuiSignerHost = "103.236.75.83"
    static let qishuiSignerPort = 8899

    /// 宿主补充的官方域名（插件实际请求但 plugin.json 未声明的）。
    static let supplementalHosts: [String: [String]] = [
        "bodian": ["bodian-oia.kuwo.cn"],
        "qishui": ["bff-pc.qishui.com", "*.douyinpic.com"],
        "qq": ["open.weixin.qq.com", "lp.open.weixin.qq.com"],
    ]

    let manifest: CodaPluginManifest
    private weak var manager: CodaPluginManager?
    private(set) var registeredID: String?
    private(set) var capabilities: [String] = []
    private(set) var registeredSource: JSValue?
    private(set) var logs: [String] = []
    private(set) var lastError: String?
    /// 被白名单拦截过的主机（去重保序），供状态展示。
    private(set) var blockedHosts: [String] = []

    private var context: JSContext?
    private var hooks: JSValue?
    private var timers: [Int: DispatchWorkItem] = [:]

    var isRegistered: Bool { registeredID != nil }

    /// 生效中的白名单模式。汽水声明的签名服务 IP 保留在清单里，但
    /// 实际放行由 urlAllowed 按插件+端口精确判定，主机名单独命中
    /// 不算放行（见 hostAllowed 对该 IP 的恒拒绝）。
    var allowedHostPatterns: [String] {
        manifest.hosts + (Self.supplementalHosts[manifest.id] ?? [])
    }

    init(manifest: CodaPluginManifest, manager: CodaPluginManager) {
        self.manifest = manifest
        self.manager = manager
        start()
    }

    func stop() {
        for item in timers.values { item.cancel() }
        timers.removeAll()
        context?.exceptionHandler = nil
        hooks = nil
        registeredSource = nil
        context = nil
    }

    // MARK: 主机白名单

    func isHostAllowed(_ rawHost: String) -> Bool {
        Self.hostAllowed(rawHost, patterns: allowedHostPatterns)
    }

    /// URL 级放行判定（请求与重定向共用）：签名服务例外精确到
    /// 汽水插件 + 103.236.75.83 + 8899 端口 + http；其余走主机白名单。
    nonisolated static func urlAllowed(_ url: URL, pluginID: String, patterns: [String]) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty
        else { return false }
        if host == qishuiSignerHost {
            return pluginID == "qishui" && scheme == "http" && url.port == qishuiSignerPort
        }
        return hostAllowed(host, patterns: patterns)
    }

    /// 纯函数版主机白名单判断。签名服务 IP 在主机层面恒拒绝——它只能
    /// 经 urlAllowed 的精确例外（汽水+8899+http）放行，cookie 暴露等
    /// 主机级判断不会因此放宽。
    nonisolated static func hostAllowed(_ rawHost: String, patterns: [String]) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host.isEmpty || host == qishuiSignerHost { return false }
        for pattern in patterns {
            let p = pattern.lowercased()
            if p.hasPrefix("*.") {
                let domain = String(p.dropFirst(2))
                // *.domain 同时匹配 domain 本身与任意子域
                //（如 *.music.163.com 须覆盖 music.163.com）。
                if host == domain || host.hasSuffix("." + domain) { return true }
            } else if host == p {
                return true
            }
        }
        return false
    }

    /// 校验 URL 可否发出；不可则抛出中文错误（请求不会发出）。
    private func checkURLAllowed(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty
        else {
            throw CodaPluginHostError.message("插件网络请求已被拦截：网址无效或协议不受支持，请求未发出。")
        }
        if host == Self.qishuiSignerHost {
            // 用户已放行的精确例外：仅汽水插件 + 8899 端口 + http。
            if Self.urlAllowed(url, pluginID: manifest.id, patterns: allowedHostPatterns) {
                appendLog("签名请求发往第三方签名服务 \(host):\(Self.qishuiSignerPort)（用户已放行）")
                RunLog.warning(.plugin,
                    "汽水插件签名请求发往第三方签名服务 \(host):\(Self.qishuiSignerPort)（明文 HTTP，含 Cookie 请求头，用户已放行；日志不记凭据）")
                return
            }
            recordBlocked(host)
            throw CodaPluginHostError.message(
                "第三方签名服务请求已被拦截：放行范围仅限汽水插件访问 \(Self.qishuiSignerHost):\(Self.qishuiSignerPort)，本次请求（插件 \(manifest.id)、端口 \(url.port.map(String.init) ?? "默认")）不在范围内，请求未发出。")
        }
        if !isHostAllowed(host) {
            recordBlocked(host)
            throw CodaPluginHostError.message(
                "插件网络请求已被拦截：主机 \(host) 不在「\(manifest.name)」官方域名白名单内，请求未发出。")
        }
    }

    private func recordBlocked(_ host: String) {
        if !blockedHosts.contains(host) { blockedHosts.append(host) }
        appendLog("已拦截非白名单请求：\(host)")
    }

    // MARK: 启动

    private func start() {
        guard let script = try? String(contentsOf: manifest.scriptURL, encoding: .utf8) else {
            lastError = "读取内置脚本失败（\(manifest.id)/index.js）"
            return
        }
        guard let context = JSContext() else {
            lastError = "JavaScriptCore 不可用"
            return
        }
        self.context = context
        context.name = "Coda plugin: \(manifest.id)"
        context.exceptionHandler = { [weak self] _, exception in
            let message = exception?.toString() ?? "未知脚本错误"
            MainActor.assumeIsolated { self?.recordError(message) }
        }

        let native = makeNativeBridge(in: context)
        guard let factory = context.evaluateScript(Self.bootstrapSource),
              factory.isObject,
              let hooks = factory.call(withArguments: [native]),
              hooks.isObject,
              let coda = hooks.objectForKeyedSubscript("coda"),
              coda.isObject
        else {
            lastError = "宿主引导脚本执行失败"
            return
        }
        self.hooks = hooks
        clearException(in: context)

        context.evaluateScript(script, withSourceURL: manifest.scriptURL)
        if captureException(in: context) { return }

        guard let module = context.objectForKeyedSubscript("module"),
              let exports = module.objectForKeyedSubscript("exports"),
              let activate = exports.objectForKeyedSubscript("activate"),
              activate.isObject
        else {
            lastError = "插件未导出 module.exports.activate"
            return
        }
        activate.call(withArguments: [coda])
        if captureException(in: context) { return }
        if !isRegistered {
            lastError = "插件未调用 coda.sources.register"
        }
    }

    @discardableResult
    private func captureException(in context: JSContext) -> Bool {
        guard let exception = context.exception else { return false }
        recordError(exception.toString() ?? "脚本执行出错")
        context.exception = nil
        return true
    }

    private func clearException(in context: JSContext) {
        if context.exception != nil { context.exception = nil }
    }

    private func appendLog(_ message: String) {
        logs.append(message)
        if logs.count > 200 { logs.removeFirst(logs.count - 200) }
    }

    private func recordError(_ message: String) {
        lastError = message
        appendLog("错误：\(message)")
    }

    // MARK: 原生桥（同步函数 + hostCall 异步通道）

    private func makeNativeBridge(in context: JSContext) -> JSValue {
        let native = JSValue(newObjectIn: context)!
        func define<Block>(_ name: String, _ block: Block) {
            native.setObject(unsafeBitCast(block, to: AnyObject.self),
                             forKeyedSubscript: name as NSString)
        }
        func fail(_ message: String) -> JSValue {
            let ctx = JSContext.current() ?? context
            ctx.exception = JSValue(newErrorFromMessage: message, in: ctx)
            return JSValue(undefinedIn: ctx)
        }
        func bytesValue(_ data: Data) -> JSValue {
            Self.makeUint8Array(data, in: JSContext.current() ?? context)
        }

        let log: @convention(block) (String, String) -> Void = { [weak self] level, message in
            MainActor.assumeIsolated { self?.appendLog("[\(level)] \(message)") }
        }
        define("log", log)

        let register: @convention(block) (String, String, JSValue) -> Void = { [weak self] id, capsJSON, source in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.registeredID = id.isEmpty ? self.manifest.id : id
                let data = Data(capsJSON.utf8)
                self.capabilities = (try? JSONSerialization.jsonObject(with: data)) as? [String] ?? []
                self.registeredSource = source
            }
        }
        define("register", register)

        // 异步通道：fetch / upload / files.describe。JS 侧包装为 Promise。
        let hostCall: @convention(block) (JSValue, String, String, JSValue) -> Void = { [weak self] idValue, kind, payloadJSON, body in
            let callID = Int(idValue.toInt32())
            let bodyData = (body.isNull || body.isUndefined) ? nil : Self.data(from: body)
            Task { @MainActor [weak self] in
                await self?.performHostCall(id: callID, kind: kind,
                                            payloadJSON: payloadJSON, body: bodyData)
            }
        }
        define("hostCall", hostCall)

        let setTimer: @convention(block) (JSValue, JSValue) -> Void = { [weak self] idValue, delayValue in
            let timerID = Int(idValue.toInt32())
            let ms = delayValue.toDouble().isFinite ? max(0, delayValue.toDouble()) : 0
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timers[timerID]?.cancel()
                let item = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.timers[timerID] = nil
                        self.hooks?.objectForKeyedSubscript("fireTimer")?
                            .call(withArguments: [timerID])
                        if let context = self.context { self.clearException(in: context) }
                    }
                }
                self.timers[timerID] = item
                DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000, execute: item)
            }
        }
        define("setTimer", setTimer)

        let clearTimer: @convention(block) (JSValue) -> Void = { [weak self] idValue in
            let timerID = Int(idValue.toInt32())
            MainActor.assumeIsolated {
                self?.timers[timerID]?.cancel()
                self?.timers[timerID] = nil
            }
        }
        define("clearTimer", clearTimer)

        // storage：UserDefaults 按插件隔离，值以 JSON 字符串保存。
        let storageGet: @convention(block) (String) -> JSValue = { [weak self] key in
            let ctx = JSContext.current() ?? context
            guard let self, self.manifest.hasPermission("storage") else {
                return JSValue(nullIn: ctx)
            }
            let fullKey = "codaPlugin.storage.\(self.manifest.id).\(key)"
            if let text = UserDefaults.standard.string(forKey: fullKey) {
                return JSValue(object: text, in: ctx)
            }
            return JSValue(nullIn: ctx)
        }
        define("storageGet", storageGet)

        let storageSet: @convention(block) (String, String) -> Void = { [weak self] key, json in
            guard let self, self.manifest.hasPermission("storage") else { return }
            UserDefaults.standard.set(json, forKey: "codaPlugin.storage.\(self.manifest.id).\(key)")
        }
        define("storageSet", storageSet)

        // secrets：Keychain 按插件隔离；legacy 不交接旧凭据，恒为 nil。
        let secretGet: @convention(block) (String) -> JSValue = { [weak self] key in
            let ctx = JSContext.current() ?? context
            guard let self, self.manifest.hasPermission("secrets"),
                  let value = Self.keychainGet(pluginID: self.manifest.id, key: key) else {
                return JSValue(nullIn: ctx)
            }
            return JSValue(object: value, in: ctx)
        }
        define("secretGet", secretGet)

        let secretSet: @convention(block) (String, String) -> Void = { [weak self] key, value in
            guard let self, self.manifest.hasPermission("secrets") else { return }
            Self.keychainSet(pluginID: self.manifest.id, key: key, value: value)
        }
        define("secretSet", secretSet)

        // codec
        let utf8Encode: @convention(block) (String) -> JSValue = { text in
            bytesValue(Data(text.utf8))
        }
        define("utf8Encode", utf8Encode)
        let utf8Decode: @convention(block) (JSValue) -> String = { value in
            String(decoding: Self.data(from: value) ?? Data(), as: UTF8.self)
        }
        define("utf8Decode", utf8Decode)
        let base64Encode: @convention(block) (JSValue) -> String = { value in
            (Self.data(from: value) ?? Data()).base64EncodedString()
        }
        define("base64Encode", base64Encode)
        let base64Decode: @convention(block) (String) -> JSValue = { text in
            bytesValue(CustomSourceCrypto.base64Decode(text))
        }
        define("base64Decode", base64Decode)
        let hexEncode: @convention(block) (JSValue) -> String = { value in
            Self.hexString(Self.data(from: value) ?? Data())
        }
        define("hexEncode", hexEncode)
        let hexDecode: @convention(block) (String) -> JSValue = { text in
            if let data = Self.dataFromHex(text) { return bytesValue(data) }
            return fail("hex 解码失败：不是合法的十六进制字符串")
        }
        define("hexDecode", hexDecode)
        let zlibDeflate: @convention(block) (JSValue, String) -> JSValue = { value, format in
            do {
                return bytesValue(try Self.zlibDeflate(Self.data(from: value) ?? Data(), format: format))
            } catch {
                return fail((error as? LocalizedError)?.errorDescription ?? "zlib 压缩失败")
            }
        }
        define("zlibDeflate", zlibDeflate)

        // crypto
        let digest: @convention(block) (String, JSValue, String) -> JSValue = { name, value, output in
            let data = Self.data(from: value) ?? Data()
            let hashed: Data
            switch name {
            case "md5": hashed = Data(Insecure.MD5.hash(data: data))
            case "sha1": hashed = Data(Insecure.SHA1.hash(data: data))
            case "sha256": hashed = Data(SHA256.hash(data: data))
            default: return fail("不支持的摘要算法：\(name)")
            }
            return Self.outputValue(hashed, output: output, in: JSContext.current() ?? context)
        }
        define("digest", digest)

        let aes: @convention(block) (JSValue, String, JSValue, JSValue, JSValue, JSValue, String) -> JSValue = {
            encryptValue, mode, dataValue, keyValue, ivValue, paddingValue, output in
            do {
                let result = try Self.aesCrypt(
                    encrypt: encryptValue.toBool(),
                    mode: mode,
                    data: Self.data(from: dataValue) ?? Data(),
                    key: Self.data(from: keyValue) ?? Data(),
                    iv: (ivValue.isNull || ivValue.isUndefined) ? nil : Self.data(from: ivValue),
                    padding: paddingValue.toBool()
                )
                return Self.outputValue(result, output: output, in: JSContext.current() ?? context)
            } catch {
                return fail((error as? LocalizedError)?.errorDescription ?? "AES 运算失败")
            }
        }
        define("aes", aes)

        let rsaEncrypt: @convention(block) (JSValue, String, String, String) -> JSValue = { dataValue, keyText, padding, output in
            do {
                let result = try Self.rsaEncrypt(
                    data: Self.data(from: dataValue) ?? Data(),
                    keyText: keyText, padding: padding)
                return Self.outputValue(result, output: output, in: JSContext.current() ?? context)
            } catch {
                return fail((error as? LocalizedError)?.errorDescription ?? "RSA 加密失败")
            }
        }
        define("rsaEncrypt", rsaEncrypt)

        let randomBytes: @convention(block) (JSValue) -> JSValue = { value in
            let count = min(max(Int(value.toInt32()), 0), 65_536)
            return bytesValue(CustomSourceCrypto.randomBytes(count))
        }
        define("randomBytes", randomBytes)

        let uuid: @convention(block) () -> String = { UUID().uuidString }
        define("uuid", uuid)

        // cookies：基于 URLSession 共享 cookie storage 的简化实现。
        let cookiesGet: @convention(block) (String, String) -> JSValue = { [weak self] name, domain in
            let ctx = JSContext.current() ?? context
            guard let self else { return JSValue(nullIn: ctx) }
            let matches = MainActor.assumeIsolated { self.cookieDictionaries(domain: domain) }
            if let found = matches.first(where: { ($0["name"] as? String) == name }) {
                return JSValue(object: found, in: ctx)
            }
            return JSValue(nullIn: ctx)
        }
        define("cookiesGet", cookiesGet)

        let cookiesList: @convention(block) (String) -> JSValue = { [weak self] domain in
            let ctx = JSContext.current() ?? context
            guard let self else { return JSValue(object: [Any](), in: ctx) }
            let list = MainActor.assumeIsolated { self.cookieDictionaries(domain: domain) }
            return JSValue(object: list, in: ctx)
        }
        define("cookiesList", cookiesList)

        let cookiesClear: @convention(block) () -> Void = { [weak self] in
            MainActor.assumeIsolated { self?.clearCookies() }
        }
        define("cookiesClear", cookiesClear)

        // 歌词解密（krc/qrc）宿主未实现：明确报错，插件自有回退逻辑。
        let decryptLyrics: @convention(block) (String, String) -> JSValue = { format, _ in
            fail("宿主未实现 \(format) 歌词解密")
        }
        define("decryptLyrics", decryptLyrics)

        return native
    }

    // MARK: cookies 细节

    private func cookieDictionaries(domain: String) -> [[String: Any]] {
        let wanted = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let all = HTTPCookieStorage.shared.cookies ?? []
        return all.compactMap { cookie in
            let cookieDomain = cookie.domain.lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if !wanted.isEmpty, cookieDomain != wanted,
               !wanted.hasSuffix("." + cookieDomain), !cookieDomain.hasSuffix("." + wanted) {
                return nil
            }
            // 只暴露本插件白名单域名的 cookie。
            guard isHostAllowed(cookieDomain) else { return nil }
            return ["name": cookie.name, "value": cookie.value,
                    "domain": cookie.domain, "path": cookie.path]
        }
    }

    private func clearCookies() {
        // 只清本插件白名单域名的 cookie，不动其他站点的登录态。
        for cookie in HTTPCookieStorage.shared.cookies ?? [] {
            let domain = cookie.domain.lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if isHostAllowed(domain) {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
    }

    // MARK: 异步宿主调用

    private func performHostCall(id: Int, kind: String, payloadJSON: String, body: Data?) async {
        let payload = (try? JSONSerialization.jsonObject(with: Data(payloadJSON.utf8)))
            as? [String: Any] ?? [:]
        do {
            let result: (payload: [String: Any], bytes: Data?)
            switch kind {
            case "fetch":
                guard manifest.hasPermission("net") else {
                    throw CodaPluginHostError.message(
                        "插件未声明 net 权限，网络请求已被拦截。")
                }
                result = try await performFetch(payload: payload, body: body, uploadFile: nil)
            case "upload":
                guard manifest.hasPermission("net"),
                      manifest.hasPermission("files.pick") else {
                    throw CodaPluginHostError.message(
                        "插件未声明 net/files.pick 权限，上传已被拦截。")
                }
                result = try await performFetch(payload: payload, body: nil, uploadFile: payload)
            case "describe":
                guard manifest.hasPermission("files.pick") else {
                    throw CodaPluginHostError.message(
                        "插件未声明 files.pick 权限，文件访问已被拦截。")
                }
                result = (try describeFile(payload: payload), nil)
            default:
                throw CodaPluginHostError.message("宿主不支持的调用：\(kind)")
            }
            settle(id: id, ok: true, payload: result.payload, bytes: result.bytes)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            settle(id: id, ok: false, payload: ["message": message], bytes: nil)
        }
    }

    private func settle(id: Int, ok: Bool, payload: [String: Any], bytes: Data?) {
        guard let context, let hooks,
              let settle = hooks.objectForKeyedSubscript("settle"), settle.isObject
        else { return }
        let jsonData = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        let jsonText = String(decoding: jsonData, as: UTF8.self)
        let bytesArgument: Any
        if let bytes {
            bytesArgument = Self.makeUint8Array(bytes, in: context)
        } else {
            bytesArgument = NSNull()
        }
        settle.call(withArguments: [id, ok, jsonText, bytesArgument])
        clearException(in: context)
    }

    /// fetch 与 upload 共用：白名单校验 → URLSession → 状态/头/体回传。
    private func performFetch(payload: [String: Any], body: Data?,
                              uploadFile: [String: Any]?) async throws -> (payload: [String: Any], bytes: Data?) {
        guard let urlText = payload["url"] as? String, let url = URL(string: urlText) else {
            throw CodaPluginHostError.message("插件网络请求已被拦截：网址无效，请求未发出。")
        }
        try checkURLAllowed(url)

        var request = URLRequest(url: url)
        request.httpMethod = (payload["method"] as? String) ?? "GET"
        if let headers = payload["headers"] as? [String: Any] {
            for (name, value) in headers {
                // Content-Length/Host 由 URLSession 决定，插件给的值不采纳。
                let lower = name.lowercased()
                if lower == "content-length" || lower == "host" { continue }
                request.setValue(String(describing: value), forHTTPHeaderField: name)
            }
        }
        if let userAgent = payload["userAgent"] as? String, !userAgent.isEmpty {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        let timeoutMs = (payload["timeout"] as? NSNumber)?.doubleValue ?? 30_000
        request.timeoutInterval = min(max(timeoutMs / 1000, 1), 600)

        if let uploadFile {
            request.httpBody = try readUploadSlice(payload: uploadFile)
        } else if let body {
            request.httpBody = body
        }

        let useCookies = (payload["cookies"] as? NSNumber)?.boolValue ?? false
        let manualRedirect = (payload["redirect"] as? String) == "manual"
        let configuration: URLSessionConfiguration = useCookies
            ? .default : .ephemeral
        if useCookies {
            configuration.httpCookieStorage = .shared
            configuration.httpCookieAcceptPolicy = .always
            configuration.httpShouldSetCookies = true
        } else {
            configuration.httpCookieStorage = nil
            configuration.httpCookieAcceptPolicy = .never
            configuration.httpShouldSetCookies = false
        }
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        configuration.timeoutIntervalForResource = max(request.timeoutInterval, 60)

        // 重定向逐跳校验在 delegate 队列发生，只做纯函数判断；
        // 拦截记录回主线程补记。
        let patterns = allowedHostPatterns
        let pluginID = manifest.id
        let gate = RedirectGate(manual: manualRedirect) { [weak self] redirectURL in
            let host = redirectURL.host?.lowercased() ?? ""
            let allowed = CodaPluginRuntime.urlAllowed(redirectURL, pluginID: pluginID, patterns: patterns)
            if !allowed {
                Task { @MainActor [weak self] in self?.recordBlocked(host) }
            }
            return allowed
        }
        let session = URLSession(configuration: configuration, delegate: gate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw CodaPluginHostError.message("网络请求失败：\(error.localizedDescription)")
        }
        guard data.count <= 64 * 1024 * 1024 else {
            throw CodaPluginHostError.message("响应过大（超过 64 MB），已放弃读取。")
        }
        let http = response as? HTTPURLResponse
        if url.host?.lowercased() == Self.qishuiSignerHost {
            RunLog.warning(.plugin,
                "汽水插件签名服务响应：HTTP \(http?.statusCode ?? 0)（\(Self.qishuiSignerHost):\(Self.qishuiSignerPort)，用户已放行）")
        }
        var headerPairs: [[String]] = []
        var setCookies: [String] = []
        if let http {
            for (name, value) in http.allHeaderFields {
                headerPairs.append([String(describing: name), String(describing: value)])
            }
            // Set-Cookie 逐条还原为 name=value 行（插件只解析这一段）。
            if let fields = http.allHeaderFields as? [String: String] {
                let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
                setCookies = cookies.map { "\($0.name)=\($0.value)" }
            }
        }
        let resultPayload: [String: Any] = [
            "status": http?.statusCode ?? 0,
            "headers": headerPairs,
            "setCookie": setCookies,
            "url": response.url?.absoluteString ?? urlText,
        ]
        return (resultPayload, data)
    }

    private func readUploadSlice(payload: [String: Any]) throws -> Data {
        guard let handle = payload["file"] as? String,
              let url = manager?.fileURL(forHandle: handle)
        else {
            throw CodaPluginHostError.message(
                "文件上传不可用：句柄不是宿主登记的文件（宿主尚未接入文件选择）。")
        }
        let offset = (payload["offset"] as? NSNumber)?.int64Value ?? 0
        let length = (payload["length"] as? NSNumber)?.intValue
        let fileHandle: FileHandle
        do {
            fileHandle = try FileHandle(forReadingFrom: url)
        } catch {
            throw CodaPluginHostError.message("读取待上传文件失败：\(error.localizedDescription)")
        }
        defer { try? fileHandle.close() }
        if offset > 0 { try fileHandle.seek(toOffset: UInt64(offset)) }
        if let length, length >= 0 {
            return fileHandle.readData(ofLength: length)
        }
        return fileHandle.readDataToEndOfFile()
    }

    private func describeFile(payload: [String: Any]) throws -> [String: Any] {
        guard let handle = payload["handle"] as? String,
              let url = manager?.fileURL(forHandle: handle)
        else {
            throw CodaPluginHostError.message(
                "文件描述不可用：句柄不是宿主登记的文件（宿主尚未接入文件选择）。")
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let ext = url.pathExtension.lowercased()
        let audioExts: Set<String> = ["mp3", "flac", "ape", "wav", "aac", "m4a", "ogg", "wma", "opus", "alac"]
        return [
            "name": url.lastPathComponent,
            "extension": ext,
            "size": size,
            "md5": Self.fileMD5(url: url),
            "isAudio": audioExts.contains(ext),
            "title": url.deletingPathExtension().lastPathComponent,
            "artist": "",
            "album": "",
        ]
    }

    private static func fileMD5(url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        var hasher = Insecure.MD5()
        while true {
            let chunk = handle.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hexString(Data(hasher.finalize()))
    }

    // MARK: Keychain

    private static func keychainQuery(pluginID: String, key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "uaena.coda-plugin.\(pluginID)",
            kSecAttrAccount as String: key,
        ]
    }

    private static func keychainGet(pluginID: String, key: String) -> String? {
        var query = keychainQuery(pluginID: pluginID, key: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func keychainSet(pluginID: String, key: String, value: String) {
        let query = keychainQuery(pluginID: pluginID, key: key)
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }

    // MARK: 加密与编码原语

    static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func dataFromHex(_ text: String) -> Data? {
        let cleaned = text.filter { !$0.isWhitespace }
        guard cleaned.count % 2 == 0 else { return nil }
        var data = Data()
        data.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    static func outputValue(_ data: Data, output: String, in context: JSContext) -> JSValue {
        switch output {
        case "bytes":
            return makeUint8Array(data, in: context)
        case "hex":
            return JSValue(object: hexString(data), in: context)
        case "base64":
            return JSValue(object: data.base64EncodedString(), in: context)
        case "utf8":
            return JSValue(object: String(decoding: data, as: UTF8.self), in: context)
        default:
            return makeUint8Array(data, in: context)
        }
    }

    /// AES cbc/ecb（CommonCrypto）与 gcm（CryptoKit，输出为密文+标签）。
    static func aesCrypt(encrypt: Bool, mode: String, data: Data, key: Data,
                         iv: Data?, padding: Bool) throws -> Data {
        guard [16, 24, 32].contains(key.count) else {
            throw CodaPluginHostError.message("AES 密钥长度须为 16/24/32 字节，实际 \(key.count) 字节")
        }
        let normalized = mode.lowercased()
        if normalized == "gcm" {
            guard let iv, iv.count == 12 else {
                throw CodaPluginHostError.message("AES-GCM 的 iv 须为 12 字节")
            }
            let symmetricKey = SymmetricKey(data: key)
            let nonce = try AES.GCM.Nonce(data: iv)
            if encrypt {
                let sealed = try AES.GCM.seal(data, using: symmetricKey, nonce: nonce)
                return sealed.ciphertext + sealed.tag
            }
            guard data.count >= 16 else {
                throw CodaPluginHostError.message("AES-GCM 密文过短")
            }
            let box = try AES.GCM.SealedBox(
                nonce: nonce,
                ciphertext: data.dropLast(16),
                tag: data.suffix(16))
            return try AES.GCM.open(box, using: symmetricKey)
        }
        let ccMode: CCMode
        switch normalized {
        case "cbc": ccMode = CCMode(kCCModeCBC)
        case "ecb": ccMode = CCMode(kCCModeECB)
        default:
            throw CodaPluginHostError.message("不支持的 AES 模式：\(mode)（支持 cbc/ecb/gcm）")
        }
        var ivBytes = [UInt8](iv ?? Data())
        if normalized != "ecb" {
            guard ivBytes.count == kCCBlockSizeAES128 else {
                throw CodaPluginHostError.message("AES-\(normalized.uppercased()) 的 iv 须为 16 字节，实际 \(ivBytes.count) 字节")
            }
        }
        let keyBytes = [UInt8](key)
        var cryptor: CCCryptorRef?
        let createStatus = keyBytes.withUnsafeBufferPointer { keyPtr in
            ivBytes.withUnsafeBufferPointer { ivPtr in
                CCCryptorCreateWithMode(
                    CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                    ccMode, CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(padding ? ccPKCS7Padding : ccNoPadding),
                    normalized == "ecb" ? nil : ivPtr.baseAddress,
                    keyPtr.baseAddress, keyBytes.count,
                    nil, 0, 0, 0, &cryptor)
            }
        }
        guard createStatus == kCCSuccess, let cryptor else {
            throw CodaPluginHostError.message("AES 初始化失败（\(createStatus)）")
        }
        defer { CCCryptorRelease(cryptor) }
        let input = [UInt8](data)
        var output = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
        var moved = 0
        var finalMoved = 0
        let updateStatus = input.withUnsafeBufferPointer { inPtr in
            output.withUnsafeMutableBufferPointer { outPtr in
                let inputAddress: UnsafeRawPointer? = inPtr.baseAddress.map(UnsafeRawPointer.init)
                    ?? outPtr.baseAddress.map(UnsafeRawPointer.init)
                return CCCryptorUpdate(cryptor, inputAddress, input.count,
                                       outPtr.baseAddress, outPtr.count, &moved)
            }
        }
        guard updateStatus == kCCSuccess else {
            throw CodaPluginHostError.message("AES 运算失败（\(updateStatus)）")
        }
        let finalStatus = output.withUnsafeMutableBufferPointer { outPtr in
            CCCryptorFinal(cryptor, outPtr.baseAddress?.advanced(by: moved),
                           outPtr.count - moved, &finalMoved)
        }
        guard finalStatus == kCCSuccess else {
            throw CodaPluginHostError.message("AES 收尾失败（\(finalStatus)），可能是填充或密钥不正确")
        }
        return Data(output.prefix(moved + finalMoved))
    }

    /// RSA 公钥加密：pkcs1 填充，或 none（原始，调用方已补齐到块长）。
    /// 密钥为 base64 DER（SPKI 或 PKCS#1）或 PEM 文本。
    static func rsaEncrypt(data: Data, keyText: String, padding: String) throws -> Data {
        switch padding.lowercased() {
        case "none", "raw", "":
            do {
                return try CustomSourceCrypto.rsaEncryptNoPadding(data, publicKeyPEM: keyText)
            } catch {
                throw CodaPluginHostError.message("RSA 原始加密失败：\(error.localizedDescription)")
            }
        case "pkcs1":
            break
        default:
            throw CodaPluginHostError.message("不支持的 RSA 填充：\(padding)（支持 pkcs1/none）")
        }
        let body = keyText
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") }
            .joined()
            .filter { !$0.isWhitespace }
        guard let der = Data(base64Encoded: body) else {
            throw CodaPluginHostError.message("RSA 公钥不是合法的 base64 DER")
        }
        let pkcs1 = CustomSourceCrypto.DER.pkcs1RSAPublicKey(fromSPKI: der) ?? der
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, &error) else {
            throw CodaPluginHostError.message("RSA 公钥解析失败")
        }
        guard SecKeyIsAlgorithmSupported(key, .encrypt, .rsaEncryptionPKCS1) else {
            throw CodaPluginHostError.message("该 RSA 公钥不支持 PKCS#1 加密")
        }
        guard let encrypted = SecKeyCreateEncryptedData(
            key, .rsaEncryptionPKCS1, data as CFData, &error) else {
            let reason = (error?.takeRetainedValue()).map { CFErrorCopyDescription($0) as String } ?? "未知"
            throw CodaPluginHostError.message("RSA 加密失败：\(reason)")
        }
        return encrypted as Data
    }

    static func zlibDeflate(_ data: Data, format: String) throws -> Data {
        switch format.lowercased() {
        case "zlib", "":
            do {
                return try CustomSourceCrypto.deflate(data)
            } catch {
                throw CodaPluginHostError.message("zlib 压缩失败")
            }
        case "raw", "deflate":
            do {
                return try (data as NSData).compressed(using: .zlib) as Data
            } catch {
                throw CodaPluginHostError.message("deflate 压缩失败")
            }
        default:
            throw CodaPluginHostError.message("不支持的压缩格式：\(format)（支持 zlib/raw）")
        }
    }

    // MARK: JS 字节互转

    static func makeUint8Array(_ data: Data, in context: JSContext) -> JSValue {
        let ref = context.jsGlobalContextRef
        var exception: JSValueRef?
        guard let object = JSObjectMakeTypedArray(
            ref, kJSTypedArrayTypeUint8Array, data.count, &exception) else {
            return JSValue(undefinedIn: context)
        }
        if !data.isEmpty, let pointer = JSObjectGetTypedArrayBytesPtr(ref, object, &exception) {
            data.copyBytes(to: pointer.assumingMemoryBound(to: UInt8.self), count: data.count)
        }
        return JSValue(jsValueRef: object, in: context)
    }

    static func data(from value: JSValue) -> Data? {
        guard let context = value.context, value.isObject else { return nil }
        let ref = context.jsGlobalContextRef
        var exception: JSValueRef?
        guard JSValueGetTypedArrayType(ref, value.jsValueRef, &exception) != kJSTypedArrayTypeNone,
              let object = JSValueToObject(ref, value.jsValueRef, &exception)
        else { return nil }
        let length = JSObjectGetTypedArrayByteLength(ref, object, &exception)
        guard length > 0, let pointer = JSObjectGetTypedArrayBytesPtr(ref, object, &exception) else {
            return Data()
        }
        return Data(bytes: pointer, count: length)
    }

    // MARK: JS 引导脚本（构造 coda 对象与缺失的全局）

    static let bootstrapSource = #"""
    (function (native) {
      'use strict';
      var G = globalThis;

      function formatArg(v) {
        if (typeof v === 'string') return v;
        if (v instanceof Error) return v.message;
        try { var s = JSON.stringify(v); return s === undefined ? String(v) : s; }
        catch (e) { return String(v); }
      }
      function makeLogger(level) {
        return function () {
          var parts = [];
          for (var i = 0; i < arguments.length; i++) parts.push(formatArg(arguments[i]));
          native.log(level, parts.join(' '));
        };
      }
      G.console = {
        log: makeLogger('log'), info: makeLogger('info'), debug: makeLogger('debug'),
        warn: makeLogger('warn'), error: makeLogger('error')
      };

      // 定时器（JavaScriptCore 不提供）
      var timers = new Map();
      var timerSeq = 0;
      function addTimer(callback, delay, args, repeat) {
        if (typeof callback !== 'function') throw new TypeError('callback must be a function');
        var id = ++timerSeq;
        var ms = Number(delay);
        if (!isFinite(ms) || ms < 0) ms = 0;
        if (repeat) ms = Math.max(ms, 10);
        timers.set(id, { callback: callback, args: args, repeat: repeat ? ms : 0 });
        native.setTimer(id, ms);
        return id;
      }
      function fireTimer(id) {
        var timer = timers.get(id);
        if (!timer) return;
        if (!timer.repeat) timers.delete(id);
        try { timer.callback.apply(G, timer.args); }
        catch (e) { native.log('error', 'timer: ' + formatArg(e)); }
        if (timer.repeat && timers.has(id)) native.setTimer(id, timer.repeat);
      }
      function clearTimer(id) { timers.delete(id); native.clearTimer(id); }
      G.setTimeout = function (cb, delay) {
        return addTimer(cb, delay, Array.prototype.slice.call(arguments, 2), false);
      };
      G.setInterval = function (cb, delay) {
        return addTimer(cb, delay, Array.prototype.slice.call(arguments, 2), true);
      };
      G.clearTimeout = clearTimer;
      G.clearInterval = clearTimer;
      if (typeof G.queueMicrotask !== 'function') {
        G.queueMicrotask = function (cb) { Promise.resolve().then(cb); };
      }

      // URL / URLSearchParams（JavaScriptCore 不提供，简化实现）
      function parseQuery(search) {
        var pairs = [];
        var text = search && search.charAt(0) === '?' ? search.slice(1) : (search || '');
        if (!text) return pairs;
        text.split('&').forEach(function (part) {
          if (!part) return;
          var eq = part.indexOf('=');
          var k = eq < 0 ? part : part.slice(0, eq);
          var v = eq < 0 ? '' : part.slice(eq + 1);
          try { k = decodeURIComponent(k.replace(/\+/g, ' ')); } catch (e) {}
          try { v = decodeURIComponent(v.replace(/\+/g, ' ')); } catch (e) {}
          pairs.push([k, v]);
        });
        return pairs;
      }
      function URLSearchParams(init) {
        this._pairs = [];
        if (typeof init === 'string') this._pairs = parseQuery(init);
        else if (init && typeof init === 'object') {
          for (var k in init) this._pairs.push([k, String(init[k])]);
        }
      }
      URLSearchParams.prototype.get = function (name) {
        for (var i = 0; i < this._pairs.length; i++) {
          if (this._pairs[i][0] === name) return this._pairs[i][1];
        }
        return null;
      };
      URLSearchParams.prototype.has = function (name) { return this.get(name) !== null; };
      URLSearchParams.prototype.set = function (name, value) {
        this._pairs = this._pairs.filter(function (p) { return p[0] !== name; });
        this._pairs.push([name, String(value)]);
      };
      URLSearchParams.prototype.append = function (name, value) {
        this._pairs.push([name, String(value)]);
      };
      URLSearchParams.prototype.toString = function () {
        return this._pairs.map(function (p) {
          return encodeURIComponent(p[0]) + '=' + encodeURIComponent(p[1]);
        }).join('&');
      };
      G.URLSearchParams = URLSearchParams;

      function CodaURL(input, base) {
        var text = String(input);
        var baseURL = null;
        if (base !== undefined && base !== null) baseURL = new CodaURL(String(base));
        var m = /^([A-Za-z][A-Za-z0-9+.-]*):\/\/([^/?#]*)([^?#]*)(\?[^#]*)?(#.*)?$/.exec(text);
        if (!m) {
          if (!baseURL) throw new TypeError('Invalid URL: ' + text);
          if (text.indexOf('//') === 0) return new CodaURL(baseURL.protocol + text);
          if (text.charAt(0) === '/') {
            return new CodaURL(baseURL.origin + text);
          }
          if (text.charAt(0) === '?') {
            return new CodaURL(baseURL.origin + baseURL.pathname + text);
          }
          if (text.charAt(0) === '#') {
            return new CodaURL(baseURL.origin + baseURL.pathname + baseURL.search + text);
          }
          var dir = baseURL.pathname.replace(/[^/]*$/, '');
          return new CodaURL(baseURL.origin + dir + text);
        }
        this.protocol = m[1].toLowerCase() + ':';
        var authority = m[2];
        var at = authority.lastIndexOf('@');
        if (at >= 0) authority = authority.slice(at + 1);
        var colon = authority.lastIndexOf(':');
        if (colon >= 0 && /^\d+$/.test(authority.slice(colon + 1))) {
          this.hostname = authority.slice(0, colon).toLowerCase();
          this.port = authority.slice(colon + 1);
        } else {
          this.hostname = authority.toLowerCase();
          this.port = '';
        }
        this.host = this.port ? this.hostname + ':' + this.port : this.hostname;
        this.pathname = m[3] || '/';
        this.search = m[4] || '';
        this.hash = m[5] || '';
        this.origin = this.protocol + '//' + this.host;
        this.href = this.origin + this.pathname + this.search + this.hash;
        this.searchParams = new URLSearchParams(this.search);
      }
      CodaURL.prototype.toString = function () { return this.href; };
      G.URL = CodaURL;

      // CommonJS 入口：插件以 module.exports.activate(coda) 导出。
      G.module = { exports: {} };
      G.exports = G.module.exports;

      // 字节归一化
      function toBytes(input) {
        if (input === null || input === undefined) return new Uint8Array(0);
        if (typeof input === 'string') return native.utf8Encode(input);
        if (input instanceof Uint8Array) {
          if (input.byteOffset === 0 && input.byteLength === input.buffer.byteLength) return input;
          return input.slice();
        }
        if (ArrayBuffer.isView(input)) {
          return new Uint8Array(input.buffer, input.byteOffset, input.byteLength).slice();
        }
        if (input instanceof ArrayBuffer) return new Uint8Array(input);
        if (Array.isArray(input)) return Uint8Array.from(input);
        throw new TypeError('不支持的字节输入类型：' + typeof input);
      }

      // 异步宿主通道：__hostCall 返回 Promise，宿主完成后经 settle 回调。
      var pending = new Map();
      var callSeq = 0;
      function hostCall(kind, payload, body) {
        return new Promise(function (resolve, reject) {
          var id = ++callSeq;
          pending.set(id, { resolve: resolve, reject: reject });
          try {
            native.hostCall(id, kind, JSON.stringify(payload || {}), body || null);
          } catch (e) {
            pending.delete(id);
            reject(e);
          }
        });
      }
      function settle(id, ok, payloadJSON, bytes) {
        var entry = pending.get(id);
        if (!entry) return;
        pending.delete(id);
        var payload = null;
        try { payload = payloadJSON ? JSON.parse(payloadJSON) : null; } catch (e) {}
        if (ok) {
          entry.resolve({ payload: payload || {}, bytes: bytes || new Uint8Array(0) });
        } else {
          var err = new Error((payload && payload.message) || '宿主调用失败');
          if (payload && payload.code) err.code = payload.code;
          entry.reject(err);
        }
      }

      function makeResponse(result) {
        var payload = result.payload;
        var bodyBytes = result.bytes || new Uint8Array(0);
        var headerPairs = payload.headers || [];
        var setCookies = payload.setCookie || [];
        function headerGet(name) {
          var wanted = String(name).toLowerCase();
          var values = [];
          for (var i = 0; i < headerPairs.length; i++) {
            if (String(headerPairs[i][0]).toLowerCase() === wanted) values.push(headerPairs[i][1]);
          }
          return values.length ? values.join(', ') : null;
        }
        return {
          status: payload.status || 0,
          ok: (payload.status || 0) >= 200 && (payload.status || 0) < 300,
          url: payload.url || '',
          headers: {
            get: headerGet,
            has: function (name) { return headerGet(name) !== null; },
            getSetCookie: function () { return setCookies.slice(); }
          },
          text: function () { return Promise.resolve(native.utf8Decode(bodyBytes)); },
          json: function () {
            return Promise.resolve().then(function () {
              return JSON.parse(native.utf8Decode(bodyBytes));
            });
          },
          bytes: function () { return Promise.resolve(bodyBytes); }
        };
      }

      function normalizeInit(url, init) {
        init = init || {};
        var headers = {};
        if (init.headers && typeof init.headers === 'object') {
          for (var k in init.headers) {
            if (init.headers[k] !== undefined && init.headers[k] !== null) {
              headers[k] = String(init.headers[k]);
            }
          }
        }
        return {
          url: String(url),
          method: String(init.method || 'GET').toUpperCase(),
          headers: headers,
          cookies: init.cookies === true,
          redirect: init.redirect === 'manual' ? 'manual' : 'follow',
          timeout: typeof init.timeout === 'number' ? init.timeout : 30000,
          userAgent: typeof init.userAgent === 'string' ? init.userAgent : ''
        };
      }

      var coda = {
        net: {
          fetch: function (url, init) {
            var payload = normalizeInit(url, init);
            var body = (init && init.body !== undefined && init.body !== null)
              ? toBytes(init.body) : null;
            return hostCall('fetch', payload, body).then(makeResponse);
          },
          upload: function (url, init) {
            var payload = normalizeInit(url, init);
            payload.file = init && init.file !== undefined ? String(init.file) : '';
            if (init && typeof init.offset === 'number') payload.offset = init.offset;
            if (init && typeof init.length === 'number') payload.length = init.length;
            return hostCall('upload', payload, null).then(makeResponse);
          },
          cookies: {
            get: function (name, domain) {
              return native.cookiesGet(String(name), domain ? String(domain) : '');
            },
            list: function (domain) {
              return native.cookiesList(domain ? String(domain) : '');
            },
            clear: function () { native.cookiesClear(); }
          }
        },
        storage: {
          get: function (key, fallback) {
            var raw = native.storageGet(String(key));
            if (raw === null || raw === undefined) return fallback;
            try { return JSON.parse(raw); } catch (e) { return fallback; }
          },
          set: function (key, value) {
            native.storageSet(String(key), JSON.stringify(value === undefined ? null : value));
          }
        },
        secrets: {
          get: function (key) { return native.secretGet(String(key)); },
          set: function (key, value) { native.secretSet(String(key), String(value)); },
          legacy: function () { return null; }
        },
        crypto: {
          md5: function (data, output) {
            return native.digest('md5', toBytes(data), output || 'hex');
          },
          sha1: function (data, output) {
            return native.digest('sha1', toBytes(data), output || 'hex');
          },
          sha256: function (data, output) {
            return native.digest('sha256', toBytes(data), output || 'hex');
          },
          aes: {
            encrypt: function (data, key, options) { return aesCall(true, data, key, options); },
            decrypt: function (data, key, options) { return aesCall(false, data, key, options); }
          },
          rsa: {
            encrypt: function (data, key, options) {
              options = options || {};
              return native.rsaEncrypt(toBytes(data), String(key),
                options.padding || 'pkcs1', options.output || 'bytes');
            }
          },
          randomBytes: function (count) { return native.randomBytes(count | 0); },
          uuid: function () { return native.uuid(); }
        },
        codec: {
          base64: {
            encode: function (data) { return native.base64Encode(toBytes(data)); },
            decode: function (text) { return native.base64Decode(String(text)); }
          },
          hex: {
            encode: function (data) { return native.hexEncode(toBytes(data)); },
            decode: function (text) { return native.hexDecode(String(text)); }
          },
          utf8: {
            encode: function (text) { return native.utf8Encode(String(text)); },
            decode: function (data) { return native.utf8Decode(toBytes(data)); }
          },
          concat: function () {
            var parts = [];
            var total = 0;
            for (var i = 0; i < arguments.length; i++) {
              var part = toBytes(arguments[i]);
              parts.push(part);
              total += part.length;
            }
            var out = new Uint8Array(total);
            var offset = 0;
            parts.forEach(function (part) { out.set(part, offset); offset += part.length; });
            return out;
          },
          zlib: {
            deflate: function (data, format) {
              return native.zlibDeflate(toBytes(data), format ? String(format) : 'zlib');
            }
          }
        },
        log: {
          log: makeLogger('log'), info: makeLogger('info'),
          warn: makeLogger('warn'), error: makeLogger('error'),
          debug: makeLogger('debug')
        },
        device: { platform: 'ios' },
        files: {
          describe: function (handle) {
            return hostCall('describe', { handle: String(handle) }, null)
              .then(function (result) { return result.payload; });
          }
        },
        decrypt: {
          lyrics: function (format, value) {
            return native.decryptLyrics(String(format), String(value));
          }
        },
        sources: {
          register: function (source) {
            if (!source || typeof source !== 'object') {
              throw new Error('coda.sources.register 需要一个对象');
            }
            var caps = source.capabilities && typeof source.capabilities === 'object'
              ? Object.keys(source.capabilities) : [];
            native.register(source.id ? String(source.id) : '', JSON.stringify(caps), source);
          },
          error: function (code, message, details) {
            if (message === undefined) { message = code; code = 'error'; }
            var err = new Error(message ? String(message) : String(code));
            err.code = String(code);
            if (details !== undefined) err.details = details;
            return err;
          }
        }
      };

      function aesCall(encrypt, data, key, options) {
        options = options || {};
        var iv = (options.iv === undefined || options.iv === null) ? null : toBytes(options.iv);
        return native.aes(encrypt, options.mode || 'cbc', toBytes(data), toBytes(key), iv,
          options.padding !== false, options.output || 'bytes');
      }

      return { coda: coda, settle: settle, fireTimer: fireTimer };
    })
    """#
}

/// 重定向逐跳校验：manual 时不跟随；follow 时只跟随白名单主机，
/// 跳向非白名单（含签名服务 IP）时停在该重定向响应，不发出请求。
private final class RedirectGate: NSObject, URLSessionTaskDelegate {
    private let manual: Bool
    private let isAllowed: @Sendable (URL) -> Bool

    init(manual: Bool, isAllowed: @escaping @Sendable (URL) -> Bool) {
        self.manual = manual
        self.isAllowed = isAllowed
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if manual {
            completionHandler(nil)
            return
        }
        guard let url = request.url, isAllowed(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
#endif
