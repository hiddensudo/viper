# Raspberry Pi Zero 2 W Wi-Fi configuration

The shared rootfs overlay installs `/etc/modprobe.d/brcmfmac.conf` for both
normal and debug images. Its `feature_disable=0x2000` option disables only
`BRCMF_FEAT_FWSUP` (bit 13 in the pinned kernel), keeping the WPA handshake in
host-side `wpa_supplicant` rather than offloading it to firmware. The existing
`S11modules` startup script loads `brcmfmac` through `modprobe`, which reads this
configuration. Module autoloads through `modprobe` use it as well.

## Observed failure and validation

On a Zero 2 W Rev 1.0 with kernel 6.12.61-v8 and BCM43430/2 firmware 9.88.4.77,
WPA2 association completed on two different access points, but no DHCP offers
were visible on the board. Requesting broadcast DHCP replies did not help.
A static IPv4 address also failed to resolve the router's MAC through ARP;
`wlan0` data RX counters remained zero.

After reloading `brcmfmac` with `feature_disable=0x2000`, the same board obtained
a DHCP lease from the original router, installed the address, default route
and DNS, and received all four gateway ping replies. This supports a firmware
handshake offload compatibility problem. A reload without the option has not
been tested as a control, so the exact firmware failure is not yet proven.
Related upstream report: https://github.com/RPi-Distro/firmware-nonfree/issues/23.

The configuration takes effect when the module is loaded, not when the file is
edited. Rebuild and flash the image, then verify a cold boot without manual
network commands: `wpa_cli -i wlan0 status` reports `COMPLETED`, `ip addr show
wlan0` has a DHCP IPv4 address, `ip route` has the expected default route, one
background `udhcpc` serves `wlan0`, and the gateway answers ping. This cold-boot
check remains pending. The diagnostic client's `-q` option exits after obtaining
a lease; normal startup must retain its background client for renewal.

The parameter is deliberately not read back through sysfs: the pinned kernel
declares it with permission mode 0, so `/sys/module/brcmfmac/parameters/
feature_disable` is absent. The `brcmfmac_wcc` module holds a reference to
`brcmfmac`; unload the former first if manually reloading the driver.
