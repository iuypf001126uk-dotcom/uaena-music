#if os(macOS)
import Foundation
import CryptoKit

// Getting the separation weights onto the machine, from inside the app.
//
// Until now the two checkpoints arrived by shell script — one of them needing a
// Python torch install to convert a PyTorch pickle — which is a fine story for
// a developer and no story at all for a user who just turned on 增强过渡. So
// both files, already converted, live as assets of one GitHub release, and this
// is the thing that fetches, verifies and installs them.
//
// KumoneCore does not depend on StemKit (see `StemSeparation`: MLX is macOS-only
// and this module is the shared playback core), so the manifest below is a
// deliberate *mirror* of `ModelDescriptor` in Sources/StemKit/Weights/ModelStore.swift
// — same file names, same sizes, same digests, same install directory. A test
// reads that file and fails if the two ever drift apart.

/// One downloadable checkpoint, described without needing StemKit.
struct StemModelSpec: Identifiable, Sendable, Equatable {


    /// File name on disk, and the release asset's name — the two are the same
    /// on purpose, so the URL is derivable rather than stored twice.
    let fileName: String
    /// Shown in settings.
    let displayName: String
    /// Expected SHA-256 of the installed file, hex, lowercase. Hardcoded, never fetched.
    let sha256: String
    /// Expected size in bytes of the installed file.
    let byteCount: Int64

    var id: String { fileName }


    /// "67 MB" / "264 MB" — decimal MB, matching what GitHub shows for the asset.
    var sizeLabel: String {
        "\(Int((Double(byteCount) / 1_000_000).rounded())) MB"
    }

    /// Mel-Band RoFormer vocals v1. The one every stem gesture needs.
    static let vocals = StemModelSpec(
        fileName: "mel_roformer_vocals.safetensors",
        displayName: String(localized: "人声分离模型"),
        sha256: "ef4aa052845a868cfaff93611477bd8f54d8081bc32f2742a9b3c738f0821191",
        byteCount: 67_402_202)

    /// BS-RoFormer four-stem. Optional: without it four-lane gestures play
    /// their two-lane form, which is a supported state everywhere downstream.
    static let fourStem = StemModelSpec(
        fileName: "bs_roformer_4stem.safetensors",
        displayName: String(localized: "人声与乐器分离模型"),
        sha256: "bc21feafc525b7431d9ad1006c4030b6ea953d0af05b0b5da4ba961eb41da141",
        byteCount: 263_558_304)

    static let all: [StemModelSpec] = [.vocals, .fourStem]

    /// `~/Library/Application Support/Kumone/Models/` — the directory
    /// `ModelStore` reads. Application Support, not Caches: the system must not
    /// be free to evict a download the user explicitly asked for.
    static var modelsDirectory: URL { KumoneDirectories.applicationSupport("Models") }
}

/// Where one model stands, as far as the settings page is concerned.
enum StemModelState: Equatable, Sendable {
    case notInstalled
    /// 0...1, best-effort: the delegate coalesces byte-count callbacks.
    case downloading(progress: Double)
    /// Hashing 264 MB takes a moment and the UI should say so rather than
    /// look frozen between "100%" and "已安装".
    case verifying
    case installed
    case failed(String)

    var isInstalled: Bool { self == .installed }

    var isBusy: Bool {
        switch self {
        case .downloading, .verifying: return true
        case .notInstalled, .installed, .failed: return false
        }
    }
}

enum StemModelError: LocalizedError, Equatable {
    case http(Int)
    case sizeMismatch(expected: Int64, actual: Int64)
    case digestMismatch

    var errorDescription: String? {
        switch self {
        case .http(let code):
            return String(localized: "下载失败（HTTP \(code)）")
        case .sizeMismatch(let expected, let actual):
            return String(localized: "文件大小不符：应为 \(expected) 字节，实际 \(actual) 字节")
        case .digestMismatch:
            return String(localized: "校验未通过，文件可能已损坏")
        }
    }
}

/// Downloads, verifies and installs the stem checkpoints.
///
/// One shared instance so the settings page and anything gating on
/// ``anyInstalled`` see the same states without being wired together.
@MainActor
public final class StemModelDownloader: ObservableObject {

    public static let shared = StemModelDownloader()

    /// Keyed by ``StemModelSpec/id`` (the file name). Absent means `.notInstalled`.
    @Published private(set) var states: [String: StemModelState] = [:]

    let directory: URL
    /// Runs on the main actor after a model lands on disk verified. The
    /// launcher points this at `StemSetup.install()` so a separator is wired
    /// in the same session — without it, a freshly downloaded model would be
    /// usable only after a relaunch.
    public var onInstalled: (@MainActor () -> Void)?
    /// The models this instance manages — the two real ones in the app; a
    /// single throwaway spec in tests, which is the only reason it is a
    /// property and not `StemModelSpec.all` spelled out everywhere.
    let specs: [StemModelSpec]
    private let session: URLSession
    private var tasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    /// Files already hashed this session. Re-hashing 264 MB every time the
    /// settings page appears would be a second of disk for no new information.
    private var verified: Set<String> = []

    init(directory: URL = StemModelSpec.modelsDirectory,
         session: URLSession = .shared,
         specs: [StemModelSpec] = StemModelSpec.all) {
        self.directory = directory
        self.session = session
        self.specs = specs
        refresh()
    }

    // MARK: - Reading

    func state(for spec: StemModelSpec) -> StemModelState {
        states[spec.id] ?? .notInstalled
    }

    func localURL(for spec: StemModelSpec) -> URL {
        directory.appendingPathComponent(spec.fileName)
    }

    /// The two-stem model is on disk — i.e. stem transitions can run at all.
    var vocalsInstalled: Bool { state(for: .vocals).isInstalled }

    /// Any checkpoint at all. What the 增强过渡 toggle should gate on: the
    /// four-stem model is a bonus, not a requirement.
    var anyInstalled: Bool { specs.contains { state(for: $0).isInstalled } }

    var allInstalled: Bool { specs.allSatisfy { state(for: $0).isInstalled } }

    // MARK: - Refreshing

    /// Re-read disk. Cheap: existence and size only, so it is safe to call on
    /// every `.task`. A file of the right size is *assumed* good until
    /// ``verifyInstalled()`` says otherwise.
    func refresh() {
        for spec in specs where !state(for: spec).isBusy {
            states[spec.id] = diskState(for: spec)
        }
    }

    private func diskState(for spec: StemModelSpec) -> StemModelState {
        let url = localURL(for: spec)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = attributes[.size] as? Int64
        else { return .notInstalled }
        guard size == spec.byteCount else {
            // Half a download, or a file from another release. Not installed,
            // and saying so out loud beats a mysterious runtime failure later.
            return .failed(String(localized: "文件不完整，请重新下载"))
        }
        return .installed
    }

    /// Hash what is on disk and demote anything that does not match its
    /// manifest — the "installed but wrong SHA" case, which otherwise surfaces
    /// as an incomprehensible MLX crash mid-transition. The bad file is deleted
    /// so the retry button starts from nothing.
    func verifyInstalled(force: Bool = false) async {
        let pending = specs.filter {
            state(for: $0).isInstalled && (force || !verified.contains($0.id))
        }
        guard !pending.isEmpty else { return }

        // Both checkpoints hash at once: 264 MB and 67 MB in sequence is a
        // second of wall clock the settings page would spend looking idle.
        let results = await withTaskGroup(of: (String, Bool).self) { group in
            for spec in pending {
                let url = localURL(for: spec)
                let id = spec.id
                let expected = spec.sha256
                group.addTask(priority: .utility) {
                    (id, (try? Self.sha256(of: url)) == expected)
                }
            }
            var found: [String: Bool] = [:]
            for await (id, ok) in group { found[id] = ok }
            return found
        }

        for spec in pending {
            guard let ok = results[spec.id], state(for: spec).isInstalled else { continue }
            if ok {
                verified.insert(spec.id)
                continue
            }
            verified.remove(spec.id)
            try? FileManager.default.removeItem(at: localURL(for: spec))
            states[spec.id] = .failed(String(localized: "校验未通过，请重新下载"))
        }
    }

    // MARK: - Downloading

    /// Start (or restart) one model's download. A second call while it runs is
    /// ignored rather than racing a duplicate task onto the same destination.
    ///
    /// Every download owns its slot through a fresh token. A cancelled task
    /// keeps running until it notices the cancellation, and by then the user
    /// may already have started a new one; everything the old task does to
    /// shared state — progress, `.verifying`, the final move onto the
    /// destination, clearing the slot — first checks it still holds the
    /// token, so a stale task can neither unregister its successor (which
    /// would let a third download start) nor overwrite what it publishes.
    /// Uaena Music: in-app model downloading from the upstream author's
    /// GitHub release was removed. Models already on disk still verify
    /// and load; new ones must be placed in the models directory manually.
    func download(_ spec: StemModelSpec) {
        states[spec.id] = .failed(String(localized: "应用内模型下载已移除，请手动将模型文件放入模型目录"))
    }

    func cancel(_ spec: StemModelSpec) {
        tasks[spec.id]?.task.cancel()
        tasks[spec.id] = nil
        states[spec.id] = diskState(for: spec)
    }

    /// Whether the download started with `token` is still the registered one.
    private func owns(_ spec: StemModelSpec, _ token: UUID) -> Bool {
        tasks[spec.id]?.token == token
    }

    private func report(_ spec: StemModelSpec, token: UUID, received: Int64, total: Int64) {
        guard owns(spec, token), case .downloading = state(for: spec) else { return }
        let fraction = total > 0 ? min(1, Double(received) / Double(total)) : 0
        states[spec.id] = .downloading(progress: fraction)
    }

    private func finish(_ spec: StemModelSpec, token: UUID, state: StemModelState) {
        // A task that was cancelled (and possibly replaced) no longer owns the
        // slot or the row; `cancel` already published the disk state.
        guard owns(spec, token) else { return }
        tasks[spec.id] = nil
        // Just downloaded means just hashed; no need to hash it again on the
        // next visit to the settings page.
        if state == .installed { verified.insert(spec.id) } else { verified.remove(spec.id) }
        states[spec.id] = state == .notInstalled ? diskState(for: spec) : state
        if state == .installed { onInstalled?() }
    }

    // MARK: - Verification

    /// Size then digest, in that order — a truncated download is the common
    /// failure and costs nothing to catch.
    nonisolated static func verify(_ url: URL, against spec: StemModelSpec) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? Int64) ?? -1
        guard size == spec.byteCount else {
            throw StemModelError.sizeMismatch(expected: spec.byteCount, actual: size)
        }
        guard try sha256(of: url) == spec.sha256 else {
            throw StemModelError.digestMismatch
        }
    }

    /// Streaming, so a 264 MB checkpoint is never resident just to be hashed.
    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
#endif
