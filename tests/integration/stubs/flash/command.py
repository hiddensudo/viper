#!/usr/bin/env python3
"""Simulate disk commands without invoking sudo or accessing block devices."""
import json
import os
from pathlib import Path
import sys


state_file = Path(os.environ["FLASH_TEST_STATE"])
state = json.loads(state_file.read_text())


def dispatch(command, args):
    with open(os.environ["FLASH_TEST_LOG"], "a") as log:
        log.write(json.dumps([command, *args]) + "\n")

    if command == "sudo":
        if not args or args[0] not in ("umount", "dd", "eject"):
            sys.exit("Unexpected privileged command")
        return dispatch(args[0], args[1:])

    if command == "lsblk":
        if args == ["-o", "NAME,TYPE,SIZE,MODEL,TRAN,RM,HOTPLUG,MOUNTPOINTS"]:
            print("NAME TYPE SIZE MODEL TRAN RM HOTPLUG MOUNTPOINTS")
            print("sdz disk 8G test-card usb 1 1")
            return 0
        if args == ["-sno", "NAME,TYPE", "/dev/sda2"]:
            print("sda2 part\nsda disk")
            return 0
        if len(args) == 3 and args[0] == "-dnro":
            device = args[2]
            devices = {
                "/dev/sdz": {"NAME": "sdz", "TYPE": "disk", "TRAN": "usb"},
                "/dev/sdz1": {"NAME": "sdz1", "TYPE": "part", "TRAN": "usb"},
                "/dev/nvme0n1": {"NAME": "nvme0n1", "TYPE": "disk", "TRAN": "nvme"},
                "/dev/sda": {"NAME": "sda", "TYPE": "disk", "TRAN": "usb"},
            }
            if device not in devices:
                return 1
            print(devices[device][args[1]])
            return 0
        if args == ["-nrpo", "NAME,MOUNTPOINTS", "/dev/sdz"]:
            print("/dev/sdz")
            for partition in (1, 2):
                mountpoint = f" /media/test-{partition}" if state["mounted"] else ""
                print(f"/dev/sdz{partition}{mountpoint}")
            return 0
    elif command == "findmnt" and args == ["-n", "-o", "SOURCE", "/"]:
        print("/dev/sda2")
        return 0
    elif command == "readlink" and len(args) == 2 and args[0] == "-f":
        print(args[1])
        return 0
    elif command == "umount":
        if args != ["/dev/sdz1", "/dev/sdz2"]:
            sys.exit("Unexpected unmount targets")
        if state.get("umount_exit", 0):
            return state["umount_exit"]
        if not state.get("stay_mounted", False):
            state["mounted"] = False
            state_file.write_text(json.dumps(state))
        return 0
    elif command == "dd":
        if "of=/dev/sdz" not in args:
            sys.exit("Unexpected write target")
        return state.get("dd_exit", 0)
    elif command == "sync" and not args:
        return state.get("sync_exit", 0)
    elif command == "eject" and args == ["--", "/dev/sdz"]:
        return state.get("eject_exit", 0)

    sys.exit(f"Unexpected command: {command} {args!r}")


sys.exit(dispatch(Path(sys.argv[0]).name, sys.argv[1:]))
