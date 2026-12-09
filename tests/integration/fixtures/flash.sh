#!/bin/bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
test -s "$root/images/sdcard.img"
printf 'Flash started\n'
