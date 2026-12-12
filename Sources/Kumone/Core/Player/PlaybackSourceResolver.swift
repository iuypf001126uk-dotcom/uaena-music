import Foundation

/// 播放 resolver 统一层（0.5.25，思路借鉴 Coda 恢复版审计结论，
/// 独立实现）。把此前分散在 PlayerService / UnblockService 的换源
/// 决策收敛成一条成文顺序，用户可见行为不变：
///
/// 1. 本地优先：已下载 / 已缓存副本先于网络（PlayerService 既有顺序）。
/// 2. 官方取链：按当前网络期望音质请求，达到期望即播，不再多查。
/// 3. 多源并发：官方拒绝/仅试听时，已启用音源并发竞速，首个验活
///    通过者播放（UnblockService），其余取消。
/// 4. 最佳报价记忆：同歌同档位短期内记住上次成功的音源，下次优先
///    发车；该源真失败即失效记忆并从当前位置换下一个，不跳歌。
/// 5. 全失败才跳歌（连续失败上限与提示沿用既有规则）。
enum PlaybackResolutionOrder {
    /// 竞速候选排序：记忆中的最佳源置顶，其余按成功率/延迟分。
    static func ranked<T>(
        _ candidates: [T],
        rememberedID: AudioSourceID?,
        id: (T) -> AudioSourceID,
        score: (T) -> Double
    ) -> [T] {
        candidates.sorted { lhs, rhs in
            let lhsRemembered = rememberedID != nil && id(lhs) == rememberedID
            let rhsRemembered = rememberedID != nil && id(rhs) == rememberedID
            if lhsRemembered != rhsRemembered { return lhsRemembered }
            return score(lhs) > score(rhs)
        }
    }
}

/// 最佳报价记忆：同歌 + 同期望档位 -> 上次验活成功的音源。
/// 只记音源 id，不记播放 URL（签名会过期）；30 分钟过期，最多
/// 200 条，进程内保存，不落盘、不含任何凭据。
final class BestOfferMemory: @unchecked Sendable {
    static let shared = BestOfferMemory()

    private struct Entry {
        var sourceID: AudioSourceID
        var storedAt: Date
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let ttl: TimeInterval
    private let capacity: Int

    init(ttl: TimeInterval = 30 * 60, capacity: Int = 200) {
        self.ttl = ttl
        self.capacity = capacity
    }

    private func key(trackID: Int, quality: AudioQuality) -> String {
        "\(trackID)|\(quality.rawValue)"
    }

    func rememberedSourceID(trackID: Int, quality: AudioQuality,
                            now: Date = Date()) -> AudioSourceID? {
        lock.lock()
        defer { lock.unlock() }
        let key = key(trackID: trackID, quality: quality)
        guard let entry = entries[key] else { return nil }
        guard now.timeIntervalSince(entry.storedAt) <= ttl else {
            entries[key] = nil
            return nil
        }
        return entry.sourceID
    }

    func recordSuccess(trackID: Int, quality: AudioQuality,
                       sourceID: AudioSourceID, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        entries[key(trackID: trackID, quality: quality)] =
            Entry(sourceID: sourceID, storedAt: now)
        if entries.count > capacity {
            // 淘汰最旧的一批，保持有界。
            let sorted = entries.sorted { $0.value.storedAt < $1.value.storedAt }
            for (key, _) in sorted.prefix(entries.count - capacity) {
                entries[key] = nil
            }
        }
    }

    /// 记忆中的源真失败（取链或起播失败）时失效，下次重新竞速。
    func invalidate(trackID: Int, quality: AudioQuality,
                    sourceID: AudioSourceID) {
        lock.lock()
        defer { lock.unlock() }
        let key = key(trackID: trackID, quality: quality)
        if entries[key]?.sourceID == sourceID {
            entries[key] = nil
        }
    }

    func removeAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
    }
}
