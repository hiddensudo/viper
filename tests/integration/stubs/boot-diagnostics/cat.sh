#!/bin/sh

case "$*" in
    *wpa_supplicant.conf*)
        echo EXPOSED_SECRET
        exit 99
        ;;
    *)
        echo "file snapshot: $*"
        ;;
esac
