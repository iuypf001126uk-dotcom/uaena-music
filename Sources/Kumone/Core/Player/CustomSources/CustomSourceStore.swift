import Combine
import Foundation

/// One imported custom source as the settings UI shows it.
struct CustomSourceItem: Identifiable, Hashable {
    enum Status: Hashable {
        /// Not started yet this launch.
        case unknown
        /// Started; serves `musicUrl` for these LX sources (`wy`, `kw`, …).
        case ready(sources: [String])
        /// Failed to start.
        case failed(String)
    }

    let id: String
    /// The id unblock and the source order use: `custom:<id>`.
    let sourceID: AudioSourceID
    let metadata: CustomSourceMetadata
    let isEnabled: Bool
    let importedAt: Date
    /// Where it was downloaded from, for an http(s) import.
    let originURL: URL?
    let status: Status
    /// A verify/测速 for this source is in flight right now; the list shows
    /// 正在测速 instead of the previous run's (stale) latency.
    let isVerifying: Bool
    /// LX platform code (`wy`, `kw`, …) → quality keys it declared, from
    /// the last successful start; empty until the script has run. The
    /// list shows 支持平台 · 最高音质 from this.
    let qualitysBySource: [String: [String]]
    /// The latest failure (start-up or request), cleared by a success.
    let lastError: String?
    /// What the script announced with `lx.send('updateAlert', …)`.
    let updateAlert: CustomSourceScript.UpdateAlert?
}

/// A row of the combined source list: built-in and custom sources in the
/// order unblock asks them.
struct AudioSourceEntry: Identifiable, Hashable {
    let id: AudioSourceID
    let displayName: String
    let isEnabled: Bool
    /// 说明副标题（内置源用；自定义源的完整信息在 item.listSubtitle）。
    let subtitle: String?
    var isCustom: Bool { !id.isBuiltIn }
}

/// Where the built-in source switches and the combined order live
/// (`SettingsManager` in the app).
@MainActor
protocol AudioSourcePreferences: AnyObject {
    var enabledAudioSourceIDs: Set<AudioSourceID> { get set }
    var audioSourceOrder: [AudioSourceID] { get set }
}

/// The imported LX Music custom sources: what the settings UI binds to and
/// what unblock draws its custom providers from.
@MainActor
final class CustomSourceStore: ObservableObject {
    static let shared = CustomSourceStore()

    /// Custom sources in unblock order.
    @Published private(set) var items: [CustomSourceItem] = []

    let runtime: CustomSourceRuntime
    private let library: CustomSourceLibrary
    private let preferences: AudioSourcePreferences
    private let downloadSession: URLSession
    private let songLookup: any CustomSourceSongLookup
    private var records: [CustomSourceRecord]
    private var statuses: [String: CustomSourceItem.Status] = [:]
    /// Sources with a verify in flight (测速中), for the list and sorting.
    private var verifyingIDs: Set<String> = []
    /// In-flight verifies by source id, so concurrent verify calls for the
    /// same source join one run instead of evicting each other's script
    /// and recording competing latencies after a sort.
    private var verifyTasks: [String: (token: UUID, task: Task<CustomSourceItem.Status, Never>)] = [:]
    /// >0 inside `speedTestAllAndSort`; each result then re-sorts at once.
    private var speedTestBatchDepth = 0
    /// Set when verifies overlap (the settings 一键测速 fires them in
    /// parallel): the batch re-sorts as each result lands, not only at
    /// the end, so the list is never left showing fresh latencies in the
    /// old order. Cleared when the last overlapping verify finishes.
    private var concurrentVerifyBatch = false
    /// Whether a batch 测速 is running (explicit or overlapping verifies).
    @Published private(set) var isSpeedTesting = false
    private var errors: [String: String] = [:]
    private var qualitysByID: [String: [String: [String]]] = [:]
    private var updateAlerts: [String: CustomSourceScript.UpdateAlert] = [:]
    private var cancellables: Set<AnyCancellable> = []

    /// Download limit for an http(s) import.
    static let downloadTimeout: TimeInterval = 20

    init(
        library: CustomSourceLibrary = .standard,
        preferences: AudioSourcePreferences? = nil,
        configuration: CustomSourceScript.Configuration = .standard,
        initFailureCooldown: TimeInterval = 60,
        downloadSession: URLSession = .shared,
        songLookup: any CustomSourceSongLookup = BuiltInSongLookup()
    ) {
        let relay = EventRelay()
        self.library = library
        self.preferences = preferences ?? SettingsManager.shared
        self.downloadSession = downloadSession
        self.songLookup = songLookup
        self.runtime = CustomSourceRuntime(
            configuration: configuration,
            initFailureCooldown: initFailureCooldown,
            loader: { record in try library.readScript(id: record.id) },
            eventHandler: { event in
                Task { @MainActor in relay.store?.apply(event) }
            }
        )
        self.records = library.loadRecords()
        relay.store = self
        rebuildItems()
        // Enabled sources start automatically at launch so the list shows
        // 已启动/可用平台 instead of sitting at 未启动 until first use.
        let enabledIDs = records.filter(\.isEnabled).map(\.id)
        if !enabledIDs.isEmpty {
            Task { @MainActor [weak self] in
                for id in enabledIDs { await self?.verify(id: id) }
            }
        }

        if let settings = self.preferences as? SettingsManager {
            settings.$enabledAudioSourceIDs.map { _ in () }
                .merge(with: settings.$audioSourceOrder.map { _ in () })
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in
                    self?.objectWillChange.send()
                    self?.rebuildItems()
                }
                .store(in: &cancellables)
        }
    }

    // MARK: - Reading

    func item(id: String) -> CustomSourceItem? {
        items.first { $0.id == id }
    }

    func lastError(for id: String) -> String? {
        errors[id]
    }

    var hasEnabledSources: Bool {
        records.contains(where: \.isEnabled)
    }

    /// Built-in sources hidden from the 自定义音源管理 list (user
    /// decision): pyncmd/酷狗 entries do not appear there. pyncmd
    /// is the retained built-in resolver with its own switch in
    /// 设置-播放 (off by default) and still takes part in unblock when
    /// that switch is on; 酷狗 never takes part (an invisible-but-
    /// enabled source could never be turned off), while its platform
    /// search/login features and the kg song lookup LX scripts rely
    /// on live elsewhere and are untouched. 酷我音源已移除
    /// （2026-12-12 用户要求），旧存储里的 kuwo 会被直接丢弃。
    static let hiddenBuiltInIDs: Set<AudioSourceID> = [.pyncmd, .kugou]
    /// Hidden built-ins that also never join unblock.
    static let excludedBuiltInIDs: Set<AudioSourceID> = [.kugou]

    /// The 自定义音源管理 list: custom sources only, in unblock order.
    var sources: [AudioSourceEntry] {
        effectiveOrder.compactMap { id in
            if Self.hiddenBuiltInIDs.contains(id) { return nil }
            guard let record = record(for: id) else { return nil }
            return AudioSourceEntry(id: id, displayName: record.metadata.name,
                                    isEnabled: record.isEnabled, subtitle: nil)
        }
    }

    /// The enabled sources, built-in and custom, as unblock providers in the
    /// user's order. 酷狗 never takes part, even if a stored
    /// preference from an older build still enables them; the stored
    /// switch itself is left alone. pyncmd takes part only when its
    /// 设置-播放 switch enabled it (default off; an existing manually
    /// enabled state is not forced off).
    func unblockProviders(quality: AudioQuality) -> [any AudioSourceProvider] {
        effectiveOrder.compactMap { id -> (any AudioSourceProvider)? in
            if Self.excludedBuiltInIDs.contains(id) { return nil }
            if id.isBuiltIn {
                // pyncmd 由设置-播放的独立开关控制（默认关）；
                // 其余内置源看启用集合。自定义源不受 pyncmd 开关影响。
                if id == .pyncmd {
                    return SettingsManager.shared.enableUnblock
                        ? UnblockService.builtInProvider(for: id) : nil
                }
                return preferences.enabledAudioSourceIDs.contains(id) ? UnblockService.builtInProvider(for: id) : nil
            }
            guard let record = record(for: id), record.isEnabled else { return nil }
            return CustomAudioSourceProvider(
                record: record,
                preferredQuality: quality,
                runtime: runtime,
                songLookup: songLookup
            )
        }
    }

    /// The script's console and error output this launch.
    func diagnostics(for id: String) async -> [CustomSourceScript.LogEntry] {
        await runtime.diagnostics(for: id)
    }

    // MARK: - Importing

    /// Imports a script from a file URL (a document picker's, security
    /// scoped or not) or downloads it from an http(s) URL. The new source
    /// is enabled and ordered last.
    @discardableResult
    func `import`(from url: URL) async throws -> CustomSourceItem {
        let data: Data
        var origin: URL?
        if url.isFileURL {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= CustomSourceLimits.maxScriptBytes else {
                throw CustomSourceError.scriptTooLarge(limit: CustomSourceLimits.maxScriptBytes)
            }
            data = try Data(contentsOf: url)
        } else if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            data = try await download(url)
            origin = url
        } else {
            throw CustomSourceError.unsupportedURL
        }
        guard let text = String(data: data, encoding: .utf8) else { throw CustomSourceError.notText }
        let fallbackName = url.deletingPathExtension().lastPathComponent
        return try importScript(text, originURL: origin, fallbackName: fallbackName.isEmpty ? nil : fallbackName)
    }

    /// Imports script text (pasted, or already read).
    @discardableResult
    func importScript(_ text: String, originURL: URL? = nil, fallbackName: String? = nil) throws -> CustomSourceItem {
        let script = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CustomSourceError.emptyScript
        }
        guard script.utf8.count <= CustomSourceLimits.maxScriptBytes else {
            throw CustomSourceError.scriptTooLarge(limit: CustomSourceLimits.maxScriptBytes)
        }
        let metadata = try CustomSourceMetadata.parse(script, fallbackName: fallbackName)
        let hash = script.customSourceContentHash
        if let existing = records.first(where: { $0.contentHash == hash }) {
            throw CustomSourceError.duplicate(name: existing.metadata.name)
        }

        let record = CustomSourceRecord(
            id: UUID().uuidString.lowercased(),
            metadata: metadata,
            isEnabled: true,
            importedAt: Date(),
            originURL: originURL,
            contentHash: hash
        )
        try library.writeScript(script, id: record.id)
        var updated = records
        updated.append(record)
        do {
            try library.saveRecords(updated)
        } catch {
            library.deleteScript(id: record.id)
            throw error
        }
        records = updated
        preferences.audioSourceOrder = AudioSourceOrdering.effectiveOrder(
            stored: preferences.audioSourceOrder,
            customIDs: records.map(\.sourceID)
        )
        rebuildItems()
        return item(id: record.id)!
    }

    /// Imports or updates a script from a subscription: an existing source
    /// with the same origin URL (or same name) is replaced in place,
    /// keeping its enabled switch and order. Returns true when changed.
    @discardableResult
    func upsertScript(_ text: String, originURL: URL, fallbackName: String?) -> Bool {
        let script = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        guard let metadata = try? CustomSourceMetadata.parse(script, fallbackName: fallbackName) else { return false }
        let hash = script.customSourceContentHash
        if let index = records.firstIndex(where: { $0.originURL == originURL || $0.metadata.name == metadata.name }) {
            guard records[index].contentHash != hash else { return false }
            let id = records[index].id
            try? library.writeScript(script, id: id)
            records[index].metadata = metadata
            records[index].contentHash = hash
            records[index].originURL = originURL
            try? library.saveRecords(records)
            let runtime = runtime
            Task { await runtime.evict(id: id) }
            rebuildItems()
            return true
        }
        return (try? importScript(script, originURL: originURL, fallbackName: fallbackName)) != nil
    }

    // MARK: - Editing

    func remove(id: String) {
        guard records.contains(where: { $0.id == id }) else { return }
        records.removeAll { $0.id == id }
        try? library.saveRecords(records)
        library.deleteScript(id: id)
        statuses[id] = nil
        errors[id] = nil
        qualitysByID[id] = nil
        verifyingIDs.remove(id)
        updateAlerts[id] = nil
        preferences.audioSourceOrder.removeAll { $0 == .custom(id) }
        let runtime = runtime
        Task { await runtime.evict(id: id) }
        rebuildItems()
    }

    func remove(atOffsets offsets: IndexSet) {
        let ids = offsets.compactMap { items.indices.contains($0) ? items[$0].id : nil }
        ids.forEach(remove(id:))
    }

    /// Reorders the custom sources among themselves (`items` offsets);
    /// built-in sources keep their places in the combined order.
    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var customOrder = items.map(\.sourceID)
        customOrder.moveElements(fromOffsets: source, toOffset: destination)
        preferences.audioSourceOrder = AudioSourceOrdering.reorderingCustom(effectiveOrder, to: customOrder)
        records.sort { lhs, rhs in
            (customOrder.firstIndex(of: lhs.sourceID) ?? .max) < (customOrder.firstIndex(of: rhs.sourceID) ?? .max)
        }
        try? library.saveRecords(records)
        rebuildItems()
    }

    func setEnabled(_ enabled: Bool, id: String) {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].isEnabled != enabled else { return }
        records[index].isEnabled = enabled
        try? library.saveRecords(records)
        if !enabled {
            let runtime = runtime
            Task { await runtime.evict(id: id) }
            statuses[id] = nil
        }
        errors[id] = nil
        rebuildItems()
        if enabled {
            // Turning a source on starts it right away and reports status.
            Task { @MainActor [weak self] in await self?.verify(id: id) }
        }
    }

    func clearLastError(id: String) {
        errors[id] = nil
        rebuildItems()
    }

    /// Starts the script now (a "test" button) and reports how it went.
    /// Concurrent calls for the same source join the one in-flight run:
    /// two runs would evict each other's script and the later, staler
    /// latency would overwrite the sorted one in place.
    @discardableResult
    func verify(id: String) async -> CustomSourceItem.Status {
        if let inFlight = verifyTasks[id] { return await inFlight.task.value }
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            await self?.performVerify(id: id) ?? .unknown
        }
        verifyTasks[id] = (token, task)
        if verifyTasks.count > 1 {
            // Overlapping verifies = a batch 测速 (一键测速 fires them in
            // parallel): re-sort as each result lands.
            concurrentVerifyBatch = true
            isSpeedTesting = true
        }
        let status = await task.value
        if verifyTasks[id]?.token == token { verifyTasks[id] = nil }
        if verifyTasks.isEmpty, speedTestBatchDepth == 0 {
            concurrentVerifyBatch = false
            isSpeedTesting = false
        }
        return status
    }

    private func performVerify(id: String) async -> CustomSourceItem.Status {
        guard let record = records.first(where: { $0.id == id }) else { return .failed(CustomSourceError.notFound.localizedDescription) }
        verifyingIDs.insert(id)
        statuses[id] = .unknown // 测速中：列表显示正在测速，不显示旧延迟
        rebuildItems()
        await runtime.evict(id: id)
        let started = Date()
        do {
            let capabilities = try await runtime.capabilities(for: record)
            statuses[id] = .ready(sources: capabilities.musicURLSources)
            qualitysByID[id] = capabilities.sources.mapValues(\.qualitys)
            errors[id] = nil
            // 测速结果持久保存：列表显示延迟 ms 与成功率，排序用同一字段。
            SourceStats.record(sourceID: id, success: true,
                               latencyMS: Int(Date().timeIntervalSince(started) * 1000))
        } catch {
            statuses[id] = .failed(error.localizedDescription)
            errors[id] = error.localizedDescription
            SourceStats.record(sourceID: id, success: false,
                               latencyMS: Int(Date().timeIntervalSince(started) * 1000))
        }
        verifyingIDs.remove(id)
        rebuildItems()
        // 批次测速中每个结果回来立即按最新延迟重排（仍在测速的排最后），
        // 不等全部测完才排，列表顺序与显示的延迟始终一致。
        if speedTestBatchDepth > 0 || concurrentVerifyBatch {
            applySmartSort()
        }
        return statuses[id] ?? .unknown
    }

    /// 一键测速全部已启用音源并按延迟排序：全部目标先标为测速中（排
    /// 最后、不显示旧延迟），并行测速，每个结果回来即重排，全部完成
    /// 后再排一次定版。顺序持久化（preferences + records），重启保持，
    /// 多源竞速共用 effectiveOrder。
    func speedTestAllAndSort() async {
        let targets = items.filter(\.isEnabled).map(\.id)
        guard !targets.isEmpty else { return }
        speedTestBatchDepth += 1
        isSpeedTesting = true
        verifyingIDs.formUnion(targets)
        for id in targets { statuses[id] = .unknown }
        rebuildItems()
        applySmartSort()
        await withTaskGroup(of: Void.self) { group in
            for id in targets {
                group.addTask { @MainActor [weak self] in _ = await self?.verify(id: id) }
            }
        }
        speedTestBatchDepth -= 1
        if speedTestBatchDepth == 0 {
            concurrentVerifyBatch = false
            isSpeedTesting = false
        }
        applySmartSort()
    }

    /// 智能排序：按最近一次测速延迟升序（快→慢，与列表显示同一字段），
    /// 正在测速其次，失败/未测排最后，同延迟成功率高者靠前，其余保持
    /// 当前相对顺序。一次性写入持久顺序（preferences + records），
    /// 列表与多源竞速共用 effectiveOrder，顺序一致。
    func applySmartSort() {
        // One stats snapshot for the whole sort: reading UserDefaults per
        // comparison let a concurrent record change keys mid-sort and
        // break the comparator's transitivity (675 ms landing after
        // 1342 ms), quite apart from decoding the store O(n log n) times.
        let stats = SourceStats.allEntries()
        let order = Self.smartSortOrder(items.map { item in
            (id: item.id,
             latencyMS: stats[item.id]?.displayLatencyMS,
             successRate: stats[item.id]?.successRate ?? -1,
             isVerifying: verifyingIDs.contains(item.id))
        })
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let sorted = order.compactMap { byID[$0] }
        let customOrder = sorted.map(\.sourceID)
        preferences.audioSourceOrder = AudioSourceOrdering.reorderingCustom(effectiveOrder, to: customOrder)
        records.sort { lhs, rhs in
            (customOrder.firstIndex(of: lhs.sourceID) ?? .max) < (customOrder.firstIndex(of: rhs.sourceID) ?? .max)
        }
        try? library.saveRecords(records)
        rebuildItems()
        objectWillChange.send()
    }

    /// The smart-sort ordering, pure for testing: measured sources by
    /// latency ascending (ties: higher success rate first), then sources
    /// still verifying, then failed/untested (`latencyMS == nil`); equal
    /// keys keep their current relative order.
    static func smartSortOrder(
        _ entries: [(id: String, latencyMS: Int?, successRate: Double, isVerifying: Bool)]
    ) -> [String] {
        func tier(_ entry: (id: String, latencyMS: Int?, successRate: Double, isVerifying: Bool)) -> Int {
            if entry.isVerifying { return 1 }
            return entry.latencyMS == nil ? 2 : 0
        }
        return entries.enumerated().sorted { lhs, rhs in
            let (a, b) = (lhs.element, rhs.element)
            if tier(a) != tier(b) { return tier(a) < tier(b) }
            let (la, lb) = (a.latencyMS ?? .max, b.latencyMS ?? .max)
            if la != lb { return la < lb }
            if a.successRate != b.successRate { return a.successRate > b.successRate }
            return lhs.offset < rhs.offset
        }.map(\.element.id)
    }

    // MARK: - Combined order

    /// Reorders the combined list (`sources` offsets). Hidden built-ins
    /// keep their slots in the stored order; only visible rows move.
    func moveSources(fromOffsets source: IndexSet, toOffset destination: Int) {
        var visible = sources.map(\.id)
        visible.moveElements(fromOffsets: source, toOffset: destination)
        var remaining = visible[...]
        preferences.audioSourceOrder = effectiveOrder.map { id in
            Self.hiddenBuiltInIDs.contains(id) ? id : (remaining.popFirst() ?? id)
        }
        rebuildItems()
    }

    /// Turns any source, built-in or custom, on or off.
    func setSourceEnabled(_ enabled: Bool, for id: AudioSourceID) {
        if let scriptID = id.customScriptID {
            setEnabled(enabled, id: scriptID)
        } else if enabled {
            preferences.enabledAudioSourceIDs.insert(id)
        } else {
            preferences.enabledAudioSourceIDs.remove(id)
        }
        objectWillChange.send()
    }

    // MARK: - Internals

    private var effectiveOrder: [AudioSourceID] {
        AudioSourceOrdering.effectiveOrder(stored: preferences.audioSourceOrder, customIDs: records.map(\.sourceID))
    }

    private func record(for id: AudioSourceID) -> CustomSourceRecord? {
        guard let scriptID = id.customScriptID else { return nil }
        return records.first { $0.id == scriptID }
    }

    private func rebuildItems() {
        items = effectiveOrder.compactMap { id in
            guard let record = record(for: id) else { return nil }
            return CustomSourceItem(
                id: record.id,
                sourceID: record.sourceID,
                metadata: record.metadata,
                isEnabled: record.isEnabled,
                importedAt: record.importedAt,
                originURL: record.originURL,
                status: statuses[record.id] ?? .unknown,
                isVerifying: verifyingIDs.contains(record.id),
                qualitysBySource: qualitysByID[record.id] ?? [:],
                lastError: errors[record.id],
                updateAlert: updateAlerts[record.id]
            )
        }
    }

    fileprivate func apply(_ event: CustomSourceRuntime.Event) {
        switch event {
        case .ready(let id, let capabilities):
            statuses[id] = .ready(sources: capabilities.musicURLSources)
            qualitysByID[id] = capabilities.sources.mapValues(\.qualitys)
        case .initFailed(let id, let message):
            statuses[id] = .failed(message)
            errors[id] = message
        case .resolved(let id):
            errors[id] = nil
        case .requestFailed(let id, let message):
            errors[id] = message
        case .updateAlert(let id, let alert):
            updateAlerts[id] = alert
        }
        guard records.contains(where: { $0.id == event.scriptID }) else { return }
        rebuildItems()
    }

    private func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: Self.downloadTimeout)
        request.setValue(CustomSourceHTTPClient.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await downloadSession.data(for: request)
        } catch {
            throw CustomSourceError.downloadFailed(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw CustomSourceError.downloadFailed("HTTP \(http.statusCode)")
        }
        guard data.count <= CustomSourceLimits.maxScriptBytes else {
            throw CustomSourceError.scriptTooLarge(limit: CustomSourceLimits.maxScriptBytes)
        }
        return data
    }

    private final class EventRelay: @unchecked Sendable {
        weak var store: CustomSourceStore?
    }
}

private extension CustomSourceRuntime.Event {
    var scriptID: String {
        switch self {
        case .ready(let id, _), .initFailed(let id, _), .resolved(let id),
             .requestFailed(let id, _), .updateAlert(let id, _):
            return id
        }
    }
}

extension Array {
    /// `move(fromOffsets:toOffset:)` with List's semantics, without SwiftUI.
    mutating func moveElements(fromOffsets source: IndexSet, toOffset destination: Int) {
        let offsets = source.filter { indices.contains($0) }.sorted()
        guard !offsets.isEmpty else { return }
        let moving = offsets.map { self[$0] }
        let shift = offsets.filter { $0 < destination }.count
        for offset in offsets.reversed() { remove(at: offset) }
        insert(contentsOf: moving, at: Swift.min(Swift.max(destination - shift, 0), count))
    }
}

/// The unblock lineup the player uses.
@MainActor
enum AudioSourceLineup {
    /// Enabled sources, built-in and custom, in the user's order.
    static func current() -> [any AudioSourceProvider] {
        CustomSourceStore.shared.unblockProviders(quality: SettingsManager.shared.audioQuality)
    }
}

extension SettingsManager: AudioSourcePreferences {}
