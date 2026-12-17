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

## Automatic startup and UART diagnostics

`/etc/init.d/rcS` runs `S11modules` before `S40network`. The former loads the
configured modules through `modprobe`; the latter calls BusyBox `/sbin/ifup -a`.
The `auto wlan0` DHCP stanza in `/etc/network/interfaces` owns startup of both
`wpa_supplicant` and the single background `udhcpc` client.

Loading the SDIO firmware is asynchronous, so return from `modprobe` does not
mean `wlan0` already exists. BusyBox executes explicit `pre-up` commands before
running `/etc/network/if-pre-up.d/`. Consequently the stanza explicitly invokes
the existing Buildroot `wait_iface` hook before bringing the link up and
starting `wpa_supplicant`. `wait-delay 15` becomes `IF_WAIT_DELAY=15`; the hook
polls for `/sys/class/net/wlan0` once per second and fails after the bounded
wait. This is polling, not a driver event subscription. If it fails, startup
reports the timeout and does not start the supplicant or DHCP client for wlan0.
The normal hook traversal checks again once the explicit pre-up steps finish.

`S99wifi-debug start` now prints a read-only network snapshot to its inherited
console (UART during normal boot) and to `/root/wifi-debug.log`. There is no
20-second sleep, module loading, service restart, or network reconfiguration.
`stop` does nothing, so shutdown cannot accidentally load modules again.
The snapshot contains kernel/driver messages, module configuration, process
state, WPA status, addresses, routes, RX/TX counters, and resolver configuration.
It does not print `/etc/wpa_supplicant.conf` or Wi-Fi keys. Association or DHCP
may still be in progress at snapshot time; this is diagnostic output, not a
network-readiness gate. The only added bounded startup wait is for the interface
to appear, not for Internet or DNS availability.

Hardware follow-up: on the rebuilt image, capture UART from `Starting modules`
through `Starting network` and the snapshot. Verify automatic association,
DHCP address/default route, a single background client, and gateway/public-IP
reachability without manual commands. The flashed image with the FWSUP option
already obtained a lease and reached 8.8.8.8 after manual startup; automatic
cold-boot startup with the interface-wait change still needs board validation.
DNS configuration is logged but resolver behavior is not changed here.
