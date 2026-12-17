#!/bin/sh

case "$*" in
    'link'|'addr show wlan0'|'route')
        echo "ip snapshot: $*"
        ;;
    *)
        echo "ip $*" >> "$TEST_MUTATIONS"
        exit 99
        ;;
esac
