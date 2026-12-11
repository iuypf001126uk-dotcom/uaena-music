# Uaena Music 开源项目调研与取舍

> 调研日期：2026-12-11。数据来源：GitHub API `GET https://api.github.com/repos/{owner}/{repo}`（stars、最近 push 时间 `pushed_at`、许可证 SPDX、仓库描述）；API 对许可证返回 `NOASSERTION`（Other）的项目，另查了 `GET /repos/{owner}/{repo}/license` 的许可证文件原文并在表中注明。查不到的如实标注，不推测填充。
>
> 本文档只做调研与判定，不代表已集成；判定结合 Uaena Music 现状：iOS 原生 Swift / SwiftUI 音乐 App，基座为 kumone（LGPL-3.0，本仓库 `LICENSE` 同为 LGPL-3.0），五平台 QQ / 网易云 / 酷狗 / 汽水 / 波点，LX 音源宿主；登录与接口已参考 guowenye/qishui-api、MakcRe/KuGouMusicApi、ldm0715/bowen_music、CharlesPikachu/musicdl（不在本次清单内）等自实现，不部署第三方 Node/Python 服务进 App。

## 判定口径

- **已用**：已作为基座、协议参考或接口对照实际用于本项目（多为参考后 Swift 自实现，而非整包引入）。
- **可借鉴**：值得下一步看思路、协议或合规引入；其中 GPL-3.0 / AGPL-3.0 项目只借鉴思路与协议事实，**不抄代码**——抄入会把整个 App 的许可证从 LGPL-3.0 升级为 GPL/AGPL 并触发更强的开源义务；MIT / Apache-2.0 / ISC / CC0 项目在保留版权声明的前提下可合规引入代码或数据。
- **不用**：已删除/查不到、无许可证、已停维、平台无关（macOS/Windows/桌面专属）、与现有实现重复或侵权风险高。

汇总：**已用 7 个 / 可借鉴 16 个 / 不用 12 个**（共 35 个）。

## 总表

| 项目 | stars | 最近更新（push） | 许可证 | 用途 | 判定与理由 |
|---|---|---|---|---|---|
| [Wow-CaiCai/Coda](https://github.com/Wow-CaiCai/Coda) | 1,599 | 2026-12-07 | 无（API 返回 null） | 面向 Mac/iPhone/iPad 的原生 SwiftUI 音乐客户端 | **不用（只作参考不抄）**：API 核实仓库只剩 `README.md` 一个文件、仓库体积 2 KB，代码已因侵权删光；无许可证，任何残留代码都不可复制。仅可从公开介绍层面参考产品形态 |
| [missuo/kumone](https://github.com/missuo/kumone) | 1,490 | 2026-12-11 | LGPL-3.0 | macOS/iOS 原生 SwiftUI 音乐播放器 | **已用**：本项目基座，播放器、曲库、歌词与界面骨架源于此，持续跟随上游更新 |
| [dimitris-c/AudioStreaming](https://github.com/dimitris-c/AudioStreaming) | 382 | 2026-12-07 | MIT | iOS Swift 音频流播放库，基于 AVAudioEngine，支持 Ogg Vorbis 等 | **可借鉴**：MIT 且同为 Swift/iOS，是均衡器、音频节点链、无缝播放与更多格式支持的候选底座；引入前需评估与现有 AVPlayer 播放链路的替换成本，先做小范围验证再决定是否整体切换 |
| [youshen2/MeloX](https://github.com/youshen2/MeloX) | 714 | 2026-12-05 | GPL-3.0 | iOS/macOS 原生 SwiftUI 第三方网易云客户端，液态玻璃设计 | **可借鉴（只看思路）**：液态玻璃界面与网易云功能组织可对照；GPL-3.0 代码不抄，避免许可证升级 |
| [mjhydri/BeatNet](https://github.com/mjhydri/BeatNet) | 543 | 2026-04-13 | CC-BY-4.0 | Python/PyTorch 的节拍、重拍、速度跟踪系统（ISMIR 2021 论文实现） | **不用**：重型深度学习模型，与 iOS 端实时播放场景不匹配（体积、算力、延迟）；CC-BY-4.0 也不是面向代码复用的许可证。节拍类效果如需做，优先用系统音频分析能力轻量实现 |
| [XIaodou0416/Beans-Music](https://github.com/XIaodou0416/Beans-Music) | 491 | 2026-10-21 | MIT | iOS 26 液态玻璃风格第三方音乐播放器（Swift） | **已用**：五平台独立 API 适配与液态玻璃界面形态的参考来源之一，接口逻辑已在 Swift 侧自实现 |
| WXRlW/Lyricify-Lyrics-Helper | 查不到 | 查不到 | 查不到 | （歌词辅助工具，仓库已不存在） | **不用**：GitHub API 返回 404，仓库已删除或改名且无法核实，不作为任何实现的依据 |
| [guowenye/qishui-api](https://github.com/guowenye/qishui-api) | 88 | 2026-07-26 | MIT | 汽水音乐 API（JavaScript） | **已用**：汽水搜索/取流等接口的对照参考，Swift 侧自实现；其后未再 push，汽水协议变化时需结合下方 libresoda / 逆向报告交叉验证 |
| [sodahub-org/libresoda](https://github.com/sodahub-org/libresoda) | 35 | 2026-11-25 | AGPL-3.0 | 汽水音乐 Rust 库：搜索/歌单/歌词/整曲取流（应用签名 + spade 解密 + 扫码登录） | **可借鉴（只看协议）**：签名接入、spade 解密与扫码登录的协议事实对补齐汽水登录/取流很有价值；AGPL-3.0 代码不抄，Rust 也不直接集成进 iOS 工程 |
| [sodahub-org/sodam](https://github.com/sodahub-org/sodam) | 207 | 2026-12-08 | AGPL-3.0 | 基于 GPUI + libresoda 的原生汽水音乐桌面客户端 | **不用**：桌面客户端，与 libresoda 的协议价值重复；看汽水协议看 libresoda 即可，界面形态对 iOS 无直接参考 |
| [guohuiyuan/music-lib](https://github.com/guohuiyuan/music-lib) | 231 | 2026-12-05 | AGPL-3.0 | Go 实现的网易云/QQ/酷狗/Bilibili/汽水等聚合搜索与下载核心库 | **可借鉴（只看协议）**：多平台聚合搜索的接口对照面很全，可用来核对五平台字段与取流参数；AGPL-3.0 代码不抄，Go 不集成 |
| [Mintcolour/bodian-music-api](https://github.com/Mintcolour/bodian-music-api) | 3 | 2026-10-15 | AGPL-3.0 | 波点音乐 API 客户端（Node.js/Electron，TypeScript） | **已用（参考）**：波点接口适配的参考来源之一，Swift 侧自实现；stars 极少且 AGPL，只作协议对照、不抄代码，后续以真机实测为准 |
| [ldm0715/bowen_music](https://github.com/ldm0715/bowen_music) | 30 | 2026-12-03 | GPL-3.0 | 非官方波点音乐第三方桌面客户端（WinUI 3，C#） | **已用（参考）**：波点登录流程的参考来源，登录逻辑已 Swift 自实现；GPL-3.0 代码不抄 |
| [yakult-green-tea/qq-music-api](https://github.com/yakult-green-tea/qq-music-api) | 35 | 2026-11-24 | MIT | 非官方 QQ 音乐 API，可独立部署或嵌入 Node.js/Electron/Serverless（TypeScript） | **可借鉴**：MIT 且仍在更新，是 QQ 接口与签名现状的对照源；不把 Node 服务塞进 App，只对照协议后 Swift 自实现 |
| [jixunmoe/qmweb-sign](https://github.com/jixunmoe/qmweb-sign) | 65 | 2025-06-12 | MIT | QQ 音乐网页端请求签名算法（zzc + ag-1，TypeScript） | **可借鉴**：签名算法本身可对照移植思路（MIT）；但已一年多未 push，QQ 签名若已轮换需先验证时效，不能直接照搬当现行方案 |
| [NeteaseCloudMusicApiEnhanced/api-enhanced](https://github.com/NeteaseCloudMusicApiEnhanced/api-enhanced) | 2,405 | 2026-12-11 | MIT | 网易云音乐 Node.js API 服务（增强版，接口覆盖最全） | **可借鉴**：MIT 且活跃，网易云接口字段/加密参数的权威对照源；只对照协议，App 内不部署 Node 服务 |
| [lucide-icons/lucide](https://github.com/lucide-icons/lucide) | 26,436 | 2026-12-11 | ISC（API 返回 NOASSERTION，许可证文件为 ISC） | 社区图标库，2,000+ 矢量 SVG 图标 | **可借鉴**：ISC 可合规使用；但 iOS 原生界面优先 SF Symbols，仅在 SF Symbols 缺失的图标上补 Lucide，并注意线宽风格统一 |
| [amll-dev/amll-ttml-db](https://github.com/amll-dev/amll-ttml-db) | 524 | 2026-12-11 | CC0-1.0 | AMLL 的 TTML 逐词歌词库 | **可借鉴（可直接用数据）**：CC0 无版权负担，是逐字歌词的数据源候选；集成需做歌曲匹配、本地缓存与离线兜底，匹配不到时回退平台歌词 |
| [sparkle-project/Sparkle](https://github.com/sparkle-project/Sparkle) | 10,048 | 2026-12-11 | MIT 式宽松许可证（API 返回 NOASSERTION，许可证文件为 MIT 风格授权文本） | macOS 软件更新框架 | **不用**：仅 macOS，iOS 用不了；iOS 侧小改动远程更新走现有自有机制即可 |
| [facebook/react](https://github.com/react/react) | 252,523 | 2026-12-11 | MIT | Web 与原生界面的 UI 库（JavaScript） | **不用**：本项目是原生 SwiftUI，不引入 React/React Native 技术栈 |
| [MakcRe/KuGouMusicApi](https://github.com/MakcRe/KuGouMusicApi) | 1,157 | 2026-12-05 | MIT | 酷狗音乐 Node.js API 服务 | **已用（参考）**：酷狗搜索/登录/取流接口的主要对照来源，Swift 侧自实现；持续活跃，酷狗协议变化时优先回看它 |
| [moli-lihuashi/Mineradio-Vision](https://github.com/moli-lihuashi/Mineradio-Vision) | 12 | 2026-12-08 | GPL-3.0 | 仅本地音乐的 Windows 桌面沉浸式播放器（Electron，歌词舞台/粒子视觉/液态玻璃） | **不用**：仓库已 archived 且自述无限期暂停更新，Windows/Electron 与 iOS 无关，GPL 代码不抄 |
| [1970905901/kgka_Music_hl](https://github.com/1970905901/kgka_Music_hl) | 18 | 2026-11-05 | 无（API 返回 null） | Flutter 开发的酷狗音乐客户端（fork 仓库） | **不用**：无许可证不可复制，Flutter 与原生 Swift 无关，酷狗协议已有 KuGouMusicApi 对照 |
| [jsososo/QQMusicApi](https://github.com/jsososo/QQMusicApi) | 1,638 | 2024-06-25 | GPL-3.0 | 基于 Express + Axios 的 QQ 音乐接口（Node.js） | **不用**：已两年多未 push，QQ 接口大概率已过时，且 GPL；QQ 对照改用仍活跃的 yakult-green-tea/qq-music-api |
| [Yyyangshenghao/simple-music](https://github.com/Yyyangshenghao/simple-music) | 15 | 2026-12-11 | GPL-3.0 | 跨平台桌面播放器（Electron + React）：网易云/QQ/Apple Music/本地，七种动态歌词样式、逐字歌词、动态背景 | **可借鉴（只看效果思路）**：动态歌词样式与逐字呈现的产品思路可参考；GPL + Electron 代码不抄 |
| [GitHub-ZC/wp_MusicApi](https://github.com/GitHub-ZC/wp_MusicApi) | 121 | 2023-02-20 | Apache-2.0 | QQ/酷我/咪咕/酷狗 Node.js 音乐接口（含 QQ 登录/扫码） | **不用**：2023 年后未再 push，各平台接口与登录流程已多轮变化，参考价值低于现有对照源 |
| [MeoProject/lx-music-api-server](https://github.com/MeoProject/lx-music-api-server) | 846 | 2026-11-30 | MIT | 适用于 LX Music 的解析接口服务器（Python 实现） | **可借鉴**：理解 LX 音源解析接口的服务端形态与协议细节，便于宿主侧兼容与自测；App 内不嵌 Python 服务 |
| [lyswhut/lx-music-mobile](https://github.com/lyswhut/lx-music-mobile) | 20,030 | 2026-11-29 | Apache-2.0 | 基于 React Native 的音乐软件（LX Music 移动端） | **已用（协议参考）**：LX 音源宿主的音源 JS API 与兼容行为以它为准绳对照实现；React Native 代码本身不引入 |
| [jiajia2222/Moumusic](https://github.com/jiajia2222/Moumusic) | 31 | 2026-12-10 | LGPL-3.0 | 基于 Kumone 与 LX Music Mobile 的跨平台音乐客户端（Swift）：自定义 LX 音源、聚合搜索、多平台切换、歌词与播放 | **可借鉴（重点）**：与本项目同基座（kumone）、同语言（Swift）、同许可证（LGPL-3.0），LX 音源管理与聚合搜索的实现可合规对照甚至借鉴代码（保留许可证与版权声明）；stars 少，需逐文件审计后再用 |
| [chongya369/qqmusic-api-py](https://github.com/chongya369/qqmusic-api-py) | 2 | 2026-09-13 | GPL-3.0 | QQ 音乐 Web 接口的 Python 反向代理封装 | **不用**：2 stars、GPL、功能与 yakult-green-tea/qq-music-api 重复且更弱 |
| [XxHuberrr/Mineradio-paused](https://github.com/XxHuberrr/Mineradio-paused) | 11,529 | 2026-11-09 | GPL-3.0（API 返回 NOASSERTION，许可证文件为 GPLv3 全文） | 沉浸式音乐播放器（电影镜头/粒子视觉/歌词舞台），仓库名即标注 paused | **不用**：已暂停、桌面端、GPL；视觉效果思路已有 simple-music / BetterLyrics 覆盖，不必再引入一个来源 |
| [zihe114514/qishui-reverse-report](https://github.com/zihe114514/qishui-reverse-report) | 5 | 2026-10-11 | AGPL-3.0 | 汽水音乐完整逆向报告：三层签名体系、Passport 登录、CENC 取流解密，附本地签名后端 | **可借鉴（只看报告）**：补 qishui-api 未覆盖的签名/登录/解密协议事实，与 libresoda 交叉验证；AGPL 代码与签名后端不抄不集成 |
| [Px-asen/Twilight-Echo-plugins](https://github.com/Px-asen/Twilight-Echo-plugins) | 17 | 2026-12-04 | Apache-2.0（API 返回 NOASSERTION，许可证文件为 Apache-2.0） | Twilight Echo 的插件集合（JavaScript，仓库无描述） | **可借鉴（谨慎）**：插件机制形态可作音源/扩展设计参考；仓库无描述、来源需逐个审计，任何插件代码引入前先查清其上游与许可证，不直接打包第三方插件 |
| [jayfunc/BetterLyrics](https://github.com/jayfunc/BetterLyrics) | 2,279 | 2026-12-11 | GPL-3.0 | 高度自定义的歌词可视化与音乐播放应用（WinUI3/Win2D，C#），支持 TTML/LRC 与多平台歌词 | **可借鉴（只看思路）**：歌词可视化与多源歌词（TTML 等）的产品思路可参考，与 amll-ttml-db 配套看；GPL + Windows 代码不抄 |
| [FFmpeg/FFmpeg](https://github.com/FFmpeg/FFmpeg) | 69,214 | 2026-12-11 | LGPL-2.1+ 为主（API 返回 NOASSERTION；`LICENSE.md` 说明多数文件 LGPL v2.1+，部分可选组件为 GPL v2+） | 音视频编解码与处理框架（C） | **可借鉴（按需）**：仅当 AVFoundation 覆盖不了的格式/解码需求出现时才考虑，且须用 LGPL 构建（禁用 GPL 组件）、自编译 xcframework 并评估包体积与编解码专利风险；当前播放链路不需要 |

## 闭源组件说明

- **字节跳动浏览器安全 SDK（bdms.js）**：闭源安全组件（Web 端风控/签名脚本，随页面下发、不可审计、无开源许可证），**不集成**：一是许可证上无权复制分发，二是其签名逻辑随时轮换且与浏览器环境强绑定，塞进 iOS App 既不可靠也可能触发平台风控；汽水相关签名问题走协议理解 + Swift 自实现路线（见 libresoda / qishui-reverse-report 的协议参考），不依赖闭源脚本。

## 最值得下一步集成的 3 个

1. **jiajia2222/Moumusic**——同 kumone 基座、同 Swift、同 LGPL-3.0，且已实现自定义 LX 音源 + 聚合搜索 + 多平台切换，是清单里唯一可合规对照代码的同构项目；先逐文件审计，再挑音源管理/聚合搜索的缺口补齐。
2. **amll-dev/amll-ttml-db**——CC0 逐词歌词库，直接服务于逐字歌词功能，无许可证负担；集成重点在歌曲匹配与缓存策略，匹配失败回退现有平台歌词。
3. **dimitris-c/AudioStreaming**——MIT、Swift、AVAudioEngine 路线，是均衡器与音频节点链（以及 Ogg 等格式）的现成候选；先做隔离验证（与现有播放链路并行小范围试用），确认稳定性与后台播放行为后再决定是否扩大。

## .codaplugin 平台插件审计（2026-12-11，用户提供 5 个文件）
- bodian/kugou/netease/qishui/qq 五个插件：无 eval/atob/WebSocket/sendBeacon，index.js 域名均为各平台官方域（波点 bd-api/mlyric/bodian-oia.kuwo.cn；酷狗 *.kugou.com；网易 *.music.163.com 等；QQ *.qq.com/微信扫码域；汽水 api.qishui.com/beta-luna.douyin.com）。
- 唯一风险：qishui 插件把含 Cookie 的完整请求头 POST 到第三方签名服务 http://103.236.75.83:8899/sign（明文 HTTP，SodaM 公开签名服务），涉及账号凭据外发。处置：0.5.2 宿主白名单曾强制拒绝该 IP；用户 2026-12-11 知情后明确决定放行，0.5.3 起精确放行（仅汽水插件 + 该 IP + 8899 端口 + http，其余插件/端口/IP 仍拦截），每次签名请求在运行日志记录去向（脱敏，不记 Cookie 原文）。
- 插件声明来源：bodian-music-api(AGPL-3.0)、Beans-Music(MIT)、KuGouMusicApi(MIT)、qishui-api(MIT)、libresoda(AGPL-3.0)、api-enhanced(MIT)、MeloX(GPL-3.0) 等，见各 plugin.json 描述。私人使用不公开，App 内不写致谢。
- CodaTweak（meizijiu-18/CodaTweak，1 star，无许可证，2026-12-11 更新）：给 Coda 本体注入的 Safari 风格底栏 dylib（hook CodaCore.PlayerService，只认 CodaIOS 可执行名）。二进制不能直接装进我们 App（无 CodaCore 类，加载无效/崩溃），不打包 dylib；效果原生复刻：Safari 式收缩底栏（左圆钮+中间迷你播放胶囊跑马灯+右圆钮）、胶囊左右滑切歌、点按进播放页、滚动收缩形变，适配我们自己的播放服务与导航，透明度比视频更透。

## K 歌音高检测参考（2026-12-11 GitHub 检索）
- vadymmarkov/Beethoven（882 stars，2021-09 后未更新，许可证 NOASSERTION）：Swift 音高检测库，已停维且许可证不清，不集成。
- alladinian/Tuna（52 stars，MIT）：音高检测工具，可借鉴；为避免新增依赖与 CI 风险，本轮自实现自相关音高检测，算法思路参考此类开源实现。
- irtemed88/PitchDetector（142 stars，MIT，2015）：RemoteIO 音高检测示例，太旧，只作思路参考。
- karaoke 类 Swift 项目多为歌词渲染（melismakit AGPL 等），与本轮 K 歌录音/评分需求不匹配，不集成。
