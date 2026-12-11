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
    /// 单源 8 秒超时，失败自动由其他源顶上。启动顺序按成功率/延迟
    /// 统计排序（快且稳的先发车，竞速本身保证不等慢源）。
    static func resolve(
        _ track: Track,
        providers: [any AudioSourceProvider],
        excluding attemptedSources: Set<AudioSourceID>
    ) async -> Resolution {
        // Only pyncmd looks a song up by its NetEase id; every other source
        // matches by name and artist, which a podcast episode has none of in
        // their catalogs, so whatever they matched would be some other
        // recording (#133).
        var seen = Set<AudioSourceID>()
        let candidates = providers.filter {
            !attemptedSources.contains($0.id) && seen.insert($0.id).inserted
                && (!track.isProgram || $0.id == .pyncmd)
        }.sorted { score($0) > score($1) }
        let attempted = Set(candidates.map(\.id))
        guard !candidates.isEmpty, !Task.isCancelled else {
            return Resolution(source: nil, attemptedSources: attempted)
        }
        let winner: ResolvedAudioSource? = await withTaskGroup(of: ResolvedAudioSource?.self) { group in
            for provider in candidates {
                group.addTask {
                    do {
                        return try await withTimeout(seconds: 8) {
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
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
        return Resolution(source: winner, attemptedSources: attempted)
    }

    /// 统计分：成功率为主、延迟为辅；无数据给中性分不垫底。
    private static func score(_ provider: any AudioSourceProvider) -> Double {
        let key = provider.id.rawValue.hasPrefix("custom:")
            ? String(provider.id.rawValue.dropFirst("custom:".count)) : provider.id.rawValue
        guard let entry = SourceStats.entry(sourceID: key), entry.attempts > 0 else { return 0.5 }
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
        KuwoAudioSourceProvider(),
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
