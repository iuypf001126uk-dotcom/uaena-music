import Foundation

/// 把音源脚本/宿主的英文报错映射成中文友好提示，列表里不直接甩英文。
/// 原文保留在诊断日志；详情页可另行显示原始错误。
enum CustomSourceFriendlyError {
    static func message(for raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        func has(_ needles: String...) -> Bool { needles.contains { lower.contains($0) } }

        if has("初始化超时", "限定时间内完成初始化", "init timed out", "initialization timed out", "inited") && has("超时", "timed out", "限定时间") {
            return String(localized: "初始化超时：脚本在限定时间内未完成启动（已放宽至 20 秒），多为其服务器响应慢，可稍后重试")
        }
        if has("无响应", "unresponsive", "not responding") {
            return String(localized: "脚本无响应：疑似卡死，已停用至下次启动")
        }
        if has("aesencrypt", "aes encrypt", "unsupported cipher", "invalid key length", "cipher failed", "invalid iv", "encryption failed") {
            return String(localized: "加密失败：宿主已补齐 AES 加密能力，若仍出现多为该音源参数与服务器不匹配")
        }
        if has("rsaencrypt", "rsa encryption", "invalid rsa") {
            return String(localized: "加密失败：RSA 加密未成功，多为该音源参数与服务器不匹配")
        }
        if has("timed out", "timeout", "请求超时") {
            return String(localized: "请求超时：对方服务器响应太慢，已自动重试一次仍未成功，可稍后重试")
        }
        if let code = httpStatusCode(in: lower) {
            return String(localized: "服务器返回错误（HTTP \(code)）：该音源服务器暂时不可用或已限制访问")
        }
        if has("获取失败", "failed to fetch", "fetch failed", "get url failed", "musicurl failed") {
            return String(localized: "获取失败：该音源服务器未返回可用链接，多为源站限制或已失效")
        }
        if has("network", "connection", "offline", "dns", "could not connect", "cannot connect",
               "ssl", "certificate", "tls", "网络", "连接") {
            return String(localized: "网络连接失败：请检查网络后重试")
        }
        if has("only http", "unsupported scheme", "invalid url") {
            return String(localized: "请求地址无效：该音源返回了不支持的链接")
        }
        if has("invalid result", "无效的链接", "invalid link") {
            return String(localized: "返回了无效链接：该音源未给出可播放地址")
        }
        if has("unsupported", "not supported", "不支持") {
            return String(localized: "不支持：该音源不支持这首歌的来源或音质")
        }
        if has("too many concurrent") {
            return String(localized: "请求过于频繁：该音源并发请求过多，请稍后重试")
        }
        if has("shut down", "script not running", "request event is not defined") {
            return String(localized: "脚本未运行：请重新测试该音源")
        }
        // 已经是中文的提示原样显示；纯英文未知报错不在列表甩原文。
        let cjk = text.unicodeScalars.filter { (0x4E00...0x9FFF).contains(Int($0.value)) }.count
        if cjk >= 2 { return text }
        return String(localized: "脚本报错：原文见该音源的诊断日志")
    }

    private static func httpStatusCode(in lower: String) -> Int? {
        for marker in ["http ", "http/", "status code ", "statuscode ", "status: "] {
            guard let range = lower.range(of: marker) else { continue }
            let digits = lower[range.upperBound...].prefix(while: \.isNumber)
            if let code = Int(digits), (400...599).contains(code) { return code }
        }
        return nil
    }
}

/// 延迟颜色分级：快绿 / 中橙 / 慢红 / 失败灰（未测、测速中同灰）。
enum CustomSourceLatencyTier: Equatable {
    case fast      // < 800 ms
    case medium    // 800–1500 ms
    case slow      // > 1500 ms
    case failed
    case untested
    case verifying

    static func tier(latencyMS: Int?, lastSuccess: Bool?, isVerifying: Bool) -> CustomSourceLatencyTier {
        if isVerifying { return .verifying }
        guard let latencyMS else { return lastSuccess == false ? .failed : .untested }
        switch latencyMS {
        case ..<800: return .fast
        case ...1500: return .medium
        default: return .slow
        }
    }
}

/// Copy for the custom-source (自定义音源) settings, shared by both platforms.
extension CustomSourceItem.Status {
    /// One line for the source list and the detail page.
    var summary: String {
        switch self {
        case .unknown:
            return String(localized: "启动中…")
        case .ready(let sources):
            guard !sources.isEmpty else { return String(localized: "可用") }
            return String(localized: "可用 · \(sources.joined(separator: "、"))")
        case .failed(let message):
            return String(localized: "失败：\(CustomSourceFriendlyError.message(for: message))")
        }
    }

    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

extension CustomSourceItem {
    /// LX 平台代码的中文名（列表显示用）。
    static func platformName(_ code: String) -> String {
        switch code {
        case "wy": return String(localized: "网易云")
        case "kw": return String(localized: "酷我")
        case "kg": return String(localized: "酷狗")
        case "tx": return String(localized: "QQ音乐")
        case "mg": return String(localized: "咪咕")
        case "local": return String(localized: "本地")
        default: return code
        }
    }

    /// 音质键的显示名与高低序（最高音质判定用）。
    static func qualityRank(_ quality: String) -> Int {
        ["128k", "320k", "flac", "flac24bit", "hires", "atmos", "atmos_plus", "master"]
            .firstIndex(of: quality) ?? -1
    }

    static func qualityName(_ quality: String) -> String {
        switch quality {
        case "128k": return "128k"
        case "320k": return "320k"
        case "flac": return "FLAC"
        case "flac24bit": return "FLAC 24bit"
        case "hires": return "Hi-Res"
        case "atmos": return "Atmos"
        case "atmos_plus": return "Atmos+"
        case "master": return "Master"
        default: return quality
        }
    }

    /// 「网易云、酷我 · 最高 FLAC」；脚本还没跑过时为 nil。
    var platformQualitySummary: String? {
        let order = ["wy", "kw", "kg", "tx", "mg", "local"]
        let platforms = order.filter { qualitysBySource[$0] != nil }
            + qualitysBySource.keys.filter { !order.contains($0) }.sorted()
        guard !platforms.isEmpty else { return nil }
        var parts = [platforms.map(Self.platformName).joined(separator: "、")]
        let best = qualitysBySource.values.flatMap { $0 }
            .max { Self.qualityRank($0) < Self.qualityRank($1) }
        if let best { parts.append(String(localized: "最高 \(Self.qualityName(best))")) }
        return parts.joined(separator: " · ")
    }

    /// 状态点：可用 ● / 失败 ● / 测速中 ◐ / 未启动·已关闭 ○。
    /// （颜色由行视图按 latencyTier/status 上色，纯文本列表靠符号区分。）
    var statusDotSymbol: String {
        if !isEnabled { return "○" }
        if isVerifying { return "◐" }
        switch status {
        case .ready: return "●"
        case .failed: return "●"
        case .unknown: return "○"
        }
    }

    var latencyTier: CustomSourceLatencyTier {
        let stats = SourceStats.entry(sourceID: id)
        return .tier(latencyMS: stats?.displayLatencyMS,
                     lastSuccess: stats?.lastSuccess, isVerifying: isVerifying)
    }

    /// 测速后显示的延迟（与排序同一字段）；失败/未测/测速中为 nil。
    var displayLatencyMS: Int? {
        isVerifying ? nil : SourceStats.entry(sourceID: id)?.displayLatencyMS
    }

    /// The list row's subtitle: 状态点 · 版本·作者 · 平台·最高音质 ·
    /// 延迟/失败原因 · 成功率。一行形态照音源管理列表：名称与开关在
    /// 行本身，延迟 ms 测速后显示。
    var listSubtitle: String {
        var parts: [String] = [statusDotSymbol]
        parts.append(metadata.version.isEmpty
            ? String(localized: "版本未知") : "v\(metadata.version)")
        parts.append(metadata.author.isEmpty
            ? String(localized: "作者未知") : metadata.author)
        if let platformQualitySummary { parts.append(platformQualitySummary) }
        if !isEnabled {
            parts.append(String(localized: "已关闭"))
        } else if isVerifying {
            parts.append(String(localized: "正在测速…"))
        } else if status.isFailure {
            parts.append(status.summary)
        } else {
            // 可用状态始终显示（平台·音质在前，这里不重复平台代码）。
            parts.append(status.isReady ? String(localized: "可用") : status.summary)
            if let stats = SourceStats.entry(sourceID: id), stats.attempts > 0 {
                if let ms = stats.displayLatencyMS {
                    parts.append(String(localized: "延迟 \(ms) ms"))
                } else if stats.lastSuccess == false {
                    parts.append(String(localized: "测速失败"))
                }
                parts.append(String(localized: "成功率 \(Int(stats.successRate * 100))% (\(stats.successes)/\(stats.attempts))"))
            } else {
                parts.append(String(localized: "未测速"))
            }
        }
        return parts.joined(separator: " · ")
    }

    var homepageURL: URL? {
        let trimmed = metadata.homepage.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }
}

extension CustomSourceScript.LogEntry {
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    /// "12:03:04 [warn] message", one entry of the diagnostics log.
    var formattedLine: String {
        "\(Self.timeFormatter.string(from: date)) [\(level.rawValue)] \(message)"
    }

    var isProblem: Bool { level == .warn || level == .error }
}

@MainActor
enum CustomSourceImport {
    /// An http(s) URL typed or pasted into the 从链接导入 prompt.
    static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }

    /// Runs an import and reports the outcome as a toast.
    static func run(_ work: @escaping @MainActor () async throws -> CustomSourceItem) {
        Task { @MainActor in
            do {
                let item = try await work()
                ToastCenter.shared.show(String(localized: "已导入「\(item.metadata.name)」"))
                // Start it right away so the list shows whether it works.
                await CustomSourceStore.shared.verify(id: item.id)
            } catch is CancellationError {
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    static var importTitle: String { String(localized: "导入音源") }
    static var fromFileTitle: String { String(localized: "从文件导入…") }
    static var fromURLTitle: String { String(localized: "从链接导入…") }
    static var fromTextTitle: String { String(localized: "粘贴脚本导入…") }
    static var footer: String {
        String(localized: "可导入洛雪音乐（LX Music）格式的自定义源脚本。拖动调整顺序，灰色歌曲会按顺序从已启用的音源中匹配。")
    }
}
