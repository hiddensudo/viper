#!/bin/bash
# Build images in Docker, then optionally flash them on the host.
set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
mode=
debug=false
clean=false
IMAGE=
download_dir=
container_name=
docker_pid=
ssids=()
signals=()

usage() {
    printf '%s\n' \
        'Usage: ./build.sh [--debug] [--clean] [--build-only | --flash-only]' \
        '  No arguments  Build the image, then flash it to an SD card.' \
        '  --build-only  Build the image without flashing.' \
        '  --flash-only  Flash the existing image without building.' \
        '  --debug       Use the debug image with tcpdump and GDB.' \
        '  --clean       Rebuild from scratch, keeping downloaded sources.' \
        '  Builds run in Docker; SD card flashing runs on the host.' \
        '  -h            Show this help.'
}

parse_arguments() {
    local argument

    for argument; do
        case "$argument" in
            --debug) debug=true ;;
            --clean) clean=true ;;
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
}

configure_paths() {
    IMAGE="$ROOT_DIR/images/sdcard.img"
    if $debug; then
        IMAGE="$ROOT_DIR/images/sdcard-debug.img"
    fi
}

check_requirements() {
    if ! command -v docker >/dev/null; then
        printf 'Docker is required. Install Docker Engine and allow this user to use it.\n' >&2
        exit 1
    fi
    if [[ ! -f "$ROOT_DIR/buildroot/utils/config" ]]; then
        printf 'Initialize Buildroot first: git submodule update --init --recursive\n' >&2
        exit 1
    fi
}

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

prepare_wifi_scan() {
    ssids=()
    signals=()
    if [[ ${VIPER_SKIP_WIFI_SCAN:-0} != 1 ]]; then
        scan_wifi
    fi
    # Only scan results cross the environment; passwords are entered over stdin.
    VIPER_WIFI_SSIDS=$(printf '%s\n' "${ssids[@]}")
    VIPER_WIFI_SIGNALS=$(printf '%s\n' "${signals[@]}")
    export VIPER_WIFI_SSIDS VIPER_WIFI_SIGNALS
}

prepare_download_cache() {
    # Keep old overrides and downloaded sources usable without manual migration.
    local cache_root=${XDG_CACHE_HOME:-$HOME/.cache}
    download_dir=${VIPER_DOWNLOAD_DIR:-${ZERO2W_DOWNLOAD_DIR:-$cache_root/viper/dl}}
    local legacy_download_dir="$cache_root/zero2w-buildroot/dl"
    if [[ -z ${VIPER_DOWNLOAD_DIR:-} && -z ${ZERO2W_DOWNLOAD_DIR:-} &&
          ! -e $download_dir && -d $legacy_download_dir ]]; then
        mkdir -p -- "${download_dir%/*}"
        ln -sT -- "$legacy_download_dir" "$download_dir" || [[ -d $download_dir ]]
    fi
    mkdir -p -- "$download_dir"
    download_dir=$(cd -- "$download_dir" && pwd)
}

cleanup() {
    docker rm --force "$container_name" >/dev/null 2>&1 || true
    if [[ -n $docker_pid ]]; then
        kill "$docker_pid" 2>/dev/null || true
        wait "$docker_pid" 2>/dev/null || true
    fi
}

prepare_container_lifecycle() {
    container_name="viper-build-$(id -u)-$$-$RANDOM"
    docker_pid=
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

build_container_image() {
    # Docker caches these dependency layers. No sources or credentials enter the image.
    docker build --tag viper-builder --file "$ROOT_DIR/Dockerfile" "$ROOT_DIR" </dev/null &
    docker_pid=$!
    wait "$docker_pid"
    docker_pid=
}

run_build_container() {
    local -a args=() docker_args=()
    if $debug; then
        args+=(--debug)
    fi
    if $clean; then
        args+=(--clean)
    fi
    docker_args=(run --rm --init --interactive
        --name "$container_name"
        --label "viper.ci-job=${VIPER_BUILD_LABEL:-local}"
        --user "$(id -u):$(id -g)"
        --cap-drop ALL --security-opt no-new-privileges
        --mount "type=bind,src=$ROOT_DIR,dst=$ROOT_DIR"
        --mount "type=bind,src=$download_dir,dst=/buildroot-downloads"
        --workdir "$ROOT_DIR"
        --env HOME=/tmp --env LC_ALL=C
        --env VIPER_WIFI_SSIDS --env VIPER_WIFI_SIGNALS)
    if [[ -t 0 && -t 1 ]]; then
        docker_args+=(--tty)
    fi

    docker "${docker_args[@]}" viper-builder \
        bash tools/build/build_image.sh "${args[@]}" <&0 &
    docker_pid=$!
    wait "$docker_pid"
    docker_pid=
}

flash_image() {
    exec "$ROOT_DIR/flash.sh" "$IMAGE"
}

main() {
    parse_arguments "$@"
    configure_paths
    if [[ $mode == --flash-only ]]; then
        flash_image
        return
    fi

    check_requirements
    prepare_wifi_scan
    prepare_download_cache
    prepare_container_lifecycle
    build_container_image
    run_build_container
    cleanup
    trap - EXIT INT TERM

    if [[ $mode != --build-only ]]; then
        flash_image
    fi
}

main "$@"
