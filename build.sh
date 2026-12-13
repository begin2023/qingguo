#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bash build-player.sh
swift build -c release
products=$(swift build -c release --show-bin-path)
app="dist/果果.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -f "$products/HongguoMac" .build/player/PlayerHelper "$app/Contents/MacOS/"
rm -f "$app/Contents/Resources/Guomu.icns"
cp Guoguo.icns "$app/Contents/Resources/"
cp Resources/Emoji.json Resources/Unicode-LICENSE.txt "$app/Contents/Resources/"
cp .build/player/FFmpeg-LICENSE.txt "$app/Contents/Resources/"
cp .build/checkouts/openhongguo/LICENSE "$app/Contents/Resources/Openhongguo-LICENSE.txt"
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app/Contents/MacOS/PlayerHelper"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
touch "$app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app"
swift RegisterIcon.swift "$app"
