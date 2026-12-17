import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import tempfile
import time
import unittest


REPO = Path(__file__).resolve().parents[2]
STUBS = Path(__file__).with_name("stubs")
CONFIG = Path(
    "external/rpi-zero2w/board/hidden-rpi-zero2w/rootfs-overlay/etc/wpa_supplicant.conf"
)


def access_point(ssid, *, signal, frequency=2412, security="WPA2"):
    """Render one synthetic row in nmcli's escaped, colon-separated format."""
    escaped_ssid = ssid.replace("\\", "\\\\").replace(":", r"\:")
    return f"{signal}:{frequency} MHz:{security}:{escaped_ssid}"


class BuildWifiIntegrationTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.checkout = Path(scratch.name)
        self.scratch = self.checkout / "tmp"
        self.scratch.mkdir()
        skeleton = self.checkout / "buildroot/system/skeleton/etc"
        skeleton.mkdir(parents=True)
        (skeleton / "passwd").write_text("root:x:0:0:root:/root:/bin/sh\n")
        (skeleton / "group").write_text("root:x:0:\nwheel:x:10:root\n")
        shutil.copy2(REPO / "build.sh", self.checkout)
        shutil.copy2(REPO / "Dockerfile", self.checkout)
        config_tool = Path("buildroot/utils/config")
        (self.checkout / config_tool.parent).mkdir()
        shutil.copy2(REPO / config_tool, self.checkout / config_tool)
        shutil.copytree(REPO / "tools/build", self.checkout / "tools/build")
        shutil.copy2(STUBS / "flash.sh", self.checkout)

        self.template = self.checkout / CONFIG
        self.template.parent.mkdir(parents=True)
        shutil.copy2(REPO / CONFIG, self.template)
        self.original_config = self.template.read_bytes()
        self.users = self.template.parents[2] / "users.txt"
        shutil.copy2(REPO / CONFIG.parents[2] / "users.txt", self.users)
        self.capture = self.checkout / "captured.conf"
        self.image = self.checkout / "images/sdcard.img"

    def run_build(self, *answers, access_points=None, cached_access_points=None, fail_build=False, options=("--build-only",), login_answers=("", "test-login-pass", "test-login-pass"), env_extra=None):
        env = {
            **os.environ,
            "PATH": f"{STUBS}:{os.environ['PATH']}",
            "TMPDIR": str(self.scratch),
            "BUILD_TEST_CAPTURE": str(self.capture),
            "BUILD_TEST_USERS": str(self.checkout / "captured-users.txt"),
            "BUILD_TEST_KCONFIG": str(self.checkout / "captured-kconfig"),
            "BUILD_TEST_FAIL": "1" if fail_build else "0",
            "BUILD_TEST_DOCKER_LOG": str(self.checkout / "docker.jsonl"),
            "VIPER_DOWNLOAD_DIR": str(self.checkout / "download-cache"),
        }
        env.update(env_extra or {})
        env.pop("BUILD_TEST_SCAN", None)
        env.pop("BUILD_TEST_CACHED_SCAN", None)
        if cached_access_points is not None:
            env["BUILD_TEST_CACHED_SCAN"] = "\n".join(cached_access_points)
        if access_points is not None:
            env["BUILD_TEST_SCAN"] = "\n".join(access_points)

        result = subprocess.run(
            ["bash", str(self.checkout / "build.sh"), *options],
            input="\n".join((*answers, *login_answers) if "--flash-only" not in options and "-h" not in options else answers) + "\n",
            text=True,
            capture_output=True,
            cwd=self.scratch,
            env=env,
            timeout=15,
        )
        self.assertEqual(self.template.read_bytes(), self.original_config)
        self.assertEqual(list(self.scratch.iterdir()), [])
        return result

    def assert_image_contains_wifi(self, result, *, ssid, password):
        self.assertEqual(result.returncode, 0, result.stderr)
        config = self.capture.read_text()
        self.assertIn(f"ssid={ssid.encode().hex()}\n", config)
        psk = hashlib.pbkdf2_hmac("sha1", password.encode(), ssid.encode(), 4096, 32)
        self.assertIn(f"psk={psk.hex()}\n", config)
        self.assertNotIn(password, config + result.stdout + result.stderr)
        self.assertNotIn("Flash started", result.stdout)
        self.assertEqual(stat.S_IMODE(self.image.stat().st_mode), 0o600)

    def test_lists_five_strongest_unique_compatible_networks(self):
        selected = r"Lab: West\Rack"
        password = r'demo:"p\ass#word'
        result = self.run_build(
            "9",
            "1",
            password,
            access_points=[
                access_point("Second", signal=67),
                access_point(selected, signal=94),
                access_point("Second", signal=80, frequency=2437),
                access_point("5 GHz only", signal=99, frequency=5180),
                access_point("Enterprise", signal=98, security="WPA2 802.1X"),
                access_point("Third", signal=78),
                access_point("Fourth", signal=70),
                access_point("Fifth", signal=64),
                access_point("Sixth", signal=60),
            ],
        )

        self.assert_image_contains_wifi(result, ssid=selected, password=password)
        menu = [line.strip() for line in result.stdout.splitlines() if line.startswith("  ")]
        self.assertEqual(
            menu,
            [
                f"1) {selected} (94% signal)",
                "2) Second (80% signal)",
                "3) Third (78% signal)",
                "4) Fourth (70% signal)",
                "5) Fifth (64% signal)",
                "0) Enter SSID manually",
            ],
        )

    def test_keeps_cached_network_when_rescan_returns_an_incomplete_list(self):
        result = self.run_build(
            "1", "example-pass",
            access_points=[access_point("Neighbor", signal=70)],
            cached_access_points=[access_point("Connected Wi-Fi", signal=95)],
        )
        self.assert_image_contains_wifi(result, ssid="Connected Wi-Fi", password="example-pass")
        self.assertLess(result.stdout.index("Searching for"), result.stdout.index("Wi-Fi networks found"))

    def test_allows_manual_ssid_when_scan_succeeds(self):
        result = self.run_build(
            "0", "Manual SSID", "example-pass",
            access_points=[access_point("Detected Wi-Fi", signal=75)],
        )
        self.assert_image_contains_wifi(result, ssid="Manual SSID", password="example-pass")

    def test_falls_back_to_manual_ssid_when_scan_is_unavailable(self):
        result = self.run_build("Offline SSID", "example-pass")
        self.assertIn("Enter the network manually", result.stdout)
        self.assert_image_contains_wifi(result, ssid="Offline SSID", password="example-pass")

    def test_keeps_previous_image_when_build_fails(self):
        self.image.parent.mkdir()
        self.image.write_text("existing image")
        result = self.run_build("Test-Fi", "example-pass", fail_build=True, options=())
        self.assertNotIn("Flash started", result.stdout)
        self.assertEqual(result.returncode, 3)
        self.assertEqual(self.image.read_text(), "existing image")

    def test_builds_then_flashes_by_default(self):
        result = self.run_build("Test-Fi", "example-pass", options=())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertLess(result.stdout.index("Image ready"), result.stdout.index("Flash started"))

    def test_flash_only_uses_existing_image(self):
        self.image.parent.mkdir()
        self.image.write_text("existing image")
        result = self.run_build(options=("--flash-only",))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Flash started", result.stdout)
        self.assertFalse(self.capture.exists())
        self.assertEqual(self.docker_calls(), [])

    def test_debug_build_and_flash_use_a_separate_image(self):
        result = self.run_build("Test-Fi", "example-pass", options=("--debug", "--build-only"))
        self.assertEqual(result.returncode, 0, result.stderr)
        config = (self.checkout / "captured-kconfig").read_text()
        for package in ("TCPDUMP", "GDB", "GDB_DEBUGGER"):
            self.assertIn(f"BR2_PACKAGE_{package}=y\n", config)
        self.assertIn('BR2_TARGET_ROOTFS_EXT2_SIZE="160M"\n', config)
        self.assertFalse(self.image.exists())
        self.assertTrue(self.image.with_name("sdcard-debug.img").exists())
        self.assertNotIn("Flash started", result.stdout)

        result = self.run_build(options=("--flash-only", "--debug"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Flash started: sdcard-debug.img", result.stdout)

    def test_help_describes_modes_without_building_or_flashing(self):
        result = self.run_build(options=("-h",))
        self.assertEqual(result.returncode, 0, result.stderr)
        for option in ("--build-only", "--flash-only", "Build the image, then flash"):
            self.assertIn(option, result.stdout)
        self.assertFalse(self.image.exists())
        self.assertNotIn("Flash started", result.stdout)
        self.assertEqual(self.docker_calls(), [])

    def test_matches_confirmed_password_for_both_logins(self):
        chosen_password = "  login with spaces  "
        result = self.run_build(
            "Test-Fi", "example-pass",
            login_answers=("", "first", "different", chosen_password, chosen_password),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Enter the same non-empty password twice", result.stderr)
        self.assertNotIn(chosen_password, result.stdout + result.stderr)

        user_record = (self.checkout / "captured-users.txt").read_text().splitlines()[-1]
        username, _, _, _, hidden_hash, *_ = user_record.split()
        self.assertEqual(username, "hidden")
        config = (self.checkout / "captured-kconfig").read_text()
        root_line = next(line for line in config.splitlines() if line.startswith("BR2_TARGET_GENERIC_ROOT_PASSWD="))
        root_hash = root_line.split("=", 1)[1].strip('"').replace("$$", "$")
        self.assertNotEqual(hidden_hash, root_hash)
        for stored_hash in (hidden_hash, root_hash):
            salt = stored_hash.split("$")[2]
            generated = subprocess.check_output(
                ["openssl", "passwd", "-6", "-salt", salt, "-stdin"],
                input=chosen_password + "\n",
                text=True,
            ).strip()
            self.assertEqual(stored_hash, generated)

    def test_uses_custom_login_after_rejecting_invalid_and_reserved_names(self):
        result = self.run_build(
            "Test-Fi", "example-pass",
            login_answers=("bad name", "root", "wheel", "lab-user", "login-pass", "login-pass"),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Start with a letter or underscore", result.stderr)
        self.assertEqual(result.stderr.count("reserved by Buildroot"), 2)
        record = (self.checkout / "captured-users.txt").read_text().splitlines()[-1].split()
        self.assertEqual(record[:4], ["lab-user", "-2", "lab-user", "-2"])
        self.assertEqual(record[5], "/home/lab-user")

    def docker_calls(self):
        log = self.checkout / "docker.jsonl"
        return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []

    def test_build_runs_as_host_user_in_docker_with_persistent_downloads(self):
        result = self.run_build("Test-Fi", "example-pass")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.docker_calls()
        self.assertEqual(calls[0][0], "build")
        run = next(call for call in calls if call[0] == "run")
        self.assertIn("--init", run)
        self.assertIn("--interactive", run)
        self.assertEqual(run[run.index("--user") + 1], f"{os.getuid()}:{os.getgid()}")
        self.assertIn(f"type=bind,src={self.checkout},dst={self.checkout}", run)
        self.assertIn(f"type=bind,src={self.checkout}/download-cache,dst=/buildroot-downloads", run)
        self.assertNotIn("example-pass", " ".join(run))
        self.assertNotIn("test-login-pass", " ".join(run))
        name = run[run.index("--name") + 1]
        self.assertIn(["rm", "--force", name], calls)

    def test_clean_option_cleans_the_selected_variant_inside_docker(self):
        result = self.run_build("Test-Fi", "example-pass", options=("--clean", "--debug", "--build-only"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Clean build requested", result.stdout)
        run = next(call for call in self.docker_calls() if call[0] == "run")
        self.assertIn("--clean", run)
        self.assertIn("--debug", run)
        self.assertTrue(self.image.with_name("sdcard-debug.img").exists())

    def test_existing_download_cache_is_reused_under_the_viper_name(self):
        cache_root = self.checkout / "cache"
        legacy = cache_root / "zero2w-buildroot/dl"
        legacy.mkdir(parents=True)
        (legacy / "existing-source.tar.gz").write_text("cached source")
        result = self.run_build("Test-Fi", "example-pass", env_extra={
            "XDG_CACHE_HOME": str(cache_root),
            "VIPER_DOWNLOAD_DIR": "",
            "ZERO2W_DOWNLOAD_DIR": "",
        })
        self.assertEqual(result.returncode, 0, result.stderr)
        current = cache_root / "viper/dl"
        self.assertTrue(current.is_symlink())
        self.assertEqual((current / "existing-source.tar.gz").read_text(), "cached source")
        self.assertEqual(current.resolve(), legacy)

    def test_legacy_download_override_is_accepted(self):
        legacy = self.checkout / "custom-downloads"
        result = self.run_build("Test-Fi", "example-pass", env_extra={
            "VIPER_DOWNLOAD_DIR": "",
            "ZERO2W_DOWNLOAD_DIR": str(legacy),
        })
        self.assertEqual(result.returncode, 0, result.stderr)
        run = next(call for call in self.docker_calls() if call[0] == "run")
        self.assertIn(f"type=bind,src={legacy},dst=/buildroot-downloads", run)

    def test_docker_build_failure_stops_before_running_or_flashing(self):
        env = {
            **os.environ,
            "PATH": f"{STUBS}:{os.environ['PATH']}",
            "VIPER_DOWNLOAD_DIR": str(self.checkout / "download-cache"),
            "BUILD_TEST_DOCKER_LOG": str(self.checkout / "docker.jsonl"),
            "BUILD_TEST_DOCKER_BUILD_EXIT": "7",
        }
        result = subprocess.run(["bash", str(self.checkout / "build.sh")],
                                input="", capture_output=True, text=True, env=env, timeout=10)
        self.assertEqual(result.returncode, 7, result.stderr)
        self.assertFalse(any(call[0] == "run" for call in self.docker_calls()))
        self.assertNotIn("Flash started", result.stdout)

    def assert_container_removed_on_signal(self, signum, exit_code):
        env = {
            **os.environ,
            "PATH": f"{STUBS}:{os.environ['PATH']}",
            "VIPER_DOWNLOAD_DIR": str(self.checkout / "download-cache"),
            "BUILD_TEST_DOCKER_LOG": str(self.checkout / "docker.jsonl"),
            "BUILD_TEST_DOCKER_WAIT": "1",
        }
        process = subprocess.Popen(["bash", str(self.checkout / "build.sh"), "--build-only"],
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, text=True, env=env)
        try:
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                if any(call[0] == "run" for call in self.docker_calls()):
                    break
                time.sleep(0.02)
            else:
                self.fail("Build container did not start")
            process.send_signal(signum)
            _, stderr = process.communicate(timeout=5)
            self.assertEqual(process.returncode, exit_code, stderr)
            calls = self.docker_calls()
            run = next(call for call in calls if call[0] == "run")
            self.assertIn(["rm", "--force", run[run.index("--name") + 1]], calls)
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate(timeout=5)

    def test_termination_removes_the_active_container(self):
        self.assert_container_removed_on_signal(signal.SIGTERM, 143)

    def test_interrupt_removes_the_active_container(self):
        self.assert_container_removed_on_signal(signal.SIGINT, 130)
