import Foundation
import os.log

/// Resolves gray tracks through the enabled third-party sources, in the
/// user's order (`AudioSourceLineup`): the direct pyncmd source, the built-in
/// search providers and any imported custom source scripts.
///
/// Only consulted once the service itself has refused a song (or offers a
/// trial) — callers own that rule and the cache precedence around it.
enum UnblockService {
    private static let log = Logger(subsystem: "sb.moe.kumone", category: "audio-source")
    private static let httpClient = AudioSourceClient.shared

    struct Resolution {
        let source: ResolvedAudioSource?
        let attemptedSources: Set<AudioSourceID>
    }

    /// 多源竞速：所有已启用音源并行请求，首个成功即用、其余取消；
    /// 单源 15 秒超时（洛雪协议预算 20 秒），失败自动由其他源顶上。启动顺序按成功率/延迟
    /// 统计排序（快且稳的先发车，竞速本身保证不等慢源）。
    static func resolve(
        _ track: Track,
        providers: [any AudioSourceProvider],
        excluding attemptedSources: Set<AudioSourceID>,
        quality: AudioQuality = .lossless
    ) async -> Resolution {
        // Only pyncmd looks a song up by its NetEase id; every other source
        // matches by name and artist, which a podcast episode has none of in
        // their catalogs, so whatever they matched would be some other
        // recording (#133).
        var seen = Set<AudioSourceID>()
        let eligible = providers.filter {
            !attemptedSources.contains($0.id) && seen.insert($0.id).inserted
                && (!track.isProgram || $0.id == .pyncmd)
        }
        // 最佳报价记忆：同歌同档位上次成功的源优先发车（仍并发竞速，
        // 只是启动顺序置顶，慢了照样被其他源顶上）。
        let remembered = BestOfferMemory.shared.rememberedSourceID(
            trackID: track.id, quality: quality)
        let candidates = PlaybackResolutionOrder.ranked(
            eligible, rememberedID: remembered, id: { $0.id }, score: score)
        guard !candidates.isEmpty, !Task.isCancelled else {
            return Resolution(source: nil, attemptedSources: [])
        }
        let winner: ResolvedAudioSource? = await withTaskGroup(of: ResolvedAudioSource?.self) { group in
            for provider in candidates {
                group.addTask {
                    do {
                        return try await withTimeout(seconds: 15) {
                            try await provider.resolve(track: track)
                        }
                    } catch {
                        if !Task.isCancelled {
                            logFailure(source: provider.id, operation: "resolve", error: error)
                        }
                        return nil
                    }
                }
            }
            var unverified: ResolvedAudioSource?
            for await result in group {
                guard let result else { continue }
                // 取到地址先验活（Range 探活）；验活失败不直接丢弃——
                // 部分 CDN 拒 Range/无 Referer 探活但播放器能播，留作
                // 兜底，没有验活通过的源时仍交给播放器试。
                if await verifyPlayable(result.url) {
                    group.cancelAll()
                    return result
                }
                if unverified == nil { unverified = result }
            }
            return unverified
        }
        if let winner {
            BestOfferMemory.shared.recordSuccess(
                trackID: track.id, quality: quality, sourceID: winner.id)
        } else if let remembered {
            BestOfferMemory.shared.invalidate(
                trackID: track.id, quality: quality, sourceID: remembered)
        }
        // 只记真正用上的源：此前把全部候选记为已尝试，赢家播放失败后
        // 其余源全被排除，只能跳歌并在下一首重复切源（用户反馈根因）。
        return Resolution(source: winner,
                          attemptedSources: winner.map { [$0.id] } ?? Set(candidates.map(\.id)))
    }

    /// 地址验活：Range 请求首 KB，200/206 且非 HTML 才算能播。
    private static func verifyPlayable(_ url: URL) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)",
                         forHTTPHeaderField: "User-Agent")
        do {
            // 流式早停：只读响应头+首块即取消，服务器忽略 Range 返回
            // 200 时也不会把整首无损下进内存。
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            var iterator = bytes.makeAsyncIterator()
            let firstByte = try await iterator.next()
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200 || http.statusCode == 206, firstByte != nil else {
                log.error("verify failed status=\((response as? HTTPURLResponse)?.statusCode ?? -1) host=\(url.host ?? "?")")
                return false
            }
            let type = http.value(forHTTPHeaderField: "Content-Type") ?? ""
            if type.contains("text/html") { return false }
            return true
        } catch {
            log.error("verify error host=\(url.host ?? "?") \(error.localizedDescription)")
            return false
        }
    }

    /// 统计分：成功率为主、延迟为辅；无数据给中性分不垫底。
    private static func score(_ provider: any AudioSourceProvider) -> Double {
        let key = provider.id.rawValue.hasPrefix("custom:")
            ? String(provider.id.rawValue.dropFirst("custom:".count)) : provider.id.rawValue
        guard let entry = SourceStats.entry(sourceID: key), entry.attempts > 0 else {
            // 2026-12-12 本地沙盒实测 19 源：长青SVIP/幻音/全豆要
            // wy+tx 均返回取链 URL，其余境外超时/失败。无真机数据时
            // 这三源优先发车，真机统计积累后以实测为准。
            let name = provider.displayName
            if name.contains("长青") { return 0.9 }
            if name.contains("幻音") { return 0.85 }
            if name.contains("全豆要") { return 0.8 }
            return 0.5
        }
        let latencyPenalty = entry.averageLatencyMS > 0
            ? min(0.4, Double(entry.averageLatencyMS) / 20000) : 0.1
        return entry.successRate - latencyPenalty
    }

    private static func withTimeout<T: Sendable>(
        seconds: Double, _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw CancellationError()
            }
            guard let result = try await group.next() else { throw CancellationError() }
            group.cancelAll()
            return result
        }
    }

    /// The built-in providers in default order.
    static let builtInProviders: [any AudioSourceProvider] = [
        PyncmdAudioSourceProvider(),
        KugouAudioSourceProvider(),
    ]

    static func builtInProvider(for id: AudioSourceID) -> (any AudioSourceProvider)? {
        builtInProviders.first { $0.id == id }
    }

    fileprivate static func pyncmd(_ track: Track) async throws -> ResolvedAudioSource {
        let urlString = "https://music-api.gdstudio.xyz/api.php?types=url&source=\(Upstream.tag)&id=\(track.id)&br=320"
        let data = try await httpClient.data(
            from: urlString,
            source: .pyncmd,
            operation: "resolve"
        )
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AudioSourceProviderError.invalidResponse
        }
        guard let bitrate = object["br"] as? Int, bitrate > 0 else {
            throw AudioSourceProviderError.missingBitrate
        }
        guard let urlValue = object["url"] as? String else {
            throw AudioSourceProviderError.missingStreamURL
        }
        guard let url = URL(string: urlValue.replacingOccurrences(of: "http://", with: "https://")) else {
            throw AudioSourceProviderError.invalidURL
        }
        return ResolvedAudioSource(id: .pyncmd, displayName: AudioSourceID.pyncmd.displayName, url: url)
    }

    private static func logFailure(source: AudioSourceID, operation: String, error: Error) {
        log.error(
            "source=\(source.rawValue, privacy: .public) operation=\(operation, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
        )
    }
}

/// The direct source: resolves the service's own song ID, no search.
struct PyncmdAudioSourceProvider: AudioSourceProvider {
    let id: AudioSourceID = .pyncmd
    let displayName = AudioSourceID.pyncmd.displayName

    func resolve(track: Track) async throws -> ResolvedAudioSource? {
        try await UnblockService.pyncmd(track)
    }
}
