#!/bin/bash
# iPhone 播放核心的无签名编译检查，可在没有手机和 Apple 账号的 Mac 上运行。
set -euo pipefail
cd "$(dirname "$0")"
platform=${1:-both}
case "$platform" in
    iphoneos|iphonesimulator|both) ;;
    *) echo "用法：bash build-ios.sh [iphoneos|iphonesimulator|both]" >&2; exit 2 ;;
esac
if [[ -z ${DEVELOPER_DIR:-} && -d /Applications/Xcode.app/Contents/Developer &&
      $(xcode-select -p 2>/dev/null || true) == /Library/Developer/CommandLineTools ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcrun --sdk iphoneos --show-sdk-path >/dev/null || {
    echo '需要安装 Xcode 并完成首次启动设置。' >&2
    exit 1
}
command -v xcodegen >/dev/null || { echo '需要 XcodeGen，请运行 brew install xcodegen。' >&2; exit 1; }
if [[ ! -d .build/checkouts/openhongguo ]]; then
    swift package resolve --force-resolved-versions
fi
bash Scripts/prepare-ios-sdk.sh
if [[ $platform == both ]]; then
    set -- iphoneos iphonesimulator
else
    set -- "$platform"
fi
for sdk in "$@"; do bash Scripts/prepare-ios-ffmpeg.sh "$sdk"; done
xcodegen generate --spec project-ios.yml
for sdk in "$@"; do
    destination='generic/platform=iOS'
    if [[ $sdk == iphonesimulator ]]; then destination+=' Simulator'; fi
    xcodebuild -project GuoguoIOS.xcodeproj -scheme GuoguoPlaybackTests \
        -configuration Debug -destination "$destination" -derivedDataPath "$PWD/.build/ios/DerivedData" \
        ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build-for-testing
done
