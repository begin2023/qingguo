#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash build-player.sh
ffmpeg=.build/player/ffmpeg-9.1
helper="$PWD/.build/player/PlayerHelper"
work=$(mktemp -d)
cleanup_media_test() {
    local item
    for item in test test.log input.mp4 plain.mp4 copy.mp4 partial.mp4 cli.mp4 tiny.mp4; do
        [[ ! -f "$work/$item" ]] || unlink "$work/$item"
    done
    rmdir "$work"
}
trap cleanup_media_test EXIT
clang -Wall -Wextra -Werror -O2 -I"$ffmpeg" -ISources/GuoguoMediaC/include \
    Sources/GuoguoMediaC/GuoguoMediaC.c Tests/MediaC/MediaTest.c \
    "$ffmpeg/libavformat/libavformat.a" "$ffmpeg/libavcodec/libavcodec.a" "$ffmpeg/libavutil/libavutil.a" \
    -framework CoreFoundation -framework CoreMedia -framework CoreVideo -o "$work/test"
cd "$work"
./test 2>test.log || { cat test.log >&2; exit 1; }
printf '%032d' 0 | "$helper" input.mp4 cli.mp4 1000000 2>>test.log
cmp cli.mp4 plain.mp4
status=0
printf '%032d' 0 | "$helper" input.mp4 tiny.mp4 1 2>>test.log || status=$?
[[ $status == 3 && ! -e tiny.mp4 ]]
if grep -Fq "$(printf '%032d' 0)" test.log; then
    echo 'Test key found in diagnostics' >&2
    exit 1
fi
echo "MP4 media library and macOS helper checks passed"
