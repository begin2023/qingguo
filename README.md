<p align="center">
  <img src="Sources/PhoneApp/Assets.xcassets/AppIcon.appiconset/Icon.png" width="96" height="96" alt="轻果应用图标">
</p>

<h1 align="center">轻果 · qingguo</h1>

<p align="center">在 Mac 上看到一半，拿起 iPhone 接着看。视频可以留在 Mac 上。</p>

轻果是为 macOS 和 iPhone 开发的原生播放器，支持在线短剧、本地视频和局域网播放。两端使用 SwiftUI 和 AVPlayer，通过 [Openhongguo](https://github.com/beilunyang/openhongguo) 访问短剧内容。

## 主要功能

| 场景 | 可以做什么 |
| --- | --- |
| 在线短剧 | 浏览精选和榜单，搜索短剧，收藏作品，按系列追更。播放时可切换清晰度、倍速和弹幕。 |
| 连续观看 | 开启自动连播后，当前季结束时可接着播放下一季。观看历史按系列折叠，展开即可查看各季进度。 |
| 本地视频 | 打开视频或文件夹，浏览封面、切换选集、从上次暂停处继续播放。 |
| 跨设备续播 | 在同一局域网内同步观看进度、收藏、追更和搜索历史。iPhone 可以直接播放 Mac 共享的视频。 |

## 让 iPhone 接着看

1. 让两台设备接入同一个可信局域网，打开轻果，并允许访问本地网络。
2. 在 Mac 上打开「本地播放」，点击「共享中」或「共享」。局域网服务默认开启，手动关闭后会记住选择。点击「添加文件夹或视频…」指定手机可以访问的内容。只想同步记录时，保持共享列表为空即可。
3. 在 iPhone 上打开「本地 → 来自 Mac」，选择这台电脑。首次连接时核对两端显示的四位数字，在 Mac 上点击「信任」。之后手机回到前台会尝试自动重连。
4. 在一台设备上暂停，在另一台设备上打开同一部短剧或同一个共享视频即可续播。切回 Mac 时也一样。

手机播放共享视频时，Mac 可以息屏，轻果会暂时阻止系统自动睡眠。仅同步记录或在手机上看在线短剧时，Mac 仍可正常睡眠。如果找不到电脑，请先确认 Mac 已唤醒、轻果正在运行且共享已开启。

> [!WARNING]
> 共享使用局域网 HTTP 连接，请只在可信网络中开启。已信任的手机可以永久删除共享列表中的 Mac 原文件，确认删除后不会进入废纸篓。若只想让手机看不到某个视频，请在 Mac 共享面板中将它移出共享范围。

## 播放操作

| 操作 | Mac | iPhone |
| --- | --- | --- |
| 播放或暂停 | 空格 | 双击画面 |
| 调整进度 | ← / → 跳转 5 秒，按住 ⇧ 时跳转 15 秒 | 左右滑动 |
| 上一集或下一集 | ⌘ + ← / → | 点击画面中央的上一集或下一集按钮 |
| 调节音量 | ↑ / ↓ 调节，M 静音 | 横屏时在右侧上下滑动调节系统音量 |

Mac 上按 F 切换全屏，按 D 开关弹幕。iPhone 还支持以下操作。

- **加速与亮度**　播放时长按画面可临时加速到 2 倍。横屏时在左侧上下滑动可调节亮度。
- **缩放与平移**　双指放大后，单指拖动可查看画面其他区域。捏回原始大小或点「还原」即可恢复滑动调节。
- **手动转屏**　轻点画面，点击进度条最右侧的双箭头即可在横屏和竖屏间切换。锁定横屏或全部操作时，解锁后才能手动转屏。
- **横屏锁定**　依次点击右上角的锁定按钮，可以固定横屏、锁定全部播放操作，再解锁。解锁后画面保持横屏，点进度条右侧的双箭头或转动手机即可切回竖屏。

## 从源码构建

在仓库根目录运行以下命令。首次构建会下载依赖并编译所需的 FFmpeg 组件。

### macOS 15 及以上

需要支持 Swift 6 的 Xcode 或 Xcode 命令行工具。

```bash
bash build.sh
```

脚本构建 Release 版本并安装到 `/Applications/轻果.app`。如果已经安装过轻果，脚本会更新该应用。

### iPhone · iOS 18 及以上

需要完整版 Xcode 并完成首次启动设置，另需 XcodeGen 和 Go 1.26 或更高版本。当前脚本为 arm64 真机和模拟器构建。

```bash
# 只构建模拟器版本
bash build-ios.sh iphonesimulator

# 只构建未签名的真机安装包
bash build-ios.sh iphoneos
```

不带参数运行 `bash build-ios.sh` 会同时构建两个版本。生成的 Xcode 工程为 `GuoguoIOS.xcodeproj`，应用方案为 `Guoguo`。真机包位于 `dist/Guoguo-unsigned.ipa`，安装前需要签名。

已有个人团队签名的开发环境可参考 [iPhone 开发记录](Docs/iOS进度.md) 和 [续签脚本](Scripts/ios-refresh.py)。构建本身不会开启自动续签。

续签脚本默认通过 Xcode 的 USB 或局域网无线连接安装，也支持通过远端 HTTPS OTA 下发签名包；远端配置仅保存在本机，不纳入仓库。

## 致谢

特别感谢 [beilunyang](https://github.com/beilunyang) 和 [Openhongguo](https://github.com/beilunyang/openhongguo) 的贡献者。你们提供的 Swift 接口让轻果的 Mac 和 iPhone 客户端能够共用同一套代码，获取短剧目录、搜索结果、分集信息、弹幕和播放地址。

轻果使用 [begin2023/openhongguo 的固定版本](https://github.com/begin2023/openhongguo/tree/fca3bb63d2b3737faa6abca904b5798b52c4ccac)，具体提交见 [Package.resolved](Package.resolved)。使用在线功能前请阅读 [上游项目的免责声明](https://github.com/beilunyang/openhongguo#免责声明)。

也感谢 [FFmpeg](https://ffmpeg.org/) 提供媒体处理能力，以及 [Unicode CLDR](https://cldr.unicode.org/) 和 [Unicode Emoji](https://www.unicode.org/emoji/) 提供中文表情名称和关键词数据。

## 许可证

轻果自有代码采用 [MIT 许可证](LICENSE)，版权归 begin2023 所有。第三方组件和数据沿用各自的许可。

| 组件或数据 | 许可证 |
| --- | --- |
| Openhongguo · Copyright 2026 beilunyang | [Apache License 2.0](https://github.com/beilunyang/openhongguo/blob/main/LICENSE) |
| FFmpeg | [GNU LGPL 2.1 或更高版本](https://ffmpeg.org/legal.html) |
| Unicode CLDR 与 Emoji 数据 | [Unicode License v3](Resources/Unicode-LICENSE.txt) |

轻果是独立开发的非官方客户端。MIT 许可不涵盖第三方视频、封面、弹幕或商标，请仅使用有权访问和分享的内容。
