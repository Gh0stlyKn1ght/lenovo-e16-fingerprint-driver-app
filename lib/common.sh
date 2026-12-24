#!/usr/bin/env bash

PROJECT_NAME="goodix-550a-kali"
# These are consumed by scripts that source this library.
# shellcheck disable=SC2034
STATE_DIR="/var/lib/$PROJECT_NAME"
# shellcheck disable=SC2034
PIN_FILE="/etc/apt/preferences.d/$PROJECT_NAME"
TARGET_USB_ID="27c6:550a"
MANAGED_PACKAGES=(libfprint-2-2 libfprint-2-tod1 libfprint-2-tod1-goodix)

info() { printf '[INFO] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

require_root() {
  [ "$(id -u)" -eq 0 ] || die "Use the installed administrator helper."
}

invoking_user() {
  local caller_uid caller_user
  if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
    printf '%s' "$SUDO_USER"
    return 0
  fi

  caller_uid=${PKEXEC_UID:-}
  case "$caller_uid" in
    ''|*[!0-9]*) printf '%s' root; return 0 ;;
  esac
  caller_user=$(getent passwd "$caller_uid" | cut -d: -f1)
  printf '%s' "${caller_user:-root}"
}

load_manifest() {
  local root=$1
  local line key value
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    key=${line%%=*}
    value=${line#*=}
    [[ $key =~ ^(LENOVO|TOD|LIBFPRINT)_(VERSION|SIZE|URL|SHA256)$ ]] || die 'Invalid manifest key'
    value=${value#\"}
    value=${value%\"}
    case "$key" in
      *_SIZE) [[ $value =~ ^[1-9][0-9]{0,6}$ ]] || die 'Invalid byte limit' ;;
      *_VERSION) [[ $value =~ ^[a-zA-Z0-9.:+~-]+$ ]] || die 'Invalid version' ;;
      *_URL) [[ $value =~ ^https://(download\.lenovo\.com|archive\.ubuntu\.com)/ ]] || die 'Invalid URL' ;;
      *_SHA256) [[ $value =~ ^[0-9a-f]{64}$ ]] || die 'Invalid hash' ;;
    esac
    printf -v "$key" '%s' "$value"
  done < "$root/manifests/releases.conf"
}

bounded_download() (
  local url=$1 output=$2 size=$3
  # Independent file ceiling even when a response omits Content-Length.
  ulimit -c 0 || exit 1
  ulimit -f "$(((size + 1023) / 1024))" || exit 1
  curl -q --fail --location --proto '=https' --tlsv1.2 --retry 2 \
    --connect-timeout 10 --max-time 90 --retry-max-time 120 \
    --speed-limit 1024 --speed-time 20 --max-filesize "$size" \
    --output "$output" "$url"
)

download_verified() {
  local url=$1 output=$2 expected=$3 size=$4
  if ! bounded_download "$url" "$output.part" "$size" ||
     [ "$(stat -c %s "$output.part")" != "$size" ] ||
     ! sha256sum --check --status <<< "$expected  $output.part" ||
     ! mv -fT "$output.part" "$output"; then
    rm -f -- "$output.part"
    die "Download, length or checksum check failed for $url"
  fi
}

write_pin_file() {
  local core_ver=$1 tod_ver=$2 driver_version=$3 pin_dir pin_temp
  pin_dir=$(dirname -- "$PIN_FILE")
  [ ! -L "$PIN_FILE" ] || die "APT pin must not be a symbolic link: $PIN_FILE"
  install -d -m 0755 "$pin_dir"
  pin_temp=$(mktemp "$pin_dir/.${PROJECT_NAME}.XXXXXX")
  if ! cat > "$pin_temp" <<EOF
Package: libfprint-2-2
Pin: version $core_ver
Pin-Priority: 1001

Package: libfprint-2-tod1
Pin: version $tod_ver
Pin-Priority: 1001

Package: libfprint-2-tod1-goodix
Pin: version $driver_version
Pin-Priority: 1001
EOF
  then
    rm -f -- "$pin_temp"
    return 1
  fi
  if ! chmod 0644 "$pin_temp" || ! mv -fT -- "$pin_temp" "$PIN_FILE"; then
    rm -f -- "$pin_temp"
    return 1
  fi
}

hold_installed_managed_packages() {
  local package status
  for package in "${MANAGED_PACKAGES[@]}"; do
    status=$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null) || continue
    case "$status" in
      installed|unpacked|half-configured|half-installed|triggers-awaited|triggers-pending)
        apt-mark hold "$package" >/dev/null \
          || warn "Could not apply safety hold for $package." ;;
    esac
  done
}

fprint_device_available() {
  # Use the same strict device identity check as the desktop application.
  python3 -I "$1/lib/gui_backend.py" --check-device
}

installed_version() {
  local version
  version=$(dpkg-query -W -f='${Version}' "$1" 2>/dev/null || true)
  printf '%s' "${version:-absent}"
}

usb_device_present() {
  local device vendor product
  for device in /sys/bus/usb/devices/*; do
    [ -r "$device/idVendor" ] || continue
    [ -r "$device/idProduct" ] || continue
    vendor=$(tr '[:upper:]' '[:lower:]' < "$device/idVendor")
    product=$(tr '[:upper:]' '[:lower:]' < "$device/idProduct")
    [ "${vendor}:${product}" = "$TARGET_USB_ID" ] && return 0
  done
  return 1
}

is_supported_os() {
  [ -r /etc/os-release ] || return 1
  # shellcheck source=/dev/null
  . /etc/os-release
  case "${ID:-}" in
    kali) return 0 ;;
    *) return 1 ;;
  esac
}

has_kali_time64_gusb() {
  dpkg-query -W -f='${db:Status-Status}' libgusb2a 2>/dev/null | grep -qx installed
}

# A blocked D-Bus activation can outlast the greeter's PAM conversation.
# Check before creating the persistent guard, even for recovery operations.
require_password_login() {
  local dir=$1 file
  local -a files=("$dir/common-auth")
  for file in "$dir/lightdm" "$dir/login" "$dir/sudo"; do
    if [[ -e $file || -L $file ]]; then files+=("$file"); fi
  done
  if ! awk '
    { sub(/#.*/, "") }
    $1 ~ /^-?auth$/ {
      if (/(^|[[:space:]\/])pam_fprintd[.]so([[:space:]]|$)/) fingerprint=1
      if (FILENAME==ARGV[1] && /(^|[[:space:]\/])pam_unix[.]so([[:space:]]|$)/) password=1
    }
    END {if (fingerprint || !password) exit 1}
  ' "${files[@]}"; then
    die 'Cannot safely pause fprintd. Keep this session open. In sudo pam-auth-update, keep Unix authentication enabled and deselect Fingerprint authentication. Test password login on another console before retrying. Check custom PAM rules if this persists.'
  fi
}

# A persistent condition also blocks D-Bus reactivation after an interruption.
SERVICE_GUARD=/etc/systemd/system/fprintd.service.d/99-goodix-install.conf
pause_fprintd() {
  local temp state
  require_password_login /etc/pam.d
  install -d -m 0755 "${SERVICE_GUARD%/*}"
  temp=$(mktemp "${SERVICE_GUARD%/*}/.goodix.XXXXXX")
  printf '[Unit]\nConditionPathExists=!%s\n' "$SERVICE_GUARD" > "$temp"
  chmod 0644 "$temp"
  mv -fT "$temp" "$SERVICE_GUARD"
  systemctl daemon-reload
  if [ "$(systemctl show -p LoadState --value fprintd.service)" != not-found ]; then
    systemctl stop fprintd.service
    state=$(systemctl show -p ActiveState --value fprintd.service)
    [ "$state" = inactive ] || die 'Could not stop fprintd safely.'
  fi
}

resume_fprintd() {
  rm -f -- "$SERVICE_GUARD"
  systemctl daemon-reload
}

lock_transaction() {
  exec 9>/run/goodix-550a-kali.lock
  flock -n 9 || die 'Another fingerprint package operation is in progress.'
}

prepare_state() {
  python3 -I "$1/lib/driver_guard.py" state
}

# mktemp creates a private, exclusive inode in the validated destination.
publish_state() {
  local source=$1 destination=$2 temp
  temp=$(mktemp "${destination%/*}/.goodix.XXXXXX") || return 1
  if ! cat -- "$source" > "$temp" || ! mv -fT -- "$temp" "$destination"; then
    rm -f -- "$temp"
    return 1
  fi
}

# USB permissions cannot revoke a descriptor opened before lockdown.
# /run is cleared by reboot. Keep the persistent service guard until retry.
REBOOT_MARKER=/run/goodix-550a-reboot-required
require_fresh_boot() {
  if [ -e "$REBOOT_MARKER" ]; then
    die 'Legacy USB access was revoked. Reboot and rerun the installed installer before using fingerprints.'
  fi
}
