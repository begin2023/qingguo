#!/bin/bash
# 真机和模拟器都是 arm64，但 Mach-O 平台不同，必须分别编译。
set -euo pipefail
cd "$(dirname "$0")/.."

if (( $# == 0 )); then
    set -- iphoneos iphonesimulator
elif (( $# != 1 )) || [[ $1 != iphoneos && $1 != iphonesimulator ]]; then
    echo "用法：bash Scripts/prepare-ios-ffmpeg.sh [iphoneos|iphonesimulator]" >&2
    exit 2
fi
if [[ -z ${DEVELOPER_DIR:-} && -d /Applications/Xcode.app/Contents/Developer &&
      $(xcode-select -p 2>/dev/null || true) == /Library/Developer/CommandLineTools ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
unset MACOSX_DEPLOYMENT_TARGET IPHONEOS_DEPLOYMENT_TARGET SDKROOT
for sdk in "$@"; do
    xcrun --sdk "$sdk" --show-sdk-path >/dev/null 2>&1 || {
        echo "缺少 $sdk SDK，请先安装并首次打开完整版 Xcode，或设置 DEVELOPER_DIR。" >&2
        exit 1
    }
done

# 与 build-player.sh 共用已校验的压缩包，隔离各平台的 configure 和对象文件。
version=9.1
checksum=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
archive="$PWD/.build/player/ffmpeg-$version.tar.xz"
root="$PWD/.build/ios/ffmpeg"
mkdir -p "$(dirname "$archive")" "$root"
if [[ ! -f "$archive" ]]; then
    part=$(mktemp "$archive.XXXXXX")
    trap 'rm -f "$part"' EXIT
    curl -fsSL --retry 3 "https://ffmpeg.org/releases/${archive##*/}" -o "$part"
    echo "$checksum  $part" | shasum -a 256 -c -
    mv "$part" "$archive"
    trap - EXIT
else
    echo "$checksum  $archive" | shasum -a 256 -c -
fi

script_hash=$(shasum -a 256 Scripts/prepare-ios-ffmpeg.sh | cut -d' ' -f1)
build_ffmpeg() (
    sdk=$1
    target=arm64-apple-ios18.0
    if [[ $sdk == iphonesimulator ]]; then target+=-simulator; fi
    prefix="$root/$sdk"
    sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
    stamp="$script_hash $target $(xcrun --sdk "$sdk" --show-sdk-build-version)"
    if [[ -f "$prefix/.stamp" && $(cat "$prefix/.stamp") == "$stamp" &&
          -s "$prefix/include/libavformat/avformat.h" && -s "$prefix/FFmpeg-LICENSE.txt" &&
          -s "$prefix/lib/libavformat.a" && -s "$prefix/lib/libavcodec.a" && -s "$prefix/lib/libavutil.a" ]]; then
        echo "FFmpeg 已就绪：$prefix"
        exit 0
    fi

    stage=$(mktemp -d "$root/$sdk.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    tar -xf "$archive" -C "$stage"
    cd "$stage/ffmpeg-$version"
    echo "正在构建 FFmpeg $version ($target)"
    ./configure --prefix=/ --target-os=darwin --arch=aarch64 --enable-cross-compile \
        --cc="$(xcrun --sdk "$sdk" --find clang)" --sysroot="$sdk_path" \
        --extra-cflags="-target $target" --extra-ldflags="-target $target" \
        --enable-pic --enable-static --disable-shared --disable-swscale --disable-swresample \
        --disable-autodetect --disable-doc --disable-debug --disable-network \
        --disable-everything --disable-programs --disable-avfilter --disable-avdevice \
        --enable-protocol=file --enable-demuxer=mov --enable-muxer=mp4 \
        --enable-parser=aac,h264,hevc --enable-decoder=aac,h264,hevc > "$root/$sdk.configure.log" || {
        tail -30 ffbuild/config.log >&2
        exit 1
    }
    make -j 6 DESTDIR="$stage/install" install-libs install-headers > "$root/$sdk.make.log"
    cp COPYING.LGPLv2.1 "$stage/install/FFmpeg-LICENSE.txt"

    # 用目标 SDK 链接实际容器读写入口，避免将另一个 arm64 平台的归档误作可用产物。
    cd "$stage/install"
    xcrun --sdk "$sdk" clang -target "$target" -Iinclude -x c - -x none \
        lib/libavformat.a lib/libavcodec.a lib/libavutil.a \
        -framework CoreFoundation -framework CoreMedia -framework CoreVideo -o "$stage/probe" <<'C'
#include <libavformat/avformat.h>
int main(void) {
    return !av_find_input_format("mov") || !av_guess_format("mp4", NULL, NULL);
}
C
    echo "$stamp" > .stamp
    cd "$root"
    rm -rf "$prefix"
    mv "$stage/install" "$prefix"
    echo "已构建并验证链接：$prefix"
)

for sdk in "$@"; do build_ffmpeg "$sdk"; done
