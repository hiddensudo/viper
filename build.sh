#!/bin/bash
set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
usage() {
    printf '%s\n' \
        'Usage: ./build.sh [--debug] [--build-only | --flash-only]' \
        '  No arguments  Build the image, then flash it to an SD card.' \
        '  --build-only  Build the image without flashing.' \
        '  --flash-only  Flash the existing image without building.' \
        '  --debug       Use the debug image with tcpdump and GDB.' \
        '  -h            Show this help.'
}

mode=
debug=false
for argument; do
    case "$argument" in
        --debug) debug=true ;;
        --build-only|--flash-only)
            if [[ -n $mode ]]; then
                usage >&2
                exit 2
            fi
            mode=$argument
            ;;
        -h) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

BUILDROOT_DIR="$ROOT_DIR/buildroot"
EXTERNAL_DIR="$ROOT_DIR/external/rpi-zero2w"
BOARD_DIR="$EXTERNAL_DIR/board/hidden-rpi-zero2w"
BASE_OVERLAY="$BOARD_DIR/rootfs-overlay"
OUTPUT_DIR="$EXTERNAL_DIR/output/images"
IMAGE="$ROOT_DIR/images/sdcard.img"
if $debug; then
    OUTPUT_DIR="$EXTERNAL_DIR/output/debug"
    IMAGE="$ROOT_DIR/images/sdcard-debug.img"
fi
if [[ $mode == --flash-only ]]; then
    exec "$ROOT_DIR/flash.sh" "$IMAGE"
fi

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
    IFS= read -r -p 'Choose a login name [hidden]: ' login_user
    login_user=${login_user:-hidden}
    if [[ ! $login_user =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
        printf 'Use up to 32 lowercase letters, digits, underscores or hyphens. Start with a letter or underscore.\n' >&2
    elif grep -q "^$login_user:" "$BUILDROOT_DIR/system/skeleton/etc/passwd" "$BUILDROOT_DIR/system/skeleton/etc/group"; then
        printf 'That name is reserved by Buildroot. Choose another.\n' >&2
    else
        break
    fi
done

while :; do
    IFS= read -r -s -p "Choose a password for $login_user and root: " login_password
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
    python3 "$ROOT_DIR/tools/build/write_wifi_config.py" \
        "$BASE_OVERLAY/etc/wpa_supplicant.conf" "$wifi_overlay/etc/wpa_supplicant.conf"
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
make_args=(-C "$BUILDROOT_DIR" BR2_EXTERNAL="$EXTERNAL_DIR" O="$OUTPUT_DIR")
make "${make_args[@]}" hidden_rpi_zero2w_defconfig

if $debug; then
    "$BUILDROOT_DIR/utils/config" --file "$OUTPUT_DIR/.config" \
        --enable PACKAGE_TCPDUMP \
        --enable PACKAGE_GDB \
        --enable PACKAGE_GDB_DEBUGGER \
        --set-str TARGET_ROOTFS_EXT2_SIZE 160M
    make "${make_args[@]}" olddefconfig
fi

# Keep credentials in the private build directory and temporary user table.
printf '%s\n%s\n' "$login_hash" "$root_hash" | (
    umask 077
    python3 "$ROOT_DIR/tools/build/write_login_config.py" \
        "$login_user" "$BOARD_DIR/users.txt" "$wifi_dir/users.txt" "$OUTPUT_DIR/.config"
)
unset login_hash root_hash
make "${make_args[@]}" \
    BR2_ROOTFS_OVERLAY="$BASE_OVERLAY $wifi_overlay" \
    BR2_ROOTFS_USERS_TABLES="$wifi_dir/users.txt" -j"$(nproc)"

mkdir -p -- "$ROOT_DIR/images"
image_tmp=$(mktemp "${IMAGE%/*}/.${IMAGE##*/}.XXXXXXXX")
cp -- "$OUTPUT_DIR/images/sdcard.img" "$image_tmp"
mv -f -- "$image_tmp" "$IMAGE"
image_tmp=
printf 'Image ready: %s\n' "$IMAGE"

if [[ $mode != --build-only ]]; then
    cleanup
    trap - EXIT
    "$ROOT_DIR/flash.sh" "$IMAGE"
fi
