#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/player
cd .build/player
version=9.1
archive="ffmpeg-$version.tar.xz"
checksum=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
media=../../Sources/GuoguoMediaC
if [[ -x LocalRemux && -x PlayerHelper && PlayerHelper -nt ../../build-player.sh && PlayerHelper -nt ../../PlayerHelper.c &&
      PlayerHelper -nt $media/GuoguoMediaC.c && PlayerHelper -nt $media/include/GuoguoMediaC.h ]]; then exit 0; fi
if [[ ! -f "$archive" ]]; then
    curl -fsSL --retry 3 "https://ffmpeg.org/releases/$archive" -o "$archive.part"
    mv "$archive.part" "$archive"
fi
echo "$checksum  $archive" | shasum -a 256 -c -
tar -xf "$archive"
cd "ffmpeg-$version"
export MACOSX_DEPLOYMENT_TARGET=15.0
./configure --disable-autodetect --disable-doc --disable-debug --disable-network \
    --disable-everything --disable-programs --enable-ffmpeg --disable-avdevice \
    --enable-protocol=file --enable-demuxer=mov,matroska --enable-muxer=mp4,image2 \
    --enable-encoder=mjpeg --enable-filter=scale \
    --enable-parser=aac,h264,hevc,ac3 --enable-decoder=aac,h264,hevc,ac3,eac3 > ../configure.log
make -j 6 ffmpeg > ../make.log
install -m 755 ffmpeg ../LocalRemux
cp COPYING.LGPLv2.1 ../FFmpeg-LICENSE.txt
clang -O2 -I. -I"../$media/include" ../../../PlayerHelper.c "../$media/GuoguoMediaC.c" \
    libavformat/libavformat.a libavcodec/libavcodec.a libavutil/libavutil.a \
    -framework CoreFoundation -framework CoreMedia -framework CoreVideo -o ../PlayerHelper
