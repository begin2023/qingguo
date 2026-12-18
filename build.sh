#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bash build-player.sh
swift build -c release
products=$(swift build -c release --show-bin-path)
app="/Applications/果果.app"
if [[ -e "$app" ]]; then
    bundle_id=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
    if [[ "$bundle_id" != "$(plutil -extract CFBundleIdentifier raw Info.plist)" ]]; then
        echo "同名应用的 Bundle ID 不匹配，已停止安装" >&2
        exit 1
    fi
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$products/HongguoMac" .build/player/PlayerHelper .build/player/LocalRemux "$app/Contents/MacOS/"
rm -f "$app/Contents/Resources/Guomu.icns"
cp Guoguo.icns "$app/Contents/Resources/"
cp Resources/Emoji.json Resources/Unicode-LICENSE.txt "$app/Contents/Resources/"
cp .build/player/FFmpeg-LICENSE.txt "$app/Contents/Resources/"
cp .build/checkouts/openhongguo/LICENSE "$app/Contents/Resources/Openhongguo-LICENSE.txt"
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app/Contents/MacOS/PlayerHelper"
codesign --force --sign - "$app/Contents/MacOS/LocalRemux"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
touch "$app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app"
swift RegisterIcon.swift "$app"
