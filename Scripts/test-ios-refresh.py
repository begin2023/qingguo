import datetime
import importlib.util
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch


class RefreshTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        spec = importlib.util.spec_from_file_location("refresh", Path(__file__).with_name("ios-refresh.py"))
        self.job = job = importlib.util.module_from_spec(spec)
        with patch.dict(os.environ, HOME=str(root)):
            spec.loader.exec_module(job)
        guard = patch.object(job.subprocess, "run", side_effect=AssertionError("不允许调用外部程序"))
        guard.start()
        self.addCleanup(guard.stop)
        self.identity = ("test-team", "target")
        self.listing = b'{"result":{"apps":[{"bundleIdentifier":"local.guomu.GuoguoPhone"}]}}'
        self.expiry = datetime.datetime.utcnow() + datetime.timedelta(hours=12)
        self.identifier = "test-profile"
        job.PROFILES.mkdir(parents=True)
        self.cached = job.PROFILES / (self.identifier + ".mobileprovision")
        self.cached.write_bytes(b"original")
        job.APP.mkdir(parents=True)
        (job.APP / "embedded.mobileprovision").write_bytes(b"original")
        job.profile = lambda path: (self.identity, self.expiry, self.identifier)
        job.verify = lambda app, expected=None: (self.identity, self.expiry)

    def test_prepare_is_mac_only(self):
        job = self.job
        job.SCRIPT = job.BASE / "Scripts/ios-refresh.py"
        job.SCRIPT.parent.mkdir()
        job.SCRIPT.write_text("fixture")
        job.INPUTS = ["Sources/PhoneApp"]
        source = job.BASE / "Sources/PhoneApp"
        source.mkdir(parents=True)
        (source / "Example.swift").write_text("fixture")

        def local_build(command, message, cwd, timeout):
            self.assertEqual(command[0], "/usr/bin/xcodebuild")
            self.assertIn("generic/platform=iOS", command)
            self.assertNotIn("-allowProvisioningUpdates", command)
            destination = command[command.index("-derivedDataPath") + 1]
            (destination / "Build/Products/Release-iphoneos/Guoguo.app").mkdir(parents=True)

        job.run = local_build
        with patch("builtins.print"):
            job.prepare()
        self.assertTrue(job.APP.is_dir())
        self.assertTrue((job.PREPARED / "Sources/PhoneApp/Example.swift").is_file())
        self.assertFalse(job.AGENT.exists())
        self.assertFalse(job.INSTALLED.exists())
        self.assertEqual(self.cached.read_bytes(), b"original")
        agent = plistlib.loads((job.PREPARED / job.AGENT.name).read_bytes())
        self.assertEqual(agent["ProgramArguments"][-1], "scheduled")

    def test_not_due_no_commands(self):
        self.expiry += datetime.timedelta(days=3)
        self.job.refresh()

    def test_offline_before_isolation(self):
        job = self.job
        with patch.object(job, "run", side_effect=job.RefreshError("offline")):
            with self.assertRaises(job.RefreshError):
                job.refresh()
        self.assertEqual(self.cached.read_bytes(), b"original")
        self.assertFalse(job.BACKUP.exists())

    def test_failed_build_restores_exact_profile(self):
        job = self.job
        other = job.PROFILES / "other.mobileprovision"
        other.write_bytes(b"unrelated")

        def interrupted(*args, **kwargs):
            self.assertFalse(self.cached.exists())
            self.assertEqual(other.read_bytes(), b"unrelated")
            raise KeyboardInterrupt()

        with patch.object(job, "run", return_value=self.listing), patch.object(job, "build", side_effect=interrupted):
            with self.assertRaises(KeyboardInterrupt):
                job.refresh()
        self.assertEqual(self.cached.read_bytes(), b"original")
        self.assertFalse(job.BACKUP.exists())

    def test_unchanged_expiry_no_install(self):
        job = self.job
        with patch.object(job, "run", return_value=self.listing), patch.object(job, "build", return_value=(job.APP, self.expiry)):
            with self.assertRaisesRegex(job.RefreshError, "没有延长"):
                job.refresh()
        self.assertFalse(job.INSTALLED.exists())

    def test_install_must_succeed_before_advancing(self):
        job = self.job
        product = job.BASE / "candidate.app"
        product.mkdir()
        (product / "embedded.mobileprovision").write_bytes(b"renewed")
        job.INSTALLED.write_bytes(b"original")
        newer = self.expiry + datetime.timedelta(days=6)
        with patch.object(job, "run", return_value=self.listing) as execute, patch.object(job, "build", return_value=(product, newer)):
            execute.side_effect = [self.listing, job.RefreshError("install failed")]
            with self.assertRaises(job.RefreshError):
                job.refresh()
            self.assertEqual(job.INSTALLED.read_bytes(), b"original")
            execute.side_effect = None
            job.refresh()
            self.assertEqual(job.INSTALLED.read_bytes(), b"renewed")
            self.assertIn("install", execute.call_args.args[0])
            self.assertIn(self.identity[1], execute.call_args.args[0])

    def test_absent_app_not_reinstalled(self):
        job = self.job
        with patch.object(job, "run", return_value=b'{"result":{"apps":[]}}'), patch.object(job, "build") as build:
            with self.assertRaisesRegex(job.RefreshError, "未发现"):
                job.refresh()
            build.assert_not_called()
        self.assertFalse(job.INSTALLED.exists())

    def test_other_app_is_not_the_requested_installation(self):
        job = self.job
        unrelated = b'{"result":{"apps":[{"bundleIdentifier":"org.example.other"}]}}'
        with patch.object(job, "run", return_value=unrelated), patch.object(job, "build") as build:
            with self.assertRaisesRegex(job.RefreshError, "未发现"):
                job.refresh()
            build.assert_not_called()

    def test_disabled_job_cannot_refresh(self):
        job = self.job
        with patch.object(job.sys, "argv", ["ios-refresh.py", "scheduled"]), patch.object(job, "refresh") as refresh:
            with self.assertRaisesRegex(job.RefreshError, "尚未启用"):
                job.main()
            refresh.assert_not_called()

    def test_crash_recovery_does_not_replace_new_cache(self):
        job = self.job
        self.cached.rename(job.BACKUP)
        self.cached.write_bytes(b"changed")
        with self.assertRaisesRegex(job.RefreshError, "已保留"):
            job.restore_profile()
        self.assertEqual(self.cached.read_bytes(), b"changed")
        self.assertEqual(job.BACKUP.read_bytes(), b"original")
        self.cached.unlink()
        job.restore_profile()
        self.assertEqual(self.cached.read_bytes(), b"original")


if __name__ == "__main__":
    unittest.main()
