#!/bin/bash
# Select, validate, and flash an SD card, then optionally eject it.
set -Eeuo pipefail

GREEN='\033[0;32m'
RED='\033[0;31m'
RESET='\033[0m'
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE=
device=

configure_image() {
    IMAGE="${1:-$SCRIPT_DIR/images/sdcard.img}"
}

check_image() {
    if [ ! -f "$IMAGE" ]; then
        printf '%b[ERROR]%b Image file not found: %s\n' "$RED" "$RESET" "$IMAGE"
        exit 1
    fi
}

is_valid_device() {
    local device="$1"
    local root_source root_disk

    # Check if the specified device is a valid block device
    # dnro: only show the device name without the /dev/ prefix
    if [ "$(lsblk -dnro TYPE "$device")" != "disk" ]; then
        printf '%b[ERROR]%b The specified device is not a disk: %s\n' "$RED" "$RESET" "$device"
        return 1
    fi
    printf '%b[ OK ]%b The specified device is a valid disk: %s\n' "$GREEN" "$RESET" "$device"

    if [ "$(lsblk -dnro TRAN "$device")" != "usb" ]; then
        printf '%b[ERROR]%b The specified device is not a USB device: %s\n' "$RED" "$RESET" "$device"
        return 1
    fi
    printf '%b[ OK ]%b The specified device is a USB device: %s\n' "$GREEN" "$RESET" "$device"

    root_source="$(findmnt -n -o SOURCE /)"

    root_disk="$(
        lsblk -sno NAME,TYPE "$root_source" |
        awk '$2 == "disk" { print "/dev/" $1; exit }'
    )"

    if [ "$(readlink -f "$device")" = "$(readlink -f "$root_disk")" ]; then
        printf '%b[ERROR]%b Refusing to overwrite the root disk: %s\n' \
            "$RED" "$RESET" "$device"
        return 1
    fi

    return 0
}

select_device() {
    while true; do
        # List available block devices
        lsblk -o NAME,TYPE,SIZE,MODEL,TRAN,RM,HOTPLUG,MOUNTPOINTS

        echo "You should write the name without the /dev/ prefix. For example, if your SD card is /dev/sdb, just enter sdb."

        # Prompt the user to enter the device name of the SD card
        read -r -p "Enter the SD card device name (e.g., sdb), or press Enter to refresh: " device
        if [[ -z $device ]]; then
            continue
        fi
        device="/dev/$device"

        if [ ! "$(lsblk -dnro NAME "$device")" ]; then
            echo "Invalid device name. Please try again. Available devices are:"
        else
            if is_valid_device "$device"; then
                break
            fi
        fi
    done
}

confirm_flash() {
    local device="$1"
    local is_correct

    # Wait for user confirmation before proceeding
    while true; do
        read -r -p "Are you sure you want to write the image to $device? This will erase all data on the device. (y/n): " is_correct

        if [[ "$is_correct" == "y" || "$is_correct" == "Y" ]]; then
            break
        elif [[ "$is_correct" == "n" || "$is_correct" == "N" ]]; then
            echo "Aborting."
            exit 1
        else
            echo "Please enter y or n."
        fi
    done
}

unmount_partitions() {
    local device="$1"
    local answer
    local -a partitions=()

    mapfile -t partitions < <(lsblk -nrpo NAME,MOUNTPOINTS "$device" | awk 'NF >= 2 { print $1 }')

    if [ "${#partitions[@]}" -gt 0 ]; then
        echo "Mounted partitions:"
        printf '%s\n' "${partitions[@]}"

        read -r -p "Would you like to unmount the partitions on $device? (y/n): " answer

        if [[ ! "$answer" =~ ^[Yy]$ ]]; then
            printf '%b[ERROR]%b Aborting unmounting of partitions on %s\n' "$RED" "$RESET" "$device"
            exit 1
        fi

        sudo umount "${partitions[@]}"
        printf '%b[ OK ]%b All partitions on %s have been unmounted\n' "$GREEN" "$RESET" "$device"
    fi
}

verify_unmounted() {
    local device="$1"

    if lsblk -nrpo NAME,MOUNTPOINTS "$device" | awk 'NF >= 2 { exit 1 }'; then
        printf '%b[ OK ]%b All partitions on %s are unmounted\n' "$GREEN" "$RESET" "$device"
    else
        printf '%b[ERROR]%b Some partitions on %s are still mounted\n' "$RED" "$RESET" "$device"
        exit 1
    fi
}

write_image() {
    local image="$1" device="$2"

    sudo dd if="$image" of="$device" bs=4M status=progress conv=fsync
    sync
    printf '%b[ OK ]%b Image written to %s successfully\n' "$GREEN" "$RESET" "$device"
}

offer_eject() {
    local device="$1"
    local answer

    while read -r -p "Safely eject the SD card ($device) now? [Y/n]: " answer; do
        case "$answer" in
            ''|[Yy])
                if sudo eject -- "$device"; then
                    printf '%b[ OK ]%b You can now remove the SD card.\n' "$GREEN" "$RESET"
                    return 0
                fi
                printf '%b[ERROR]%b Could not eject %s. Keep the SD card inserted.\n' "$RED" "$RESET" "$device" >&2
                exit 1
                ;;
            [Nn]) break ;;
            *) printf 'Please enter y or n.\n' ;;
        esac
    done
    printf 'SD card left inserted. Eject %s before removing it.\n' "$device"
}

main() {
    configure_image "$@"
    check_image
    select_device
    confirm_flash "$device"
    unmount_partitions "$device"
    verify_unmounted "$device"
    write_image "$IMAGE" "$device"
    offer_eject "$device"
}

main "$@"
