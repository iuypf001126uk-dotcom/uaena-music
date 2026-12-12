#if os(iOS)
// ExtraFeatures (iOS): 听歌统计 / 听歌识曲 / 本地 K 歌 / 喜马拉雅相声专区。
// 四个页面均可直接 push：ListeningStatsViewController、
// ShazamRecognizeViewController、KaraokeViewController、
// XimalayaCrosstalkViewController。主程接入播放统计只需在开始播放时调用
// ListeningStatsStore.record(_:duration:)（见下方 Store 说明）。
import AVFoundation
import ShazamKit
import UIKit

// MARK: - 共享玻璃风格组件（高透明：柔和渐变底 + 半透明毛玻璃卡片）

/// 柔和渐变背景，随深浅色模式切换色板，不使用纯黑/纯白实心底。
private final class ExtraGradientView: UIView {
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
                UIColor(red: 0.10, green: 0.11, blue: 0.18, alpha: 1).cgColor,
                UIColor(red: 0.08, green: 0.10, blue: 0.16, alpha: 1).cgColor,
                UIColor(red: 0.13, green: 0.10, blue: 0.17, alpha: 1).cgColor,
            ]
        } else {
            gradient.colors = [
                UIColor(red: 0.93, green: 0.95, blue: 0.98, alpha: 1).cgColor,
                UIColor(red: 0.96, green: 0.94, blue: 0.96, alpha: 1).cgColor,
                UIColor(red: 0.90, green: 0.94, blue: 0.98, alpha: 1).cgColor,
            ]
        }
    }
}

/// 半透明毛玻璃卡片容器，内容加到 contentView 里。
private final class ExtraGlassCardView: UIView {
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

private func extraMakeLabel(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular,
                            color: UIColor = .label, lines: Int = 0,
                            alignment: NSTextAlignment = .left) -> UILabel {
    let label = UILabel()
    label.text = text
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    label.numberOfLines = lines
    label.textAlignment = alignment
    return label
}

private func extraMakeButton(_ title: String, symbol: String? = nil,
                             prominent: Bool = true) -> UIButton {
    var config = GlassStyle.buttonConfiguration(prominent: prominent)
    config.title = title
    if let symbol {
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 4
    }
    config.cornerStyle = .capsule
    config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
    config.titleLineBreakMode = .byTruncatingTail
    config.baseBackgroundColor = prominent
        ? UIColor.systemPink.withAlphaComponent(0.42)
        : UIColor.white.withAlphaComponent(0.20)
    config.baseForegroundColor = prominent ? .white : .label
    let button = UIButton(configuration: config)
    button.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
    button.titleLabel?.adjustsFontSizeToFitWidth = true
    button.titleLabel?.minimumScaleFactor = 0.75
    button.titleLabel?.numberOfLines = 1
    button.titleLabel?.lineBreakMode = .byTruncatingTail
    button.heightAnchor.constraint(equalToConstant: 54).isActive = true
    return button
}

/// 给页面铺渐变底，返回内容安全区锚点所在的视图（即 view 本身）。
@MainActor
private func extraInstallGradient(on viewController: UIViewController) {
    // 与全 App 一致的高透明彩色背板，不再用单独的淡渐变。
    viewController.installGlassBackdrop(inNavigationBar: true)
}

/// 远程封面加载（带内存缓存），失败保持占位图。
@MainActor
private enum ExtraImageLoader {
    private static var cache: [URL: UIImage] = [:]

    static func load(_ urlString: String?, into imageView: UIImageView) {
        imageView.image = UIImage(systemName: "music.note")
        imageView.tintColor = .secondaryLabel
        guard let urlString, let url = URL(string: extraHTTPS(urlString)) else { return }
        if let cached = cache[url] {
            imageView.image = cached
            return
        }
        Task { @MainActor in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data) else { return }
            cache[url] = image
            imageView.image = image
        }
    }
}

/// 喜马拉雅等接口常返回 http:// 或 // 开头地址，统一升级为 https（满足 ATS）。
private func extraHTTPS(_ string: String) -> String {
    if string.hasPrefix("//") { return "https:" + string }
    if string.hasPrefix("http://") { return "https://" + String(string.dropFirst(7)) }
    return string
}

private func extraFormatDuration(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let secs = total % 60
    if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
    return String(format: "%d:%02d", minutes, secs)
}

private func extraFormatPlayCount(_ count: Int64) -> String {
    if count >= 100_000_000 {
        return String(format: "%.1f亿", Double(count) / 100_000_000)
    }
    if count >= 10_000 {
        return String(format: "%.1f万", Double(count) / 10_000)
    }
    return "\(count)"
}

/// 麦克风权限申请（iOS 17+ 走 AVAudioApplication，旧系统走 AVAudioSession）。
private func extraRequestRecordPermission(_ completion: @escaping @MainActor (Bool) -> Void) {
    if #available(iOS 17.0, *) {
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in completion(granted) }
        }
    } else {
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            Task { @MainActor in completion(granted) }
        }
    }
}

@MainActor
private func extraShowAlert(on viewController: UIViewController, title: String, message: String) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .default))
    viewController.present(alert, animated: true)
}

@MainActor
private func extraShowMicrophoneDenied(on viewController: UIViewController) {
    let alert = UIAlertController(
        title: "需要麦克风权限",
        message: "没有麦克风权限就无法录音或识曲。请到「设置 → 隐私与安全性 → 麦克风」里允许 Uaena Music 使用麦克风。",
        preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "去设置", style: .default) { _ in
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    })
    viewController.present(alert, animated: true)
}

// MARK: - 1. 本地听歌统计

/// 本地听歌统计存储：JSON 文件落在 Application Support，覆盖安装不丢。
/// 主程接入：在每次开始播放一首歌时调用
/// `ListeningStatsStore.record(track, duration: track.duration)` 即可，
/// duration 为该曲时长（秒）；若想按实际收听时长记，传实际播放秒数。
enum ListeningStatsStore {
    struct Entry: Codable {
        var title: String
        var artist: String
        var duration: Double
        var date: Date
        /// 实际收听秒数（切歌时回填；旧记录无此字段按整曲估算）。
        var actualSeconds: Double?
        var trackID: Int?
        /// 报告聚合用：有实际秒数用实际，否则整曲估算。
        var effectiveDuration: Double { actualSeconds.map { min($0, duration > 0 ? duration : $0) } ?? duration }
    }

    private static let lock = NSLock()
    private static let maxEntries = 5000

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("UaenaMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("listening-stats.json")
    }

    /// 记录一次播放（Track 版，优先用这个）。
    static func record(_ track: Track, duration: Double) {
        record(trackTitle: track.name, artist: track.artistNames, duration: duration, trackID: track.id)
    }

    /// 切歌时回填上一首实际收听秒数，避免跳过/试听也算满整曲。
    static func finishLast(actualSeconds: Double) {
        guard actualSeconds > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        var entries = loadLocked()
        guard var last = entries.last, last.actualSeconds == nil else { return }
        last.actualSeconds = actualSeconds
        entries[entries.count - 1] = last
        saveLocked(entries)
    }

    /// 记录一次播放（字段版，供非 Track 来源使用）。
    static func record(trackTitle: String, artist: String, duration: Double, trackID: Int? = nil) {
        let title = trackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var entries = loadLocked()
        entries.append(Entry(title: title,
                             artist: artist.trimmingCharacters(in: .whitespacesAndNewlines),
                             duration: max(0, duration),
                             date: Date(), actualSeconds: nil, trackID: trackID))
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        saveLocked(entries)
    }

    /// 全部记录，按时间正序。
    static func allEntries() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        saveLocked([])
    }

    private static func loadLocked() -> [Entry] {
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            return []
        }
        return entries
    }

    private static func saveLocked(_ entries: [Entry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// 听歌统计页：总次数、总时长、最近播放、常听歌手 Top、常听歌曲 Top。
@MainActor
final class ListeningStatsViewController: UIViewController {
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    /// 听歌报告周期：周 / 月 / 年 / 全部（0.5.25）。
    private var periodIndex = 3
    private let periodControl = UISegmentedControl(
        items: ["本周", "本月", "本年", "全部"])

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "听歌统计"
        extraInstallGradient(on: self)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
        ])
        periodControl.selectedSegmentIndex = periodIndex
        periodControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.periodIndex = self.periodControl.selectedSegmentIndex
            self.render()
        }, for: .valueChanged)
        navigationItem.titleView = periodControl
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(title: "清空", style: .plain,
                            target: self, action: #selector(clearTapped)),
            UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"),
                            style: .plain, target: self,
                            action: #selector(shareReportTapped)),
        ]
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        render()
    }

    @objc private func clearTapped() {
        let alert = UIAlertController(title: "清空听歌统计？",
                                      message: "本机保存的播放记录会被删除，无法恢复。",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "清空", style: .destructive) { [weak self] _ in
            ListeningStatsStore.clear()
            self?.render()
        })
        present(alert, animated: true)
    }

    private func periodEntries() -> [ListeningStatsStore.Entry] {
        let all = ListeningStatsStore.allEntries()
        let calendar = Calendar.current
        let now = Date()
        let start: Date?
        switch periodIndex {
        case 0: start = calendar.dateInterval(of: .weekOfYear, for: now)?.start
        case 1: start = calendar.dateInterval(of: .month, for: now)?.start
        case 2: start = calendar.dateInterval(of: .year, for: now)?.start
        default: start = nil
        }
        guard let start else { return all }
        return all.filter { $0.date >= start }
    }

    private var periodName: String {
        ["本周", "本月", "本年", "全部时间"][min(max(periodIndex, 0), 3)]
    }

    private func render() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let entries = periodEntries()
        guard !entries.isEmpty else {
            let card = makeCard(title: "还没有听歌记录")
            let hint = extraMakeLabel(
                "播放几首歌之后，这里会显示你的总播放次数、总时长、最近播放和常听排行。统计只保存在本机。",
                size: 14, color: .secondaryLabel)
            card.contentView.addSubview(hint)
            pin(hint, in: card.contentView, top: 44)
            stack.addArrangedSubview(card)
            return
        }

        let totalDuration = entries.reduce(0) { $0 + $1.effectiveDuration }
        let summary = makeCard(title: "听歌报告 · \(periodName)")
        let summaryText = extraMakeLabel(
            "总播放次数：\(entries.count) 次\n总时长：\(extraFormatDuration(totalDuration))\n最长连续听歌：\(longestStreakDays(entries)) 天",
            size: 16, weight: .semibold)
        summary.contentView.addSubview(summaryText)
        pin(summaryText, in: summary.contentView, top: 44)
        stack.addArrangedSubview(summary)
        stack.addArrangedSubview(makeRankCard(
            title: "听歌趋势（按天）",
            rows: trendRows(entries)))
        stack.addArrangedSubview(makeRankCard(
            title: "听歌时段",
            rows: timeOfDayRows(entries)))

        stack.addArrangedSubview(makeRankCard(
            title: "常听歌手 Top 5",
            rows: topRows(entries.map { $0.artist.isEmpty ? "未知歌手" : $0.artist }, limit: 5)))
        stack.addArrangedSubview(makeRankCard(
            title: "常听歌曲 Top 5",
            rows: topRows(entries.map { entry in
                entry.artist.isEmpty ? entry.title : "\(entry.title) · \(entry.artist)"
            }, limit: 5)))

        let recent = makeCard(title: "最近播放")
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        let lines = entries.suffix(20).reversed().map { entry in
            let artist = entry.artist.isEmpty ? "" : " · \(entry.artist)"
            return "\(entry.title)\(artist)  \(formatter.string(from: entry.date))"
        }
        let recentLabel = extraMakeLabel(lines.joined(separator: "\n"), size: 14)
        recent.contentView.addSubview(recentLabel)
        pin(recentLabel, in: recent.contentView, top: 44)
        stack.addArrangedSubview(recent)
    }

    private func longestStreakDays(_ entries: [ListeningStatsStore.Entry]) -> Int {
        let calendar = Calendar.current
        let days = Set(entries.map { calendar.startOfDay(for: $0.date) }).sorted()
        var best = 0
        var current = 0
        var previous: Date?
        for day in days {
            if let previous,
               calendar.dateComponents([.day], from: previous, to: day).day == 1 {
                current += 1
            } else {
                current = 1
            }
            best = max(best, current)
            previous = day
        }
        return best
    }

    private func trendRows(_ entries: [ListeningStatsStore.Entry]) -> [String] {
        let calendar = Calendar.current
        var byDay: [Date: (count: Int, duration: Double)] = [:]
        for entry in entries {
            let day = calendar.startOfDay(for: entry.date)
            byDay[day, default: (0, 0)].count += 1
            byDay[day, default: (0, 0)].duration += entry.effectiveDuration
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd"
        return byDay.sorted { $0.key > $1.key }.prefix(14).map { day, value in
            "\(formatter.string(from: day)) · \(value.count) 次 · \(extraFormatDuration(value.duration))"
        }
    }

    private func timeOfDayRows(_ entries: [ListeningStatsStore.Entry]) -> [String] {
        let buckets = [("凌晨 0–6 点", 0..<6), ("上午 6–12 点", 6..<12),
                       ("下午 12–18 点", 12..<18), ("晚上 18–24 点", 18..<24)]
        return buckets.map { name, range in
            let count = entries.filter {
                range.contains(Calendar.current.component(.hour, from: $0.date))
            }.count
            return "\(name)：\(count) 次"
        }
    }

    /// 生成听歌报告分享卡图片并调起系统分享（纯本地渲染）。
    @objc private func shareReportTapped() {
        let entries = periodEntries()
        guard !entries.isEmpty else {
            let alert = UIAlertController(title: "还没有听歌记录",
                message: "播放几首歌之后再生成报告分享卡。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
            return
        }
        let totalDuration = entries.reduce(0) { $0 + $1.effectiveDuration }
        let topArtist = topRows(entries.map {
            $0.artist.isEmpty ? "未知歌手" : $0.artist }, limit: 1).first ?? ""
        let topSong = topRows(entries.map { $0.title }, limit: 1).first ?? ""
        let size = CGSize(width: 750, height: 1000)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let colors = [UIColor(red: 0.85, green: 0.15, blue: 0.25, alpha: 1).cgColor,
                          UIColor(red: 0.45, green: 0.10, blue: 0.55, alpha: 1).cgColor]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: colors as CFArray, locations: [0, 1])!
            context.cgContext.drawLinearGradient(
                gradient, start: .zero,
                end: CGPoint(x: size.width, y: size.height), options: [])
            let lines: [(String, CGFloat, UIFont.Weight)] = [
                ("Uaena Music 听歌报告", 44, .bold),
                (periodName, 30, .semibold),
                ("播放 \(entries.count) 次 · \(extraFormatDuration(totalDuration))", 34, .semibold),
                ("最长连续听歌 \(longestStreakDays(entries)) 天", 28, .regular),
                ("常听歌手 \(topArtist)", 28, .regular),
                ("常听歌曲 \(topSong)", 28, .regular),
            ]
            var y: CGFloat = 110
            for (text, fontSize, weight) in lines {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: fontSize, weight: weight),
                    .foregroundColor: UIColor.white,
                ]
                (text as NSString).draw(
                    in: CGRect(x: 60, y: y, width: size.width - 120, height: 90),
                    withAttributes: attributes)
                y += fontSize + 42
            }
        }
        let activity = UIActivityViewController(
            activityItems: [image], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = view
        present(activity, animated: true)
    }

    private func topRows(_ values: [String], limit: Int) -> [String] {
        var counts: [String: Int] = [:]
        for value in values { counts[value, default: 0] += 1 }
        return counts.sorted { $0.value > $1.value }
            .prefix(limit)
            .enumerated()
            .map { "\($0.offset + 1). \($0.element.key)（\($0.element.value) 次）" }
    }

    private func makeRankCard(title: String, rows: [String]) -> ExtraGlassCardView {
        let card = makeCard(title: title)
        let label = extraMakeLabel(rows.isEmpty ? "暂无数据" : rows.joined(separator: "\n"), size: 14)
        card.contentView.addSubview(label)
        pin(label, in: card.contentView, top: 44)
        return card
    }

    private func makeCard(title: String) -> ExtraGlassCardView {
        let card = ExtraGlassCardView()
        let titleLabel = extraMakeLabel(title, size: 17, weight: .bold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 14),
            titleLabel.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
        ])
        return card
    }

    private func pin(_ label: UILabel, in container: UIView, top: CGFloat) {
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: top),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),
        ])
    }
}

// MARK: - 2. 听歌识曲（ShazamKit）

/// ShazamKit 听歌识曲页。
/// 注意：真识别需要 App 具备 com.apple.developer.shazamkit entitlement，
/// 且工程需开启 ShazamKit 能力；没有 entitlement 时 SHSession 会报错，
/// 本页会如实把错误显示出来，不会假装识别成功。
@MainActor
final class ShazamRecognizeViewController: UIViewController, SHSessionDelegate {
    private let statusLabel = extraMakeLabel("点下方按钮，开始听周围正在播放的音乐",
                                             size: 15, color: .secondaryLabel, alignment: .center)
    private let pulseView = UIView()
    private let toggleButton = extraMakeButton("开始识曲", symbol: "shazam.logo.fill")
    private let resultCard = ExtraGlassCardView()
    private let artworkView = UIImageView()
    private let resultTitleLabel = extraMakeLabel("", size: 18, weight: .bold)
    private let resultArtistLabel = extraMakeLabel("", size: 14, color: .secondaryLabel)
    private let searchButton = extraMakeButton("在 Uaena Music 里搜索这首歌", symbol: "magnifyingglass")
    private let copyButton = extraMakeButton("复制歌名", symbol: "doc.on.doc", prominent: false)
    private let noteLabel = extraMakeLabel(
        "说明：识曲由 ShazamKit 提供，需要 App 开通 ShazamKit 能力（entitlement）后才能真正识别；未开通时这里会显示系统返回的错误。",
        size: 12, color: .secondaryLabel, alignment: .center)

    private var audioEngine: AVAudioEngine?
    private var session: SHSession?
    private var isRecognizing = false
    private var timeoutTask: Task<Void, Never>?
    private var matchedTitle: String?
    private var matchedArtist: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "听歌识曲"
        extraInstallGradient(on: self)

        pulseView.backgroundColor = UIColor.systemPink.withAlphaComponent(0.35)
        pulseView.layer.cornerRadius = 70
        pulseView.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: "music.note"))
        icon.tintColor = .white
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        pulseView.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: pulseView.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: pulseView.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 56),
            icon.heightAnchor.constraint(equalToConstant: 56),
        ])

        artworkView.contentMode = .scaleAspectFill
        artworkView.clipsToBounds = true
        artworkView.layer.cornerRadius = 12
        artworkView.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        artworkView.translatesAutoresizingMaskIntoConstraints = false
        let resultTextStack = UIStackView(arrangedSubviews: [resultTitleLabel, resultArtistLabel])
        resultTextStack.axis = .vertical
        resultTextStack.spacing = 4
        resultTextStack.translatesAutoresizingMaskIntoConstraints = false
        resultCard.contentView.addSubview(artworkView)
        resultCard.contentView.addSubview(resultTextStack)
        NSLayoutConstraint.activate([
            artworkView.topAnchor.constraint(equalTo: resultCard.contentView.topAnchor, constant: 14),
            artworkView.leadingAnchor.constraint(equalTo: resultCard.contentView.leadingAnchor, constant: 14),
            artworkView.bottomAnchor.constraint(equalTo: resultCard.contentView.bottomAnchor, constant: -14),
            artworkView.widthAnchor.constraint(equalToConstant: 72),
            artworkView.heightAnchor.constraint(equalToConstant: 72),
            resultTextStack.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 14),
            resultTextStack.trailingAnchor.constraint(equalTo: resultCard.contentView.trailingAnchor, constant: -14),
            resultTextStack.centerYAnchor.constraint(equalTo: resultCard.contentView.centerYAnchor),
        ])
        resultCard.isHidden = true
        searchButton.isHidden = true
        copyButton.isHidden = true

        toggleButton.addAction(UIAction { [weak self] _ in self?.toggleTapped() }, for: .touchUpInside)
        searchButton.addAction(UIAction { [weak self] _ in self?.searchTapped() }, for: .touchUpInside)
        copyButton.addAction(UIAction { [weak self] _ in self?.copyTapped() }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [
            pulseView, statusLabel, toggleButton, resultCard, searchButton, copyButton, noteLabel,
        ])
        stack.axis = .vertical
        stack.spacing = 18
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            pulseView.widthAnchor.constraint(equalToConstant: 140),
            pulseView.heightAnchor.constraint(equalToConstant: 140),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 36),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            resultCard.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            resultCard.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isRecognizing { stopRecognition(status: "已停止识曲") }
    }

    private func toggleTapped() {
        if isRecognizing {
            stopRecognition(status: "已停止识曲")
        } else {
            extraRequestRecordPermission { [weak self] granted in
                guard let self else { return }
                if granted {
                    self.startRecognition()
                } else {
                    extraShowMicrophoneDenied(on: self)
                }
            }
        }
    }

    private func startRecognition() {
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.record, mode: .default)
            try audioSession.setActive(true)

            let engine = AVAudioEngine()
            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else {
                statusLabel.text = "麦克风不可用，请检查设备后重试"
                return
            }
            let shazamSession = SHSession()
            shazamSession.delegate = self
            session = shazamSession
            inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, time in
                // Tap 回调在音频线程，只把 buffer 交给 SHSession，不碰 UI。
                shazamSession.matchStreamingBuffer(buffer, at: time)
            }
            engine.prepare()
            try engine.start()
            audioEngine = engine
            isRecognizing = true
            resultCard.isHidden = true
            searchButton.isHidden = true
            copyButton.isHidden = true
            statusLabel.text = "正在聆听…把手机靠近声源"
            toggleButton.configuration?.title = "停止识曲"
            startPulse()
            timeoutTask?.cancel()
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, self.isRecognizing, !Task.isCancelled else { return }
                self.stopRecognition(status: "听了 20 秒还没认出来，换个安静点的位置再试试")
            }
        } catch {
            statusLabel.text = "启动识曲失败：\(error.localizedDescription)"
        }
    }

    private func stopRecognition(status: String) {
        timeoutTask?.cancel()
        timeoutTask = nil
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        session = nil
        isRecognizing = false
        toggleButton.configuration?.title = "开始识曲"
        statusLabel.text = status
        pulseView.layer.removeAllAnimations()
        pulseView.transform = .identity
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startPulse() {
        pulseView.transform = .identity
        UIView.animate(withDuration: 0.9, delay: 0,
                       options: [.autoreverse, .repeat, .allowUserInteraction]) { [weak self] in
            self?.pulseView.transform = CGAffineTransform(scaleX: 1.18, y: 1.18)
        }
    }

    private func searchTapped() {
        guard let matchedTitle else { return }
        let query = [matchedTitle, matchedArtist ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        navigationController?.pushViewController(SearchViewController(query: query), animated: true)
    }

    private func copyTapped() {
        guard let matchedTitle else { return }
        UIPasteboard.general.string = [matchedTitle, matchedArtist ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        statusLabel.text = "歌名已复制，去探索页粘贴搜索也可以"
    }

    // MARK: SHSessionDelegate（回调不在主线程，统一切回主线程更新 UI）

    nonisolated func session(_ session: SHSession, didFind match: SHMatch) {
        guard let item = match.mediaItems.first else { return }
        let title = item.title ?? "未知歌曲"
        let artist = item.artist ?? ""
        let artwork = item.artworkURL?.absoluteString
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.matchedTitle = title
            self.matchedArtist = artist
            self.resultTitleLabel.text = title
            self.resultArtistLabel.text = artist.isEmpty ? "未知歌手" : artist
            ExtraImageLoader.load(artwork, into: self.artworkView)
            self.resultCard.isHidden = false
            self.searchButton.isHidden = false
            self.copyButton.isHidden = false
            self.stopRecognition(status: "识别到了这首歌")
        }
    }

    nonisolated func session(_ session: SHSession, didNotFindMatchFor signature: SHSignature,
                             error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.isRecognizing else { return }
            // 没匹配上时继续听，等超时或用户手动停止；有错误则如实提示。
            if let error {
                self.stopRecognition(status: "识曲出错：\(error.localizedDescription)")
            } else {
                self.statusLabel.text = "还没认出来，继续聆听中…"
            }
        }
    }

    nonisolated func session(_ session: SHSession, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.stopRecognition(
                status: "识曲失败：\(error.localizedDescription)。若提示权限或 entitlement 相关，说明 App 还未开通 ShazamKit 能力。")
        }
    }
}

// MARK: - 3. 本地 K 歌

/// 本地 K 歌页：大字歌词跟唱 + 录音/回放 + 原唱控制 + 逐句评分。
/// 伴奏模式是中置声道抵消的人声削弱（非完美消除）；多人实时房间
/// 需要服务器，本地没有，界面里已写清。
@MainActor
/// 音高线视图：实时画最近音高轨迹（自实现，算法思路参考开源音高检测
/// 项目 Beethoven/Tuna 的自相关法，登记见 docs/OPEN-SOURCE.md）。
private final class KaraokePitchView: UIView {
    var samples: [Double] = [] { didSet { setNeedsDisplay() } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.white.withAlphaComponent(0.08)
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.7
        layer.borderColor = UIColor.white.withAlphaComponent(0.4).cgColor
        heightAnchor.constraint(equalToConstant: 84).isActive = true
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) {
        // 参考轨道：每 12 半音一条细网格 + 中央参考带。
        let grid = UIBezierPath()
        for midi in stride(from: 48.0, through: 72.0, by: 12.0) {
            let y = yPosition(midi, in: rect)
            grid.move(to: CGPoint(x: 10, y: y))
            grid.addLine(to: CGPoint(x: rect.width - 10, y: y))
        }
        UIColor.label.withAlphaComponent(0.10).setStroke()
        grid.lineWidth = 0.7
        grid.stroke()
        guard samples.count > 1 else {
            let text = "开始录音后这里显示实时音高线" as NSString
            text.draw(at: CGPoint(x: 14, y: rect.midY - 8), withAttributes: [
                .font: UIFont.systemFont(ofSize: 13),
                .foregroundColor: UIColor.secondaryLabel,
            ])
            return
        }
        // 中值+指数平滑去尖峰毛刺，无声段断开。
        var smoothed: [Double] = []
        var ema: Double = 0
        for (index, midi) in samples.enumerated() {
            guard midi > 0 else { smoothed.append(0); ema = 0; continue }
            let window = samples[max(0, index - 2)...min(samples.count - 1, index + 2)]
                .filter { $0 > 0 }.sorted()
            let median = window.isEmpty ? midi : window[window.count / 2]
            ema = ema == 0 ? median : ema * 0.55 + median * 0.45
            smoothed.append(ema)
        }
        // 逐段着色：与局部中值偏差小=唱准（绿），偏离=琥珀；平滑曲线连接。
        var segment: [CGPoint] = []
        var segmentMidis: [Double] = []
        func flush() {
            guard segment.count > 1 else { segment = []; segmentMidis = []; return }
            let median = segmentMidis.sorted()[segmentMidis.count / 2]
            for i in 1..<segment.count {
                let hit = abs(segmentMidis[i] - median) <= 1.0
                let path = UIBezierPath()
                path.move(to: segment[i - 1])
                let mid = CGPoint(x: (segment[i - 1].x + segment[i].x) / 2,
                                  y: (segment[i - 1].y + segment[i].y) / 2)
                path.addQuadCurve(to: segment[i], controlPoint: mid)
                (hit ? UIColor.systemGreen : UIColor.systemOrange)
                    .withAlphaComponent(0.85).setStroke()
                path.lineWidth = 2.2
                path.lineCapStyle = .round
                path.stroke()
            }
            segment = []; segmentMidis = []
        }
        for (index, midi) in smoothed.enumerated() {
            guard midi > 0 else { flush(); continue }
            let x = 10 + (rect.width - 20) * CGFloat(index) / CGFloat(max(smoothed.count - 1, 1))
            segment.append(CGPoint(x: x, y: yPosition(midi, in: rect)))
            segmentMidis.append(midi)
        }
        flush()
        // 当前音高点。
        if let last = smoothed.last, last > 0 {
            let center = CGPoint(x: rect.width - 10, y: yPosition(last, in: rect))
            let dot = UIBezierPath(arcCenter: center, radius: 4, startAngle: 0,
                                   endAngle: .pi * 2, clockwise: true)
            UIColor.systemGreen.setFill()
            dot.fill()
            UIColor.white.withAlphaComponent(0.9).setStroke()
            dot.lineWidth = 1.2
            dot.stroke()
        }
    }

    private func yPosition(_ midi: Double, in rect: CGRect) -> CGFloat {
        let normalized = min(max((midi - 45) / 31, 0), 1)
        return rect.height - 10 - CGFloat(normalized) * (rect.height - 20)
    }
}

/// 自相关音高检测：返回 Hz，检测不到返回 0。
private func karaokeDetectPitch(_ buffer: AVAudioPCMBuffer) -> Double {
    guard let channel = buffer.floatChannelData?[0] else { return 0 }
    let count = Int(buffer.frameLength)
    guard count > 1024 else { return 0 }
    let sampleRate = buffer.format.sampleRate
    var rms: Float = 0
    for i in 0..<count { rms += channel[i] * channel[i] }
    rms = sqrt(rms / Float(count))
    guard rms > 0.01 else { return 0 }
    let minPeriod = Int(sampleRate / 600)
    let maxPeriod = min(Int(sampleRate / 70), count / 2)
    var bestPeriod = 0
    var bestCorrelation: Float = 0
    for period in minPeriod...maxPeriod {
        var correlation: Float = 0
        let limit = count - period
        for i in 0..<limit { correlation += channel[i] * channel[i + period] }
        correlation /= Float(limit)
        if correlation > bestCorrelation {
            bestCorrelation = correlation
            bestPeriod = period
        }
    }
    guard bestPeriod > 0, bestCorrelation > rms * rms * 0.35 else { return 0 }
    return sampleRate / Double(bestPeriod)
}

final class KaraokeViewController: UIViewController, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    private let songLabel = extraMakeLabel("暂无正在播放的歌曲", size: 20, weight: .bold,
                                           alignment: .center)
    private let artistLabel = extraMakeLabel("先在任意页面播放一首歌，再回来跟唱",
                                             size: 14, color: .secondaryLabel, alignment: .center)
    private let previousLyricLabel = extraMakeLabel("", size: 16, color: .secondaryLabel,
                                                    alignment: .center)
    private let currentLyricLabel = extraMakeLabel("歌词将在这里大字显示", size: 28, weight: .bold,
                                                   alignment: .center)
    private let nextLyricLabel = extraMakeLabel("", size: 16, color: .secondaryLabel,
                                                alignment: .center)
    private let statusLabel = extraMakeLabel("", size: 13, color: .secondaryLabel, alignment: .center)
    private let originalButton = extraMakeButton("原唱", symbol: "playpause.fill")
    private let recordButton = extraMakeButton("开始录音", symbol: "mic.fill")
    private let playbackButton = extraMakeButton("回放录音", symbol: "play.circle", prominent: false)
    private let accompanimentSwitch = UISwitch()
    private let accompanimentNote = extraMakeLabel(
        "伴奏模式：中置声道抵消削弱原唱人声（低频保留），不是完美消除，混响与和声仍能听到；单声道或当前音源不支持处理时无效。",
        size: 12, color: .secondaryLabel)
    private let roomNote = extraMakeLabel(
        "多人实时 K 歌房需要服务器支持，当前版本只有本地跟唱与录音。",
        size: 12, color: .secondaryLabel, alignment: .center)

    private var recorder: AVAudioRecorder?
    private var recordingPlayer: AVAudioPlayer?
    private let pitchView = KaraokePitchView()
    private let scoreLabel = extraMakeLabel("", size: 16, weight: .bold, alignment: .center)
    private let totalScoreLabel = extraMakeLabel("", size: 15, weight: .semibold, alignment: .center)
    private let lineScorePopup = extraMakeLabel("", size: 30, weight: .heavy, alignment: .center)
    /// 逐句评分状态：当前句音高样本（带播放进度）、已完成句分数。
    private var scoringLineIndex: Int?
    private var linePitchSamples: [(progress: Double, midi: Double)] = []
    private var finishedLineScores: [(text: String, score: Int)] = []
    private let presetControl = UISegmentedControl(items: ["原声", "KTV", "录音棚", "舞台"])
    private let pitchSlider = UISlider()
    private let speedSlider = UISlider()
    private let vocalSlider = UISlider()
    private let accompanimentSlider = UISlider()
    private var pitchEngine: AVAudioEngine?
    private var pitchSamples: [Double] = []
    private var playbackEngine: AVAudioEngine?
    private var playbackNode: AVAudioPlayerNode?
    private var recordingURL: URL?
    private var isRecording = false
    private var refreshTimer: Timer?

    @objc private func closeKaraoke() {
        if navigationController?.presentingViewController != nil,
           navigationController?.viewControllers.first === self {
            dismiss(animated: true)
        } else {
            navigationController?.popViewController(animated: true)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "K 歌"
        extraInstallGradient(on: self)
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close, target: self, action: #selector(closeKaraoke))

        let lyricCard = ExtraGlassCardView()
        let lyricStack = UIStackView(arrangedSubviews: [
            previousLyricLabel, currentLyricLabel, nextLyricLabel,
        ])
        lyricStack.axis = .vertical
        lyricStack.spacing = 12
        lyricStack.alignment = .center
        lyricStack.translatesAutoresizingMaskIntoConstraints = false
        lyricCard.contentView.addSubview(lyricStack)
        NSLayoutConstraint.activate([
            lyricStack.topAnchor.constraint(equalTo: lyricCard.contentView.topAnchor, constant: 22),
            lyricStack.bottomAnchor.constraint(equalTo: lyricCard.contentView.bottomAnchor, constant: -22),
            lyricStack.leadingAnchor.constraint(equalTo: lyricCard.contentView.leadingAnchor, constant: 16),
            lyricStack.trailingAnchor.constraint(equalTo: lyricCard.contentView.trailingAnchor, constant: -16),
        ])

        let switchRow = UIStackView(arrangedSubviews: [
            extraMakeLabel("伴奏模式（人声削弱）", size: 15, weight: .semibold),
            accompanimentSwitch,
        ])
        switchRow.axis = .horizontal
        switchRow.spacing = 12
        switchRow.alignment = .center
        accompanimentSwitch.addAction(UIAction { [weak self] _ in
            self?.accompanimentChanged()
        }, for: .valueChanged)

        originalButton.addAction(UIAction { [weak self] _ in
            PlayerService.shared.togglePlayPause()
            self?.refresh()
        }, for: .touchUpInside)
        recordButton.addAction(UIAction { [weak self] _ in self?.recordTapped() }, for: .touchUpInside)
        playbackButton.addAction(UIAction { [weak self] _ in self?.playbackTapped() }, for: .touchUpInside)
        playbackButton.isEnabled = false

        let buttonRow = UIStackView(arrangedSubviews: [originalButton, recordButton, playbackButton])
        buttonRow.axis = .horizontal
        buttonRow.spacing = 10
        buttonRow.distribution = .fillEqually

        GlassStyle.styleSegmented(presetControl)
        presetControl.selectedSegmentIndex = 1
        func sliderRow(_ title: String, _ slider: UISlider,
                       min: Float, max: Float, value: Float) -> UIStackView {
            slider.minimumValue = min
            slider.maximumValue = max
            slider.value = value
            // 正常尺寸圆钮（系统默认在新系统上过大）。
            let thumb = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { context in
                UIColor.white.setFill()
                context.cgContext.fillEllipse(in: CGRect(x: 1, y: 1, width: 18, height: 18))
                UIColor.black.withAlphaComponent(0.12).setStroke()
                context.cgContext.strokeEllipse(in: CGRect(x: 1.5, y: 1.5, width: 17, height: 17))
            }
            slider.setThumbImage(thumb, for: .normal)
            slider.setThumbImage(thumb, for: .highlighted)
            let row = UIStackView(arrangedSubviews: [
                extraMakeLabel(title, size: 14, weight: .semibold), slider,
            ])
            row.axis = .horizontal
            row.spacing = 12
            row.alignment = .center
            return row
        }
        accompanimentSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            PlayerService.shared.volume = self.accompanimentSlider.value
        }, for: .valueChanged)
        let shareButton = extraMakeButton("保存/分享录音", symbol: "square.and.arrow.up", prominent: false)
        shareButton.addAction(UIAction { [weak self] _ in self?.shareRecording() }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [
            songLabel, artistLabel, lyricCard, pitchView, totalScoreLabel, scoreLabel, buttonRow, statusLabel,
            presetControl,
            sliderRow("升降调", pitchSlider, min: -6, max: 6, value: 0),
            sliderRow("变速", speedSlider, min: 0.7, max: 1.3, value: 1),
            sliderRow("人声", vocalSlider, min: 0, max: 1, value: 0.9),
            sliderRow("伴奏", accompanimentSlider, min: 0, max: 1, value: PlayerService.shared.volume),
            shareButton,
            switchRow, accompanimentNote, roomNote,
        ])
        stack.axis = .vertical
        stack.spacing = 16
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -32),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -20),
        ])
        lineScorePopup.alpha = 0
        lineScorePopup.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(lineScorePopup)
        NSLayoutConstraint.activate([
            lineScorePopup.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            lineScorePopup.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 150),
        ])
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        refreshTimer?.invalidate()
        refreshTimer = nil
        if isRecording { stopRecording() }
        recordingPlayer?.stop()
        AudioSpectrum.setVocalReduction(0)
        accompanimentSwitch.isOn = false
    }

    private func refresh() {
        let player = PlayerService.shared
        guard let track = player.currentTrack else {
            songLabel.text = "暂无正在播放的歌曲"
            artistLabel.text = "先在任意页面播放一首歌，再回来跟唱"
            previousLyricLabel.text = ""
            currentLyricLabel.text = "歌词将在这里大字显示"
            nextLyricLabel.text = ""
            return
        }
        songLabel.text = track.name
        artistLabel.text = track.artistNames.isEmpty ? "未知歌手" : track.artistNames
        guard let lyrics = player.lyrics, lyrics.hasUsableLyrics else {
            previousLyricLabel.text = ""
            currentLyricLabel.text = "这首歌暂时没有可用歌词"
            nextLyricLabel.text = "可以先听原唱跟唱，或换一首有歌词的歌"
            return
        }
        let index = lyrics.activeIndex(at: player.progress) ?? 0
        if isRecording { updateLineScoring() }
        previousLyricLabel.text = index > 0 ? lyrics.lines[index - 1].text : ""
        currentLyricLabel.text = lyrics.lines[index].text
        nextLyricLabel.text = index + 1 < lyrics.lines.count ? lyrics.lines[index + 1].text : ""
    }

    private func accompanimentChanged() {
        if accompanimentSwitch.isOn {
            // 中置声道抵消，强度 0.85：人声明显变弱，低频保留。
            AudioSpectrum.setVocalReduction(0.85)
            statusLabel.text = AudioSpectrum.shared.vocalReductionAvailable
                ? "伴奏模式已开：原唱人声已削弱（非完美消除）"
                : "伴奏模式已开，但当前音源不支持音频处理（或单声道），可能听不出变化；换一首歌再试"
        } else {
            AudioSpectrum.setVocalReduction(0)
            statusLabel.text = "伴奏模式已关：原唱人声已恢复"
        }
    }

    private func recordTapped() {
        if isRecording {
            stopRecording()
            return
        }
        extraRequestRecordPermission { [weak self] granted in
            guard let self else { return }
            if granted {
                self.startRecording()
            } else {
                extraShowMicrophoneDenied(on: self)
            }
        }
    }

    private func startRecording() {
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try audioSession.setActive(true)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("uaena-karaoke-\(Int(Date().timeIntervalSince1970)).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ]
            let newRecorder = try AVAudioRecorder(url: url, settings: settings)
            newRecorder.delegate = self
            newRecorder.prepareToRecord()
            guard newRecorder.record() else {
                statusLabel.text = "录音启动失败，请重试"
                return
            }
            recorder = newRecorder
            recordingURL = url
            isRecording = true
            pitchSamples = []
            scoreLabel.text = ""
            totalScoreLabel.text = "累计 0 分 · 已唱 0 句"
            scoringLineIndex = nil
            linePitchSamples = []
            finishedLineScores = []
            startPitchDetection()
            recordButton.configuration?.title = "停止录音"
            statusLabel.text = "正在录音…跟着歌词唱吧"
        } catch {
            statusLabel.text = "录音启动失败：\(error.localizedDescription)"
        }
    }

    private func startPitchDetection() {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            let hz = karaokeDetectPitch(buffer)
            let midi = hz > 0 ? 69 + 12 * log2(hz / 440) : 0
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                self.pitchSamples.append(midi)
                if self.pitchSamples.count > 160 { self.pitchSamples.removeFirst() }
                self.pitchView.samples = self.pitchSamples
                self.linePitchSamples.append((PlayerService.shared.progress, midi))
                self.updateLineScoring()
            }
        }
        engine.prepare()
        try? engine.start()
        pitchEngine = engine
    }

    /// 逐句评分：歌词行切换时给上一句打分并弹出分数（全民K歌式）。
    /// 算法（娱乐评分，无原唱参考旋律）：有声比例 45% + 音高稳定性
    /// （相邻样本音高差）35% + 与歌词时间轴对齐度（首个有声样本离
    /// 句首的延迟）20%。
    private func updateLineScoring() {
        guard isRecording, let lyrics = PlayerService.shared.lyrics,
              lyrics.hasUsableLyrics else { return }
        let index = lyrics.activeIndex(at: PlayerService.shared.progress)
        if scoringLineIndex == nil {
            scoringLineIndex = index
            return
        }
        guard let current = scoringLineIndex, index != current else { return }
        if lyrics.lines.indices.contains(current) {
            finalizeLine(lyrics.lines[current])
        }
        scoringLineIndex = index
        if let index, lyrics.lines.indices.contains(index) {
            let lineStart = lyrics.lines[index].time
            linePitchSamples = linePitchSamples.filter { $0.progress >= lineStart }
        } else {
            linePitchSamples = []
        }
    }

    private func finalizeLine(_ line: LyricLine) {
        let samples = linePitchSamples.filter { $0.progress >= line.time - 0.3 && $0.progress <= line.end + 0.5 }
        let voiced = samples.filter { $0.midi > 0 }
        guard samples.count >= 4, !voiced.isEmpty else { return }
        let voicedRatio = Double(voiced.count) / Double(samples.count)
        var diffs: [Double] = []
        for i in 1..<voiced.count {
            diffs.append(min(abs(voiced[i].midi - voiced[i - 1].midi), 4))
        }
        let meanDiff = diffs.isEmpty ? 0 : diffs.reduce(0, +) / Double(diffs.count)
        let stability = max(0, 1 - meanDiff / 2.5)
        let firstVoicedDelay = max(0, (voiced.first?.progress ?? line.time) - line.time)
        let alignment = max(0, 1 - firstVoicedDelay / 2.0)
        let score = Int(min(100, max(0, voicedRatio * 45 + stability * 35 + alignment * 20)))
        finishedLineScores.append((line.text, score))
        let total = finishedLineScores.reduce(0) { $0 + $1.score }
        let average = total / max(finishedLineScores.count, 1)
        totalScoreLabel.text = "累计 \(total) 分 · 已唱 \(finishedLineScores.count) 句 · 平均 \(average) 分"
        let verdict = score >= 90 ? "完美" : score >= 80 ? "不错" : score >= 65 ? "加油" : "再接再厉"
        lineScorePopup.text = "\(score) 分 · \(verdict)"
        lineScorePopup.textColor = score >= 80 ? .systemGreen : score >= 65 ? .systemOrange : .secondaryLabel
        lineScorePopup.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
        UIView.animate(withDuration: 0.25) {
            self.lineScorePopup.alpha = 1
            self.lineScorePopup.transform = .identity
        } completion: { _ in
            UIView.animate(withDuration: 0.4, delay: 0.9) { self.lineScorePopup.alpha = 0 }
        }
    }

    private func stopPitchDetectionAndScore() {
        pitchEngine?.inputNode.removeTap(onBus: 0)
        pitchEngine?.stop()
        pitchEngine = nil
        // 收尾当前句，再出总成绩单（总分/评级/每句分数）。
        if let lyrics = PlayerService.shared.lyrics, lyrics.hasUsableLyrics,
           let current = scoringLineIndex, lyrics.lines.indices.contains(current) {
            finalizeLine(lyrics.lines[current])
            scoringLineIndex = nil
        }
        guard !finishedLineScores.isEmpty else {
            scoreLabel.text = "成绩单：录音太短或没检测到人声，再唱一段吧"
            return
        }
        let total = finishedLineScores.reduce(0) { $0 + $1.score }
        let average = total / finishedLineScores.count
        let grade = average >= 90 ? "S" : average >= 80 ? "A" : average >= 70 ? "B" : average >= 60 ? "C" : "D"
        totalScoreLabel.text = "累计 \(total) 分 · 已唱 \(finishedLineScores.count) 句 · 平均 \(average) 分"
        let lines = finishedLineScores.enumerated()
            .map { "第\($0.offset + 1)句 \($0.element.score)分：\($0.element.text)" }
            .joined(separator: "\n")
        scoreLabel.numberOfLines = 0
        scoreLabel.text = "成绩单：总分 \(total) · 平均 \(average) 分 · 评级 \(grade)（娱乐评分）\n\(lines)"
        RunLog.info(.playback, "K歌完成 总分\(total) 平均\(average) 评级\(grade) 句数\(finishedLineScores.count)")
    }

    private func shareRecording() {
        guard let recordingURL else {
            statusLabel.text = "还没有录音，先录一段再保存/分享"
            return
        }
        let controller = UIActivityViewController(
            activityItems: [recordingURL], applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = view
        present(controller, animated: true)
    }

    private func stopRecording() {
        stopPitchDetectionAndScore()
        recorder?.stop()
        recorder = nil
        isRecording = false
        recordButton.configuration?.title = "开始录音"
        playbackButton.isEnabled = recordingURL != nil
        statusLabel.text = "录音完成，点「回放录音」听听效果"
    }

    private func playbackTapped() {
        if let node = playbackNode, node.isPlaying {
            node.stop()
            playbackEngine?.stop()
            playbackNode = nil
            playbackButton.configuration?.title = "回放录音"
            return
        }
        guard let recordingURL else {
            statusLabel.text = "还没有录音，先录一段吧"
            return
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            let file = try AVAudioFile(forReading: recordingURL)
            let engine = AVAudioEngine()
            let node = AVAudioPlayerNode()
            let timePitch = AVAudioUnitTimePitch()
            timePitch.pitch = pitchSlider.value * 100
            timePitch.rate = speedSlider.value
            let reverb = AVAudioUnitReverb()
            switch presetControl.selectedSegmentIndex {
            case 1: reverb.loadFactoryPreset(.mediumHall); reverb.wetDryMix = 35
            case 2: reverb.loadFactoryPreset(.smallRoom); reverb.wetDryMix = 18
            case 3: reverb.loadFactoryPreset(.largeHall); reverb.wetDryMix = 55
            default: reverb.wetDryMix = 0
            }
            engine.attach(node)
            engine.attach(timePitch)
            engine.attach(reverb)
            engine.connect(node, to: timePitch, format: file.processingFormat)
            engine.connect(timePitch, to: reverb, format: file.processingFormat)
            engine.connect(reverb, to: engine.mainMixerNode, format: file.processingFormat)
            engine.mainMixerNode.outputVolume = vocalSlider.value
            try engine.start()
            node.scheduleFile(file, at: nil) { [weak self] in
                Task { @MainActor [weak self] in
                    self?.playbackButton.configuration?.title = "回放录音"
                    self?.playbackNode = nil
                    self?.playbackEngine?.stop()
                }
            }
            node.play()
            playbackEngine = engine
            playbackNode = node
            playbackButton.configuration?.title = "停止回放"
            statusLabel.text = "正在回放（混响预设/升降调/变速作用于录音回放；原唱升降调播放引擎暂不支持）"
        } catch {
            statusLabel.text = "回放失败：\(error.localizedDescription)"
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, !flag else { return }
            self.statusLabel.text = "录音未成功完成，请重试"
            self.playbackButton.isEnabled = false
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.playbackButton.configuration?.title = "回放录音"
        }
    }
}

// MARK: - 4. 喜马拉雅相声专区

/// 喜马拉雅相声专辑（只取相声关键词的公开搜索结果）。
private struct XimalayaAlbum {
    var id: Int64
    var title: String
    var cover: String?
    var playCount: Int64
    var nickname: String
    var trackCount: Int
    var isPaid: Bool
    var year: Int?
}

/// 喜马拉雅相声曲目；playURL 为空表示付费或接口未给出免费地址，不绕过。
private struct XimalayaTrack {
    var id: Int64
    var title: String
    var duration: Double
    var playURL: String?
    var isPaid: Bool
    var playCount: Int64
}

/// 喜马拉雅公开接口（实测 2026-12-11）：
/// - 专辑搜索 search.ximalaya.com/front/v1?core=album&kw=相声 可用；
/// - 专辑曲目 www.ximalaya.com/revision/play/album 返回空列表、
///   revision/album/v1/getTracksList 需要登录，均不可用；
/// - mobile.ximalaya.com/mobile/others/ca/album/track/{id}/true/{page}/{size}
///   可用，曲目含 playPathAacv224 / playUrl64 等免费地址（http 升级 https 后可播）。
/// 账号手机登录优先、PC 扫码备选（XimalayaAccountStore）；官方未开放收听时长
/// 上报接口，听相声只做本地统计，界面如实说明，不假装同步。
/// 播放与音乐共用同一播放器/迷你条/播放页（直链进统一队列）。
@MainActor
final class XimalayaCrosstalkViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let statusLabel = extraMakeLabel("正在加载相声专辑…", size: 14,
                                             color: .secondaryLabel, alignment: .center)
    private let noteLabel = extraMakeLabel(
        "数据与播放源来自喜马拉雅官方接口；点上方按钮用手机登录喜马拉雅账号。官方未开放收听时长上报，听相声只做本地统计。付费内容不提供播放。滚动到底自动加载更多。",
        size: 12, color: .secondaryLabel, alignment: .center)
    private let loginButton = extraMakeButton("登录喜马拉雅账号", prominent: true)
    private let loadMoreButton = extraMakeButton("加载更多专辑", prominent: false)

    private var albums: [XimalayaAlbum] = []
    private var page = 1
    private var isLoading = false
    private var hasMore = true

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "郭德纲于谦相声"
        extraInstallGradient(on: self)
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "album")
        tableView.rowHeight = 92
        tableView.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        loadMoreButton.translatesAutoresizingMaskIntoConstraints = false
        loadMoreButton.addAction(UIAction { [weak self] _ in self?.loadAlbums(reset: false) },
                                 for: .touchUpInside)
        // 滚动自动加载（不用点大按钮）；按钮默认隐藏，设置里可打开。
        loadMoreButton.isHidden = !SettingsManager.shared.showXimalayaLoadMoreButton
        // 列表占满整屏：说明与加载按钮进表尾，不再固定在半屏处把
        // 卡片裁成半截；顶部留白让首张卡片完整露出。
        tableView.contentInset.top = 8
        tableView.contentInset.bottom = 16
        tableView.verticalScrollIndicatorInsets.bottom = tableView.contentInset.bottom
        loginButton.addAction(UIAction { [weak self] _ in self?.openLogin() },
                              for: .touchUpInside)
        installTableHeaderFooter()
        view.addSubview(tableView)
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])
        navigationItem.rightBarButtonItems = (navigationItem.rightBarButtonItems ?? []) + [
            UIBarButtonItem(title: "排序", primaryAction: UIAction { [weak self] _ in self?.cycleSort() }),
        ]
        loadAlbums(reset: true)
    }

    /// 表头放显眼的喜马拉雅登录入口，表尾放加载按钮与说明文字，
    /// 都随列表滚动，不固定悬浮裁切卡片。
    private func installTableHeaderFooter() {
        // 顶部不挂登录提示条（用户要求去掉）；未登录时导航栏小按钮入口，
        // 已登录状态只在账号管理里看。
        tableView.tableHeaderView = nil

        let footer = UIView(frame: CGRect(x: 0, y: 0, width: view.bounds.width, height: 120))
        loadMoreButton.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(loadMoreButton)
        footer.addSubview(noteLabel)
        NSLayoutConstraint.activate([
            loadMoreButton.topAnchor.constraint(equalTo: footer.topAnchor, constant: 8),
            loadMoreButton.centerXAnchor.constraint(equalTo: footer.centerXAnchor),
            noteLabel.topAnchor.constraint(equalTo: loadMoreButton.bottomAnchor, constant: 10),
            noteLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 16),
            noteLabel.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -16),
            noteLabel.bottomAnchor.constraint(equalTo: footer.bottomAnchor, constant: -12),
        ])
        tableView.tableFooterView = footer
    }

    private func refreshLoginButton() {
        let loggedIn = !(XimalayaAccountStore.nickname ?? "").isEmpty
        var items = (navigationItem.rightBarButtonItems ?? [])
            .filter { $0.accessibilityIdentifier != "ximalaya-login" }
        if !loggedIn {
            let item = UIBarButtonItem(
                title: String(localized: "喜马拉雅登录"),
                primaryAction: UIAction { [weak self] _ in self?.openLogin() })
            item.accessibilityIdentifier = "ximalaya-login"
            items.append(item)
        }
        navigationItem.rightBarButtonItems = items
    }

    private func openLogin() {
        let login = XimalayaLoginViewController()
        login.onLoginFinished = { [weak self] in self?.refreshLoginButton() }
        let nav = UINavigationController(rootViewController: login)
        present(nav, animated: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshLoginButton()
    }

    private var sortMode = 0  // 0 热度 1 年份 2 名称
    private func cycleSort() {
        sortMode = (sortMode + 1) % 3
        applySort()
        let names = ["按热度排序", "按年份排序（新到旧，年份未知在最后）", "按名称排序"]
        statusLabel.isHidden = false
        statusLabel.text = names[sortMode]
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if !(self?.albums.isEmpty ?? true) { self?.statusLabel.isHidden = true }
        }
    }

    private func applySort() {
        switch sortMode {
        case 1:
            albums.sort { ($0.year ?? 0, $0.playCount) > ($1.year ?? 0, $1.playCount) }
        case 2:
            albums.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        default:
            albums.sort { $0.playCount > $1.playCount }
        }
        tableView.reloadData()
    }

    private func loadAlbums(reset: Bool) {
        guard !isLoading else { return }
        if reset {
            page = 1
            hasMore = true
        }
        guard hasMore else { return }
        isLoading = true
        loadMoreButton.isEnabled = false
        if albums.isEmpty { statusLabel.isHidden = false }
        let requestPage = page
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isLoading = false
                self.loadMoreButton.isEnabled = self.hasMore
            }
            do {
                let fetched = try await Self.fetchAlbums(page: requestPage)
                if reset { self.albums = fetched } else { self.albums.append(contentsOf: fetched) }
                self.hasMore = fetched.count >= 20
                self.page = requestPage + 1
                self.statusLabel.isHidden = !self.albums.isEmpty
                self.statusLabel.text = self.albums.isEmpty ? "暂时没有找到相声专辑，稍后再试" : ""
                self.loadMoreButton.isHidden = !self.hasMore
                    || !SettingsManager.shared.showXimalayaLoadMoreButton
                self.applySort()
            } catch {
                self.statusLabel.isHidden = false
                self.statusLabel.text = "加载失败：\(error.localizedDescription)\n下拉或继续滚动重试"
                self.loadMoreButton.isHidden = !SettingsManager.shared.showXimalayaLoadMoreButton
            }
        }
    }

    private static func fetchAlbums(page: Int) async throws -> [XimalayaAlbum] {
        // 只收郭德纲于谦：双关键词合并去重，再严格过滤标题/主播。
        var merged: [XimalayaAlbum] = []
        var seen = Set<Int64>()
        for keyword in ["郭德纲于谦", "郭德纲相声"] {
            for album in try await fetchAlbums(page: page, keyword: keyword)
            where seen.insert(album.id).inserted {
                merged.append(album)
            }
        }
        return merged
    }

    private static func fetchAlbums(page: Int, keyword: String) async throws -> [XimalayaAlbum] {
        var components = URLComponents(string: "https://search.ximalaya.com/front/v1")
        components?.queryItems = [
            URLQueryItem(name: "core", value: "album"),
            URLQueryItem(name: "kw", value: keyword),
            URLQueryItem(name: "page", value: "\(page)"),
            URLQueryItem(name: "rows", value: "30"),
            URLQueryItem(name: "condition", value: "relation"),
            URLQueryItem(name: "device", value: "iPhone"),
        ]
        guard let url = components?.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let docs = response["docs"] as? [[String: Any]] else {
            throw URLError(.cannotParseResponse)
        }
        return docs.compactMap { doc in
            guard let id = extraInt64(doc["id"]) else { return nil }
            let rawTitle = (doc["title"] as? String) ?? "未命名专辑"
            let title = rawTitle.replacingOccurrences(of: "<em>", with: "")
                .replacingOccurrences(of: "</em>", with: "")
            let nickname = (doc["nickname"] as? String) ?? ""
            // 其他人一律不要：标题或主播须含郭德纲/于谦。
            guard title.contains("郭德纲") || title.contains("于谦")
                    || nickname.contains("郭德纲") || nickname.contains("于谦") else { return nil }
            let yearText = (doc["last_uptrack_at"] as? String).map { String($0.prefix(4)) }
            return XimalayaAlbum(
                id: id,
                title: title,
                cover: doc["cover_path"] as? String,
                playCount: extraInt64(doc["play"]) ?? 0,
                nickname: nickname,
                trackCount: Int(extraInt64(doc["tracks"]) ?? 0),
                isPaid: (doc["is_paid"] as? Bool) ?? false,
                year: yearText.flatMap(Int.init))
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        albums.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "album", for: indexPath)
        let album = albums[indexPath.row]
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }

        let card = ExtraGlassCardView()
        card.translatesAutoresizingMaskIntoConstraints = false
        let cover = UIImageView()
        cover.contentMode = .scaleAspectFill
        cover.clipsToBounds = true
        cover.layer.cornerRadius = 12
        cover.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        cover.translatesAutoresizingMaskIntoConstraints = false
        ExtraImageLoader.load(album.cover, into: cover)
        let paidMark = album.isPaid ? " · 付费专辑" : " · 免费"
        let yearMark = album.year.map { " · \($0)年" } ?? " · 年份未知"
        let titleLabel = extraMakeLabel(album.title, size: 15, weight: .semibold, lines: 2)
        let metaLabel = extraMakeLabel(
            "\(album.nickname) · 播放 \(extraFormatPlayCount(album.playCount)) · \(album.trackCount) 集\(yearMark)\(paidMark)",
            size: 12, color: .secondaryLabel, lines: 1)
        let textStack = UIStackView(arrangedSubviews: [titleLabel, metaLabel])
        textStack.axis = .vertical
        textStack.spacing = 5
        textStack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(cover)
        card.contentView.addSubview(textStack)
        cell.contentView.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 5),
            card.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -5),
            card.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            cover.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 10),
            cover.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -10),
            cover.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 10),
            cover.widthAnchor.constraint(equalToConstant: 62),
            textStack.leadingAnchor.constraint(equalTo: cover.trailingAnchor, constant: 12),
            textStack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -12),
            textStack.centerYAnchor.constraint(equalTo: card.contentView.centerYAnchor),
        ])
        return cell
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // 滚到接近底部自动加载下一页，不用点按钮。
        let threshold = scrollView.contentSize.height - scrollView.bounds.height * 1.5
        if scrollView.contentOffset.y > threshold, hasMore, !isLoading, !albums.isEmpty {
            loadAlbums(reset: false)
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let album = albums[indexPath.row]
        navigationController?.pushViewController(
            XimalayaAlbumTracksViewController(album: album), animated: true)
    }
}

/// 相声专辑曲目页：与音乐共用同一播放器——点曲目把本专辑可播
/// 曲目进统一播放队列（直链注册表），迷你条/播放页/切集/倍速/
/// 定时关闭都走 PlayerService，不再有独立相声播放条。
/// 滚动到底自动加载下一页；「加载更多」大按钮默认隐藏，
/// 设置「相声页显示加载更多按钮」打开才显示。
@MainActor
private final class XimalayaAlbumTracksViewController: UIViewController,
    UITableViewDataSource, UITableViewDelegate {
    private let album: XimalayaAlbum
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let statusLabel = extraMakeLabel("正在加载曲目…", size: 14,
                                             color: .secondaryLabel, alignment: .center)
    private let loadMoreButton = extraMakeButton("加载更多曲目", prominent: false)

    private var tracks: [XimalayaTrack] = []
    private var page = 1
    private var isLoading = false
    private var hasMore = true

    init(album: XimalayaAlbum) {
        self.album = album
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 相声曲目在统一队列里的负 id（与喜马拉雅曲目 id 稳定映射）。
    private func queueTrackID(for track: XimalayaTrack) -> Int {
        -Int(track.id % 1_900_000_000) - 100_000_000
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = album.title
        extraInstallGradient(on: self)
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "track")
        tableView.rowHeight = 68
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.contentInset.top = 8
        tableView.contentInset.bottom = 16
        tableView.verticalScrollIndicatorInsets.bottom = tableView.contentInset.bottom
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        loadMoreButton.translatesAutoresizingMaskIntoConstraints = false
        loadMoreButton.isHidden = !SettingsManager.shared.showXimalayaLoadMoreButton
        loadMoreButton.addAction(UIAction { [weak self] _ in self?.loadTracks(reset: false) },
                                 for: .touchUpInside)
        // 加载按钮进表尾随滚动，不悬浮裁切曲目卡片。
        let footer = UIView(frame: CGRect(x: 0, y: 0, width: view.bounds.width, height: 64))
        loadMoreButton.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(loadMoreButton)
        NSLayoutConstraint.activate([
            loadMoreButton.centerXAnchor.constraint(equalTo: footer.centerXAnchor),
            loadMoreButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])
        tableView.tableFooterView = footer
        view.addSubview(tableView)
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
        ])
        loadTracks(reset: true)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let threshold = scrollView.contentSize.height - scrollView.bounds.height * 1.5
        if scrollView.contentOffset.y > threshold, hasMore, !isLoading, !tracks.isEmpty {
            loadTracks(reset: false)
        }
    }

    private func loadTracks(reset: Bool) {
        guard !isLoading else { return }
        if reset {
            page = 1
            hasMore = true
        }
        guard hasMore else { return }
        isLoading = true
        loadMoreButton.isEnabled = false
        if tracks.isEmpty { statusLabel.isHidden = false }
        let requestPage = page
        let albumID = album.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isLoading = false
                self.loadMoreButton.isEnabled = self.hasMore
            }
            do {
                let fetched = try await Self.fetchTracks(albumID: albumID, page: requestPage)
                if reset { self.tracks = fetched } else { self.tracks.append(contentsOf: fetched) }
                self.hasMore = fetched.count >= 30
                self.page = requestPage + 1
                self.statusLabel.isHidden = !self.tracks.isEmpty
                self.statusLabel.text = self.tracks.isEmpty
                    ? "这个专辑暂时没有可播曲目，可能已下架或需要付费" : ""
                self.loadMoreButton.isHidden = !self.hasMore
                    || !SettingsManager.shared.showXimalayaLoadMoreButton
                self.tableView.reloadData()
            } catch {
                self.statusLabel.isHidden = false
                self.statusLabel.text = "曲目加载失败：\(error.localizedDescription)\n继续滚动重试"
                self.loadMoreButton.isHidden = !SettingsManager.shared.showXimalayaLoadMoreButton
            }
        }
    }

    private static func fetchTracks(albumID: Int64, page: Int) async throws -> [XimalayaTrack] {
        let urlString = "https://mobile.ximalaya.com/mobile/others/ca/album/track/\(albumID)/true/\(page)/30"
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tracksObject = root["tracks"] as? [String: Any],
              let list = tracksObject["list"] as? [[String: Any]] else {
            throw URLError(.cannotParseResponse)
        }
        return list.compactMap { item in
            guard let id = extraInt64(item["trackId"]) else { return nil }
            let candidates = ["playPathAacv224", "playPathHq", "playPathAacv164", "playUrl64", "playUrl32"]
            let playURL = candidates
                .compactMap { item[$0] as? String }
                .first { !$0.isEmpty }
                .map(extraHTTPS)
            return XimalayaTrack(
                id: id,
                title: (item["title"] as? String) ?? "未命名曲目",
                duration: (item["duration"] as? NSNumber)?.doubleValue ?? 0,
                playURL: playURL,
                isPaid: (item["isPaid"] as? Bool) ?? false,
                playCount: extraInt64(item["playtimes"]) ?? 0)
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        tracks.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "track", for: indexPath)
        let track = tracks[indexPath.row]
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }

        let card = ExtraGlassCardView()
        card.translatesAutoresizingMaskIntoConstraints = false
        let isCurrent = PlayerService.shared.currentTrack?.id == queueTrackID(for: track)
        let titleLabel = extraMakeLabel(
            (isCurrent ? "▶ " : "") + track.title,
            size: 15, weight: isCurrent ? .bold : .regular, lines: 1)
        let paidMark = track.isPaid ? " · 付费" : (track.playURL == nil ? " · 暂无免费地址" : "")
        let metaLabel = extraMakeLabel(
            "\(extraFormatDuration(track.duration)) · 播放 \(extraFormatPlayCount(track.playCount))\(paidMark)",
            size: 12, color: .secondaryLabel, lines: 1)
        let textStack = UIStackView(arrangedSubviews: [titleLabel, metaLabel])
        textStack.axis = .vertical
        textStack.spacing = 4
        textStack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(textStack)
        cell.contentView.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 4),
            card.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -4),
            card.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            textStack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -10),
            textStack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 14),
            textStack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -14),
        ])
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        play(tracks[indexPath.row])
    }

    /// 进统一播放队列：本专辑全部可播曲目成队列（可切集），
    /// 直链登记后由 PlayerService 播放，迷你条/播放页与音乐一致。
    private func play(_ track: XimalayaTrack) {
        guard track.playURL != nil else {
            extraShowAlert(on: self, title: "这一集暂时不能播",
                           message: track.isPaid
                               ? "这是付费内容，本页不绕过付费，请在喜马拉雅官方 App 内收听。"
                               : "接口没有给出免费播放地址，换一集试试。")
            return
        }
        var queue: [Track] = []
        var start: Track?
        for item in tracks {
            guard let playURL = item.playURL, let url = URL(string: playURL) else { continue }
            let id = queueTrackID(for: item)
            DirectStreamRegistry.register(trackID: id, url: url)
            let queueTrack = Track(
                id: id, name: item.title,
                artists: [ArtistRef(id: 0, name: "郭德纲 于谦")],
                album: AlbumRef(id: 0, name: album.title, picUrl: album.cover.map(extraHTTPS)),
                durationMS: Int(item.duration * 1000))
            queue.append(queueTrack)
            if item.id == track.id { start = queueTrack }
        }
        guard let start else { return }
        PlayerService.shared.play(tracks: queue, source: .none, startAt: start)
        XimalayaAccountStore.noteListening(trackTitle: track.title, seconds: 0)
        statusLabel.isHidden = true
        tableView.reloadData()
    }
}

/// JSON 数值字段容错读取（Int / Double / 字符串都可能出现）。
private func extraInt64(_ value: Any?) -> Int64? {
    if let number = value as? NSNumber { return number.int64Value }
    if let string = value as? String { return Int64(string) }
    return nil
}
#endif
