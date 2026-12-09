import hashlib
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]
BOARD = Path("external/rpi-zero2w/board/hidden-rpi-zero2w")
CONFIG = BOARD / "rootfs-overlay/etc/wpa_supplicant.conf"
SCAN = "\n".join(
    (
        "67:2412 MHz:WPA2:Second",
        r"94:2412 MHz:WPA2:Lab\: West\\Rack",
        "80:2437 MHz:WPA2:Second",
        "99:5180 MHz:WPA2:5GHz",
        "98:2412 MHz:WPA2 802.1X:Enterprise",
        "78:2462 MHz:WPA2:Third",
        "70:2462 MHz:WPA2:Fourth",
        "64:2437 MHz:WPA2:Fifth",
        "60:2437 MHz:WPA2:Sixth",
    )
)


class BuildWifiTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.tools = self.root / "bin"
        self.temp = self.root / "tmp"
        for folder in (self.tools, self.temp, self.root / "buildroot"):
            folder.mkdir()
        shutil.copy2(REPO / "build.sh", self.root)
        (self.root / CONFIG).parent.mkdir(parents=True)
        shutil.copy2(REPO / CONFIG, self.root / CONFIG)
        self.template = (self.root / CONFIG).read_bytes()
        self.env = {
            **os.environ,
            "PATH": f"{self.tools}:{os.environ['PATH']}",
            "TMPDIR": str(self.temp),
            "TEST_WIFI_CONFIG": str(self.root / "observed.conf"),
            "TEST_WIFI_SCAN": SCAN,
        }
        self.stub(
            "nmcli",
            """#!/bin/sh
if [ "${TEST_WIFI_OFFLINE:-0}" = 1 ]; then
    exit 8
fi
printf '%s\n' "$TEST_WIFI_SCAN"
""",
        )
        self.stub(
            "make",
            """#!/bin/bash
set -euo pipefail
for arg; do
    case $arg in
        O=*) output=${arg#O=} ;;
        BR2_ROOTFS_OVERLAY=*) overlay=${arg##* } ;;
        hidden_rpi_zero2w_defconfig) exit 0 ;;
    esac
done
source="$overlay/etc/wpa_supplicant.conf"
test "$(stat -c %a "$source")" = 600
cp "$source" "$TEST_WIFI_CONFIG"
if [[ ${TEST_BUILD_FAIL:-0} == 1 ]]; then
    exit 3
fi
mkdir -p -- "$output/images"
printf 'test image\n' > "$output/images/sdcard.img"
""",
        )

    def stub(self, name, source):
        path = self.tools / name
        path.write_text(source)
        path.chmod(0o755)

    def build(self, inputs):
        result = subprocess.run(
            ["bash", str(self.root / "build.sh")],
            input=inputs,
            text=True,
            capture_output=True,
            cwd=self.temp,
            env=self.env,
            timeout=15,
            check=False,
        )
        self.assertEqual(self.template, (self.root / CONFIG).read_bytes())
        self.assertEqual(list(self.temp.iterdir()), [])
        return result

    def assert_wifi(self, ssid, password, result):
        self.assertEqual(result.returncode, 0, result.stderr)
        config = (self.root / "observed.conf").read_text()
        self.assertIn(f"ssid={ssid.encode().hex()}\n", config)
        psk = hashlib.pbkdf2_hmac("sha1", password.encode(), ssid.encode(), 4096, 32)
        self.assertIn(f"psk={psk.hex()}\n", config)
        self.assertNotIn(password, config + result.stdout + result.stderr)
        image = self.root / "images/sdcard.img"
        self.assertEqual(stat.S_IMODE(image.stat().st_mode), 0o600)

    def test_selects_from_five_strongest_unique_compatible_networks(self):
        password = 'demo:"p\\ass#word'
        result = self.build(f"9\n1\n{password}\n")
        self.assert_wifi("Lab: West\\Rack", password, result)
        self.assertIn("1) Lab: West\\Rack", result.stdout)
        self.assertIn("2) Second (80% signal)", result.stdout)
        self.assertIn("5) Fifth", result.stdout)
        for name in ("Sixth", "5GHz", "Enterprise", "(67% signal)"):
            self.assertNotIn(name, result.stdout)

    def test_allows_manual_ssid_when_scan_succeeds(self):
        result = self.build("0\nManual SSID\nexample-pass\n")
        self.assert_wifi("Manual SSID", "example-pass", result)

    def test_falls_back_to_manual_ssid_when_scan_is_unavailable(self):
        self.env["TEST_WIFI_OFFLINE"] = "1"
        result = self.build("Offline SSID\nexample-pass\n")
        self.assert_wifi("Offline SSID", "example-pass", result)
        self.assertIn("Enter the network manually", result.stdout)

    def test_keeps_previous_image_when_build_fails(self):
        self.env["TEST_BUILD_FAIL"] = "1"
        image = self.root / "images/sdcard.img"
        image.parent.mkdir()
        image.write_text("existing image")
        result = self.build("0\nTest-Fi\nexample-pass\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(image.read_text(), "existing image")


if __name__ == "__main__":
    unittest.main()
