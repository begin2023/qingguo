# 果果 iPhone 版开发记录

目标机型为 iPhone 17 Pro Max。保留 Mac 版功能，优先验证真实播放，然后做手机交互。签名方案以免费的个人账号配合 Mac 上的 Sideloadly 自动刷新为目标，还需实际验证。自动刷新不能延长单次签名的有效期。

## 2026-12-18　第一阶段，播放核心

分支为 `codex/ios-playback`，从 `c33c523` 开始。当前是 iOS 播放测试工程，不能当作手机 App 安装。最低部署版本暂定 iOS 18，沿用现有下载器使用的 Synchronization.Mutex。iOS 工程使用 Swift 6，仅编译 arm64，覆盖 iPhone 和 Apple Silicon 模拟器。

- `Sources/Shared` 同时给 SwiftPM 的 Mac 目标和 Xcode 的手机目标使用。包括榜单和搜索、收藏、追更、历史、续看、选流、下载、预加载、倍速、缓存设置、弹幕文字转换和日志。两端的数据各自保存在设备上，尚未同步。
- `Sources/GuoguoMediaC` 共用同一份 MP4 处理代码。Mac 保留 PlayerHelper 子进程。手机在应用内同步调用 C 库，通过回调检查任务取消，用单文件写入限额保护磁盘。不能在 App 进程中设置全局文件大小限制。
- `Sources/GuoguoIOS/PhonePlayback.swift` 负责选集分页、播放准备、恢复进度、预载交接和释放文件。后续由页面负责取消上一项播放任务，定时调用 save 和 updatePreload，按场景状态调用 setActive，播放结束时向 finished 传递通知中的原始 item，退出时调用 stop。仅在冷启动清理失效缓存。
- `project-ios.yml` 是 XcodeGen 配置，生成的工程、SDK、FFmpeg 和编译输出不提交。SwiftPM 锁定的 openhongguo 是 `fca3bb63`，Mac 远程二进制只有 macOS。iOS 从同一提交导出完整源码树，在 `.build/ios` 下单独构建 Go 绑定和两套 FFmpeg 库。

### 已在 Mac 验证

- `swift test` 通过 5 项测试，覆盖清晰度、分集分页、倍速与内存分配、历史老数据、收藏和续看。测试使用隔离的 UserDefaults。
- `bash Scripts/test-media-c.sh` 使用 6000 个合成 AAC 包，逐包验证处理结果、时间戳、输出限额、取消、失败清理和 Mac 子进程输出一致性。
- `bash Scripts/test-playback-probe.sh` 需要网络，使用手机端的 Swift 播放逻辑与进程内 C 适配器，在 Mac 上静音试播热播榜首部作品。首次验证首帧为 1280×720，AVPlayer 时间超过 1 秒，暂停、保存进度、退出和清理临时视频通过。此项无法代替手机验证。
- `bash Scripts/prepare-ios-sdk.sh --prepare-only` 和 Go 绑定的 3 项测试通过。已安装 Go 1.27.5 和 XcodeGen 2.49.1，生成工程成功。Mac Release 通过 `bash build.sh` 安装，签名校验通过。

### 接力步骤

1. 确认 Xcode 首次设置和 iOS SDK。执行 `bash build-ios.sh`，检查两种平台的 build-for-testing 结果。单平台参数为 `iphoneos` 或 `iphonesimulator`。依赖为完整 Xcode、Go 1.26+、XcodeGen。新检出先运行 `swift package resolve --force-resolved-versions`。
2. 安装对应模拟器运行时后，运行下方命令。若机型不可用，先用 `xcrun simctl list devices available` 确认名称。模拟器测试不能代替真机上的签名、蜂窝网络、后台和硬件解码验证。
3. 在 `project-ios.yml` 加入 application 目标并复用 Playback 模板，单独添加 SwiftUI 入口、图标、启动页及第三方许可文件。先做榜单到真实播放的完整路径，检查网络地址是否符合 iOS 传输要求。真机和模拟器跑通后再推进下列功能。
4. 每次更新本文件记录已经实测的范围和首个未过的检查。按根目录 AGENTS.md 交付，Mac 端已有独立未提交的 WatchView、LocalWatchView、VideoControls 修改，继续开发时先核实归属。

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
bash build-ios.sh
xcodebuild -project GuoguoIOS.xcodeproj -scheme GuoguoPlaybackTests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' test
```

### 后续验收清单

- [ ] 首页、五个榜单、搜索、分页、收藏、系列、历史、清空撤销和设置，覆盖窄屏、空状态、满列表和错误重试。
- [ ] 竖屏与横屏、灵动岛和底部安全区域、播放手势、0.5–4 倍速、清晰度、选集、连播、预载、弹幕、暂停和恢复。快速切集、缓存不足和断网不得留下过期画面或临时文件。
- [ ] 通过系统文件选择器授权文件和目录，验证权限恢复、递归扫描、封面缓存、搜索排序、列表连播和本地进度。不能直接沿用 Mac 的绝对路径恢复机制。
- [ ] 签名安装、无线刷新、过期恢复和覆盖更新后保留收藏与进度。避免提交 Apple 账号、设备标识、签名材料和任何运行日志。
