import os
from pathlib import Path
import subprocess
import tempfile
from textwrap import dedent
import unittest


REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "external/rpi-zero2w/board/hidden-rpi-zero2w/rootfs-overlay/etc/init.d/S99wifi-debug"


class BootDiagnosticsTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.log = self.root / "wifi-debug.log"
        self.mutations = self.root / "mutations"
        self.script = self.root / "S99wifi-debug"
        self.script.write_text(SCRIPT.read_text().replace("/root/wifi-debug.log", str(self.log)))
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env = {**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}"}
        for name in (
            "modprobe",
            "rmmod",
            "ifup",
            "ifdown",
            "killall",
            "sleep",
            "wpa_supplicant",
            "udhcpc",
        ):
            self.stub(name, f"echo {name} >> '{self.mutations}'\nexit 99")

        self.stub(
            "ip",
            f"""\
            case "$*" in
                'link'|'addr show wlan0'|'route')
                    echo "ip snapshot: $*"
                    ;;
                *)
                    echo "ip $*" >> '{self.mutations}'
                    exit 99
                    ;;
            esac
            """,
        )
        self.stub(
            "cat",
            """\
            case "$*" in
                *wpa_supplicant.conf*)
                    echo EXPOSED_SECRET
                    exit 99
                    ;;
                *)
                    echo "file snapshot: $*"
                    ;;
            esac
            """,
        )
        self.stub("lsmod", "echo 'brcmfmac 368640 1 brcmfmac_wcc'")
        self.stub("ps", "echo '169 root udhcpc -i wlan0'")
        self.stub("uname", "echo 'Linux test-kernel'")
        self.stub("dmesg", "echo 'brcmfmac: firmware snapshot'")
        self.stub("wpa_cli", "echo 'simulated unavailable WPA socket' >&2\nexit 1")

    def stub(self, name, body):
        path = self.bin / name
        path.write_text("#!/bin/sh\n" + dedent(body).strip() + "\n")
        path.chmod(0o755)

    def run_script(self, *args):
        return subprocess.run(["sh", str(self.script), *args], env=self.env,
                              capture_output=True, text=True, timeout=5)

    def test_start_tees_snapshot_and_errors_without_mutating_network(self):
        result = self.run_script("start")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, self.log.read_text())
        for expected in ("BOOT NETWORK SNAPSHOT", "simulated unavailable WPA socket",
                         "brcmfmac: firmware snapshot", "END BOOT NETWORK SNAPSHOT"):
            self.assertIn(expected, result.stdout)
        self.assertNotIn("EXPOSED_SECRET", result.stdout)
        self.assertFalse(self.mutations.exists())
        self.assertEqual(self.log.stat().st_mode & 0o777, 0o600)

    def test_stop_does_not_run_diagnostics_or_change_existing_log(self):
        self.log.write_text("previous boot\n")
        result = self.run_script("stop")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertEqual(self.log.read_text(), "previous boot\n")
        self.assertFalse(self.mutations.exists())

    def test_invalid_action_fails_without_running_commands(self):
        result = self.run_script("invalid")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Usage:", result.stderr)
        self.assertFalse(self.log.exists())
        self.assertFalse(self.mutations.exists())


if __name__ == "__main__":
    unittest.main()
