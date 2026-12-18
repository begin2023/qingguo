# 果果 iPhone 版开发记录

目标机型为 iPhone 17 Pro Max。保留 Mac 版功能，优先验证真实播放，然后做手机交互。签名方案以免费的个人账号配合 Mac 上的 Sideloadly 自动刷新为目标，还需实际验证。自动刷新不能延长单次签名的有效期。

## 2026-12-18　第一阶段，播放核心

分支为 `codex/ios-playback`，从 `c33c523` 开始。第一阶段先完成了播放测试工程，第二阶段加入了独立应用。最低部署版本暂定 iOS 18，沿用现有下载器使用的 Synchronization.Mutex。iOS 工程使用 Swift 6，仅编译 arm64，覆盖 iPhone 和 Apple Silicon 模拟器。

- `Sources/Shared` 同时给 SwiftPM 的 Mac 目标和 Xcode 的手机目标使用。包括榜单和搜索、收藏、追更、历史、续看、选流、下载、预加载、倍速、缓存设置、弹幕文字转换和日志。两端的数据各自保存在设备上，尚未同步。
- `Sources/GuoguoMediaC` 共用同一份 MP4 处理代码。Mac 保留 PlayerHelper 子进程。手机在应用内同步调用 C 库，通过回调检查任务取消，用单文件写入限额保护磁盘。不能在 App 进程中设置全局文件大小限制。
- `Sources/GuoguoIOS/PhonePlayback.swift` 负责选集分页、播放准备、恢复进度、预载交接和释放文件。后续由页面负责取消上一项播放任务，定时调用 save 和 updatePreload，按场景状态调用 setActive，播放结束时向 finished 传递通知中的原始 item，退出时调用 stop。仅在冷启动清理失效缓存。
- `project-ios.yml` 是 XcodeGen 配置，生成的工程、SDK、FFmpeg 和编译输出不提交。SwiftPM 锁定的 openhongguo 是 `fca3bb63`，Mac 远程二进制只有 macOS。iOS 从同一提交导出完整源码树，在 `.build/ios` 下单独构建 Go 绑定和两套 FFmpeg 库。

### 已在 Mac 验证

- `swift test` 通过 5 项测试，覆盖清晰度、分集分页、倍速与内存分配、历史老数据、收藏和续看。测试使用隔离的 UserDefaults。
- `bash Scripts/test-media-c.sh` 使用 6000 个合成 AAC 包，逐包验证处理结果、时间戳、输出限额、取消、失败清理和 Mac 子进程输出一致性。
- `bash Scripts/test-playback-probe.sh` 需要网络，使用手机端的 Swift 播放逻辑与进程内 C 适配器，在 Mac 上静音试播热播榜首部作品。首次验证首帧为 1280×720，AVPlayer 时间超过 1 秒，暂停、保存进度、退出和清理临时视频通过。此项无法代替手机验证。
- `bash Scripts/prepare-ios-sdk.sh --prepare-only` 和 Go 绑定的 3 项测试通过。已安装 Go 1.27.5 和 XcodeGen 2.49.1，生成工程成功。Mac Release 通过 `bash build.sh` 安装，签名校验通过。

## 2026-12-19　第二阶段，iPhone 应用已在模拟器播放

**当前已按用户要求暂停，等用户明确要求继续再启动模拟器。** 之前的提交为 `22b1c38`（共享播放核心）和 `b26771a`（Mac 浅色图标、播放防息屏、误标 MP4 的 MKV 自动重封装）。Mac 端已实际播放用户指定的 4K 原片。用户自行观察息屏问题，不做计时验证。自动重封装目前仅在 Mac 上可用。

- Xcode 27.3、iOS 27.3 运行时和 iPhone 17 Pro Max 模拟器已就绪。新增 `Sources/PhoneApp`、浅色图标、`Guoguo` 应用与 UI 测试，最低 iOS 18。精选、搜索、五个榜单、收藏、系列、历史与播放设置已接入。播放器支持选集、上下滑动、倍速、清晰度、预载、自动连播、弹幕、进度和后台暂停。
- 本地页支持系统文件及文件夹选择、书签恢复、递归扫描、搜索排序、缩略图、连播和续看。Mac 端仍默认按原路径恢复。手机端文件授权及播放仍待实测。
- Mac 的 `swift test` 和 17 Pro Max 模拟器的 `GuoguoPlaybackTests` 各通过 7 项。首轮两项 UI 测试通过，实际查看了精选封面、播放画面、暂停、84 集选集面板、横竖屏、历史、设置和本地空状态，切换新剧榜时截图仍为封面占位。
- 首轮日志发现翻页时加载指示器被替换导致任务反复取消。已保留同一视图并按滚动可见性加载。增加搜索、滚动与收藏交互测试后已编译，iPhone 17e 窄屏复测按用户要求中止。新逻辑尚未复验。未生成真机 IPA，未连接实体设备，未签名安装或配置自动续签。
- 本次不提交工作区原有的 `WatchView.swift`、`LocalWatchView.swift`、`VideoControls.swift` 独立修改。不要提交个人账号、签名、日志、设备标识或构建产物。

### 下次从这里接续

1. 每次只运行一台模拟器，复测翻页与搜索，查看日志中是否仍密集出现 `catalog.cancelled`，确认下一页实际出现。补查窄屏、收藏、系列、历史清空撤销、选集切换和失败重试。UI 测试会联网并写入模拟器的历史，调试播放使用 `-GuoguoMuted`。
2. 验证文件选择器跨启动授权、本地列表连播和 iCloud 文件。测试结束后用 `xcrun simctl shutdown` 加对应模拟器 ID 关闭。
3. 执行 `bash build-ios.sh iphoneos`，校验 `dist/Guoguo-unsigned.ipa` 的结构及架构。未签名的包不能直接安装。连上用户的真机后再验证签名、覆盖升级保留数据和自动刷新。Mac 与 iPhone 的收藏和观看进度目前各自保存。

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
bash build-ios.sh iphonesimulator
xcodebuild -project GuoguoIOS.xcodeproj -scheme GuoguoPlaybackTests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' -parallel-testing-enabled NO test
xcodebuild -project GuoguoIOS.xcodeproj -scheme Guoguo \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' -parallel-testing-enabled NO test
```
