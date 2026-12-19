import argparse
import contextlib
import datetime
import fcntl
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import uuid


BUNDLE = "local.guomu.GuoguoPhone"
LABEL = BUNDLE + ".refresh"
BASE = Path.home() / "Library/Application Support/轻果/iOSRefresh"
PREPARED = BASE / "prepared"
APP = PREPARED / "Guoguo.app"
INSTALLED = BASE / "installed.mobileprovision"
BACKUP = BASE / "pending-restore.mobileprovision"
PROFILES = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
AGENT = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")
DOMAIN = f"gui/{os.getuid()}"
SCRIPT = Path(__file__).resolve()
PROJECT = "GuoguoIOS.xcodeproj"
SDK = ".build/ios/openhongguo/bindings/mobile/ios"
INPUTS = [
    PROJECT + "/project.pbxproj", PROJECT + "/xcshareddata/xcschemes/Guoguo.xcscheme",
    "Sources/PhoneApp", "Sources/Shared", "Sources/GuoguoIOS", "Sources/GuoguoMediaC",
    "Sources/HongguoMac/LocalPlaybackStore.swift", "Sources/HongguoMac/LocalPlaylist.swift",
    "Sources/HongguoMac/VideoDirectory.swift", "Resources/Emoji.json", "Resources/Unicode-LICENSE.txt",
    "Tests/PhoneUITests", "Tests/PlaybackTests", ".build/ios/ffmpeg/iphoneos",
    ".build/ios/FFmpeg-LICENSE.txt", ".build/ios/openhongguo/LICENSE",
    SDK + "/Package.swift", SDK + "/Sources", SDK + "/Tests", SDK + "/OpenhongguoCore.xcframework",
]


class RefreshError(Exception):
    pass


def run(command, message, cwd=None, timeout=60):
    try:
        result = subprocess.run(command, capture_output=True, cwd=cwd, timeout=timeout, check=True)
    except (OSError, subprocess.SubprocessError):
        raise RefreshError(message) from None
    return result.stdout


def profile(path):
    data = plistlib.loads(run(["/usr/bin/security", "cms", "-D", "-i", path], "无法读取签名描述文件"))
    teams = data.get("TeamIdentifier", [])
    devices = data.get("ProvisionedDevices", [])
    if (not data.get("LocalProvision") or len(teams) != 1 or len(devices) != 1
            or data["Entitlements"]["application-identifier"] != teams[0] + "." + BUNDLE):
        raise RefreshError("需要轻果的个人团队开发签名，且描述文件必须只关联一台设备")
    return (teams[0], devices[0]), data["ExpirationDate"], str(uuid.UUID(data["UUID"])).upper()


def verify(app, expected=None):
    run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], "轻果签名校验失败")
    identity, expiry, _ = profile(app / "embedded.mobileprovision")
    info = plistlib.loads((app / "Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != BUNDLE or (expected and identity != expected):
        raise RefreshError("应用、开发团队或目标设备与原签名不符")
    if expiry <= datetime.datetime.utcnow():
        raise RefreshError("描述文件已过期")
    return identity, expiry


def build(snapshot, output, identity, renew=False):
    team, device = identity
    destination = "platform=iOS,id=" + device if renew else "generic/platform=iOS"
    command = ["/usr/bin/xcodebuild", "-project", PROJECT, "-scheme", "Guoguo",
               "-destination", destination, "-configuration", "Release", "-derivedDataPath", output,
               "-skipPackageUpdates", "-quiet", "CODE_SIGN_STYLE=Automatic", "DEVELOPMENT_TEAM=" + team]
    if renew:
        command.append("-allowProvisioningUpdates")
    run(command + ["build"], "Xcode 构建或签名失败，请检查工程、个人团队登录和签名有效期",
        cwd=snapshot, timeout=900)
    app = output / "Build/Products/Release-iphoneos/Guoguo.app"
    _, expiry = verify(app, identity)
    return app, expiry


def agent_data():
    return plistlib.dumps({
        "Label": LABEL,
        "ProgramArguments": ["/usr/bin/python3", "-I", str(PREPARED / SCRIPT.name), "scheduled"],
        "StartInterval": 4 * 3600,
        "RunAtLoad": True,
        "ProcessType": "Background",
    })


def local_time(expiry):
    return expiry.replace(tzinfo=datetime.timezone.utc).astimezone().strftime("%Y-%m-%d %H:%M:%S %Z")


def prepare():
    if AGENT.exists() or BACKUP.exists():
        raise RefreshError("请先执行 disable，再替换待续签的版本")
    source = SCRIPT.parent.parent
    previous = source / ".build/ios/DeviceDerivedData/Build/Products/Debug-iphoneos/Guoguo.app"
    if INSTALLED.exists():
        identity, expiry, _ = profile(INSTALLED)
        if expiry <= datetime.datetime.utcnow():
            identity, _ = verify(previous)
    else:
        identity, _ = verify(previous)
    with tempfile.TemporaryDirectory(dir=BASE) as temporary:
        stage = Path(temporary) / "prepared"
        for relative in INPUTS:
            origin, target = source / relative, stage / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            if origin.is_dir():
                shutil.copytree(origin, target, symlinks=True, ignore=shutil.ignore_patterns(".DS_Store"))
            else:
                shutil.copyfile(origin, target)
        product, expiry = build(stage, Path(temporary) / "derived", identity)
        product.rename(stage / APP.name)
        shutil.copyfile(SCRIPT, stage / SCRIPT.name)
        (stage / AGENT.name).write_bytes(agent_data())
        old = Path(temporary) / "old"
        if PREPARED.exists():
            PREPARED.rename(old)
        try:
            stage.rename(PREPARED)
        except OSError:
            if old.exists():
                old.rename(PREPARED)
            raise
    print(f"轻果 Release 通过签名校验，有效至 {local_time(expiry)}。仅完成 Mac 准备，未启用自动安装。")


def restore_profile():
    if not BACKUP.exists():
        return
    _, _, identifier = profile(BACKUP)
    original = PROFILES / (identifier + ".mobileprovision")
    try:
        os.link(BACKUP, original)
    except FileExistsError:
        if original.read_bytes() != BACKUP.read_bytes():
            raise RefreshError("同名描述文件已变化，已保留原件待恢复")
    BACKUP.unlink()


@contextlib.contextmanager
def fresh_profile(previous):
    _, _, identifier = profile(previous)
    original = PROFILES / (identifier + ".mobileprovision")
    if BACKUP.exists():
        raise RefreshError("旧描述文件尚未恢复")
    try:
        if original.is_file() and not original.is_symlink() and original.read_bytes() == previous.read_bytes():
            original.rename(BACKUP)
        yield
    finally:
        restore_profile()


def install(app, device):
    run(["/usr/bin/xcrun", "devicectl", "device", "install", "app", "--device", device,
         app, "--timeout", "120"], "未完成安装，请确认手机连接、解锁及开发者模式", timeout=150)
    temporary = INSTALLED.with_suffix(".new")
    shutil.copyfile(app / "embedded.mobileprovision", temporary)
    temporary.replace(INSTALLED)


def refresh(initial=False):
    restore_profile()
    embedded = APP / "embedded.mobileprovision"
    identity, prepared_expiry, _ = profile(embedded)
    previous = INSTALLED if INSTALLED.exists() else embedded
    last_identity, last_expiry, _ = profile(previous)
    if identity != last_identity:
        raise RefreshError("团队或设备已改变，请重新核实目标签名")
    deadline = datetime.datetime.utcnow() + datetime.timedelta(hours=48)
    if initial and prepared_expiry >= last_expiry and prepared_expiry > deadline:
        verify(APP, identity)
        install(APP, identity[1])
        return
    if not initial and last_expiry > deadline:
        return
    listing = run(["/usr/bin/xcrun", "devicectl", "device", "info", "apps", "--device", identity[1],
                   "--bundle-id", BUNDLE, "--json-output", "-", "--timeout", "20"], "手机暂不可用，本轮未续签")
    apps = json.loads(listing).get("result", {}).get("apps", [])
    if not initial and not any(app.get("bundleIdentifier") == BUNDLE for app in apps):
        raise RefreshError("未发现目标手机上已安装的轻果，本轮未续签")
    with tempfile.TemporaryDirectory(dir=BASE) as output:
        with fresh_profile(previous):
            app, expiry = build(PREPARED, Path(output), identity, renew=True)
        if expiry <= last_expiry:
            raise RefreshError("新签名没有延长有效期，本轮未安装")
        install(app, identity[1])


def enable():
    if (AGENT.exists() or (PREPARED / AGENT.name).read_bytes() != agent_data()
            or (PREPARED / SCRIPT.name).read_bytes() != SCRIPT.read_bytes()):
        raise RefreshError("已启用或设置有变化，请先检查 status")
    refresh(initial=True)
    AGENT.parent.mkdir(parents=True, exist_ok=True)
    with AGENT.open("xb") as stream:
        stream.write(agent_data())
    try:
        run(["/bin/launchctl", "bootstrap", DOMAIN, AGENT], "已安装，但无法启用定时续签")
    except RefreshError:
        AGENT.unlink()
        raise
    print("已安装轻果并启用定时续签")


def disable():
    if AGENT.exists():
        if AGENT.read_bytes() != agent_data():
            raise RefreshError("定时任务内容不匹配，请检查配置")
        if loaded():
            run(["/bin/launchctl", "bootout", DOMAIN + "/" + LABEL], "未能停止定时续签任务")
        AGENT.unlink()
    restore_profile()
    print("已关闭定时续签")


def loaded():
    return subprocess.run(["/bin/launchctl", "print", DOMAIN + "/" + LABEL], capture_output=True).returncode == 0


def status():
    if APP.exists():
        print("已准备版本到期时间", local_time(profile(APP / "embedded.mobileprovision")[1]))
    if INSTALLED.exists():
        print("脚本上次成功安装的签名到期时间", local_time(profile(INSTALLED)[1]))
    print("定时续签", "已加载" if loaded() else "未加载")
    if (BASE / "result.txt").exists():
        print((BASE / "result.txt").read_text())


def main():
    parser = argparse.ArgumentParser(description="轻果 iOS 个人团队签名。仅 enable 会安装并启动定时任务。")
    parser.add_argument("action", choices=["prepare", "status", "enable", "disable", "scheduled"])
    action = parser.parse_args().action
    os.umask(0o077)
    os.environ["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"
    BASE.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (BASE / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if action != "scheduled":
            return {"prepare": prepare, "status": status, "enable": enable, "disable": disable}[action]()
        if SCRIPT != PREPARED / SCRIPT.name or not AGENT.exists() or AGENT.read_bytes() != agent_data():
            raise RefreshError("定时续签尚未启用")
        now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")
        result = BASE / "result.txt"
        try:
            refresh()
        except RefreshError as error:
            result.write_text(f"{now} {error}")
            raise
        result.write_text(f"{now} 已检查签名")


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    try:
        main()
    except RefreshError as error:
        sys.exit(str(error))
    except BlockingIOError:
        sys.exit("已有签名任务在运行")
    except (OSError, KeyError, ValueError, plistlib.InvalidFileException):
        sys.exit("未能读取轻果签名或工程，请核对本机构建文件及访问权限")
