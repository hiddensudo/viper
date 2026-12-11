#!/bin/bash
set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
usage() {
    printf '%s\n' \
        'Usage: ./build.sh [--build-only | --flash-only | -h]' \
        '  No arguments  Build the image, then flash it to an SD card.' \
        '  --build-only  Build the image without flashing.' \
        '  --flash-only  Flash the existing image without building.' \
        '  -h            Show this help.'
}

if (( $# > 1 )); then
    usage >&2
    exit 2
fi

case "${1-}" in
    ''|--build-only) ;;
    --flash-only) exec "$ROOT_DIR/flash.sh" ;;
    -h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

BUILDROOT_DIR="$ROOT_DIR/buildroot"
EXTERNAL_DIR="$ROOT_DIR/external/rpi-zero2w"
BOARD_DIR="$EXTERNAL_DIR/board/hidden-rpi-zero2w"
BASE_OVERLAY="$BOARD_DIR/rootfs-overlay"
OUTPUT_DIR="$EXTERNAL_DIR/output/images"

scan_wifi() {
    local cached fresh signal frequency security ssid known duplicate

    if ! command -v nmcli >/dev/null; then
        return 0
    fi
    printf 'Searching for available Wi-Fi networks...\n'
    local -a list_args=(--wait 8 --terse --escape yes --colors no
        --fields SIGNAL,FREQ,SECURITY,SSID device wifi list)
    # Keep known networks if the first rescan returns only a partial list.
    cached=$(LC_ALL=C nmcli "${list_args[@]}" --rescan no 2>/dev/null) || cached=
    fresh=$(LC_ALL=C nmcli "${list_args[@]}" --rescan yes 2>/dev/null) || fresh=

    while IFS=: read -r signal frequency security ssid; do
        # Show only networks compatible with the image's personal WPA setup.
        if [[ ! $signal =~ ^[0-9]+$ || ! $frequency =~ ^(24[0-9]{2})([[:space:]]MHz)?$ ||
              $security != *WPA[12]* || $security == *802.1X* || -z $ssid ||
              $ssid == *[[:cntrl:]]* ]]; then
            continue
        fi

        ssid=${ssid//\\:/:}
        ssid=${ssid//\\\\/\\}
        duplicate=false
        for known in "${ssids[@]}"; do
            if [[ $known == "$ssid" ]]; then
                duplicate=true
                break
            fi
        done
        if [[ $duplicate == true ]]; then
            continue
        fi

        ssids+=("$ssid")
        signals+=("$signal")
        if (( ${#ssids[@]} == 5 )); then
            break
        fi
    done < <(printf '%s\n' "$cached" "$fresh" | LC_ALL=C sort -t : -k1,1nr)

    return 0
}

ssids=()
signals=()
scan_wifi

if (( ${#ssids[@]} > 0 )); then
    printf 'Wi-Fi networks found by this computer:\n'
    for index in "${!ssids[@]}"; do
        printf '  %d) %s (%s%% signal)\n' "$(( index + 1 ))" "${ssids[index]}" "${signals[index]}"
    done
    printf '  0) Enter SSID manually\n'

    while :; do
        read -r -p 'Choose a network [0]: ' choice
        if [[ -z $choice || $choice == 0 ]]; then
            read -r -p 'Enter Wi-Fi SSID: ' wifi_ssid
            break
        fi
        if [[ $choice =~ ^[1-5]$ ]] && (( choice <= ${#ssids[@]} )); then
            wifi_ssid=${ssids[choice - 1]}
            break
        fi
        printf 'Select a network from the list or enter 0.\n' >&2
    done
else
    printf 'No compatible Wi-Fi scan results. Enter the network manually.\n'
    read -r -p 'Enter Wi-Fi SSID: ' wifi_ssid
fi

read -r -s -p 'Enter Wi-Fi password: ' wifi_password
printf '\n'

while :; do
    IFS= read -r -s -p 'Choose a password for hidden and root: ' login_password
    printf '\n'
    IFS= read -r -s -p 'Confirm login password: ' login_confirmation
    printf '\n'
    if [[ -n $login_password && $login_password == "$login_confirmation" ]]; then
        break
    fi
    printf 'Enter the same non-empty password twice.\n' >&2
done
unset login_confirmation
login_hash=$(printf '%s\n' "$login_password" | openssl passwd -6 -stdin)
root_hash=$(printf '%s\n' "$login_password" | openssl passwd -6 -stdin)
unset login_password

wifi_dir=$(mktemp -d)
wifi_overlay="$wifi_dir/overlay"
image_tmp=
cleanup() {
    rm -f -- "$wifi_overlay/etc/wpa_supplicant.conf" "$wifi_dir/users.txt"
    rmdir -- "$wifi_overlay/etc" "$wifi_overlay" "$wifi_dir" 2>/dev/null || true
    if [[ -n $image_tmp ]]; then
        rm -f -- "$image_tmp"
    fi
}
trap cleanup EXIT
mkdir -p -- "$wifi_overlay/etc"

# Send the credential over stdin rather than passing it on a command line.
printf '%s\0%s\0' "$wifi_ssid" "$wifi_password" | (
    umask 077
    python3 -c '
import hashlib
import re
import sys
from pathlib import Path

ssid, password, _ = sys.stdin.buffer.read().split(b"\0")
if not 1 <= len(ssid) <= 32:
    sys.exit("The Wi-Fi SSID must be 1 to 32 bytes.")
if re.fullmatch(rb"[0-9a-fA-F]{64}", password):
    psk = password.decode("ascii").lower()
elif 8 <= len(password) <= 63 and all(32 <= char <= 126 for char in password):
    psk = hashlib.pbkdf2_hmac("sha1", password, ssid, 4096, 32).hex()
else:
    sys.exit("Use an 8 to 63 character WPA passphrase or a 64-digit hexadecimal PSK.")

template = Path(sys.argv[1]).read_text().rstrip()
Path(sys.argv[2]).write_text(
    f"{template}\n\nnetwork={{\n    ssid={ssid.hex()}\n    psk={psk}\n}}\n"
)
' "$BASE_OVERLAY/etc/wpa_supplicant.conf" "$wifi_overlay/etc/wpa_supplicant.conf"
)
unset wifi_password

# Build output includes the board-specific Wi-Fi credential.
mkdir -p -- "$OUTPUT_DIR"
chmod 700 -- "$OUTPUT_DIR"
exec 9>"$OUTPUT_DIR/.build.lock"
if ! flock -n 9; then
    printf 'Cannot lock the build output directory: %s\n' "$OUTPUT_DIR" >&2
    exit 1
fi
make -C "$BUILDROOT_DIR" BR2_EXTERNAL="$EXTERNAL_DIR" O="$OUTPUT_DIR" \
    hidden_rpi_zero2w_defconfig

# Keep credentials in the private build directory and temporary user table.
printf '%s\n%s\n' "$login_hash" "$root_hash" | (
    umask 077
    python3 -c '
import re
import sys
from pathlib import Path

user_hash, root_hash = sys.stdin.read().splitlines()
source, target, config = map(Path, sys.argv[1:])
users, matches = re.subn(
    r"^(hidden\s+\S+\s+\S+\s+\S+\s+)\*", r"\g<1>" + user_hash,
    source.read_text(), flags=re.MULTILINE
)
if matches != 1:
    sys.exit("Expected one locked hidden user in the users table.")
target.write_text(users)

settings = config.read_text()
settings, matches = re.subn(
    r"^# BR2_TARGET_ENABLE_ROOT_LOGIN is not set$",
    lambda _: "BR2_TARGET_ENABLE_ROOT_LOGIN=y\n"
              + "BR2_TARGET_GENERIC_ROOT_PASSWD=\"" + root_hash.replace("$", "$$") + "\"",
    settings, flags=re.MULTILINE
)
if matches != 1:
    sys.exit("Expected password login for root to be disabled in the base config.")
config.write_text(settings)
' "$BOARD_DIR/users.txt" "$wifi_dir/users.txt" "$OUTPUT_DIR/.config"
)
unset login_hash root_hash
make -C "$BUILDROOT_DIR" BR2_EXTERNAL="$EXTERNAL_DIR" O="$OUTPUT_DIR" \
    BR2_ROOTFS_OVERLAY="$BASE_OVERLAY $wifi_overlay" \
    BR2_ROOTFS_USERS_TABLES="$wifi_dir/users.txt" -j"$(nproc)"

mkdir -p -- "$ROOT_DIR/images"
image_tmp=$(mktemp "$ROOT_DIR/images/.sdcard.img.XXXXXXXX")
cp -- "$OUTPUT_DIR/images/sdcard.img" "$image_tmp"
mv -f -- "$image_tmp" "$ROOT_DIR/images/sdcard.img"
image_tmp=
printf 'Image ready: %s\n' "$ROOT_DIR/images/sdcard.img"

if (( $# == 0 )); then
    cleanup
    trap - EXIT
    "$ROOT_DIR/flash.sh"
fi
