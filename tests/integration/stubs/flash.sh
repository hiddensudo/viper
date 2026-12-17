#!/bin/bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
image="${1:-$root/images/sdcard.img}"
test -s "$image"
printf 'Flash started: %s\n' "${image##*/}"
