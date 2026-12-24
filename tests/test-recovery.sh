#!/usr/bin/env bash
set -euo pipefail

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
test_root=$(mktemp -d /tmp/goodix-550a-recovery-test.XXXXXX)
trap 'rm -rf -- "$test_root"' EXIT

# shellcheck source=lib/common.sh
. "$ROOT/lib/common.sh"
# shellcheck disable=SC2034
PIN_FILE="$test_root/preferences/goodix-550a-kali"
# shellcheck disable=SC2034
STATE_DIR="$test_root/state"


write_pin_file '1:core-test' '1:tod-test' 'driver-test'
test "$(stat -c '%a' "$PIN_FILE")" = 644
grep -q '^Package: libfprint-2-2$' "$PIN_FILE"
grep -q '^Pin: version 1:core-test$' "$PIN_FILE"
grep -q '^Pin: version 1:tod-test$' "$PIN_FILE"
grep -q '^Pin: version driver-test$' "$PIN_FILE"
test "$(grep -c '^Pin-Priority: 1001$' "$PIN_FILE")" -eq 3

hold_log="$test_root/holds.log"
dpkg-query() {
  case "${*: -1}" in
    libfprint-2-2) printf '%s\n' installed ;;
    libfprint-2-tod1) printf '%s\n' half-configured ;;
    libfprint-2-tod1-goodix) printf '%s\n' unpacked ;;
    *) return 1 ;;
  esac
}
apt-mark() {
  printf '%s\n' "$*" >> "$hold_log"
}
hold_installed_managed_packages
test "$(wc -l < "$hold_log")" -eq 3
grep -qx 'hold libfprint-2-2' "$hold_log"
grep -qx 'hold libfprint-2-tod1' "$hold_log"
grep -qx 'hold libfprint-2-tod1-goodix' "$hold_log"

pin_line=$(grep -n 'write_pin_file.*LIBFPRINT_VERSION' "$ROOT/install.sh" | cut -d: -f1)
apt_line=$(grep -n '^apt-get install -y' "$ROOT/install.sh" | cut -d: -f1)
test "$pin_line" -lt "$apt_line" || {
  printf 'The safety pin must be persisted before APT changes packages.\n' >&2
  exit 1
}
grep -q "trap 'installation_failed 130' INT" "$ROOT/install.sh"
grep -q "trap 'installation_failed 143' TERM HUP" "$ROOT/install.sh"

# A failed write must leave an existing pin intact, even under an if condition.
(
  cat() { printf 'truncated'; return 1; }
  if write_pin_file broken broken broken; then exit 1; fi
  grep -qx 'Pin: version 1:core-test' "$PIN_FILE"
)

# shellcheck source=uninstall.sh
. "$ROOT/uninstall.sh"
# shellcheck disable=SC2034
PIN_FILE="$test_root/preferences/goodix-550a-kali"
# shellcheck disable=SC2034
STATE_DIR="$test_root/state"

check_restore_plan <<< 'Remv libfprint-2-tod1:amd64 [test]'
for unexpected in fprintd libpam-fprintd lenovo-e16-fingerprint-driver-app; do
  if check_restore_plan <<< "Remv $unexpected [test]"; then exit 1; fi
done

# Run with errexit enabled even for negative tests. An if around main
# would silently disable errexit inside every command under test.
run_case() (
  set -e
  local scenario=$1 log="$test_root/$1.log"
  shift
  require_root() { :; }
  lock_transaction() { :; }
  prepare_state() { :; }
  pause_fprintd() { :; }
  resume_fprintd() { :; }
  require_command() { :; }
  is_supported_os() { return 0; }
  apt-mark() { printf 'mark %s\n' "$*" >> "$log"; }
  apt-get() {
    printf 'apt %s\n' "$*" >> "$log"
    if [ "$1" = -s ]; then
      if [ "$scenario" = unsafe ]; then echo 'Remv fprintd'; fi
      if [ "$scenario" = changed ] && grep -q '^mark unhold ' "$log"; then
        echo 'Remv lenovo-e16-fingerprint-driver-app'
      fi
      echo 'Remv libfprint-2-tod1'
    elif [ "$scenario" = interrupted ]; then
      return 100
    fi
  }
  rm() { printf 'rm %s\n' "$*" >> "$log"; }
  udevadm() { :; }
  systemctl() { :; }
  main "$@"
)

run_case default
run_case legacy --keep-fingerprints
run_case preview --dry-run
for mode in default legacy; do
  grep -q '^apt -y install libfprint-2-2/kali-rolling .*libfprint-2-tod1-goodix- libfprint-2-tod1-$' "$test_root/$mode.log"
  grep -q "^rm -f $PIN_FILE$" "$test_root/$mode.log"
done
test "$(wc -l < "$test_root/preview.log")" -eq 1
set +e
run_case unsafe
unsafe_status=$?
run_case changed
changed_status=$?
run_case interrupted
interrupted_status=$?
set -e
test "$unsafe_status" -ne 0
test "$(wc -l < "$test_root/unsafe.log")" -eq 1
test "$changed_status" -ne 0
if grep -q '^apt -y ' "$test_root/changed.log"; then exit 1; fi
test "$interrupted_status" -eq 100
test "$(grep -c '^mark hold ' "$test_root/interrupted.log")" -eq 3
if grep -q '^rm ' "$test_root/interrupted.log"; then exit 1; fi

# Download failures must never publish partial files or overwrite a good copy.
download="$test_root/download"
printf original > "$download"
for failure in oversized truncated wrong_hash; do
  (
    bounded_download() {
      case "$failure" in
        oversized) printf excess > "$2"; return 63 ;;
        truncated) printf x > "$2" ;;
        wrong_hash) printf bad > "$2" ;;
      esac
    }
    download_verified fixture "$download" "$(printf abc | sha256sum | cut -d' ' -f1)" 3
  ) && exit 1
  test ! -e "$download.part"
  test "$(< "$download")" = original
done


# Publishing replaces the leaf without modifying its old target.
echo unchanged > "$test_root/canary"
ln -s "$test_root/canary" "$test_root/state-file"
echo replacement > "$test_root/bytes"
publish_state "$test_root/bytes" "$test_root/state-file"
test "$(< "$test_root/canary")" = unchanged
test ! -L "$test_root/state-file"
cmp "$test_root/bytes" "$test_root/state-file"

REBOOT_MARKER="$test_root/reboot-required"
touch "$REBOOT_MARKER"
if (require_fresh_boot); then exit 1; fi
rm "$REBOOT_MARKER"
require_fresh_boot

# A password path must exist before install or rollback blocks D-Bus activation.
pam="$test_root/pam"
mkdir "$pam"
if (require_password_login "$pam"); then exit 1; fi
printf 'auth required pam_deny.so\n' > "$pam/common-auth"
if (require_password_login "$pam"); then exit 1; fi
printf 'auth [success=1 default=ignore] pam_unix.so\n# auth sufficient pam_fprintd.so\n' > "$pam/common-auth"
require_password_login "$pam"
for service in lightdm login sudo common-auth; do
  printf '%s\n' '-auth [success=2 default=ignore] /lib/security/pam_fprintd.so timeout=10' >> "$pam/$service"
  if (require_password_login "$pam"); then exit 1; fi
  rm "$pam/$service"
done
