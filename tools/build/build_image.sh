#!/bin/bash
# Internal entry point: build.sh runs this inside the build container.
set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
BUILDROOT_DIR="$ROOT_DIR/buildroot"
EXTERNAL_DIR="$ROOT_DIR/external/rpi-zero2w"
BOARD_DIR="$EXTERNAL_DIR/board/hidden-rpi-zero2w"
BASE_OVERLAY="$BOARD_DIR/rootfs-overlay"

debug=false
clean=false
OUTPUT_DIR=
IMAGE=
wifi_ssid=
wifi_password=
login_user=
login_hash=
root_hash=
credentials_dir=
wifi_overlay=
image_tmp=
make_args=()

parse_arguments() {
    local argument

    for argument; do
        case "$argument" in
            --debug) debug=true ;;
            --clean) clean=true ;;
            *) printf 'Unknown container build option: %s\n' "$argument" >&2; exit 2 ;;
        esac
    done
}

configure_paths() {
    OUTPUT_DIR="$EXTERNAL_DIR/output/images"
    IMAGE="$ROOT_DIR/images/sdcard.img"
    if $debug; then
        OUTPUT_DIR="$EXTERNAL_DIR/output/debug"
        IMAGE="$ROOT_DIR/images/sdcard-debug.img"
    fi
}

prompt_wifi_credentials() {
    local index choice
    local -a ssids=() signals=()

    if [[ -n ${VIPER_WIFI_SSIDS:-} ]]; then
        mapfile -t ssids <<< "$VIPER_WIFI_SSIDS"
        mapfile -t signals <<< "$VIPER_WIFI_SIGNALS"
    fi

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
}

prompt_login_credentials() {
    local login_password login_confirmation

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
}

cleanup() {
    rm -f -- "$wifi_overlay/etc/wpa_supplicant.conf" "$credentials_dir/users.txt"
    rmdir -- "$wifi_overlay/etc" "$wifi_overlay" "$credentials_dir" 2>/dev/null || true
    if [[ -n $image_tmp ]]; then
        rm -f -- "$image_tmp"
    fi
}

prepare_workspace() {
    credentials_dir=$(mktemp -d)
    wifi_overlay="$credentials_dir/overlay"
    trap cleanup EXIT
    mkdir -p -- "$wifi_overlay/etc"
}

write_wifi_config() {
    # Send the credential over stdin rather than passing it on a command line.
    printf '%s\0%s\0' "$wifi_ssid" "$wifi_password" | (
        umask 077
        python3 "$ROOT_DIR/tools/build/write_wifi_config.py" \
            "$BASE_OVERLAY/etc/wpa_supplicant.conf" "$wifi_overlay/etc/wpa_supplicant.conf"
    )
    unset wifi_password
}

prepare_build_config() {
    # Build output includes the board-specific Wi-Fi credential.
    mkdir -p -- "$OUTPUT_DIR"
    chmod 700 -- "$OUTPUT_DIR"
    exec 9>"$OUTPUT_DIR/.build.lock"
    if ! flock -n 9; then
        printf 'Cannot lock the build output directory: %s\n' "$OUTPUT_DIR" >&2
        exit 1
    fi
    make_args=(-C "$BUILDROOT_DIR" BR2_EXTERNAL="$EXTERNAL_DIR" O="$OUTPUT_DIR"
        BR2_DL_DIR="${BR2_DL_DIR:-/buildroot-downloads}")
    make "${make_args[@]}" hidden_rpi_zero2w_defconfig
    if $clean; then
        make "${make_args[@]}" clean
    fi

    if $debug; then
        "$BUILDROOT_DIR/utils/config" --file "$OUTPUT_DIR/.config" \
            --enable PACKAGE_TCPDUMP \
            --enable PACKAGE_GDB \
            --enable PACKAGE_GDB_DEBUGGER \
            --set-str TARGET_ROOTFS_EXT2_SIZE 160M
        make "${make_args[@]}" olddefconfig
    fi
}

write_login_config() {
    # Keep credentials in the private build directory and temporary user table.
    printf '%s\n%s\n' "$login_hash" "$root_hash" | (
        umask 077
        python3 "$ROOT_DIR/tools/build/write_login_config.py" \
            "$login_user" "$BOARD_DIR/users.txt" "$credentials_dir/users.txt" "$OUTPUT_DIR/.config"
    )
    unset login_hash root_hash
}

build_image() {
    make "${make_args[@]}" \
        BR2_ROOTFS_OVERLAY="$BASE_OVERLAY $wifi_overlay" \
        BR2_ROOTFS_USERS_TABLES="$credentials_dir/users.txt" -j"$(nproc)"
}

publish_image() {
    mkdir -p -- "$ROOT_DIR/images"
    image_tmp=$(mktemp "${IMAGE%/*}/.${IMAGE##*/}.XXXXXXXX")
    cp -- "$OUTPUT_DIR/images/sdcard.img" "$image_tmp"
    mv -f -- "$image_tmp" "$IMAGE"
    image_tmp=
    printf 'Image ready: %s\n' "$IMAGE"
}

main() {
    parse_arguments "$@"
    configure_paths
    prompt_wifi_credentials
    prompt_login_credentials
    prepare_workspace
    write_wifi_config
    prepare_build_config
    write_login_config
    build_image
    publish_image
}

main "$@"
