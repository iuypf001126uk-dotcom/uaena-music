# 0.5.25 需求台账（Coda 审计可借鉴项更新）

来源：`~/workspace/coda-audit/RESTORED-AUDIT-2026-12-13.md`，用户「然后更新过去」。
只借思路/协议事实独立实现，不抄 Coda 代码（AGPL 红线）。

| # | 需求 | 触达面 | 状态 |
|---|---|---|---|
| 1 | 期望音质 Wi-Fi/蜂窝分档（已有，核对不回退）+ 实际音质文件头探针（远程少量字节）+ 标称不符明确标出 + 优选逐项列格式/大小/码率/响应时间 | 设置持久化、音源优选页 | 进行中 |
| 2 | 插件权限确认 UI（net/storage/secrets/ui.web/files.pick + hosts，确认后启用）+ 能力版本化协商（search@1 形式，兼容五插件）；白名单与汽水签名门控不放宽 | 插件页、插件宿主桥、自动更新审计 | 进行中 |
| 3 | 播放 resolver 统一：本地优先、多源并发、达期望音质即播、失败当前位置换源、最佳报价记忆 | PlayerServiceIOS、UnblockService | 进行中 |
| 4 | 五插件 1.0.1：验 sha256、差异审计干净才更新内置；不干净停该插件保留旧版；汽水签名不扩大 | CodaPlugins 内置包、订阅源 | 审计中 |
| 5 | 不回退：高透明玻璃默认 96%、首页大封面横滑、各平台本平台推荐、底栏不叠字、弹窗最上层、切账号只走点头像、酷我音源已去、pdone 19 音源、pyncmd 默认关、椰子不内置、App 内无开源致谢 | 全 App | 交付前核对 |
| 6 | 只交付最终版 IPA 实文件，核实版本/构建/Bundle ID/设备族/最低 iOS/字节/md5，推送 GitHub 构建成功，仓库不转私密 | 交付 | 待构建 |

未真机验证项在交付回报中诚实列出；真机行为为最终判据。

## 扩大范围：按 Coda 源码逐模块对照（2026-12-13 追加）
- [x] 播放界面按 Coda：流动背景（NowPlayingFluidBackground→NowPlayingBackdrop 光晕漂移+封面呼吸，暂停冻结）、封面左右滑切歌（NowPlayingArtworkSwipe→沉浸/横屏布局）、封面/歌词/评论/列表分段（Panels→panelSwitch+pager 直达评论）、横屏左右分栏封面+歌词/评论切换（已有 RegularLayout 核对保留）、音量横条常显与音质徽标（已有保留）、歌名歌手左对齐大字（已有保留）
- [x] 探索跟随当前平台（Explore/AggregateExplore→非网易云本平台推荐封面，点开取歌）
- [x] 音乐库非网易云诚实空状态（LibraryView→platformNote）
- [x] iPad 侧边栏底部跟随当前平台+点头像切换（SidebarView→headerProfile+AccountSwitcher）
- [x] 搜索代表来源服从用户启用顺序（AggregateSearch/SearchIdentity→rankAggregated 优先级）
- [x] 聚合语义文案统一（AggregateMode→账号管理页脚说明；不做多平台首页混排，守定版）
- [x] Cover Flow（CoverFlowView/PhoneCoverFlow→自研 CoverFlowViewController，音乐库入口，倒影/吸附/点中心打开）
- [x] 运行日志启动即记录+下载/存储/设置/同步/账号分类（RunLog→bootstrap 提前+分类扩展）
- [x] 已下载页内搜索过滤（DownloadedMusicView→UISearchController 本地过滤）
- [x] 听歌报告实际秒数（ListeningLog/Accumulator→finishLast 回填+effectiveDuration）
- [x] 听歌报告周期/趋势/时段/分享卡、AMLL TTML 歌词源（含和声行并入翻译槽）
- [ ] 剩余：下载跨平台选源钉住、存储逐项细分删除、设置二级分组+搜索、性能采样、歌词并行竞速评分与逐曲源记忆、iPad 窄窗侧边栏自动收起、Cover Flow 横屏自动覆盖与歌单详情入口（本版为音乐库显式入口）
