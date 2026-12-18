#!/bin/bash
# 在独立的源码副本中构建 SwiftPM 锁定版本，Mac 继续使用原来的远程二进制包。
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "果果 iOS SDK：$*" >&2; exit 1; }
if (( $# > 1 )) || [[ $# == 1 && ${1:-} != --prepare-only ]]; then
    fail "用法：bash Scripts/prepare-ios-sdk.sh [--prepare-only]"
fi

checkout="$PWD/.build/checkouts/openhongguo"
workspace="$PWD/.build/ios"
source_dir="$workspace/openhongguo"
package="$source_dir/bindings/mobile/ios"
framework="$package/OpenhongguoCore.xcframework"
revision=$(/usr/bin/python3 -I - <<'PY'
import json
with open("Package.resolved") as f:
    pins = json.load(f)["pins"]
print(next((p["state"]["revision"] for p in pins if p["identity"] == "openhongguo"), ""))
PY
)
[[ $revision =~ ^[0-9a-f]{40}$ ]] || fail "Package.resolved 没有锁定 openhongguo 的提交。"

has_slices() {
    [[ -f "$framework/Info.plist" ]] || return 1
    /usr/bin/python3 -I - "$framework" <<'PY'
from pathlib import Path
import plistlib, sys
root = Path(sys.argv[1])
with (root / "Info.plist").open("rb") as f:
    libs = plistlib.load(f)["AvailableLibraries"]
found = set()
for lib in libs:
    if lib["SupportedPlatform"] == "ios" and "arm64" in lib["SupportedArchitectures"]:
        binary = root / lib["LibraryIdentifier"] / lib["LibraryPath"] / "OpenhongguoCore"
        if binary.is_file() and binary.stat().st_size:
            found.add(lib.get("SupportedPlatformVariant", "device"))
sys.exit(not {"device", "simulator"} <= found)
PY
}

if [[ -f "$source_dir/.revision" && $(cat "$source_dir/.revision") == "$revision" && -f "$package/Package.swift" ]]; then
    if [[ $# == 0 ]] && has_slices; then
        echo "已就绪：$package ($revision)"
        exit 0
    fi
else
    git -C "$checkout" cat-file -e "$revision^{commit}" 2>/dev/null ||
        fail "未找到 $revision 的 SwiftPM 源码，请先运行 swift package --force-resolved-versions resolve。"
    mkdir -p "$workspace"
    stage=$(mktemp -d "$workspace/openhongguo.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    # core/go.mod 用 ../../.. 指向仓库根目录，不能只导出 bindings/mobile。
    git -C "$checkout" archive "$revision" | tar -xf - -C "$stage"
    echo "$revision" > "$stage/.revision"
    rm -rf "$source_dir"
    mv "$stage" "$source_dir"
    trap - EXIT
fi

if [[ -z ${DEVELOPER_DIR:-} && -d /Applications/Xcode.app/Contents/Developer &&
      $(xcode-select -p 2>/dev/null || true) == /Library/Developer/CommandLineTools ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
if [[ $# == 0 ]]; then
    for sdk in iphoneos iphonesimulator; do
        xcrun --sdk "$sdk" --show-sdk-path >/dev/null 2>&1 ||
            fail "缺少 $sdk SDK，请安装并首次打开完整版 Xcode，或设置 DEVELOPER_DIR。仅准备源码和工具可加 --prepare-only。"
    done
fi

command -v go >/dev/null || fail "需要 Go 1.26 或更高版本，请安装并将 go 加入 PATH。"
export GOWORK=off GOTOOLCHAIN=local GOBIN="$workspace/bin"
mkdir -p "$GOBIN"
export PATH="$GOBIN:$PATH"
# 直接使用 go.mod 中固定的两个工具版本。gomobile init 会把 gobind 换成最新版。
(
    cd "$source_dir/bindings/mobile/core" || exit 1
    go install -mod=readonly golang.org/x/mobile/cmd/gomobile golang.org/x/mobile/cmd/gobind
) || fail "构建 gomobile 和 gobind 失败，请检查 Go 版本、模块缓存和下载网络。"
if [[ ${1:-} == --prepare-only ]]; then
    echo "源码和工具已就绪 ($revision)。本次未构建 XCFramework。"
    exit 0
fi

sh "$source_dir/bindings/mobile/build.sh" ios || fail "构建 XCFramework 失败，请检查上方的 gomobile 和 Xcode 日志。"
has_slices || fail "产物缺少 arm64 真机或模拟器二进制文件。"
echo "已构建真机和模拟器 SDK：$package ($revision)"
