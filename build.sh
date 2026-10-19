#!/bin/bash

ROOT_DIR=$(pwd)
BUILDROOT_DIR="$ROOT_DIR/buildroot"
EXTERNAL_DIR="$ROOT_DIR/external/rpi-zero2w"
OUTPUT_DIR="$EXTERNAL_DIR/output/images"

GREEN='\033[0;32m'
RED='\033[0;31m'
RESET='\033[0m'

# Write down the wifi ssid and password to a file
read -r -p "Enter Wi-Fi SSID: " wifi_ssid
read -r -s -p "Enter Wi-Fi password: " wifi_password

while true; do
    echo "You entered:"
    echo "SSID: $wifi_ssid"
    echo "Password: $wifi_password"

    read -r -p "Are these correct? (y/n): " is_correct

    if [[ "$is_correct" == "y" || "$is_correct" == "Y" ]]; then
        break
    elif [[ "$is_correct" == "n" || "$is_correct" == "N" ]]; then
        read -r -p "Enter Wi-Fi SSID: " wifi_ssid
        read -r -s -p "Enter Wi-Fi password: " wifi_password
        echo
    else
        echo "Please enter y or n."
    fi
done

CONFIG="$ROOT_DIR/external/rpi-zero2w/board/hidden-rpi-zero2w/rootfs-overlay/etc/wpa_supplicant.conf"

sed -i \
    -e "s|ssid=.*|ssid=\"$wifi_ssid\"|g" \
    -e "s|psk=.*|psk=\"$wifi_password\"|g" \
    "$CONFIG"

echo "Wifi ssid and password written to $CONFIG"

# Load the buildroot environment
echo "Loading the buildroot environment..."

if make -C "$BUILDROOT_DIR" \
    BR2_EXTERNAL="$EXTERNAL_DIR" \
    O="$OUTPUT_DIR" \
    hidden_rpi_zero2w_defconfig
then
    printf '%b[ OK ]%b Buildroot configuration loaded\n' "$GREEN" "$RESET"
else
    printf '%b[ERROR]%b Failed to load Buildroot configuration\n' "$RED" "$RESET"
    exit 1
fi

echo "Building the image..."

if make -C "$BUILDROOT_DIR" \
    BR2_EXTERNAL="$EXTERNAL_DIR" \
    O="$OUTPUT_DIR" \
    -j"$(nproc)"
then
    printf '\n%b[ OK ]%b Build completed\n' "$GREEN" "$RESET"
    printf '       Images: %s\n\n' "$OUTPUT_DIR/images"
else
    printf '%b[ERROR]%b Image build failed\n' "$RED" "$RESET"
    exit 1
fi

# Restore placeholders and remove Wi-Fi credentials from the source config
sed -i \
    -e 's|ssid=.*|ssid="<WIFI_SSID>"|' \
    -e 's|psk=.*|psk="<WIFI_PASSWORD>"|' \
    "$CONFIG"

printf '%b[ OK ]%b Wi-Fi placeholders restored\n' "$GREEN" "$RESET"
printf '       Config: %s\n\n' "$CONFIG"

if [ ! -f "$OUTPUT_DIR/images/sdcard.img" ]; then
    printf '%b[ERROR]%b Image file not found: %s\n' "$RED" "$RESET" "$OUTPUT_DIR/images/sdcard.img"
    exit 1
fi

# Copy the generated image to the images directory
if [ ! -d "$ROOT_DIR/images" ]; then
    mkdir -p "$ROOT_DIR/images"
fi

cp "$OUTPUT_DIR/images/sdcard.img" "$ROOT_DIR/images/sdcard.img"

printf '%b[ OK ]%b Image copied to images directory\n' "$GREEN" "$RESET"