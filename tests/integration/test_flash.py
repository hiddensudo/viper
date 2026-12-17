import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[2]
STUB = Path(__file__).with_name("stubs") / "flash/command.py"


class FlashIntegrationTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.script = self.root / "flash.sh"
        shutil.copy2(REPO / "flash.sh", self.script)
        self.image = self.root / "images/sdcard.img"
        self.image.parent.mkdir()
        self.image.write_bytes(b"test SD card image")
        self.log = self.root / "commands.jsonl"
        self.state = self.root / "state.json"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        # Every disk/privileged command is intercepted, including sudo itself.
        for name in ("lsblk", "findmnt", "readlink", "sudo", "umount", "dd", "sync", "eject"):
            target = self.bin / name
            shutil.copy2(STUB, target)
            target.chmod(0o755)
        self.env = {
            **os.environ,
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "FLASH_TEST_STATE": str(self.state),
            "FLASH_TEST_LOG": str(self.log),
        }

    def run_flash(self, *answers, image=None, **state):
        self.state.write_text(json.dumps({"mounted": False, **state}))
        command = ["bash", str(self.script)]
        if image is not None:
            command.append(str(image))
        return subprocess.run(command, input="\n".join(answers) + ("\n" if answers else ""),
                              capture_output=True, text=True, env=self.env,
                              cwd=self.root, timeout=10)

    def calls(self, name=None):
        calls = [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []
        return [call for call in calls if name is None or call[0] == name]

    def assert_no_mutations(self):
        for name in ("sudo", "umount", "dd", "sync", "eject"):
            self.assertEqual(self.calls(name), [], name)

    def test_missing_image_fails_before_listing_devices(self):
        self.image.unlink()
        result = self.run_flash()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Image file not found", result.stdout)
        self.assertEqual(self.calls(), [])

    def test_writes_default_image_then_syncs_and_can_leave_card_inserted(self):
        result = self.run_flash("sdz", "y", "n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls("dd"), [["dd", f"if={self.image}", "of=/dev/sdz",
                                            "bs=4M", "status=progress", "conv=fsync"]])
        self.assertEqual(self.calls("umount"), [])
        self.assertEqual(self.calls("eject"), [])
        self.assertIn("Image written to /dev/sdz successfully", result.stdout)
        self.assertIn("SD card left inserted", result.stdout)
        operations = [call[0] for call in self.calls()]
        self.assertLess(operations.index("dd"), operations.index("sync"))
        self.assertEqual(self.image.read_bytes(), b"test SD card image")

    def test_custom_image_with_spaces_unmounts_before_writing_and_ejects_after_sync(self):
        custom = self.root / "debug image.img"
        custom.write_bytes(b"debug image")
        result = self.run_flash("sdz", "y", "y", "y", image=custom, mounted=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls("umount"), [["umount", "/dev/sdz1", "/dev/sdz2"]])
        self.assertIn(f"if={custom}", self.calls("dd")[0])
        self.assertEqual(self.calls("eject"), [["eject", "--", "/dev/sdz"]])
        operations = [call[0] for call in self.calls()]
        for first, second in (("umount", "dd"), ("dd", "sync"), ("sync", "eject")):
            self.assertLess(operations.index(first), operations.index(second))
        self.assertIn("You can now remove the SD card", result.stdout)

    def test_refresh_and_unknown_device_return_to_selection(self):
        result = self.run_flash("", "missing", "sdz", "y", "n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Invalid device name", result.stdout)
        listings = [call for call in self.calls("lsblk") if call[1] == "-o"]
        self.assertEqual(len(listings), 3)
        self.assertEqual(len(self.calls("dd")), 1)

    def test_partition_is_rejected_without_writing(self):
        result = self.run_flash("sdz1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not a disk", result.stdout)
        self.assert_no_mutations()

    def test_non_usb_disk_is_rejected_without_writing(self):
        result = self.run_flash("nvme0n1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not a USB device", result.stdout)
        self.assert_no_mutations()

    def test_root_disk_is_rejected_even_when_it_is_usb(self):
        result = self.run_flash("sda")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Refusing to overwrite the root disk", result.stdout)
        self.assert_no_mutations()

    def test_declining_flash_does_not_unmount_or_write(self):
        result = self.run_flash("sdz", "n", mounted=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Aborting.", result.stdout)
        self.assert_no_mutations()

    def test_invalid_confirmation_retries_and_accepts_uppercase_yes(self):
        result = self.run_flash("sdz", "maybe", "Y", "n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Please enter y or n.", result.stdout)
        self.assertEqual(len(self.calls("dd")), 1)

    def test_declining_unmount_does_not_write(self):
        result = self.run_flash("sdz", "y", "n", mounted=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Aborting unmounting", result.stdout)
        self.assert_no_mutations()

    def test_unmount_failure_stops_before_write(self):
        result = self.run_flash("sdz", "y", "y", mounted=True, umount_exit=42)
        self.assertEqual(result.returncode, 42)
        self.assertEqual(len(self.calls("umount")), 1)
        for name in ("dd", "sync", "eject"):
            self.assertEqual(self.calls(name), [])

    def test_still_mounted_partition_stops_before_write(self):
        result = self.run_flash("sdz", "y", "y", mounted=True, stay_mounted=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Some partitions on /dev/sdz are still mounted", result.stdout)
        self.assertEqual(self.calls("dd"), [])

    def test_write_failure_is_propagated_without_sync_or_eject(self):
        result = self.run_flash("sdz", "y", dd_exit=23)
        self.assertEqual(result.returncode, 23)
        self.assertEqual(len(self.calls("dd")), 1)
        self.assertEqual(self.calls("sync"), [])
        self.assertEqual(self.calls("eject"), [])
        self.assertNotIn("Image written", result.stdout)

    def test_sync_failure_stops_before_success_message_and_eject(self):
        result = self.run_flash("sdz", "y", sync_exit=24)
        self.assertEqual(result.returncode, 24)
        self.assertEqual(self.calls("eject"), [])
        self.assertNotIn("Image written", result.stdout)

    def test_eject_failure_reports_error_and_exits_one(self):
        result = self.run_flash("sdz", "y", "y", eject_exit=17)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Could not eject /dev/sdz", result.stderr)

    def test_empty_eject_answer_accepts_default(self):
        result = self.run_flash("sdz", "y", "")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.calls("eject")), 1)

    def test_invalid_eject_answer_retries(self):
        result = self.run_flash("sdz", "y", "maybe", "n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Please enter y or n.", result.stdout)
        self.assertEqual(self.calls("eject"), [])

    def test_eof_at_device_selection_does_not_write(self):
        result = self.run_flash()
        self.assertNotEqual(result.returncode, 0)
        self.assert_no_mutations()

    def test_eof_at_write_confirmation_does_not_write(self):
        result = self.run_flash("sdz")
        self.assertNotEqual(result.returncode, 0)
        self.assert_no_mutations()

    def test_eof_at_eject_prompt_leaves_card_inserted(self):
        result = self.run_flash("sdz", "y")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("SD card left inserted", result.stdout)
        self.assertEqual(self.calls("eject"), [])
