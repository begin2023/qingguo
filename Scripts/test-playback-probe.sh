#!/bin/bash
# 在 Mac 上用 iOS 的进程内适配器试播一集，需联网。不会写入用户观看历史。
set -euo pipefail
cd "$(dirname "$0")/.."
bash build-player.sh
swift build
products=$(swift build --show-bin-path)
ffmpeg=.build/player/ffmpeg-9.1
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
clang -O2 -I"$ffmpeg" -ISources/GuoguoMediaC/include -c Sources/GuoguoMediaC/GuoguoMediaC.c -o "$work/Media.o"
swiftc -swift-version 6 -parse-as-library -I "$products" -F "$products" \
    -import-objc-header Sources/GuoguoMediaC/include/GuoguoMediaC.h \
    Sources/Shared/*.swift Sources/GuoguoIOS/*.swift Tests/PlaybackProbe/PlaybackProbe.swift \
    "$products/Openhongguo.o" -framework OpenhongguoCore "$work/Media.o" \
    "$ffmpeg/libavformat/libavformat.a" "$ffmpeg/libavcodec/libavcodec.a" "$ffmpeg/libavutil/libavutil.a" \
    -framework CoreFoundation -framework CoreMedia -framework CoreVideo -o "$work/probe"
"$work/probe"
