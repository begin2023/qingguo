#!/bin/bash
# 构建 iOS 模拟器应用和未签名的真机 IPA，不需要连接设备。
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
cp ".build/ios/ffmpeg/$1/FFmpeg-LICENSE.txt" .build/ios/FFmpeg-LICENSE.txt
xcodegen generate --spec project-ios.yml
for sdk in "$@"; do
    destination='generic/platform=iOS'
    if [[ $sdk == iphonesimulator ]]; then destination+=' Simulator'; fi
    common=(-project GuoguoIOS.xcodeproj -destination "$destination" -derivedDataPath "$PWD/.build/ios/DerivedData" ARCHS=arm64)
    xcodebuild "${common[@]}" -scheme GuoguoPlaybackTests -configuration Debug CODE_SIGNING_ALLOWED=NO build-for-testing
    if [[ $sdk == iphonesimulator ]]; then
        xcodebuild "${common[@]}" -scheme Guoguo -configuration Debug build
    else
        xcodebuild "${common[@]}" -scheme Guoguo -configuration Release CODE_SIGNING_ALLOWED=NO build
        mkdir -p dist
        stage=$(mktemp -d "$PWD/.build/ios/package.XXXXXX")
        mkdir "$stage/Payload"
        ditto .build/ios/DerivedData/Build/Products/Release-iphoneos/Guoguo.app "$stage/Payload/Guoguo.app"
        ditto -c -k --keepParent --norsrc "$stage/Payload" "$stage/Guoguo.ipa"
        mv "$stage/Guoguo.ipa" dist/Guoguo-unsigned.ipa
        rm -rf "$stage"
        echo '未签名安装包已生成，签名后才能安装到 iPhone。'
    fi
done
