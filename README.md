# Uaena Music

个人自用的 iOS 原生聚合音乐播放器。界面信息架构参考用户提供的参考视频布局
（推荐 / 探索 / 音乐库三标签 + 悬浮播放条），代码基于开源项目
[missuo/kumone](https://github.com/missuo/kumone) 改造，界面与功能逐步按
目标布局重排；不使用任何第三方闭源 App 的代码与素材。

> 本仓库为私有仓库，仅供个人开发与自用，不分发安装包。

## 功能清单（目标）

- **推荐**：专属精选推荐横滑卡片（按平台分）、听歌模式卡片网格、
  推荐歌曲 / 新歌速递列表（带平台标识）
- **探索**：聚合搜索（综合 / 各平台筛选）、排行榜、分类歌单
- **音乐库**：按平台分区的歌单、收藏、下载、右上角设置入口
- **悬浮播放条**：液态玻璃标签栏 + 迷你播放器，点开沉浸式播放页
  （封面取色、同步歌词）
- **账号管理**：多平台账号卡片（启用/关闭、拖动排序决定优先级）、
  登录数据导入/导出
- **LX 音源导入**：从文件 / 链接 / 剪贴板导入用户自备的 LX Music
  自定义音源脚本；音源列表显示名称、版本、作者、成功率、延迟、
  支持平台、最高音质与开关；多音源并行竞速、失败自动切换；
  GitHub 音源仓库订阅与定时更新（规划中）

## 当前完成度（第二里程碑）

- [x] 应用显示名改为「Uaena Music」，Bundle ID 改为 `app.uaena.music`
- [x] iPhone 标签栏固定为 推荐 / 探索 / 音乐库 三标签 + 悬浮播放条；
      探索页导航栏带搜索入口
- [x] 内置灰歌解锁源（pyncmd / 酷狗 / 酷我）**默认关闭**；
      只有用户自己导入的 LX 音源会参与解析
- [x] LX 自定义音源模块（基座自带）：JavaScriptCore 沙盒运行时、
      脚本头元数据解析（名称/版本/作者）、文件/链接/粘贴导入界面
      —— 已有实现，后续按目标设置页结构补成功率/延迟统计与仓库订阅
- [x] 去掉启动算术题门槛，打开直接进主界面
- [x] 去掉上游版本更新检查与弹窗（GitHub release 查询、TrollStore
      自动安装、下载 IPA 入口、macOS Sparkle 更新、分轨模型自动下载）
- [x] 五平台账号卡片（汽水/QQ/网易云/酷狗/波点）：彩色卡片、登录
      状态、启用开关、拖动排序、登录数据剪贴板导入/导出
      （音乐库与设置页均可进入）
- [x] 平台适配层 `PlatformAdapter`（search/songURL/lyrics/playlists）：
      网易云完整实现；酷狗搜索已接入官方移动搜索接口，播放地址
      匿名请求对付费歌会被拒（如实报错）；QQ/汽水/波点为框架桩，
      显示待接入，不编造数据
- [x] 探索搜索平台筛选（综合/汽水/QQ/网易云/酷狗/波点）
- [x] 推荐页顶部音乐平台栏目（按启用顺序，未登录显示状态）
- [ ] 听歌模式网格、酷狗/QQ/汽水/波点账号登录与播放队列接入
- [ ] GitHub 音源仓库订阅、音源成功率/延迟统计与智能排序

## 外联清理清单（2026-12-11 审计）

已移除：
- 上游更新检查：`api.github.com/repos/missuo/kumone` 查询、
  「发现新版本」弹窗、TrollStore `apple-magnifier://install` 入口、
  IPA 下载入口、设置页更新区、macOS Sparkle 依赖与菜单项
- 分轨模型自动下载：原作者 GitHub release 与 Hugging Face 拉取
  （macOS AutoMix 模型改为仅本地已有文件校验使用）
- 启动算术题门槛（iOS 与 macOS 两端）
- 遥测/统计/崩溃上报/远程配置/公告拉取：全仓扫描未发现此类 SDK
  或接口（无 Firebase/Sentry/友盟/Bugly 等）

保留的外联（逐个域名）：
- `music.163.com` / `interface.music.163.com`：网易云官方接口
  （登录、搜索、歌单、歌词、播放地址）
- `*.music.126.net`：网易云官方音频/图片 CDN
- `163cn.tv`：网易云官方分享短链解析
- `mobilecdn.kugou.com`：酷狗官方移动搜索接口（酷狗搜索与
  LX 音源的酷狗歌曲匹配）
- `trackercdn.kugou.com`：酷狗官方播放地址接口（内置酷狗源与
  酷狗适配器；内置源默认关闭）
- `search.kuwo.cn` / `antiserver.kuwo.cn`：酷我官方搜索/播放接口
  （内置酷我源，默认关闭；LX 音源的酷我歌曲匹配）
- `music-api.gdstudio.xyz`：内置 pyncmd 解析源（第三方，默认关闭，
  用户可自行开启）
- 用户自己导入的 LX 音源脚本访问的域名：由脚本决定，沙盒运行，
  本体不预置任何音源与订阅
- 同步功能走用户自选的本地/iCloud 文件夹，无作者服务器

## 合规声明

- 本体**不内置任何音源、不预置任何订阅仓库**；导入的脚本及其访问的
  服务由使用者自行选择并承担责任。
- 不绕过付费/VIP/试听限制的内置机制：内置第三方解析源默认关闭，
  播放优先使用使用者自己账号有权播放的地址。
- 不分发 IPA、不使用各音乐平台商标做宣传，应用名避开平台字样。

## 上游与许可证

本项目基于 [missuo/kumone](https://github.com/missuo/kumone)
（原生 SwiftUI 网易云音乐客户端）改造，感谢原作者。
上游以 **LGPL-3.0** 授权，仓库内保留 `LICENSE` 与 `COPYING` 及原作者
版权声明；上游原始说明见 `README_UPSTREAM.md` / `README_UPSTREAM_CN.md`。

## 源码同步工作流

源码以本私有 GitHub 仓库为准，每次更新都同步：

1. 本地修改（`~/workspace/uaena-player/`）
2. `git commit` 并 `git push` 到私有仓库 `uaena-music`
3. 需要安装包时，手动触发 GitHub Actions 的
   **iOS unsigned IPA** workflow（私有仓库 macOS 构建分钟有限，
   故设为手动触发，不随每次推送自动构建），产物为无签名 IPA，
   用 SideStore 自签安装

## 构建

- iOS：Xcode 打开 `ios/KumoneIOS.xcworkspace`，scheme `KumoneIOS`
  （内部工程名沿用上游，显示名为 Uaena Music）；或用上面的
  GitHub Actions workflow 出无签名 IPA
- macOS：`make app`（沿用上游构建脚本）
