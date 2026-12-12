#if os(iOS)
// RunLog+iOS.swift — Uaena Music App 内运行日志（iOS / UIKit）。
//
// 入口：RunLogViewController() 无参构造，可直接 push（设置 → 更多功能 →
// 运行日志）。全局埋点便捷函数，任意线程可调用：
//   RunLog.info(.login, "二维码已生成，开始轮询")
//   RunLog.warning(.source, "音源 X 测速超时")
//   RunLog.error(.playback, "取流失败：\(error.localizedDescription)")
//   RunLog.shared.log(category: .network, level: .info, message: "…")
// 主程建议在 App 启动最早处（AppDelegate / SceneDelegate）调用一次
// RunLog.bootstrap()，以便启动行与未捕获异常 handler 尽早生效；不调用
// 也会在首次访问 RunLog.shared 时自动安装（设置页打开时即会触发）。
//
// 持久化：Application Support/UaenaMusic/run-log.txt，串行队列写文件，
// 滚动保留最近 7 天、文件约 2MB 上限自动裁剪最旧行。只存本地，
// 不上报、不联网。写入前统一脱敏（手机号掩码、长 token/Cookie 串
// 掩码、密码/验证码等键值掩码），调用方仍不应把凭据原文传进来。
import Foundation
import UIKit

// MARK: - 分类与级别

/// 运行日志分类（rawValue 即写入文件与界面展示的中文名）。
enum RunLogCategory: String, CaseIterable, Sendable {
    case launch = "启动"
    case login = "登录"
    case search = "搜索"
    case playback = "播放"
    case source = "音源"
    case plugin = "插件"
    case network = "网络"
    case download = "下载"
    case storage = "存储"
    case settings = "设置"
    case sync = "同步"
    case account = "账号"
    case exception = "异常"
}

/// 运行日志级别（rawValue 即写入文件与界面展示的中文名）。
enum RunLogLevel: String, CaseIterable, Sendable {
    case info = "信息"
    case warning = "警告"
    case error = "错误"
}

/// 一条已解析的日志。category/level 解析失败时为 nil，界面退回展示
/// 文件里的原始文本（categoryText/levelText），筛选时不命中具体分类。
struct RunLogEntry: Sendable {
    let timestampText: String
    let category: RunLogCategory?
    let categoryText: String
    let level: RunLogLevel?
    let levelText: String
    let message: String
    let rawLine: String
}

// MARK: - RunLog 单例

/// App 内运行日志：本地文件持久化 + 脱敏 + 滚动裁剪。
/// 线程安全：所有文件读写都走内部串行队列，log 可在任意线程调用，
/// 且永不抛错、永不阻塞调用方（未捕获异常时同步落盘除外）。
final class RunLog: @unchecked Sendable {
    static let shared: RunLog = {
        let log = RunLog()
        log.installHooks()
        return log
    }()

    /// 有新日志写入时在主线程发出，日志页据此防抖刷新。
    static let didChangeNotification = Notification.Name("UaenaMusic.RunLog.didChange")

    /// 保留天数与文件大小上限（约 2MB，裁剪目标略低避免反复裁剪）。
    private static let retentionDays: Double = 7
    private static let maxFileBytes = 2 * 1024 * 1024
    private static let trimTargetBytes = 1_800_000
    /// 单条消息长度上限，超长截断（防插件/接口把整段响应写进日志）。
    private static let maxMessageCharacters = 2_000

    private let queue = DispatchQueue(label: "UaenaMusic.RunLog", qos: .utility)
    // 以下状态只在 queue 上读写（previousExceptionHandler 在安装
    // handler 之前写好、之后只读，异常线程读取无竞态）。
    private var didInstallHooks = false
    private var didLogLaunch = false
    private var writesSinceTrim = 0
    private var observers: [NSObjectProtocol] = []
    private var previousExceptionHandler: NSUncaughtExceptionHandler?

    private init() {}

    // MARK: 全局便捷函数

    /// 主程在启动最早处调用一次即可；重复调用无副作用。
    static func bootstrap() {
        shared.installHooks()
    }

    static func log(_ category: RunLogCategory, _ level: RunLogLevel, _ message: String) {
        shared.log(category: category, level: level, message: message)
    }

    static func info(_ category: RunLogCategory, _ message: String) {
        shared.log(category: category, level: .info, message: message)
    }

    static func warning(_ category: RunLogCategory, _ message: String) {
        shared.log(category: category, level: .warning, message: message)
    }

    static func error(_ category: RunLogCategory, _ message: String) {
        shared.log(category: category, level: .error, message: message)
    }

    // MARK: 文件位置

    /// Application Support/UaenaMusic/run-log.txt（覆盖安装不丢失）。
    var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("UaenaMusic", isDirectory: true)
            .appendingPathComponent("run-log.txt", isDirectory: false)
    }

    // MARK: 写入

    func log(category: RunLogCategory, level: RunLogLevel, message: String) {
        let date = Date()
        let clean = Self.sanitize(message)
        queue.async { [weak self] in
            self?.appendLine(date: date, category: category, level: level, message: clean)
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    /// 等待队列里已排队的写入全部落盘（导出/分享前用）。
    func flush() {
        queue.sync {}
    }

    /// 必须在 queue 上调用。
    private func appendLine(date: Date, category: RunLogCategory,
                            level: RunLogLevel, message: String) {
        let line = "[\(Self.timestampFormatter.string(from: date))] "
            + "[\(category.rawValue)] [\(level.rawValue)] \(message)\n"
        writeToFile(Data(line.utf8))
        writesSinceTrim += 1
        if writesSinceTrim >= 200 || currentFileSize() > Self.maxFileBytes {
            writesSinceTrim = 0
            trimLocked()
        }
    }

    /// 必须在 queue 上调用。任何失败都静默放弃，日志不能拖垮业务。
    private func writeToFile(_ data: Data) {
        let url = fileURL
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: url.deletingLastPathComponent(),
                                        withIntermediateDirectories: true)
            if !manager.fileExists(atPath: url.path) {
                manager.createFile(atPath: url.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // 磁盘满/权限异常时放弃这一条，不重试、不上报。
        }
    }

    /// 必须在 queue 上调用。
    private func currentFileSize() -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        return (attributes?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// 滚动裁剪：先按 7 天过滤，再按大小从最旧行开始丢弃。
    /// 必须在 queue 上调用。
    private func trimLocked() {
        let url = fileURL
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              !text.isEmpty else { return }
        let cutoff = Date().addingTimeInterval(-Self.retentionDays * 24 * 60 * 60)
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { line in
                // 解析不出时间戳的行无法判断新旧，直接丢弃，
                // 保证文件只由本系统写入的行组成。
                guard let date = Self.parseTimestamp(line) else { return false }
                return date >= cutoff
            }
        var totalBytes = lines.reduce(0) { $0 + $1.utf8.count + 1 }
        var dropCount = 0
        while totalBytes > Self.trimTargetBytes, dropCount < lines.count {
            totalBytes -= lines[dropCount].utf8.count + 1
            dropCount += 1
        }
        if dropCount > 0 {
            lines.removeFirst(dropCount)
        }
        let kept = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        if kept != text {
            try? kept.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: 读取 / 清空 / 导出

    /// 读取全部日志（文件顺序：旧 → 新），completion 在主线程回调。
    func loadEntries(completion: @escaping ([RunLogEntry]) -> Void) {
        queue.async { [weak self] in
            let entries = self?.readEntriesLocked() ?? []
            DispatchQueue.main.async { completion(entries) }
        }
    }

    /// 读取日志原文（复制全部用），completion 在主线程回调。
    func loadRawText(completion: @escaping (String) -> Void) {
        queue.async { [weak self] in
            let text = self?.readRawTextLocked() ?? ""
            DispatchQueue.main.async { completion(text) }
        }
    }

    /// 清空日志文件（不留「已清空」行，列表真正变空）。
    func clear(completion: (() -> Void)? = nil) {
        queue.async { [weak self] in
            if let self {
                try? FileManager.default.removeItem(at: self.fileURL)
                self.writesSinceTrim = 0
            }
            DispatchQueue.main.async { completion?() }
        }
    }

    /// 导出快照：先等写入落盘，再复制到临时目录带时间戳文件名，
    /// 分享期间原文件继续写入也不受影响。completion 在主线程回调。
    func prepareExportFile(completion: @escaping (URL) -> Void) {
        queue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async {
                    completion(FileManager.default.temporaryDirectory
                        .appendingPathComponent("UaenaMusic-run-log.txt"))
                }
                return
            }
            let source = self.fileURL
            // 文件不存在时先建空文件，保证分享出去的是真文件。
            if !FileManager.default.fileExists(atPath: source.path) {
                self.writeToFile(Data("（暂无日志）\n".utf8))
            }
            let stamp = Self.exportStampFormatter.string(from: Date())
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("UaenaMusic-run-log-\(stamp).txt")
            try? FileManager.default.removeItem(at: destination)
            let exported: URL
            if (try? FileManager.default.copyItem(at: source, to: destination)) != nil {
                exported = destination
            } else {
                exported = source
            }
            DispatchQueue.main.async { completion(exported) }
        }
    }

    /// 必须在 queue 上调用。
    private func readRawTextLocked() -> String {
        (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }

    /// 必须在 queue 上调用。
    private func readEntriesLocked() -> [RunLogEntry] {
        readRawTextLocked()
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { Self.parseLine(String($0)) }
    }

    // MARK: 解析与格式化

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    private static let exportStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    private static let lineRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^\[([^\]]+)\] \[([^\]]+)\] \[([^\]]+)\] (.*)$"#)

    private static func parseLine(_ line: String) -> RunLogEntry {
        let range = NSRange(line.startIndex..., in: line)
        if let regex = lineRegex,
           let match = regex.firstMatch(in: line, range: range),
           match.numberOfRanges == 5 {
            func group(_ index: Int) -> String {
                guard let swiftRange = Range(match.range(at: index), in: line) else { return "" }
                return String(line[swiftRange])
            }
            let categoryText = group(2)
            let levelText = group(3)
            return RunLogEntry(timestampText: group(1),
                               category: RunLogCategory(rawValue: categoryText),
                               categoryText: categoryText,
                               level: RunLogLevel(rawValue: levelText),
                               levelText: levelText,
                               message: group(4),
                               rawLine: line)
        }
        return RunLogEntry(timestampText: "", category: nil, categoryText: "未知",
                           level: nil, levelText: "信息", message: line, rawLine: line)
    }

    /// 行首 "[yyyy-MM-dd HH:mm:ss.SSS]" 的时间戳，裁剪时用。
    private static func parseTimestamp(_ line: String) -> Date? {
        guard line.hasPrefix("["), line.count > 24 else { return nil }
        let stamp = String(line.dropFirst().prefix(23))
        return timestampFormatter.date(from: stamp)
    }

    // MARK: 脱敏（写入前兜底过滤）

    /// (正则, 替换模板) 依次套用。顺序敏感：先掩码键值与 Cookie 头，
    /// 再掩码手机号/邮箱，最后掩码 JWT 与长串，避免长串规则先把
    /// 键名一起吞掉导致模板失效。
    private static let sanitizeRules: [(NSRegularExpression, String)] = {
        let definitions: [(String, String, NSRegularExpression.Options)] = [
            // Cookie 头整段掩码（到行尾）。
            (#"(?i)\bCookie\s*:\s*[^\n]+"#, "Cookie: ***", []),
            // Authorization 头整段掩码。
            (#"(?i)\bAuthorization\s*:\s*[^\n]+"#, "Authorization: ***", []),
            // Bearer 令牌。
            (#"(?i)\bBearer\s+[A-Za-z0-9._\-+/=]+"#, "Bearer ***", []),
            // 密码/验证码/令牌类键值：password=…、token: …、密码=… 等。
            (#"(?i)\b(password|passwd|pwd|access_token|refresh_token|id_token|token|cookie|secret|api[_-]?key|session[_-]?id|auth|credential|sms[_-]?code|verify[_-]?code|verification[_-]?code|captcha)\b(\s*[:=]\s*)[^\s,;，；&]+"#,
             "$1$2***", []),
            (#"(密码|验证码|校验码)(\s*[:：=]\s*)\S+"#, "$1$2***", []),
            // JWT 三段式。
            (#"\b[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\b"#,
             "***（JWT 已掩码）***", []),
            // 中国大陆手机号：138****5678（允许空格/连字符分隔）。
            (#"(?<!\d)(1[3-9]\d)[ \-]?\d{4}[ \-]?(\d{4})(?!\d)"#, "$1****$2", []),
            // 邮箱：a***@example.com。
            (#"\b([A-Za-z0-9._%+\-])[A-Za-z0-9._%+\-]*(@[A-Za-z0-9.\-]+\.[A-Za-z]{2,})\b"#,
             "$1***$2", []),
            // 长 token/Cookie 串（32 位以上字母数字与 _-+ 组合）。
            (#"\b[A-Za-z0-9_\-+]{32,}={0,2}"#, "***（长串已掩码）***", []),
        ]
        return definitions.compactMap { pattern, template, options in
            (try? NSRegularExpression(pattern: pattern, options: options))
                .map { ($0, template) }
        }
    }()

    /// 脱敏 + 单行化 + 截断。纯函数，任意线程可调用。
    static func sanitize(_ raw: String) -> String {
        // 先粗截断，避免对超长字符串跑多条正则。
        var text = String(raw.prefix(8_000))
        for (regex, template) in sanitizeRules {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, range: range,
                                                  withTemplate: template)
        }
        // 一行一条日志：换行/制表符压成空格。
        text = text.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if text.count > maxMessageCharacters {
            text = String(text.prefix(maxMessageCharacters)) + "…（已截断）"
        }
        return text.isEmpty ? "（空消息）" : text
    }

    // MARK: 启动钩子与未捕获异常

    /// 安装启动/前后台通知与未捕获异常 handler，幂等。
    func installHooks() {
        var shouldInstall = false
        queue.sync {
            if !didInstallHooks {
                didInstallHooks = true
                shouldInstall = true
            }
        }
        guard shouldInstall else { return }

        // 先记下原 handler，记录完再链回去，不吞掉系统/其他 SDK 的处理。
        previousExceptionHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler { exception in
            RunLog.shared.handleUncaughtException(exception)
        }

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didFinishLaunchingNotification,
            object: nil, queue: nil) { [weak self] _ in
            self?.logLaunchOnce()
        })
        observers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: nil) { [weak self] _ in
            self?.log(category: .launch, level: .info, message: "App 回到前台")
        })
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: nil) { [weak self] _ in
            self?.log(category: .launch, level: .info, message: "App 进入后台")
            self?.flush()
        })
        observers.append(center.addObserver(
            forName: UIApplication.willTerminateNotification,
            object: nil, queue: nil) { [weak self] _ in
            self?.log(category: .launch, level: .info, message: "App 即将退出")
            self?.flush()
        })

        // 首次访问可能已晚于启动通知（例如打开设置页才触发），
        // 直接补记启动行；logLaunchOnce 保证只记一次。
        logLaunchOnce()
        queue.async { [weak self] in self?.trimLocked() }
    }

    private func logLaunchOnce() {
        var shouldLog = false
        queue.sync {
            if !didLogLaunch {
                didLogLaunch = true
                shouldLog = true
            }
        }
        guard shouldLog else { return }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        log(category: .launch, level: .info,
            message: "App 启动，版本 \(AppVersionInfo.versionAndBuild)，"
                + "系统 iOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)")
    }

    /// 未捕获异常：同步落盘（进程即将终止，异步队列来不及），
    /// 然后链回原 handler。
    private func handleUncaughtException(_ exception: NSException) {
        let name = exception.name.rawValue
        let reason = exception.reason ?? "（无原因）"
        let stack = exception.callStackSymbols.prefix(12).joined(separator: " | ")
        let message = Self.sanitize("未捕获异常 \(name)：\(reason)；堆栈：\(stack)")
        let line = "[\(Self.timestampFormatter.string(from: Date()))] "
            + "[\(RunLogCategory.exception.rawValue)] "
            + "[\(RunLogLevel.error.rawValue)] \(message)\n"
        queue.sync { [weak self] in
            self?.writeToFile(Data(line.utf8))
        }
        previousExceptionHandler?(exception)
    }
}

// MARK: - 日志页玻璃组件（高透明：柔和渐变底 + 半透明卡片，深浅自适应）

/// 柔和渐变背景，随深浅色模式切换色板。
private final class RunLogGradientView: UIView {
    private let gradient = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(gradient)
        applyColors()
        isUserInteractionEnabled = false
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
                UIColor(red: 0.15, green: 0.13, blue: 0.27, alpha: 1).cgColor,
                UIColor(red: 0.09, green: 0.17, blue: 0.29, alpha: 1).cgColor,
                UIColor(red: 0.23, green: 0.12, blue: 0.21, alpha: 1).cgColor,
            ]
        } else {
            gradient.colors = [
                UIColor(red: 0.98, green: 0.91, blue: 0.94, alpha: 1).cgColor,
                UIColor(red: 0.89, green: 0.93, blue: 1.00, alpha: 1).cgColor,
                UIColor(red: 0.92, green: 0.96, blue: 0.91, alpha: 1).cgColor,
            ]
        }
    }
}

/// 级别配色：信息蓝、警告橙、错误红。
private func runLogLevelColor(_ level: RunLogLevel?) -> UIColor {
    switch level {
    case .info: return .systemBlue
    case .warning: return .systemOrange
    case .error: return .systemRed
    case nil: return .secondaryLabel
    }
}

/// 日志行：半透明玻璃卡片内含时间/分类/级别徽标 + 内容（可多行，
/// 长按可选中复制单条由系统文本选择不便提供，整行点击复制该条）。
@MainActor
private final class RunLogCell: UITableViewCell {
    static let reuseIdentifier = "RunLogCell"

    private let card = UIView()
    private let timeLabel = UILabel()
    private let categoryLabel = UILabel()
    private let levelLabel = UILabel()
    private let messageLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        card.backgroundColor = GlassStyle.cardFill()
        card.layer.cornerRadius = 14
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 0.7
        updateBorderColor()

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = .secondaryLabel
        categoryLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        categoryLabel.textColor = NativeTheme.accent
        levelLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        levelLabel.textAlignment = .center
        levelLabel.layer.cornerRadius = 7
        levelLabel.layer.cornerCurve = .continuous
        levelLabel.clipsToBounds = true
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.textColor = .label
        messageLabel.numberOfLines = 0

        let meta = UIStackView(arrangedSubviews: [timeLabel, categoryLabel, levelLabel, UIView()])
        meta.axis = .horizontal
        meta.alignment = .center
        meta.spacing = 8
        levelLabel.setContentHuggingPriority(.required, for: .horizontal)
        levelLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true

        let stack = UIStackView(arrangedSubviews: [meta, messageLabel])
        stack.axis = .vertical
        stack.spacing = 5
        card.addPinnedSubview(stack, insets: UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        contentView.addPinnedSubview(card, insets: UIEdgeInsets(top: 4, left: 16, bottom: 4, right: 16))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            card.backgroundColor = GlassStyle.cardFill()
            updateBorderColor()
        }
    }

    private func updateBorderColor() {
        card.layer.borderColor = GlassStyle.cardStroke()
            .resolvedColor(with: traitCollection).cgColor
    }

    func configure(with entry: RunLogEntry) {
        // 只显示月-日 时:分:秒，年份在导出文件里完整保留。
        timeLabel.text = entry.timestampText.count > 11
            ? String(entry.timestampText.dropFirst(5).prefix(14))
            : entry.timestampText
        categoryLabel.text = entry.categoryText
        levelLabel.text = entry.levelText
        let color = runLogLevelColor(entry.level)
        levelLabel.textColor = color
        levelLabel.backgroundColor = color.withAlphaComponent(0.16)
        messageLabel.text = entry.message
        accessibilityLabel = "\(entry.timestampText) \(entry.categoryText) "
            + "\(entry.levelText) \(entry.message)"
    }
}

// MARK: - 运行日志页

/// 运行日志页：列表（最新在上）+ 分类胶囊筛选 + 搜索过滤 +
/// 一键复制全部 / 导出分享 / 清空。无参构造，可直接 push。
@MainActor
final class RunLogViewController: UIViewController,
                                  UITableViewDataSource, UITableViewDelegate,
                                  UISearchBarDelegate {
    private let searchBar = UISearchBar()
    private let filterScrollView = UIScrollView()
    private let filterStack = UIStackView()
    private let countLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()
    private var capsuleButtons: [UIButton] = []

    /// 全部日志，最新在上。
    private var allEntries: [RunLogEntry] = []
    /// nil 表示「全部」。
    private var selectedCategory: RunLogCategory?
    private var searchText = ""
    private var reloadPending = false

    private var filteredEntries: [RunLogEntry] {
        allEntries.filter { entry in
            if let selectedCategory, entry.category != selectedCategory {
                return false
            }
            if !searchText.isEmpty,
               !entry.rawLine.localizedCaseInsensitiveContains(searchText) {
                return false
            }
            return true
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "运行日志"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.clockwise"),
            primaryAction: UIAction { [weak self] _ in self?.reload() })

        view.addPinnedSubview(RunLogGradientView())
        buildSearchBar()
        buildFilterCapsules()
        buildTable()
        let actionBar = buildActionBar()

        countLabel.font = .systemFont(ofSize: 12)
        countLabel.textColor = .secondaryLabel
        countLabel.numberOfLines = 0
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.isHidden = true

        for subview in [searchBar, filterScrollView, countLabel,
                        tableView, emptyLabel, actionBar] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            searchBar.topAnchor.constraint(equalTo: safe.topAnchor, constant: 6),
            searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),

            filterScrollView.topAnchor.constraint(equalTo: searchBar.bottomAnchor, constant: 4),
            filterScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            filterScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            filterScrollView.heightAnchor.constraint(equalToConstant: 40),

            countLabel.topAnchor.constraint(equalTo: filterScrollView.bottomAnchor, constant: 2),
            countLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            countLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),

            tableView.topAnchor.constraint(equalTo: countLabel.bottomAnchor, constant: 6),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: actionBar.topAnchor, constant: -8),

            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            emptyLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),

            actionBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            actionBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            actionBar.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -10),
        ])

        NotificationCenter.default.addObserver(
            self, selector: #selector(runLogDidChange),
            name: RunLog.didChangeNotification, object: nil)
        reload()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    // MARK: 构建子视图

    private func buildSearchBar() {
        searchBar.placeholder = "搜索日志内容"
        searchBar.searchBarStyle = .minimal
        searchBar.backgroundImage = UIImage()
        searchBar.delegate = self
        searchBar.returnKeyType = .search
        searchBar.searchTextField.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.14)
                : UIColor.white.withAlphaComponent(0.20)
        }
        searchBar.searchTextField.textColor = .label
    }

    private func buildFilterCapsules() {
        filterScrollView.showsHorizontalScrollIndicator = false
        filterStack.axis = .horizontal
        filterStack.alignment = .center
        filterStack.spacing = 8
        filterScrollView.addSubview(filterStack)
        filterStack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            filterStack.topAnchor.constraint(equalTo: filterScrollView.contentLayoutGuide.topAnchor),
            filterStack.bottomAnchor.constraint(equalTo: filterScrollView.contentLayoutGuide.bottomAnchor),
            filterStack.leadingAnchor.constraint(
                equalTo: filterScrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            filterStack.trailingAnchor.constraint(
                equalTo: filterScrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            filterStack.heightAnchor.constraint(
                equalTo: filterScrollView.frameLayoutGuide.heightAnchor),
        ])
        let titles: [(String, RunLogCategory?)] =
            [("全部", nil as RunLogCategory?)]
            + RunLogCategory.allCases.map { ($0.rawValue, Optional($0)) }
        for (title, category) in titles {
            let button = UIButton(type: .system)
            button.addAction(UIAction { [weak self] _ in
                self?.selectedCategory = category
                self?.refreshCapsules()
                self?.refreshList()
            }, for: .touchUpInside)
            button.accessibilityLabel = "筛选分类：\(title)"
            capsuleButtons.append(button)
            filterStack.addArrangedSubview(button)
        }
        refreshCapsules()
    }

    private func refreshCapsules() {
        let categories: [RunLogCategory?] =
            [nil] + RunLogCategory.allCases.map { Optional($0) }
        for (button, category) in zip(capsuleButtons, categories) {
            let selected = category == selectedCategory
            var config = GlassStyle.buttonConfiguration(prominent: selected)
            config.title = category?.rawValue ?? "全部"
            config.cornerStyle = .capsule
            config.contentInsets = NSDirectionalEdgeInsets(
                top: 7, leading: 14, bottom: 7, trailing: 14)
            config.baseBackgroundColor = selected
                ? NativeTheme.accent.withAlphaComponent(0.5)
                : UIColor { traits in
                    traits.userInterfaceStyle == .dark
                        ? UIColor.white.withAlphaComponent(0.16)
                        : UIColor.white.withAlphaComponent(0.20)
                }
            config.baseForegroundColor = selected ? .white : .label
            button.configuration = config
            button.titleLabel?.font = .systemFont(
                ofSize: 14, weight: selected ? .semibold : .regular)
        }
    }

    private func buildTable() {
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(RunLogCell.self,
                           forCellReuseIdentifier: RunLogCell.reuseIdentifier)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 68
        tableView.keyboardDismissMode = .onDrag
        tableView.contentInset = UIEdgeInsets(top: 2, left: 0, bottom: 8, right: 0)
    }

    /// 底部玻璃操作条：复制全部 / 导出分享 / 清空。
    private func buildActionBar() -> UIView {
        let bar = UIView()
        bar.backgroundColor = GlassStyle.cardFill()
        bar.layer.cornerRadius = 20
        bar.layer.cornerCurve = .continuous
        bar.layer.borderWidth = 0.7
        bar.layer.borderColor = GlassStyle.cardStroke()
            .resolvedColor(with: traitCollection).cgColor

        let copy = actionButton(title: "复制全部", symbol: "doc.on.doc",
                                destructive: false) { [weak self] _ in
            self?.copyAll()
        }
        let share = actionButton(title: "导出分享", symbol: "square.and.arrow.up",
                                 destructive: false) { [weak self] sender in
            self?.exportAndShare(from: sender)
        }
        let clear = actionButton(title: "清空", symbol: "trash",
                                 destructive: true) { [weak self] _ in
            self?.confirmClear()
        }
        let stack = UIStackView(arrangedSubviews: [copy, share, clear])
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 6
        bar.addPinnedSubview(stack, insets: UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10))
        return bar
    }

    private func actionButton(title: String, symbol: String, destructive: Bool,
                              handler: @escaping (UIButton) -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 5
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(
            top: 9, leading: 8, bottom: 9, trailing: 8)
        config.baseForegroundColor = destructive ? .systemRed : NativeTheme.accent
        config.background.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.12)
                : UIColor.white.withAlphaComponent(0.45)
        }
        let button = UIButton(configuration: config)
        button.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        button.addAction(UIAction { [weak button] _ in
            if let button { handler(button) }
        }, for: .touchUpInside)
        return button
    }

    // MARK: 数据刷新

    @objc private func runLogDidChange() {
        // 写入频繁时防抖合并刷新，避免列表抖动。
        guard viewIfLoaded?.window != nil, !reloadPending else { return }
        reloadPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            self.reloadPending = false
            self.reload()
        }
    }

    private func reload() {
        RunLog.shared.loadEntries { [weak self] entries in
            guard let self else { return }
            self.allEntries = Array(entries.reversed())
            self.refreshList()
        }
    }

    private func refreshList() {
        let shown = filteredEntries.count
        countLabel.text = "共 \(allEntries.count) 条"
            + (shown == allEntries.count ? "" : "，筛选后 \(shown) 条")
            + " · 仅保存在本机，保留最近 7 天"
        emptyLabel.text = allEntries.isEmpty
            ? "暂无日志\n使用 App 后这里会记录启动、登录、搜索、播放等运行情况"
            : "没有符合筛选条件的日志"
        emptyLabel.isHidden = shown > 0
        tableView.reloadData()
    }

    // MARK: 操作

    private func copyAll() {
        RunLog.shared.loadRawText { [weak self] text in
            guard let self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                ToastCenter.shared.show("暂无日志可复制")
                return
            }
            UIPasteboard.general.string = text
            ToastCenter.shared.show("已复制全部日志（\(self.allEntries.count) 条）")
        }
    }

    private func exportAndShare(from sender: UIButton) {
        RunLog.shared.prepareExportFile { [weak self, weak sender] url in
            guard let self else { return }
            let activity = UIActivityViewController(activityItems: [url],
                                                    applicationActivities: nil)
            // iPad 上必须给 popover 锚点，否则崩溃。
            if let popover = activity.popoverPresentationController, let sender {
                popover.sourceView = sender
                popover.sourceRect = sender.bounds
            }
            self.present(activity, animated: true)
        }
    }

    private func confirmClear() {
        guard !allEntries.isEmpty else {
            ToastCenter.shared.show("暂无日志")
            return
        }
        let alert = UIAlertController(
            title: "清空运行日志？",
            message: "将删除本机保存的全部 \(allEntries.count) 条日志，无法恢复。",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
            RunLog.shared.clear { [weak self] in
                self?.reload()
                ToastCenter.shared.show("运行日志已清空")
            }
        })
        present(alert, animated: true)
    }

    // MARK: UISearchBarDelegate

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        self.searchText = searchText.trimmingCharacters(in: .whitespaces)
        refreshList()
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        searchBar.text = ""
        searchText = ""
        searchBar.resignFirstResponder()
        refreshList()
    }

    // MARK: UITableViewDataSource / Delegate

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        filteredEntries.count
    }

    func tableView(_ tableView: UITableView,
                   cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(
            withIdentifier: RunLogCell.reuseIdentifier, for: indexPath)
        if let logCell = cell as? RunLogCell {
            logCell.configure(with: filteredEntries[indexPath.row])
        }
        return cell
    }

    /// 点击单条复制该条原文。
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let entry = filteredEntries[indexPath.row]
        UIPasteboard.general.string = entry.rawLine
        ToastCenter.shared.show("已复制该条日志")
    }
}
#endif
