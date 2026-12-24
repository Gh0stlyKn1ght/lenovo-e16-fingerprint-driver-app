#!/usr/bin/env bash
set -euo pipefail
umask 077

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib/common.sh
. "$ROOT/lib/common.sh"
load_manifest "$ROOT"
target_user=$(invoking_user)

ASSUME_YES=0
DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    --yes) ASSUME_YES=1 ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help)
      printf 'Usage: sudo %s [--dry-run] [--yes]\n' "$0"
      exit 0 ;;
    *) die "Unknown argument: $arg" ;;
  esac
done

if [ "$DRY_RUN" -ne 1 ]; then
  require_root
fi
for command in apt-get apt-mark curl dpkg dpkg-deb gdbus python3 sha256sum unzip readelf; do require_command "$command"; done
[ "$(dpkg --print-architecture)" = amd64 ] || die 'The Lenovo driver is amd64-only.'
is_supported_os || die 'Only Kali Linux is supported by this installer.'
usb_device_present || die "Fingerprint reader $TARGET_USB_ID was not detected."
has_kali_time64_gusb || die 'Kali time64 package libgusb2a must be installed.'

info "Detected $TARGET_USB_ID. Existing libfprint: $(installed_version libfprint-2-2)"
info 'This installs a proprietary Goodix module into the authentication stack.'
if [ "$ASSUME_YES" -ne 1 ]; then
  printf 'Type the USB ID (%s) to continue: ' "$TARGET_USB_ID"
  read -r confirmation
  [ "$confirmation" = "$TARGET_USB_ID" ] || die 'Confirmation did not match; no changes made.'
fi

workdir=$(mktemp -d /tmp/goodix-550a-install.XXXXXX)
cleanup() { rm -rf -- "$workdir"; }
trap cleanup EXIT
mkdir -p "$workdir/downloads" "$workdir/repack"

info 'Downloading verified upstream artifacts.'
download_verified "$LENOVO_URL" "$workdir/downloads/lenovo.zip" "$LENOVO_SHA256"
download_verified "$TOD_URL" "$workdir/downloads/tod.deb" "$TOD_SHA256"
download_verified "$LIBFPRINT_URL" "$workdir/downloads/libfprint.deb" "$LIBFPRINT_SHA256"
unzip -q "$workdir/downloads/lenovo.zip" -d "$workdir/lenovo"

# Lenovo wraps the Debian package in a second ZIP archive.
nested_zip=$(find "$workdir/lenovo" -type f -name '*.zip' -print -quit)
if [ -n "$nested_zip" ]; then
  unzip -q "$nested_zip" -d "$workdir/lenovo/package"
fi

driver_deb=$(find "$workdir/lenovo" -type f -name '*.deb' -print -quit)
[ -n "$driver_deb" ] || die 'Lenovo archive did not contain a Debian package.'
[ "$(dpkg-deb -f "$driver_deb" Package)" = libfprint-2-tod1-goodix ] || die 'Unexpected Lenovo package name.'
[ "$(dpkg-deb -f "$driver_deb" Version)" = "$LENOVO_VERSION" ] || die 'Unexpected Lenovo driver version.'

# The Lenovo archive has historically carried desktop-user ownership and
# group-writable modes.  Never install a root-loaded module with those modes.
dpkg-deb -R "$driver_deb" "$workdir/repack/driver"
find "$workdir/repack/driver" \( -type f -o -type d \) -exec chmod go-w {} +
dpkg-deb --build --root-owner-group "$workdir/repack/driver" "$workdir/driver-kali.deb" >/dev/null
driver_deb="$workdir/driver-kali.deb"

# Kali renamed libgusb2 to libgusb2a during the 64-bit time_t transition. Both
# expose libgusb.so.2; rewrite only the dependency metadata after confirming ABI.
dpkg-deb -R "$workdir/downloads/tod.deb" "$workdir/repack/tod"
sed -i 's/\blibgusb2\b/libgusb2a/g' "$workdir/repack/tod/DEBIAN/control"
find "$workdir/repack/tod" \( -type f -o -type d \) -exec chmod go-w {} +
dpkg-deb --build --root-owner-group "$workdir/repack/tod" "$workdir/tod-kali.deb" >/dev/null

dpkg-deb -R "$workdir/downloads/libfprint.deb" "$workdir/repack/libfprint"
sed -i 's/\blibgusb2\b/libgusb2a/g' "$workdir/repack/libfprint/DEBIAN/control"
find "$workdir/repack/libfprint" \( -type f -o -type d \) -exec chmod go-w {} +
dpkg-deb --build --root-owner-group "$workdir/repack/libfprint" "$workdir/libfprint-kali.deb" >/dev/null

readelf -d "$workdir/repack/tod/usr/lib/x86_64-linux-gnu/libfprint-2-tod.so.1" | grep -F 'libgusb.so.2' >/dev/null \
  || die 'Unexpected TOD library ABI; refusing metadata rewrite.'
grep -Fq 'libgusb.so.2' < <(ldconfig -p) || die 'libgusb runtime ABI is unavailable.'

info 'Simulating package transaction.'
export LC_ALL=C
apt-get -s --no-remove install --reinstall --allow-downgrades "$workdir/tod-kali.deb" "$workdir/libfprint-kali.deb" "$driver_deb" fprintd libpam-fprintd > "$workdir/apt-simulation.log"
if grep -Eq '^(Remv|Conf) (login|libpam0g|systemd|sudo)\b' "$workdir/apt-simulation.log"; then
  cat "$workdir/apt-simulation.log"
  die 'APT simulation would alter a critical authentication package.'
fi

if [ "$DRY_RUN" -eq 1 ]; then
  cat "$workdir/apt-simulation.log"
  info 'Dry run passed. No packages or configuration were changed.'
  exit 0
fi

for state_path in "$STATE_DIR" "$STATE_DIR/packages"; do
  if { [ -e "$state_path" ] || [ -L "$state_path" ]; } \
    && { [ ! -d "$state_path" ] || [ -L "$state_path" ]; }; then
    die "Installer state path must be a real directory: $state_path"
  fi
done
install -d -o root -g root -m 0700 "$STATE_DIR" "$STATE_DIR/packages"
chmod 0700 "$STATE_DIR"
dpkg-query -W -f='${binary:Package}\t${Version}\n' > "$STATE_DIR/packages-before.tsv"
cp "$workdir/tod-kali.deb" "$workdir/libfprint-kali.deb" "$driver_deb" "$STATE_DIR/packages/"
# PIN_FILE is project-specific and managed exclusively by this installer.
# Remove backups created by older releases so uninstall cannot restore a stale pin.
rm -f "$STATE_DIR/preferences.backup"
if [ ! -f "$STATE_DIR/holds-before.txt" ]; then
  prior_holds=$(apt-mark showhold)
  awk '/^(libfprint-2-2|libfprint-2-tod1|libfprint-2-tod1-goodix)$/' <<< "$prior_holds" > "$STATE_DIR/holds.tmp"
  mv -fT "$STATE_DIR/holds.tmp" "$STATE_DIR/holds-before.txt"
fi

installation_failed() {
  local status=$1
  trap - EXIT INT TERM HUP
  warn 'Installation did not complete; preserving the exact APT pin and safety holds.'
  hold_installed_managed_packages
  warn "Run $ROOT/uninstall.sh to restore the distribution packages."
  cleanup
  exit "$status"
}

# Persist the desired pin before APT changes the authentication stack. This
# protects a partially installed version even after SIGKILL or power loss.
write_pin_file "$LIBFPRINT_VERSION" "$TOD_VERSION" "$LENOVO_VERSION"
trap 'installation_failed $?' EXIT
trap 'installation_failed 130' INT
trap 'installation_failed 143' TERM HUP
apt-get install -y --no-remove --reinstall --allow-downgrades --allow-change-held-packages \
  "$workdir/tod-kali.deb" "$workdir/libfprint-kali.deb" "$driver_deb" \
  fprintd libpam-fprintd

# dpkg does not always replace ownership on pre-existing shared directories.
# Secure every path from which root-run fprintd loads the proprietary module.
driver_root=/usr/lib/x86_64-linux-gnu/libfprint-2
driver_dir="$driver_root/tod-1"
driver_file="$driver_dir/libfprint-tod-goodix-550a-${LENOVO_VERSION}.so"
driver_rule=/lib/udev/rules.d/60-libfprint-2-tod1-goodix.rules
for path in "$driver_root" "$driver_dir" "$driver_file" "$driver_rule"; do
  [ -e "$path" ] || die "Installed driver path is missing: $path"
  [ ! -L "$path" ] || die "Installed driver path must not be a symbolic link: $path"
  chown root:root "$path"
  chmod go-w "$path"
done

apt-mark hold libfprint-2-2 libfprint-2-tod1 libfprint-2-tod1-goodix >/dev/null

udevadm control --reload-rules
udevadm trigger --subsystem-match=usb --attr-match=idVendor=27c6 --attr-match=idProduct=550a || true
"$ROOT/repair-power.sh"
systemctl restart fprintd.service

if ! fprint_device_available "$ROOT" > "$STATE_DIR/device-test.log" 2>&1; then
  die 'Driver installed, but fprintd did not expose a single Goodix 550A. Disconnect other readers and retry.'
fi
chmod 0600 "$STATE_DIR"/*.log "$STATE_DIR"/*.tsv 2>/dev/null || true
trap - EXIT INT TERM HUP
trap cleanup EXIT

info 'Goodix 550A detected. Check your fingerprint login settings before use.'
info "Enroll with: fprintd-enroll -f right-index-finger $target_user"
info 'After successful enrollment and verification, enable PAM explicitly with pam-auth-update.'
