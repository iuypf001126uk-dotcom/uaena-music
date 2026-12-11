import Foundation

/// GitHub 音源仓库订阅：预置 pdone/lx-music-source（用户要求内置），
/// 可添加/删除其他仓库、手动立即更新、定时自动更新。脚本仍由用户
/// 订阅拉取、在沙盒运行；关闭或删除订阅即停止更新，已导入音源保留。
@MainActor
final class SourceSubscriptionStore: ObservableObject {
    static let shared = SourceSubscriptionStore()

    struct Subscription: Codable, Identifiable, Equatable {
        var repo: String            // owner/name
        var isEnabled: Bool = true
        var autoUpdate: Bool = true
        var lastCommitSHA: String?
        var lastCheckedAt: Date?
        var lastUpdatedCount: Int = 0
        var id: String { repo }
    }

    @Published private(set) var subscriptions: [Subscription] = []
    @Published private(set) var isUpdating = false
    @Published private(set) var lastMessage: String?

    /// 自动更新周期（小时），默认每天一次。
    var autoUpdateIntervalHours: Int {
        get { UserDefaults.standard.integer(forKey: Self.intervalKey).nonZero ?? 24 }
        set { UserDefaults.standard.set(newValue, forKey: Self.intervalKey) }
    }

    private static let storageKey = "sourceSubscriptions.v1"
    private static let seededKey = "sourceSubscriptions.seededPreset"
    private static let intervalKey = "sourceSubscriptions.intervalHours"
    static let presetRepo = "pdone/lx-music-source"

    /// 预置 19 个音源清单（用户 2026-12-12 W 音乐源汇总核对）：
    /// 目录 → 显示名。ikun/六音在仓库 archive/ 下，其余在根目录。
    /// 拉取走 jsDelivr 镜像（国内 raw.githubusercontent 不稳），
    /// 失败回退 raw；综合搜索固定音源列表含全部 19 个。
    static let presetSources: [(folder: String, path: String, name: String)] = [
        ("changqing", "changqing/latest.js", "长青SVIP"),
        ("feichangdao", "feichangdao/latest.js", "非常刀"),
        ("fish", "fish/latest.js", "fish_music"),
        ("flower", "flower/latest.js", "野花"),
        ("grass", "grass/latest.js", "野草"),
        ("helloworld", "helloworld/latest.js", "Hello World"),
        ("huanyin", "huanyin/latest.js", "幻音"),
        ("huibq", "huibq/latest.js", "Huibq"),
        ("hyw", "hyw/latest.js", "HYW公益版"),
        ("ikun", "archive/ikun/latest.js", "ikun"),
        ("jiexiang", "jiexiang/latest.js", "杰翔聚合"),
        ("juhe", "juhe/latest.js", "聚合API(CF)"),
        ("qdy", "qdy/latest.js", "全豆要"),
        ("qingliang", "qingliang/latest.js", "轻量"),
        ("sixyin", "archive/sixyin/latest.js", "六音"),
        ("suyin", "suyin/latest.js", "溯音"),
        ("xinghai", "xinghai/latest.js", "星海"),
        ("xinglan", "xinglan/latest.js", "星澜"),
        ("yuningxi", "yuningxi/latest.js", "lx-玉宁熙-Pro"),
    ]

    private init() {
        load()
        if !UserDefaults.standard.bool(forKey: Self.seededKey) {
            UserDefaults.standard.set(true, forKey: Self.seededKey)
            if !subscriptions.contains(where: { $0.repo == Self.presetRepo }) {
                subscriptions.insert(Subscription(repo: Self.presetRepo), at: 0)
                save()
            }
        }
    }

    func add(repo raw: String) {
        let repo = raw.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "https://github.com/", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard repo.split(separator: "/").count == 2,
              !subscriptions.contains(where: { $0.repo == repo }) else { return }
        subscriptions.append(Subscription(repo: repo))
        save()
    }

    func remove(repo: String) {
        subscriptions.removeAll { $0.repo == repo }
        save()
    }

    func setEnabled(_ enabled: Bool, repo: String) {
        guard let i = subscriptions.firstIndex(where: { $0.repo == repo }) else { return }
        subscriptions[i].isEnabled = enabled
        save()
    }

    func setAutoUpdate(_ on: Bool, repo: String) {
        guard let i = subscriptions.firstIndex(where: { $0.repo == repo }) else { return }
        subscriptions[i].autoUpdate = on
        save()
    }

    /// 启动时调用：到期的自动更新订阅逐个更新。
    func updateDueSubscriptions() async {
        let interval = TimeInterval(autoUpdateIntervalHours * 3600)
        for sub in subscriptions where sub.isEnabled && sub.autoUpdate {
            if let last = sub.lastCheckedAt, Date().timeIntervalSince(last) < interval { continue }
            await update(repo: sub.repo)
        }
    }

    /// 拉取仓库根目录的 .js 音源脚本清单与最新提交，逐个导入/更新。
    /// 更新已有音源时保留其启用开关状态。
    func update(repo: String) async {
        guard !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }
        do {
            let sha = try? await latestCommitSHA(repo: repo)
            let files = repo == Self.presetRepo ? Self.presetFiles() : try await scriptFiles(repo: repo)
            var changed = 0
            for file in files {
                guard let text = try? await downloadWithFallback(file) else { continue }
                if CustomSourceStore.shared.upsertScript(text, originURL: file.downloadURL,
                                                         fallbackName: file.name) {
                    changed += 1
                }
            }
            if let i = subscriptions.firstIndex(where: { $0.repo == repo }) {
                subscriptions[i].lastCommitSHA = sha
                subscriptions[i].lastCheckedAt = Date()
                subscriptions[i].lastUpdatedCount = changed
                save()
            }
            lastMessage = String(localized: "\(repo) 更新完成：\(changed) 个音源有变化")
        } catch {
            lastMessage = String(localized: "\(repo) 更新失败：\(error.localizedDescription)")
        }
    }

    // MARK: - GitHub API

    private struct RepoFile { let name: String; let downloadURL: URL; var fallbackURL: URL? }

    /// 预置清单 → jsDelivr 镜像为主、raw 兜底。
    private static func presetFiles() -> [RepoFile] {
        presetSources.compactMap { source in
            guard let mirror = URL(string: "https://cdn.jsdelivr.net/gh/\(presetRepo)@main/\(source.path)"),
                  let raw = URL(string: "https://raw.githubusercontent.com/\(presetRepo)/main/\(source.path)")
            else { return nil }
            return RepoFile(name: source.name, downloadURL: mirror, fallbackURL: raw)
        }
    }

    private func downloadWithFallback(_ file: RepoFile) async throws -> String {
        do { return try await download(file.downloadURL) }
        catch {
            guard let fallback = file.fallbackURL else { throw error }
            return try await download(fallback)
        }
    }

    private func latestCommitSHA(repo: String) async throws -> String? {
        let url = URL(string: "https://api.github.com/repos/\(repo)/commits?per_page=1")!
        let data = try await downloadData(url)
        let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        return list?.first?["sha"] as? String
    }

    private func scriptFiles(repo: String) async throws -> [RepoFile] {
        // Recursive tree: pdone/lx-music-source keeps each source in its
        // own folder (changqing/latest.js …); the repo root has no .js,
        // so a root-only listing imported zero sources.
        let url = URL(string: "https://api.github.com/repos/\(repo)/git/trees/HEAD?recursive=1")!
        let data = try await downloadData(url)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let tree = object?["tree"] as? [[String: Any]] ?? []
        return tree.compactMap { entry in
            // 只取每个音源的 latest.js（pdone 共 19 个，含 archive/ikun、
            // archive/sixyin 两个归档音源，全部纳入默认启用参与竞速）。
            guard let path = entry["path"] as? String, path.hasSuffix("/latest.js"),
                  let downloadURL = URL(string: "https://raw.githubusercontent.com/\(repo)/HEAD/\(path)") else { return nil }
            let folder = path.split(separator: "/").dropLast().last.map(String.init)
            let file = path.split(separator: "/").last.map(String.init) ?? path
            return RepoFile(name: folder ?? String(file.dropLast(3)), downloadURL: downloadURL)
        }
    }

    private func download(_ url: URL) async throws -> String {
        let data = try await downloadData(url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CustomSourceError.notText
        }
        return text
    }

    private func downloadData(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("UaenaMusic", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw URLError(.badServerResponse)
        }
        return data
    }

    // MARK: - Persistence

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([Subscription].self, from: data) else { return }
        subscriptions = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(subscriptions) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

private extension Int {
    var nonZero: Int? { self == 0 ? nil : self }
}

/// 音源成功率/延迟统计（本地持久），供列表显示与智能排序。
enum SourceStats {
    struct Entry: Codable {
        var attempts = 0
        var successes = 0
        var totalLatencyMS = 0
        /// Most recent test outcome: sorting/display use this, not the
        /// cumulative average (which barely moved and ranked failures,
        /// average 0, first).
        var lastLatencyMS: Int?
        var lastSuccess: Bool?
        var successRate: Double { attempts == 0 ? 0 : Double(successes) / Double(attempts) }
        var averageLatencyMS: Int { successes == 0 ? 0 : totalLatencyMS / successes }
        /// Sort key: last successful latency; failures/untested last.
        var sortLatencyMS: Int {
            if lastSuccess == true, let lastLatencyMS { return lastLatencyMS }
            if lastSuccess == nil, successes > 0 { return averageLatencyMS }
            return .max
        }
        /// The latency the list shows — the very field sorting uses, so
        /// the displayed number can never disagree with the order.
        /// `nil` for failed/untested (shown as 测速失败/未测速, sorted last).
        var displayLatencyMS: Int? {
            sortLatencyMS == .max ? nil : sortLatencyMS
        }
    }

    private static let key = "sourceStats.v1"
    private static let lock = NSLock()

    static func record(sourceID: String, success: Bool, latencyMS: Int) {
        lock.lock(); defer { lock.unlock() }
        var all = load()
        var entry = all[sourceID] ?? Entry()
        entry.attempts += 1
        entry.lastLatencyMS = max(0, latencyMS)
        entry.lastSuccess = success
        if success {
            entry.successes += 1
            entry.totalLatencyMS += max(0, latencyMS)
        }
        all[sourceID] = entry
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func entry(sourceID: String) -> Entry? { load()[sourceID] }

    /// One consistent snapshot of every entry, for sorting: per-comparison
    /// `entry` reads let a concurrent record change keys mid-sort.
    static func allEntries() -> [String: Entry] { load() }

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }

    private static func load() -> [String: Entry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return decoded
    }
}
