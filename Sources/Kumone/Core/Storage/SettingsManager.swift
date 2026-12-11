#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Combine
import Network

enum AudioQuality: String, CaseIterable, Identifiable {
    case standard
    case higher
    case exhigh
    case lossless
    case hires

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: return String(localized: "标准")
        case .higher: return String(localized: "较高")
        case .exhigh: return String(localized: "极高")
        case .lossless: return String(localized: "无损")
        case .hires: return "Hi-Res"
        }
    }

    var badge: String {
        switch self {
        case .standard: return String(localized: "标准")
        case .higher: return String(localized: "较高")
        case .exhigh: return String(localized: "极高")
        case .lossless: return String(localized: "无损")
        case .hires: return String(localized: "高解析")
        }
    }
}

/// 音源优选的音源模式：自动（官方平台与自定义源同时查询竞速）、
/// 官方（只用官方平台）、自定义（优先自定义源）。
enum SourceMode: String, CaseIterable, Identifiable {
    case auto
    case official
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return String(localized: "自动")
        case .official: return String(localized: "官方")
        case .custom: return String(localized: "自定义")
        }
    }
}

/// 音源优选页的期望音质档位（Wi-Fi / 蜂窝各一份），比播放链路现有的
/// `AudioQuality` 多出母带与最高两档。统一方式：`wifiQuality` /
/// `cellularQuality` 是用户期望的持久化来源，`SettingsManager.audioQuality`
/// 始终同步为当前网络对应档位的 `audioQuality` 映射（母带/最高在现有
/// 取流链路里落到 Hi-Res，自定义源再由 `LXQuality` 落到 master），
/// 播放、下载、缓存等既有代码继续只读 `audioQuality`，不出现两套期望。
enum SourceQualityPreference: String, CaseIterable, Identifiable, Comparable {
    case standard
    case higher
    case exhigh
    case lossless
    case hires
    case master
    case highest

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: return String(localized: "标准")
        case .higher: return String(localized: "较高")
        case .exhigh: return String(localized: "极高")
        case .lossless: return String(localized: "无损")
        case .hires: return "Hi-Res"
        case .master: return String(localized: "母带")
        case .highest: return String(localized: "最高")
        }
    }

    /// 现有取流链路能表达的最高对应档位。
    var audioQuality: AudioQuality {
        switch self {
        case .standard: return .standard
        case .higher: return .higher
        case .exhigh: return .exhigh
        case .lossless: return .lossless
        case .hires, .master, .highest: return .hires
        }
    }

    init(_ quality: AudioQuality) {
        switch quality {
        case .standard: self = .standard
        case .higher: self = .higher
        case .exhigh: self = .exhigh
        case .lossless: self = .lossless
        case .hires: self = .hires
        }
    }

    private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    static func < (lhs: SourceQualityPreference, rhs: SourceQualityPreference) -> Bool {
        lhs.rank < rhs.rank
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case auto, light, dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return String(localized: "跟随系统")
        case .light: return String(localized: "浅色")
        case .dark: return String(localized: "深色")
        }
    }

    #if os(macOS)
    /// `NSApp.appearance` for the setting; nil follows the system.
    var nsAppearance: NSAppearance? {
        switch self {
        case .auto: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
    #else
    /// The window's `overrideUserInterfaceStyle` for the setting.
    var userInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .auto: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
    #endif
}

/// What to show above Japanese lyrics.
enum LyricsAnnotation: String, CaseIterable, Identifiable {
    case off
    case romaji
    case furigana

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return String(localized: "关闭")
        case .romaji: return String(localized: "罗马音")
        case .furigana: return String(localized: "汉字读音")
        }
    }
}

public enum NowPlayingMode: String, CaseIterable, Identifiable {
    case vinyl
    case classic
    case immersive
    case minimal

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .vinyl: return String(localized: "黑胶模式")
        case .classic: return String(localized: "经典模式")
        case .immersive: return String(localized: "沉浸模式")
        case .minimal: return String(localized: "简洁模式")
        }
    }
}

/// Layout used by the full-width now-playing page — iPhone landscape and
/// iPad — where `NowPlayingMode`'s compact layouts no longer apply. Kept
/// separate so a phone in portrait can stay on 黑胶 while landscape opens on
/// a lyrics-first page.
public enum LandscapeNowPlayingStyle: String, CaseIterable, Identifiable {
    /// Artwork and transport on the left, lyrics on the right (the original
    /// full-width page).
    case classic
    /// Lyrics fill the page, with a small header and a floating transport
    /// capsule at the bottom.
    case immersive

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .classic: return String(localized: "经典双栏")
        case .immersive: return String(localized: "沉浸歌词")
        }
    }
}

@MainActor
final class SettingsManager: ObservableObject {
    static let shared = SettingsManager()

    /// Internal rather than private: `AudioCache` reads its own limit straight
    /// from `UserDefaults` before any settings object exists, and must spell
    /// the key the same way.
    enum Keys {
        static let quality = "settings.audioQuality"
        static let sourceMode = "settings.sourceMode"
        static let comprehensiveFixedSource = "settings.comprehensiveFixedSource"
        static let wifiQuality = "settings.wifiQuality"
        static let cellularQuality = "settings.cellularQuality"
        static let preferAtmos = "settings.preferAtmos"
        static let appearance = "settings.appearance"
        static let nowPlayingMode = "settings.nowPlayingMode"
        static let landscapeNowPlayingStyle = "settings.landscapeNowPlayingStyle"
        static let openAlbumOnArtworkClick = "settings.openAlbumOnArtworkClick"
        static let swipeToComments = "settings.swipeToComments"
        static let hapticsEnabled = "settings.hapticsEnabled"
        static let showTranslation = "settings.showLyricsTranslation"
        static let showRomaji = "settings.showLyricsRomaji"  // migrated to `annotation`
        static let annotation = "settings.lyricsAnnotation"
        static let verbatimLyrics = "settings.verbatimLyrics"
        static let lyricsOffset = "settings.lyricsOffsetSeconds"
        static let glassRipple = "settings.glassRippleEnabled"
        static let glassTransparency = "settings.glassTransparency"
        static let customBackground = "settings.customBackgroundEnabled"
        static let customBackgroundOpacity = "settings.customBackgroundOpacity"
        static let customBackgroundBlur = "settings.customBackgroundBlur"
        static let customBackgroundDim = "settings.customBackgroundDim"
        static let bottomBarCollapse = "settings.bottomBarCollapseEnabled"
        static let toastEnabled = "settings.toastEnabled"
        static let lockScreenLyrics = "settings.lockScreenLyrics"
        static let automixTempoMatch = "settings.automixTempoMatch"
        static let automixBars = "settings.automixTransitionBars"
        static let automixConfidence = "settings.automixConfidence"
        static let automixMaxRate = "settings.automixMaxRate"
        static let notificationLyrics = "settings.notificationLyrics"
        static let accentColor = "settings.accentColor"
        static let bottomBarMarquee = "settings.bottomBarMarqueeEnabled"
        static let volume = "settings.volume"
        static let fmMode = "settings.fmMode"
        static let unblock = "settings.enableUnblock"
        static let unblockSources = "settings.enabledUnblockSources"
        /// Device-local, not synced: it names custom sources only this
        /// device has.
        static let audioSourceOrder = "settings.audioSourceOrder"
        static let desktopLyrics = "settings.showDesktopLyrics"
        static let showHotSearch = "settings.showHotSearch"
        static let lyricsFontScale = "settings.lyricsFontScale"
        static let automix = "settings.automixEnabled"
        static let automixTransitions = "settings.automixTransitions"
        static let automixOrder = "settings.automixOrder"
        static let loudnessCompensation = "settings.loudnessCompensation"
        static let audioCacheLimit = "settings.audioCacheLimit"
        #if os(macOS)
        static let menuBarPlayer = "settings.showMenuBarPlayer"
        static let spatialAudioPlayback = "settings.spatialAudioPlayback"
        static let automixStems = "settings.automixStems"
        static let outputDevice = "settings.outputDeviceUID"
        #endif
        static let desktopLyricsCentered = "settings.desktopLyricsCentered"
        static let mainWindowAmbientBackground = "settings.showMainWindowAmbientBackground"
        static let mainWindowAmbientBackgroundIntensity = "settings.mainWindowAmbientBackgroundIntensity"
        static let enableAudioCache = "settings.enableAudioCache"
        static let audioCacheSizeMB = "settings.audioCacheSizeMB"
        static let audioCacheAutomatic = "settings.audioCacheAutomatic"
        #if os(iOS)
        static let soundEffectPreset = "settings.soundEffectPreset"
        static let customEqualizerGains = "settings.customEqualizerGains"
        static let proSoundEnabled = "settings.proSoundEnabled"
        static let carSoundOptimize = "settings.carSoundOptimize"
        static let pitchSemitones = "settings.pitchSemitones"
        static let showExploreTab = "settings.showExploreTab"
        static let showFMTab = "settings.showFMTab"
        static let showSearchTab = "settings.showSearchTab"
        static let showHomeShazam = "settings.showHomeShazam"
        static let showHomeStats = "settings.showHomeStats"
        static let showXimalayaLoadMoreButton = "settings.showXimalayaLoadMoreButton"
        #endif
    }

    /// 当前网络的期望音质（播放链路唯一读取的档位）。由
    /// `wifiQuality` / `cellularQuality` 按当前网络同步而来；在本页之外
    /// （如设置页）直接改它时，反写回当前网络的那份期望，两边不打架。
    /// 音源优选页为当前歌曲临时切档走 `setTemporaryAudioQuality`，
    /// 不反写期望。
    @Published var audioQuality: AudioQuality {
        didSet {
            UserDefaults.standard.set(audioQuality.rawValue, forKey: Keys.quality)
            guard !qualitySyncSuspended else { return }
            let preference = SourceQualityPreference(audioQuality)
            qualitySyncSuspended = true
            if isCellularNetwork {
                if cellularQuality != preference { cellularQuality = preference }
            } else if wifiQuality != preference {
                wifiQuality = preference
            }
            qualitySyncSuspended = false
        }
    }

    /// 音源优选：音源模式（自动/官方/自定义）。
    @Published var sourceMode: SourceMode {
        didSet { UserDefaults.standard.set(sourceMode.rawValue, forKey: Keys.sourceMode) }
    }

    /// 综合搜索固定音源（LX 自定义源 id）：nil = 自动用筛选出的
    /// 优质音源竞速锁定；固定后综合搜索点播优先走该音源，
    /// 失败明示并回退其他优质音源。综合搜索不用官方取链。
    @Published var comprehensiveFixedSourceID: String? {
        didSet {
            if let comprehensiveFixedSourceID {
                UserDefaults.standard.set(comprehensiveFixedSourceID, forKey: Keys.comprehensiveFixedSource)
            } else {
                UserDefaults.standard.removeObject(forKey: Keys.comprehensiveFixedSource)
            }
        }
    }

    /// 音源优选：Wi-Fi（及有线等非蜂窝网络）下的期望音质。
    @Published var wifiQuality: SourceQualityPreference = .exhigh {
        didSet {
            UserDefaults.standard.set(wifiQuality.rawValue, forKey: Keys.wifiQuality)
            syncAudioQualityFromNetworkPreference()
        }
    }

    /// 音源优选：蜂窝网络下的期望音质。
    @Published var cellularQuality: SourceQualityPreference = .exhigh {
        didSet {
            UserDefaults.standard.set(cellularQuality.rawValue, forKey: Keys.cellularQuality)
            syncAudioQualityFromNetworkPreference()
        }
    }

    /// 音源优选：优先全景声。下一首取流时生效（当前歌曲不中断重取）。
    @Published var preferAtmos: Bool = false {
        didSet { UserDefaults.standard.set(preferAtmos, forKey: Keys.preferAtmos) }
    }

    /// 当前是否为蜂窝网络（`NWPathMonitor` 实测；未知时按非蜂窝计）。
    @Published private(set) var isCellularNetwork = false

    /// 同步互斥：`audioQuality` 与双网络期望互相写回时防递归。
    private var qualitySyncSuspended = false
    private let networkMonitor = NWPathMonitor()

    /// 把当前网络的期望同步到 `audioQuality`。
    private func syncAudioQualityFromNetworkPreference() {
        guard !qualitySyncSuspended else { return }
        let target = (isCellularNetwork ? cellularQuality : wifiQuality).audioQuality
        guard audioQuality != target else { return }
        qualitySyncSuspended = true
        audioQuality = target
        qualitySyncSuspended = false
    }

    /// 只为当前歌曲临时切档（音源优选点选/切最佳时用）：改
    /// `audioQuality` 让重新取流按此档位请求，但不反写 Wi-Fi/蜂窝期望；
    /// 切完由调用方用原值再调用一次恢复。
    func setTemporaryAudioQuality(_ quality: AudioQuality) {
        qualitySyncSuspended = true
        audioQuality = quality
        qualitySyncSuspended = false
    }

    static let audioCacheSizeRangeMB = 100...10_000
    static let audioCacheSizeStepMB = 100

    /// Use locally stored audio files before resolving a remote source and
    /// retain completed remote playback for future requests. The 歌曲缓存
    /// switch on both platforms, one key for both. Off, downloads still play
    /// and existing cache is kept (clearing is separate), but nothing is read
    /// from it or added to it. On macOS the engine still needs local files
    /// while it plays; `EngineAudioCache` keeps those as temporary files and
    /// removes them once playback is done with them.
    @Published var enableAudioCache: Bool = true {
        didSet { UserDefaults.standard.set(enableAudioCache, forKey: Keys.enableAudioCache) }
    }

    /// Size the song cache from the device's free space instead of
    /// `audioCacheSizeMB`; see `AutomaticCacheLimit`.
    @Published var audioCacheAutomatic: Bool = true {
        didSet { UserDefaults.standard.set(audioCacheAutomatic, forKey: Keys.audioCacheAutomatic) }
    }

    static func normalizedAudioCacheSizeMB(_ value: Int) -> Int {
        let boundedValue = min(
            max(value, audioCacheSizeRangeMB.lowerBound),
            audioCacheSizeRangeMB.upperBound
        )
        let distanceFromLowerBound = boundedValue - audioCacheSizeRangeMB.lowerBound
        return audioCacheSizeRangeMB.lowerBound
            + Int((Double(distanceFromLowerBound) / Double(audioCacheSizeStepMB)).rounded())
                * audioCacheSizeStepMB
    }

    @Published var audioCacheSizeMB: Int = 0 {
        didSet {
            let normalizedValue = Self.normalizedAudioCacheSizeMB(audioCacheSizeMB)
            guard normalizedValue == audioCacheSizeMB else {
                audioCacheSizeMB = normalizedValue
                return
            }
            UserDefaults.standard.set(audioCacheSizeMB, forKey: Keys.audioCacheSizeMB)
        }
    }

    @Published var appearance: AppAppearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Keys.appearance) }
    }

    @Published var nowPlayingMode: NowPlayingMode {
        didSet { UserDefaults.standard.set(nowPlayingMode.rawValue, forKey: Keys.nowPlayingMode) }
    }

    @Published var landscapeNowPlayingStyle: LandscapeNowPlayingStyle {
        didSet {
            UserDefaults.standard.set(
                landscapeNowPlayingStyle.rawValue, forKey: Keys.landscapeNowPlayingStyle
            )
        }
    }

    @Published var openAlbumOnArtworkClick: Bool {
        didSet { UserDefaults.standard.set(openAlbumOnArtworkClick, forKey: Keys.openAlbumOnArtworkClick) }
    }

    /// On iPhone, swipe left from the now-playing lyrics to the song's
    /// comments. Off keeps the lyrics alone; 查看评论 in the menu still
    /// opens them (#225).
    @Published var swipeToComments: Bool {
        didSet { UserDefaults.standard.set(swipeToComments, forKey: Keys.swipeToComments) }
    }

    /// Light taps on iPhone: opening now playing, the dismiss threshold,
    /// play / pause, skip and like (#215). On by default.
    @Published var hapticsEnabled: Bool {
        didSet { UserDefaults.standard.set(hapticsEnabled, forKey: Keys.hapticsEnabled) }
    }

    @Published var showLyricsTranslation: Bool {
        didSet { UserDefaults.standard.set(showLyricsTranslation, forKey: Keys.showTranslation) }
    }

    /// Check for updates on launch. When off, no update sheet appears
    /// automatically; the user can still check manually (#42).

    /// Reading shown for Japanese lyrics: a romaji line above, furigana over
    /// the kanji, or nothing.
    @Published var lyricsAnnotation: LyricsAnnotation {
        didSet { UserDefaults.standard.set(lyricsAnnotation.rawValue, forKey: Keys.annotation) }
    }

    /// Karaoke-style word-by-word highlighting: the service's own timing when the
    /// song has verbatim (yrc) lyrics, else the line's time spread across its
    /// characters.
    @Published var verbatimLyrics: Bool {
        didSet { UserDefaults.standard.set(verbatimLyrics, forKey: Keys.verbatimLyrics) }
    }
    /// User lyrics timing offset in seconds (positive = lyrics earlier).
    @Published var lyricsOffsetSeconds: Double {
        didSet { UserDefaults.standard.set(lyricsOffsetSeconds, forKey: Keys.lyricsOffset) }
    }
    /// Water-on-glass ripple effects on glass surfaces.
    @Published var glassRippleEnabled: Bool {
        didSet { UserDefaults.standard.set(glassRippleEnabled, forKey: Keys.glassRipple) }
    }

    /// 全局液态玻璃透明度：0 最实（磨砂）、1 最透。默认 0.92——比用户
    /// 视频还透、接近清玻璃：底下卡片文字图片明显透出，只靠边缘高光 +
    /// 轻微模糊 + 文字对比可读，不要粉白实心。玻璃材质公式随该值单调
    /// 变透（GlassSurfaceView：材质 alpha 与填充 alpha 均随 t 增大而减小）。
    nonisolated static let glassTransparencyRange = 0.0...1.0
    nonisolated static let defaultGlassTransparency = 0.92

    nonisolated static func normalizedGlassTransparency(_ value: Double) -> Double {
        guard value.isFinite else { return defaultGlassTransparency }
        return min(max(value, glassTransparencyRange.lowerBound), glassTransparencyRange.upperBound)
    }

    @Published var glassTransparency: Double {
        didSet {
            let normalized = Self.normalizedGlassTransparency(glassTransparency)
            guard normalized == glassTransparency else {
                glassTransparency = normalized
                return
            }
            UserDefaults.standard.set(glassTransparency, forKey: Keys.glassTransparency)
        }
    }

    /// 自定义背景图（相册选图，图片文件只存本地 Documents）。
    @Published var customBackgroundEnabled: Bool {
        didSet { UserDefaults.standard.set(customBackgroundEnabled, forKey: Keys.customBackground) }
    }
    /// 背景图不透明度 0...1，默认 0.85。
    @Published var customBackgroundOpacity: Double {
        didSet { UserDefaults.standard.set(min(max(customBackgroundOpacity, 0), 1), forKey: Keys.customBackgroundOpacity) }
    }
    /// 背景图模糊程度 0...1，默认 0.35。
    @Published var customBackgroundBlur: Double {
        didSet { UserDefaults.standard.set(min(max(customBackgroundBlur, 0), 1), forKey: Keys.customBackgroundBlur) }
    }
    /// 背景图暗化/遮罩程度 0...1，默认 0.18（文字可读保底）。
    @Published var customBackgroundDim: Double {
        didSet { UserDefaults.standard.set(min(max(customBackgroundDim, 0), 1), forKey: Keys.customBackgroundDim) }
    }

    /// 底栏滚动收缩（Safari 式三段收缩态），默认开。
    /// 顶部提示弹窗开关（2026-12-12 用户要求可关掉/打开），默认开。
    @Published var toastEnabled: Bool {
        didSet { UserDefaults.standard.set(toastEnabled, forKey: Keys.toastEnabled) }
    }

    /// 锁屏歌词（2026-12-12 用户要求），默认开。
    @Published var lockScreenLyrics: Bool {
        didSet { UserDefaults.standard.set(lockScreenLyrics, forKey: Keys.lockScreenLyrics) }
    }

    /// AutoMix 优化项（2026-12-12）：速度匹配/过渡小节/分析置信度/
    /// 最大速度调整，真实写入 TransitionPlanner.Config。
    @Published var automixTempoMatch: Bool {
        didSet { UserDefaults.standard.set(automixTempoMatch, forKey: Keys.automixTempoMatch) }
    }
    @Published var automixTransitionBars: Int {
        didSet { UserDefaults.standard.set(automixTransitionBars, forKey: Keys.automixBars) }
    }
    @Published var automixConfidence: Double {
        didSet { UserDefaults.standard.set(automixConfidence, forKey: Keys.automixConfidence) }
    }
    @Published var automixMaxRate: Double {
        didSet { UserDefaults.standard.set(automixMaxRate, forKey: Keys.automixMaxRate) }
    }

    /// 通知栏显示当前歌词（2026-12-12 系统播放页），默认关。
    @Published var notificationLyrics: Bool {
        didSet { UserDefaults.standard.set(notificationLyrics, forKey: Keys.notificationLyrics) }
    }
    @Published var accentColor: String {
        didSet { UserDefaults.standard.set(accentColor, forKey: Keys.accentColor) }
    }

    @Published var bottomBarCollapseEnabled: Bool {
        didSet { UserDefaults.standard.set(bottomBarCollapseEnabled, forKey: Keys.bottomBarCollapse) }
    }
    /// 收缩态歌名歌手跑马灯滚动，默认开；关则静态截断。
    @Published var bottomBarMarqueeEnabled: Bool {
        didSet { UserDefaults.standard.set(bottomBarMarqueeEnabled, forKey: Keys.bottomBarMarquee) }
    }

    /// Resolve gray tracks from third-party sources (unblock-style).
    @Published var enableUnblock: Bool {
        didSet { UserDefaults.standard.set(enableUnblock, forKey: Keys.unblock) }
    }

    /// Built-in third-party sources eligible for gray-track resolution.
    /// Custom sources keep their own switch (`CustomSourceStore`), since
    /// this set syncs to devices that do not have them.
    @Published var enabledAudioSourceIDs: Set<AudioSourceID> {
        didSet {
            UserDefaults.standard.set(
                enabledAudioSourceIDs.map(\.rawValue).sorted(),
                forKey: Keys.unblockSources
            )
        }
    }

    /// The order unblock asks sources in, built-in and custom
    /// (`custom:<id>`) alike. Sources missing from it follow in default
    /// order; see `AudioSourceOrdering.effectiveOrder`.
    @Published var audioSourceOrder: [AudioSourceID] {
        didSet {
            UserDefaults.standard.set(audioSourceOrder.map(\.rawValue), forKey: Keys.audioSourceOrder)
        }
    }

    var canResolveUnblockedTracks: Bool {
        // 音源优选选了「官方」时第三方/自定义源不参与取流；「自动」与
        // 「自定义」沿用现有竞速链路（官方无地址或试听时多源竞速）。
        // enableUnblock 只是 pyncmd 内置解析源的开关（默认关），
        // 不能当全部音源总闸：此前它关着时 LX 自定义源从未参与
        // 取链（用户问「音源有在起作用吗」根因）。自定义源启用
        // 即参与；pyncmd 仅其开关开启时参与。
        sourceMode != .official
            && (CustomSourceStore.shared.hasEnabledSources
                || (enableUnblock && !enabledAudioSourceIDs.isEmpty))
    }

    /// The 热搜 list on the search page; off hides it (#101).
    @Published var showHotSearch: Bool {
        didSet { UserDefaults.standard.set(showHotSearch, forKey: Keys.showHotSearch) }
    }

    nonisolated static let lyricsFontScaleRange = 0.8...1.6

    /// `value` within `lyricsFontScaleRange`; 1 for a value that is no number.
    nonisolated static func normalizedLyricsFontScale(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return min(max(value, lyricsFontScaleRange.lowerBound), lyricsFontScaleRange.upperBound)
    }

    /// Multiplier on the now-playing lyrics' text size, 1 as designed (#187).
    @Published var lyricsFontScale: Double {
        didSet {
            let normalized = Self.normalizedLyricsFontScale(lyricsFontScale)
            guard normalized == lyricsFontScale else {
                lyricsFontScale = normalized
                return
            }
            UserDefaults.standard.set(lyricsFontScale, forKey: Keys.lyricsFontScale)
        }
    }

    /// Floating desktop lyrics window (LyricsX-style).
    @Published var showDesktopLyrics: Bool {
        didSet { UserDefaults.standard.set(showDesktopLyrics, forKey: Keys.desktopLyrics) }
    }

    /// The AutoMix master switch. Off means no per-track analysis at all, and
    /// every sub-setting below is inert. Opt-in: AutoMix costs CPU (analysis),
    /// sometimes network (the order's candidates) and sometimes GPU (stems),
    /// so it does not turn itself on.
    ///
    /// On iOS it also picks the player: on, playback moves from `AVPlayer` to
    /// the dual-deck engine (`AutoMixPlaybackBackend`); off, iOS keeps its
    /// `AVPlayer` path exactly as it was (#222).
    @Published var automixEnabled: Bool {
        didSet { UserDefaults.standard.set(automixEnabled, forKey: Keys.automix) }
    }

    /// Beat-matched / crossfaded hand-overs between queue tracks. Off still
    /// gives gapless playback, and off is *only* a statement about the seam:
    /// analysis still runs when another sub-setting below wants it.
    @Published var automixTransitionsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(automixTransitionsEnabled,
                                      forKey: Keys.automixTransitions)
        }
    }

    /// The `.autoMix` queue order — reorder the queue by how well the seams
    /// come out. It scores candidates, which means downloading tracks the
    /// listener has not asked for yet, so it is off by default even under an
    /// AutoMix that is on.
    @Published var automixOrderEnabled: Bool {
        didSet { UserDefaults.standard.set(automixOrderEnabled, forKey: Keys.automixOrder) }
    }

    /// Even out mastering loudness differences between songs, so the next
    /// track does not arrive several dB louder. Needs AutoMix's per-track
    /// analysis, so it is inert while AutoMix is off.
    @Published var loudnessCompensationEnabled: Bool {
        didSet {
            UserDefaults.standard.set(loudnessCompensationEnabled,
                                      forKey: Keys.loudnessCompensation)
        }
    }
    #if os(macOS)

    /// Play through the system `AVPlayer` instead of the AutoMix engine while
    /// AutoMix is off, so macOS can attach AirPods Spatial Audio (#179). Opt-in:
    /// the engine path keeps gapless hand-overs and is what everyone gets by
    /// default. Ignored while AutoMix is on, which needs the engine.
    @Published var spatialAudioPlaybackEnabled: Bool {
        didSet {
            UserDefaults.standard.set(spatialAudioPlaybackEnabled,
                                      forKey: Keys.spatialAudioPlayback)
        }
    }

    /// Let a hand-over separate stems on the GPU. Real money in heat and
    /// battery, and it needs a model on disk, so it is opt-in on top of
    /// opt-in; without it every gesture plays its whole-mix form.
    @Published var automixStemsEnabled: Bool {
        didSet { UserDefaults.standard.set(automixStemsEnabled, forKey: Keys.automixStems) }
    }

    /// Audio cache LRU limit in bytes; 0 = unlimited. AudioCache reads the
    /// same defaults key at startup and receives changes from here.
    @Published var audioCacheLimit: Int64 {
        didSet {
            UserDefaults.standard.set(audioCacheLimit, forKey: Keys.audioCacheLimit)
            Task { await EngineAudioCache.shared.setLimitBytes(audioCacheLimit) }
        }
    }

    /// CoreAudio UID of the chosen output device; "" follows the system
    /// default. UID rather than the numeric AudioDeviceID, which is not
    /// stable across launches. Written by `AudioOutputController`.
    @Published var outputDeviceUID: String {
        didSet { UserDefaults.standard.set(outputDeviceUID, forKey: Keys.outputDevice) }
    }
    #endif

    /// Lock the desktop-lyrics capsule to the horizontal centre of the screen
    /// instead of the free-drag position (#48).
    @Published var desktopLyricsCentered: Bool {
        didSet { UserDefaults.standard.set(desktopLyricsCentered, forKey: Keys.desktopLyricsCentered) }
    }

    static let mainWindowAmbientBackgroundIntensityRange = 0.5...1.5

    /// Default song-cache ceiling, shared with `AudioCache` so the two cannot
    /// disagree about what "unset" means. iOS sizes `EngineAudioCache` from its
    /// own cache settings instead (see `AutoMixPlaybackBackend`), and only
    /// reads this as the value before that first sizing.
    nonisolated static let defaultAudioCacheLimit: Int64 = 2_147_483_648  // 2 GB

    /// Artwork-tinted overlay on the main app interface.
    @Published var showMainWindowAmbientBackground: Bool {
        didSet {
            UserDefaults.standard.set(
                showMainWindowAmbientBackground,
                forKey: Keys.mainWindowAmbientBackground
            )
        }
    }

    /// Multiplier applied to the main interface's artwork tint.
    @Published var mainWindowAmbientBackgroundIntensity: Double {
        didSet {
            UserDefaults.standard.set(
                mainWindowAmbientBackgroundIntensity,
                forKey: Keys.mainWindowAmbientBackgroundIntensity
            )
        }
    }

    #if os(iOS)
    /// Tab bar (#110): the 精选 tab. 推荐 and 我的 always show.
    @Published var showExploreTab: Bool {
        didSet { UserDefaults.standard.set(showExploreTab, forKey: Keys.showExploreTab) }
    }

    /// Tab bar (#110): the 漫游 (personal FM) tab.
    @Published var showFMTab: Bool {
        didSet { UserDefaults.standard.set(showFMTab, forKey: Keys.showFMTab) }
    }

    /// Tab bar (#110): search as a tab of its own, as before. Off leaves
    /// search to be reached from within the other tabs.
    @Published var showSearchTab: Bool {
        didSet { UserDefaults.standard.set(showSearchTab, forKey: Keys.showSearchTab) }
    }

    /// 首页听歌识曲入口显示开关（默认开，关了首页入口消失）。
    @Published var showHomeShazam: Bool {
        didSet { UserDefaults.standard.set(showHomeShazam, forKey: Keys.showHomeShazam) }
    }

    /// 首页听歌统计入口显示开关（默认开）。
    @Published var showHomeStats: Bool {
        didSet { UserDefaults.standard.set(showHomeStats, forKey: Keys.showHomeStats) }
    }

    /// 相声页「加载更多」大按钮显示开关（默认关：滚动自动加载，
    /// 不显示大按钮；打开后才显示按钮手动加载）。
    @Published var showXimalayaLoadMoreButton: Bool {
        didSet { UserDefaults.standard.set(showXimalayaLoadMoreButton, forKey: Keys.showXimalayaLoadMoreButton) }
    }

    @Published var soundEffectPreset: SoundEffectPreset {
        didSet {
            UserDefaults.standard.set(soundEffectPreset.rawValue, forKey: Keys.soundEffectPreset)
            publishSoundEffectParameters()
        }
    }

    /// 专业音效总开关：关 = 直通原声（EQ/空间/混响/压缩全旁通）。
    @Published var proSoundEnabled: Bool {
        didSet {
            UserDefaults.standard.set(proSoundEnabled, forKey: Keys.proSoundEnabled)
            publishSoundEffectParameters()
        }
    }

    /// 车载音响优化：低频/人声补偿 + 动态压缩，叠加在当前预设上。
    @Published var carSoundOptimize: Bool {
        didSet {
            UserDefaults.standard.set(carSoundOptimize, forKey: Keys.carSoundOptimize)
            publishSoundEffectParameters()
        }
    }

    /// 升降调半音数（-6...6，变调不变速，音频 tap 内 OLA 变调）。
    @Published var pitchSemitones: Float {
        didSet {
            let clamped = min(max(pitchSemitones, -6), 6)
            if clamped != pitchSemitones { pitchSemitones = clamped; return }
            UserDefaults.standard.set(pitchSemitones, forKey: Keys.pitchSemitones)
            publishSoundEffectParameters()
        }
    }

    @Published private(set) var customEqualizerGains: [Float] {
        didSet {
            let normalized = EqualizerConfiguration(gains: customEqualizerGains).gains
            guard normalized == customEqualizerGains else {
                customEqualizerGains = normalized
                return
            }
            UserDefaults.standard.set(
                normalized.map(Double.init), forKey: Keys.customEqualizerGains)
            if soundEffectPreset == .custom { publishSoundEffectParameters() }
        }
    }

    var customEqualizerConfiguration: EqualizerConfiguration {
        EqualizerConfiguration(gains: customEqualizerGains)
    }

    var isCustomEqualizerEnabled: Bool {
        soundEffectPreset == .custom
    }

    func selectSoundEffect(_ preset: SoundEffectPreset) {
        soundEffectPreset = preset
    }

    func setCustomEqualizerEnabled(_ isEnabled: Bool) {
        if isEnabled {
            soundEffectPreset = .custom
        } else if soundEffectPreset == .custom {
            soundEffectPreset = .original
        }
    }

    func updateCustomEqualizerGain(at index: Int, to value: Float) {
        guard customEqualizerGains.indices.contains(index) else { return }
        var gains = customEqualizerGains
        gains[index] = min(
            max(value, EqualizerConfiguration.gainRange.lowerBound),
            EqualizerConfiguration.gainRange.upperBound)
        customEqualizerGains = gains
        if soundEffectPreset != .custom { soundEffectPreset = .custom }
    }

    func resetCustomEqualizer() {
        customEqualizerGains = EqualizerConfiguration.flat.gains
        if soundEffectPreset != .custom { soundEffectPreset = .custom }
    }

    private func publishSoundEffectParameters() {
        SoundEffectParameterStore.publish(
            SoundEffectParameters(
                preset: soundEffectPreset,
                custom: customEqualizerConfiguration,
                enabled: proSoundEnabled,
                carOptimize: carSoundOptimize),
            pitchSemitones: pitchSemitones)
    }
    #endif

    private init() {
        let defaults = UserDefaults.standard
        audioQuality = defaults.string(forKey: Keys.quality).flatMap(AudioQuality.init) ?? .lossless // 默认无损优先（2026-12-12 按 Apple Music 式优化）
        sourceMode = defaults.string(forKey: Keys.sourceMode).flatMap(SourceMode.init) ?? .auto
        comprehensiveFixedSourceID = defaults.string(forKey: Keys.comprehensiveFixedSource)
        enableAudioCache = defaults.flag(Keys.enableAudioCache, default: true)
        // A size somebody chose stays chosen; the untouched default becomes automatic.
        audioCacheAutomatic = defaults.object(forKey: Keys.audioCacheAutomatic) as? Bool
            ?? (defaults.object(forKey: Keys.audioCacheSizeMB) as? Int).map { $0 == AudioCache.defaultMaximumSizeMB } ?? true
        let storedAudioCacheSizeMB = defaults.object(forKey: Keys.audioCacheSizeMB) as? Int
            ?? AudioCache.defaultMaximumSizeMB
        let normalizedAudioCacheSizeMB = Self.normalizedAudioCacheSizeMB(storedAudioCacheSizeMB)
        audioCacheSizeMB = normalizedAudioCacheSizeMB
        defaults.set(normalizedAudioCacheSizeMB, forKey: Keys.audioCacheSizeMB)
        appearance = defaults.string(forKey: Keys.appearance).flatMap(AppAppearance.init) ?? .auto
        nowPlayingMode = defaults.string(forKey: Keys.nowPlayingMode).flatMap(NowPlayingMode.init) ?? .immersive
        landscapeNowPlayingStyle = defaults.string(forKey: Keys.landscapeNowPlayingStyle)
            .flatMap(LandscapeNowPlayingStyle.init) ?? .classic
        openAlbumOnArtworkClick = defaults.flag(Keys.openAlbumOnArtworkClick, default: true)
        swipeToComments = defaults.flag(Keys.swipeToComments, default: true)
        hapticsEnabled = defaults.flag(Keys.hapticsEnabled, default: true)
        showLyricsTranslation = defaults.flag(Keys.showTranslation, default: true)
        // Carry over the old on/off romaji toggle for anyone who had it on.
        lyricsAnnotation = defaults.string(forKey: Keys.annotation).flatMap(LyricsAnnotation.init)
            ?? (defaults.bool(forKey: Keys.showRomaji) ? .romaji : .off)
        verbatimLyrics = defaults.flag(Keys.verbatimLyrics, default: true)
        lyricsOffsetSeconds = defaults.double(forKey: Keys.lyricsOffset)
        glassRippleEnabled = defaults.flag(Keys.glassRipple, default: true)
        glassTransparency = Self.normalizedGlassTransparency(
            defaults.object(forKey: Keys.glassTransparency) as? Double ?? Self.defaultGlassTransparency)
        customBackgroundEnabled = defaults.flag(Keys.customBackground, default: false)
        customBackgroundOpacity = defaults.object(forKey: Keys.customBackgroundOpacity) as? Double ?? 0.85
        customBackgroundBlur = defaults.object(forKey: Keys.customBackgroundBlur) as? Double ?? 0.35
        customBackgroundDim = defaults.object(forKey: Keys.customBackgroundDim) as? Double ?? 0.18
        bottomBarCollapseEnabled = defaults.flag(Keys.bottomBarCollapse, default: true)
        toastEnabled = defaults.flag(Keys.toastEnabled, default: true)
        lockScreenLyrics = defaults.flag(Keys.lockScreenLyrics, default: true)
        automixTempoMatch = defaults.flag(Keys.automixTempoMatch, default: true)
        automixTransitionBars = defaults.object(forKey: Keys.automixBars) as? Int ?? 8
        automixConfidence = defaults.object(forKey: Keys.automixConfidence) as? Double ?? 0.6
        automixMaxRate = defaults.object(forKey: Keys.automixMaxRate) as? Double ?? 0.04
        notificationLyrics = defaults.flag(Keys.notificationLyrics, default: false)
        accentColor = defaults.string(forKey: Keys.accentColor) ?? "red"
        bottomBarMarqueeEnabled = defaults.flag(Keys.bottomBarMarquee, default: true)
        enableUnblock = defaults.flag(Keys.unblock, default: false)
        if let rawSourceIDs = defaults.stringArray(forKey: Keys.unblockSources) {
            enabledAudioSourceIDs = Set(rawSourceIDs.compactMap(AudioSourceID.init).filter(\.isBuiltIn))
        } else {
            // Uaena Music: built-in gray-track sources ship OFF by default;
            // only user-imported LX sources resolve tracks out of the box.
            enabledAudioSourceIDs = []
        }
        audioSourceOrder = (defaults.stringArray(forKey: Keys.audioSourceOrder) ?? [])
            .compactMap(AudioSourceID.init(rawValue:))
        showDesktopLyrics = defaults.flag(Keys.desktopLyrics, default: false)
        showHotSearch = defaults.flag(Keys.showHotSearch, default: true)
        lyricsFontScale = Self.normalizedLyricsFontScale(
            defaults.object(forKey: Keys.lyricsFontScale) as? Double ?? 1)
        automixEnabled = defaults.flag(Keys.automix, default: false)
        automixTransitionsEnabled =
            defaults.flag(Keys.automixTransitions, default: true)
        automixOrderEnabled = defaults.flag(Keys.automixOrder, default: false)
        loudnessCompensationEnabled =
            defaults.flag(Keys.loudnessCompensation, default: true)
        #if os(macOS)
        spatialAudioPlaybackEnabled =
            defaults.flag(Keys.spatialAudioPlayback, default: false)
        automixStemsEnabled = defaults.flag(Keys.automixStems, default: false)
        audioCacheLimit = (defaults.object(forKey: Keys.audioCacheLimit) as? Int64)
            ?? Self.defaultAudioCacheLimit
        outputDeviceUID = defaults.string(forKey: Keys.outputDevice) ?? ""
        #endif
        desktopLyricsCentered = defaults.flag(Keys.desktopLyricsCentered, default: false)
        showMainWindowAmbientBackground = defaults.object(
            forKey: Keys.mainWindowAmbientBackground
        ) as? Bool ?? true
        let storedAmbientBackgroundIntensity = defaults.object(
            forKey: Keys.mainWindowAmbientBackgroundIntensity
        ) as? Double ?? 1
        mainWindowAmbientBackgroundIntensity = min(
            max(storedAmbientBackgroundIntensity, Self.mainWindowAmbientBackgroundIntensityRange.lowerBound),
            Self.mainWindowAmbientBackgroundIntensityRange.upperBound
        )
        #if os(iOS)
        showExploreTab = defaults.flag(Keys.showExploreTab, default: true)
        showFMTab = defaults.flag(Keys.showFMTab, default: true)
        showSearchTab = defaults.flag(Keys.showSearchTab, default: true)
        showHomeShazam = defaults.flag(Keys.showHomeShazam, default: true)
        showHomeStats = defaults.flag(Keys.showHomeStats, default: true)
        showXimalayaLoadMoreButton = defaults.flag(Keys.showXimalayaLoadMoreButton, default: false)
        soundEffectPreset = SoundEffectPreferences.preset(
            from: defaults, key: Keys.soundEffectPreset)
        customEqualizerGains = SoundEffectPreferences.customConfiguration(
            from: defaults, key: Keys.customEqualizerGains).gains
        proSoundEnabled = defaults.flag(Keys.proSoundEnabled, default: true)
        carSoundOptimize = defaults.flag(Keys.carSoundOptimize, default: false)
        pitchSemitones = min(max(defaults.float(forKey: Keys.pitchSemitones), -6), 6)
        publishSoundEffectParameters()
        #endif
        // 网络类型变化时把 audioQuality 切到该网络的期望档位。回调先到
        // 主队列再进 MainActor，避免与设置写入竞态。
        // 双网络期望首次缺省时以既有 audioQuality 为种子，升级不改用户档位。
        wifiQuality = defaults.string(forKey: Keys.wifiQuality)
            .flatMap(SourceQualityPreference.init) ?? SourceQualityPreference(audioQuality)
        cellularQuality = defaults.string(forKey: Keys.cellularQuality)
            .flatMap(SourceQualityPreference.init) ?? SourceQualityPreference(audioQuality)
        preferAtmos = defaults.flag(Keys.preferAtmos, default: false)
        networkMonitor.pathUpdateHandler = { [weak self] path in
            let cellular = path.usesInterfaceType(.cellular)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isCellularNetwork = cellular
                self.syncAudioQualityFromNetworkPreference()
            }
        }
        networkMonitor.start(queue: DispatchQueue(label: "settings.network-monitor"))
    }
}

private extension UserDefaults {
    /// A stored Bool, or `fallback` when unset. Unlike `object(forKey:) as? Bool`
    /// it also reads launch-argument values (`-settings.x NO` arrives as a
    /// string), which `bool(forKey:)` parses.
    func flag(_ key: String, default fallback: Bool) -> Bool {
        object(forKey: key) == nil ? fallback : bool(forKey: key)
    }
}
