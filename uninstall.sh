#!/bin/bash -p
set -euo pipefail
if (( EUID == 0 )); then
  export PATH=/usr/sbin:/usr/bin:/sbin:/bin
  if [[ ${BASH_SOURCE[0]} != /usr/libexec/goodix-550a/uninstall.sh ]]; then
    echo 'Administrator actions require the installed Debian package.' >&2
    exit 1
  fi
fi
umask 077

ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/common.sh
. "$ROOT/lib/common.sh"

restore_previous_holds() {
  local package
  [ -f "$STATE_DIR/holds-before.txt" ] || return 0
  while IFS= read -r package; do
    case "$package" in
      libfprint-2-2|libfprint-2-tod1|libfprint-2-tod1-goodix) ;;
      *) continue ;;
    esac
    if [ "$(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null)" = installed ]; then
      apt-mark hold "$package" >/dev/null
    fi
  done < "$STATE_DIR/holds-before.txt"
}

rollback_on_error() {
  local status=$1
  trap - EXIT INT TERM HUP
  warn 'Restoration interrupted. Retaining the pin and protecting remaining packages.'
  hold_installed_managed_packages
  exit "$status"
}

check_restore_plan() {
  local action package rest
  while read -r action package rest; do
    case "$action" in
      Remv|Purg)
        case "${package%:amd64}" in
          libfprint-2-tod1|libfprint-2-tod1-goodix) ;;
          *) warn "Refusing unexpected removal of $package $rest"; return 1 ;;
        esac ;;
    esac
  done
}

main() {
  local dry_run=0 plan
  local -a transaction=(install libfprint-2-2/kali-rolling fprintd libpam-fprintd
    libfprint-2-tod1-goodix- libfprint-2-tod1-)
  case "${1:-}" in
    ''|--keep-fingerprints) ;;
    --dry-run) dry_run=1 ;;
    -h|--help) printf 'Usage: %s [--dry-run|--keep-fingerprints]\n' "$0"; return 0 ;;
    *) die 'Unknown option. See --help.' ;;
  esac
  [ "$#" -le 1 ] || die 'Too many arguments.'
  if [ "$dry_run" -eq 0 ]; then require_root; fi
  is_supported_os || die 'Restoration requires Kali Linux.'
  for command in apt-get apt-mark udevadm systemctl; do require_command "$command"; done
  export LC_ALL=C
  # Resolve the Kali replacement while the foreign version is still pinned.
  plan=$(apt-get -s "${transaction[@]}")
  printf '%s\n' "$plan"
  check_restore_plan <<< "$plan"
  if [ "$dry_run" -eq 1 ]; then
    info 'Restore simulation passed. No changes were made.'
    return 0
  fi

  lock_transaction
  prepare_state "$ROOT"
  pause_fprintd
  trap 'rollback_on_error $?' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  apt-mark unhold "${MANAGED_PACKAGES[@]}" >/dev/null
  # Holds affect dependency resolution. Check the unheld plan too.
  plan=$(apt-get -s "${transaction[@]}")
  check_restore_plan <<< "$plan"
  apt-get -y "${transaction[@]}"
  restore_previous_holds
  rm -f "$PIN_FILE"
  trap - EXIT INT TERM HUP
  rm -f "$STATE_DIR/holds-before.txt" "$STATE_DIR/preferences.backup"
  rm -f /etc/udev/rules.d/99-goodix-550a-kali.rules
  udevadm control --reload-rules
  udevadm trigger --action=change --subsystem-match=usb \
    --attr-match=idVendor=27c6 --attr-match=idProduct=550a || true
  resume_fprintd
  systemctl restart fprintd.service || warn 'Could not restart fprintd.'
  info 'Kali packages restored. No fingerprint deletion was requested.'
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
