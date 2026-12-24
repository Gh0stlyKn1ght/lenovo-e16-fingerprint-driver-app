#!/bin/bash -p
set -euo pipefail
if (( EUID == 0 )); then
  export PATH=/usr/sbin:/usr/bin:/sbin:/bin
  if [[ ${BASH_SOURCE[0]} != /usr/libexec/goodix-550a/repair-power.sh ]]; then
    echo 'Administrator actions require the installed Debian package.' >&2
    exit 1
  fi
fi

(( EUID == 0 )) || { echo 'Use the installed helper as administrator.' >&2; exit 1; }
# Mark any already-exposed device before tightening access. A permissions
# change alone cannot invalidate previously opened USB file descriptors.
reader_node() {
  [ -r "$device/idVendor" ] || return 1
  [ -r "$device/idProduct" ] || return 1
  vendor=$(< "$device/idVendor")
  product=$(< "$device/idProduct")
  [ "$vendor:$product" = 27c6:550a ] || return 1
  printf -v node '/dev/bus/usb/%03d/%03d' "$(< "$device/busnum")" "$(< "$device/devnum")"
}
for device in /sys/bus/usb/devices/*; do
  reader_node || continue
  if [[ $(stat -c '%u:%g:%a' "$node") != 0:0:600 ]]; then
    touch /run/goodix-550a-reboot-required
  fi
done
RULE_FILE=/etc/udev/rules.d/99-goodix-550a-kali.rules
install -d -m 0755 /etc/udev/rules.d
temp=$(mktemp /etc/udev/rules.d/.goodix.XXXXXX)
trap 'rm -f -- "$temp"' EXIT
cat > "$temp" <<'RULES'
ACTION=="add|change", SUBSYSTEM=="usb", ATTR{idVendor}=="27c6", ATTR{idProduct}=="550a", TEST=="power/control", ATTR{power/control}="on", ENV{ID_AUTOSUSPEND}="0"
ACTION=="add|change", SUBSYSTEM=="usb", ATTR{idVendor}=="27c6", ATTR{idProduct}=="550a", OWNER:="root", GROUP:="root", MODE:="0600", TAG-="uaccess"
RULES
chmod 0644 "$temp"
mv -fT "$temp" "$RULE_FILE"
udevadm control --reload-rules
udevadm trigger --settle --action=change --subsystem-match=usb --attr-match=idVendor=27c6 --attr-match=idProduct=550a

found=0
for device in /sys/bus/usb/devices/*; do
  reader_node || continue
  found=1
  if [[ ! -c "$node" || -L "$node" ]] ||
     ! setfacl -b "$node" ||
     [[ $(stat -c '%u:%g:%a' "$node") != 0:0:600 ]]; then
    echo 'Cannot confirm root-only sensor access. Deauthorizing reader.' >&2
    printf 0 > "$device/authorized"
    exit 1
  fi
  printf on > "$device/power/control"
done
[ "$found" = 1 ] || { echo 'No matching reader.' >&2; exit 1; }
echo 'Root-only access verified. Autosuspend disabled.'
if [ -e /run/goodix-550a-reboot-required ]; then
  echo 'Reboot required to revoke old USB access. Then rerun the installed installer.' >&2
fi
