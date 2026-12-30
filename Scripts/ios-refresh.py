import argparse
import contextlib
import datetime
import fcntl
import html
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import urllib.parse
import uuid


BUNDLE = "local.guomu.GuoguoPhone"
LABEL = BUNDLE + ".refresh"
BASE = Path.home() / "Library/Application Support/轻果/iOSRefresh"
PREPARED = BASE / "prepared"
APP = PREPARED / "Guoguo.app"
INSTALLED = BASE / "installed.mobileprovision"
BACKUP = BASE / "pending-restore.mobileprovision"
PUBLISHED = BASE / "published.mobileprovision"
PUBLISH_STATE = BASE / "published.json"
REMOTE_CONFIG = BASE / "remote-ota.json"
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


def remote_config():
    if not REMOTE_CONFIG.exists():
        return None
    try:
        data = json.loads(REMOTE_CONFIG.read_text())
    except (OSError, ValueError):
        raise RefreshError("远程安装配置无法读取") from None
    host = data.get("host") if isinstance(data, dict) else None
    base_url = data.get("baseUrl") if isinstance(data, dict) else None
    public_path = data.get("path") if isinstance(data, dict) else None
    root = data.get("remoteRoot") if isinstance(data, dict) else None
    if (not isinstance(host, str) or not re.fullmatch(r"[A-Za-z0-9._-]+", host)
            or not isinstance(base_url, str) or not re.fullmatch(r"https://[A-Za-z0-9.:-]+", base_url)
            or not isinstance(public_path, str) or not re.fullmatch(r"k/[0-9a-f]{32}", public_path)
            or not isinstance(root, str) or not re.fullmatch(r"/[A-Za-z0-9._/-]+", root)):
        raise RefreshError("远程安装配置无效")
    return {"host": host, "baseUrl": base_url.rstrip("/"), "path": public_path,
            "remoteRoot": root.rstrip("/"), "token": public_path.split("/", 1)[1]}


def ssh_base():
    config = Path.home() / ".ssh/config"
    return ["-F", str(config), "-o", "BatchMode=yes", "-o", "ConnectTimeout=15"]


def remote_run(config, script, message, timeout=60):
    return run(["/usr/bin/ssh", *ssh_base(), config["host"], script], message, timeout=timeout)


def publish_remote(app, expiry):
    config = remote_config()
    if not config:
        raise RefreshError("尚未配置远程安装")
    info = plistlib.loads((app / "Info.plist").read_bytes())
    if info.get("CFBundleIdentifier") != BUNDLE:
        raise RefreshError("准备包的应用标识与轻果不符")
    version = str(info.get("CFBundleVersion", ""))
    if not version:
        raise RefreshError("准备包缺少构建号")
    public_url = config["baseUrl"] + "/" + config["path"]
    manifest_url = public_url + "/manifest.plist"
    release = datetime.datetime.utcnow().strftime("%Y%m%dT%H%M%SZ") + "-" + uuid.uuid4().hex[:8]
    root = config["remoteRoot"]
    incoming = root + "/releases/.incoming-" + release
    final = root + "/releases/" + release
    with tempfile.TemporaryDirectory(dir=BASE) as temporary:
        stage = Path(temporary)
        ipa = stage / "Guoguo.ipa"
        run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(app), str(ipa)],
            "无法打包轻果 IPA", timeout=300)
        icon = app / "AppIcon60x60@2x.png"
        if icon.is_file():
            shutil.copyfile(icon, stage / "icon.png")
        assets = [{"kind": "software-package", "url": public_url + "/Guoguo.ipa"}]
        if icon.is_file():
            assets.extend([
                {"kind": "display-image", "url": public_url + "/icon.png", "needs-shine": False},
                {"kind": "full-size-image", "url": public_url + "/icon.png", "needs-shine": False},
            ])
        manifest = {"items": [{"assets": assets, "metadata": {
            "bundle-identifier": BUNDLE, "bundle-version": version, "kind": "software", "title": "轻果",
        }}]}
        (stage / "manifest.plist").write_bytes(plistlib.dumps(manifest))
        install_link = "itms-services://?action=download-manifest&url=" + urllib.parse.quote(manifest_url, safe="")
        page = (
            "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\">"
            "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
            "<title>轻果远程安装</title><style>"
            "body{margin:0;min-height:100vh;display:grid;place-items:center;background:#f5f5f7;color:#1d1d1f;"
            "font-family:-apple-system,BlinkMacSystemFont,'PingFang SC',sans-serif}"
            "main{width:min(86vw,430px);padding:36px 30px;border-radius:26px;background:#fff;text-align:center;"
            "box-shadow:0 18px 50px rgba(0,0,0,.09)}h1{margin:0 0 8px;font-size:30px}"
            ".sub{margin:0 0 24px;color:#6e6e73;line-height:1.6}.install{display:block;padding:16px 20px;"
            "border-radius:16px;background:#007aff;color:#fff;font-size:19px;font-weight:650;text-decoration:none}"
            ".meta{margin:22px 0 0;color:#6e6e73;font-size:14px;line-height:1.7}"
            "</style></head><body><main><h1>轻果</h1>"
            "<p class=\"sub\">通过 HTTPS 安全连接下载并覆盖安装，保留原有数据。</p>"
            "<a class=\"install\" href=\"" + html.escape(install_link, quote=True) + "\">安装 / 更新轻果</a>"
            "<p class=\"meta\">构建 " + html.escape(version) + "<br>个人团队签名有效至 "
            + html.escape(local_time(expiry)) + "<br>请使用 iPhone 的 Safari 打开本页并确认安装。</p>"
            "</main></body></html>"
        )
        (stage / "index.html").write_text(page, encoding="utf-8")
        files = [str(stage / name) for name in ("Guoguo.ipa", "manifest.plist", "index.html", "icon.png")
                 if (stage / name).is_file()]
        remote_run(config, "install -d -m 755 " + shlex.quote(incoming), "无法在远程服务器创建发布目录")
        run(["/usr/bin/scp", "-q", "-r", *ssh_base(), *files, config["host"] + ":" + incoming + "/"],
            "无法上传轻果安装包到远程服务器", timeout=900)
        hostname = urllib.parse.urlsplit(config["baseUrl"]).hostname
        port = urllib.parse.urlsplit(config["baseUrl"]).port or 443
        probe = ["--resolve", hostname + ":" + str(port) + ":127.0.0.1"]
        script = "\n".join([
            "set -e",
            "umask 022",
            "test -s " + shlex.quote(incoming + "/Guoguo.ipa"),
            "test -s " + shlex.quote(incoming + "/manifest.plist"),
            "test -s " + shlex.quote(incoming + "/index.html"),
            "chmod 755 " + shlex.quote(incoming),
            "chmod 644 " + shlex.quote(incoming) + "/*",
            "mv " + shlex.quote(incoming) + " " + shlex.quote(final),
            "ln -s " + shlex.quote("../../releases/" + release) + " "
            + shlex.quote(root + "/public/k/." + config["token"] + ".next"),
            "mv -Tf " + shlex.quote(root + "/public/k/." + config["token"] + ".next") + " "
            + shlex.quote(root + "/public/k/" + config["token"]),
            "ls -1dt " + shlex.quote(root + "/releases") + "/* 2>/dev/null | tail -n +5 | xargs -r rm -rf --",
            "/usr/bin/curl --noproxy '*' -fsS --max-time 15 " + " ".join(probe) + " -o /dev/null "
            + shlex.quote(manifest_url),
            "/usr/bin/curl --noproxy '*' -fsS --max-time 15 " + " ".join(probe) + " -I -o /dev/null "
            + shlex.quote(public_url + "/Guoguo.ipa"),
        ])
        remote_run(config, script, "无法在远程服务器启用新安装包或校验失败", timeout=90)
    profile_data = (app / "embedded.mobileprovision").read_bytes()
    _, _, identifier = profile(app / "embedded.mobileprovision")
    PUBLISHED.write_bytes(profile_data)
    state = {"release": release, "expiry": expiry.replace(tzinfo=datetime.timezone.utc).isoformat(),
             "profile": identifier, "publishedAt": datetime.datetime.now(datetime.timezone.utc).isoformat()}
    temporary_state = PUBLISH_STATE.with_suffix(".new")
    temporary_state.write_text(json.dumps(state, ensure_ascii=False))
    temporary_state.replace(PUBLISH_STATE)
    return release


def build(snapshot, output, identity, renew=False, offline=False):
    team, device = identity
    destination = "platform=iOS,id=" + device if renew and not offline else "generic/platform=iOS"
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


def publish_current():
    if not remote_config():
        raise RefreshError("尚未配置远程安装")
    restore_profile()
    identity, expiry = verify(APP)
    if PUBLISHED.exists():
        published_identity, published_expiry, _ = profile(PUBLISHED)
        if published_identity != identity:
            raise RefreshError("已发布签名的团队或设备与准备包不符")
        if published_expiry > expiry:
            raise RefreshError("已发布签名比准备包新，本轮未覆盖")
    publish_remote(APP, expiry)
    print(f"已发布当前准备版本到远程安装页，有效至 {local_time(expiry)}。")


def refresh_remote(force=False):
    if not remote_config():
        raise RefreshError("尚未配置远程安装")
    restore_profile()
    embedded = APP / "embedded.mobileprovision"
    identity, prepared_expiry, _ = profile(embedded)
    candidates = []
    if INSTALLED.exists():
        last_identity, last_expiry, _ = profile(INSTALLED)
        if last_identity != identity:
            raise RefreshError("团队或设备已改变，请重新核实目标签名")
        candidates.append((last_expiry, INSTALLED))
    else:
        candidates.append((prepared_expiry, embedded))
    if PUBLISHED.exists():
        published_identity, published_expiry, _ = profile(PUBLISHED)
        if published_identity != identity:
            raise RefreshError("已发布签名的团队或设备与准备包不符")
        candidates.append((published_expiry, PUBLISHED))
    last_expiry, previous = max(candidates, key=lambda item: item[0])
    deadline = datetime.datetime.utcnow() + datetime.timedelta(hours=48)
    if not force and last_expiry > deadline:
        if not PUBLISHED.exists() or profile(PUBLISHED)[1] < last_expiry:
            if prepared_expiry < last_expiry:
                raise RefreshError("已安装签名比准备包新，请重新 prepare 后再发布")
            verify(APP, identity)
            publish_remote(APP, prepared_expiry)
        return
    with tempfile.TemporaryDirectory(dir=BASE) as output:
        with fresh_profile(previous):
            app, expiry = build(PREPARED, Path(output), identity, renew=True, offline=True)
        if expiry <= last_expiry:
            raise RefreshError("新签名没有延长有效期，本轮未发布")
        verify(app, identity)
        publish_remote(app, expiry)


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
    if PUBLISHED.exists():
        print("上次成功发布的签名到期时间", local_time(profile(PUBLISHED)[1]))
    if remote_config():
        print("远程安装页 已配置（HTTPS OTA）")
    print("定时续签", "已加载" if loaded() else "未加载")
    if (BASE / "result.txt").exists():
        print((BASE / "result.txt").read_text())


def main():
    parser = argparse.ArgumentParser(description="轻果 iOS 个人团队签名。仅 enable 会安装并启动定时任务。")
    parser.add_argument("action", choices=["prepare", "status", "enable", "disable", "scheduled", "publish", "refresh-remote"])
    parser.add_argument("--force", action="store_true", help="仅用于 refresh-remote：不等到期，立即尝试续签并发布")
    arguments = parser.parse_args()
    action = arguments.action
    os.umask(0o077)
    os.environ["DEVELOPER_DIR"] = "/Applications/Xcode.app/Contents/Developer"
    BASE.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (BASE / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if action != "scheduled":
            return {"prepare": prepare, "status": status, "enable": enable, "disable": disable,
                    "publish": publish_current, "refresh-remote": lambda: refresh_remote(arguments.force)}[action]()
        if SCRIPT != PREPARED / SCRIPT.name or not AGENT.exists() or AGENT.read_bytes() != agent_data():
            raise RefreshError("定时续签尚未启用")
        now = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")
        result = BASE / "result.txt"
        try:
            if remote_config():
                refresh_remote()
            else:
                refresh()
        except RefreshError as error:
            result.write_text(f"{now} {error}")
            raise
        result.write_text(f"{now} 已检查远程签名" if remote_config() else f"{now} 已检查签名")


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
