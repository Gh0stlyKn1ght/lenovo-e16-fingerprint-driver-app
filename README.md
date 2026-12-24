# Lenovo E16 Fingerprint Driver App

[![Shell tests](https://github.com/Gh0stlyKn1ght/lenovo-e16-fingerprint-driver-app/actions/workflows/shell.yml/badge.svg)](https://github.com/Gh0stlyKn1ght/lenovo-e16-fingerprint-driver-app/actions/workflows/shell.yml)
[![CodeQL](https://github.com/Gh0stlyKn1ght/lenovo-e16-fingerprint-driver-app/actions/workflows/codeql.yml/badge.svg)](https://github.com/Gh0stlyKn1ght/lenovo-e16-fingerprint-driver-app/actions/workflows/codeql.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

A safety-oriented Kali Linux installer for the Goodix MOH fingerprint reader
`27c6:550a`. This project makes Lenovo's proprietary Ubuntu TOD driver usable
on current Kali systems without redistributing the driver, and provides
a native GTK setup and recovery application.

Created for and initially validated on Kali Linux by
[@Gh0stlyKn1ght](https://github.com/Gh0stlyKn1ght).

> [!IMPORTANT]
> This unofficial project loads a proprietary, unauditable Goodix binary into
> the privileged fingerprint service and installs pinned foreign packages.
> Read the [full disclosure](docs/FULL-DISCLOSURE.md), [security model](SECURITY.md),
> and [third-party notices](THIRD_PARTY_NOTICES.md) before installation.

![Goodix Fingerprint Setup showing a detected reader and ready driver](assets/app-ready.png)

## Hardware status

Validated on:

- Lenovo ThinkPad E16 Gen 1 AMD, type `21JT`;
- Goodix MOH fingerprint reader `27c6:550a`;
- Kali Linux Rolling 2026.3, amd64;
- GTK 3 on XFCE/X11;
- driver detection and right-index enrollment confirmed on real hardware.

This project intentionally rejects other USB product IDs. Similar-looking
Goodix readers such as `27c6:55a4` and `27c6:55b4` use different protocols.

Lenovo also ships different fingerprint modules in some configurations of the
same laptop. See the tiered [hardware and distribution compatibility
matrix](docs/SUPPORTED-HARDWARE.md); `27c6:550a` is always the authoritative
check.

## Why this project exists

Upstream libfprint does not support this reader. Lenovo publishes a working
x86-64 TOD plug-in, but current Kali uses the time64 `libgusb2a` package and
standard libfprint without TOD loading. Existing setup scripts install foreign
packages directly, ignore failures, and modify PAM before verifying hardware.

This installer instead:

- accepts only the exact USB ID `27c6:550a` on amd64;
- downloads the proprietary package from Lenovo and verifies its SHA-256;
- verifies Canonical TOD artifacts before use;
- adapts the `libgusb2` dependency metadata to Kali's ABI-compatible
  `libgusb2a` only after checking the shared-library ABI;
- asks APT to simulate the complete transaction first;
- records package state and provides rollback;
- pins the TOD stack against accidental partial upgrades;
- preserves the exact pin and reapplies holds if installation is interrupted;
- verifies that fprintd sees the device;
- disables runtime autosuspend for `27c6:550a` to prevent mid-enrollment stalls;
- never enables fingerprint PAM automatically;
- provides a native GUI without putting privileged package logic in the UI.

## How it works

1. The preflight checks the exact USB ID, amd64 architecture, Kali environment,
   installed packages, and Kali's `libgusb2a` runtime.
2. The installer downloads Lenovo's Goodix `0.0.9` TOD module and Canonical's
   TOD-enabled libfprint packages over HTTPS.
3. Every artifact must match a pinned SHA-256 before it is extracted or used.
4. Package metadata is adapted from Ubuntu's `libgusb2` name to Kali's
   ABI-compatible `libgusb2a` only after checking for `libgusb.so.2`.
5. APT simulates the complete transaction. Installation stops if it would
   alter critical login, PAM, sudo, or system packages unexpectedly.
6. A narrow udev override disables runtime autosuspend only for `27c6:550a`.
   This prevents the vendor driver from stalling partway through enrollment.
7. The GUI uses PolicyKit for installation and restoration. Enrollment,
   verification, reset, and diagnostics run as the signed-in user.
8. Package scripts may refresh PAM configuration. The app does not select
   fingerprint login. Enroll and verify before enabling login manually.

## Security model

### Encryption requirement

The filesystem containing `/var/lib/fprint` and all swap devices **must be
encrypted before enrolling a fingerprint**. LUKS full-disk encryption with
encrypted swap satisfies this requirement. On an unencrypted system, an
offline attacker may recover biometric templates or deleted-data remnants;
file permissions and template deletion do not prevent forensic recovery.

The application documents but does not enforce this requirement. Users who
choose to enroll without disk encryption explicitly accept that residual risk.

- No fingerprint data, proprietary binary, diagnostic report, or hardware
  capture is stored in this repository.
- The application has no telemetry and no upload functionality.
- Templates are stored locally below `/var/lib/fprint/`, protected by a
  mode-`0700` service state directory.
- `fprintd` is systemd-sandboxed with `NoNewPrivileges`, protected home and
  system paths, and address families restricted to local IPC and netlink. The
  loaded proprietary driver cannot open an Internet socket under this policy.
- A late udev rule restricts raw access to this exact sensor to root-run
  `fprintd`, preventing ordinary `plugdev` applications from bypassing it.
- The installer only downloads reviewed Lenovo/Canonical artifacts and verifies
  pinned cryptographic hashes. It never uploads files.
- PAM is never enabled automatically. Password authentication and recovery
  remain available.
- Diagnostics omit biometric data, USB serials, and network identifiers.
- Git ignores diagnostics, templates, captures, `.fprint` files, packages, and
  driver binaries.

The Goodix module is proprietary and cannot be audited by this project.
Fingerprint templates should be treated as sensitive and non-revocable. Use
fingerprint authentication as a convenience factor rather than the only
credential. Read
[SECURITY.md](SECURITY.md) for the full threat model.

## Desktop setup utility

The native GTK utility shows live reader, driver, and APT-protection status and provides guided
actions for installation, enrollment, verification, resetting enrolled prints,
diagnostics, and restoring Kali packages.

Launch it from the repository for development or inspection:

```sh
./goodix-550a-gui
```

The checkout disables administrator actions. Use the Debian package for
installation, repair and recovery. Never authorize a script from a writable
checkout. Build as an ordinary user using the packaging instructions below.
Obtain the expected SHA-256 independently from the successful GitHub Actions
build on the trusted main commit. A checksum beside the download alone cannot
establish authenticity.

Stage a copy in a private root directory and check that exact copy before
installing it. Replace EXPECTED_SHA256 with the independent digest. If the
hash differs, stop and investigate the build environment.

    sudo install -d -m 0700 /root/goodix-stage
    sudo install -m 0600 dist/lenovo-e16-fingerprint-driver-app_0.1.0~beta4_amd64.deb /root/goodix-stage/app.deb
    echo 'EXPECTED_SHA256  /root/goodix-stage/app.deb' | sudo sha256sum -c - && sudo apt install /root/goodix-stage/app.deb

Use APT to remove the application after restoring Kali packages. Application
removal alone leaves the driver and fingerprints in place.

The GUI uses the existing audited scripts for privileged operations. A normal
PolicyKit authorization dialog appears when installing or restoring packages.
Enrollment and verification run as the signed-in user. Package scripts can
refresh PAM configuration. Keep a working password.

Current GUI requirements are Python 3, PyGObject, GTK 3, PolicyKit, and the
standard `fprintd` command-line clients. These are present by default on the
target Kali XFCE installation.

The interface provides:

- live reader, package, and service status;
- verified driver installation;
- selectable-finger enrollment with cancellation;
- fingerprint verification;
- deletion of enrolled prints;
- sanitized diagnostic export;
- one-click restoration of Kali packages.

## Before changing or restoring the driver

Keep your current session open. Run `sudo pam-auth-update`, keep **Unix
authentication** selected and deselect **Fingerprint authentication**.
Test your password on a second console (Ctrl+Alt+F3). This preserves access
if the installer pauses fprintd across a reboot. The installer and rollback
check common-auth and direct LightDM, login and sudo rules before pausing.
Review custom PAM includes separately. The app does not change these settings.
After a successful installation, verify the reader with `fprintd-verify`
before opting back into fingerprint authentication. Existing prints are retained.

## Usage

Clone and inspect the project:

```sh
git clone https://github.com/Gh0stlyKn1ght/lenovo-e16-fingerprint-driver-app.git
cd lenovo-e16-fingerprint-driver-app
```

Inspect the system without changing it:

```sh
./preflight.sh
```

Download, verify, and simulate the transaction:

```sh
./install.sh --dry-run
```

Install after reviewing the dry run:

```sh
sudo /usr/libexec/goodix-550a/install.sh
```

Or launch the installed GUI and choose **Install driver**:

```sh
/usr/bin/goodix-550a-gui
```

On LightDM GTK Greeter 2.0.9 a successful scan can hide the password box
and wait for **Enter** or **Log In** to start the session. This is normal.

Enroll and verify before enabling PAM:

```sh
fprintd-enroll -f right-index-finger
fprintd-verify
sudo pam-auth-update
```

Restore distribution packages:

```sh
./uninstall.sh --dry-run
sudo /usr/libexec/goodix-550a/uninstall.sh
```

Restoration retains fingerprints. The legacy `--keep-fingerprints` flag still works. To remove
your own records, choose **Reset enrolled prints** while the driver is
working, before restoration. Other users must manage their own records.

Repair an existing installation that stalls during enrollment:

```sh
sudo /usr/libexec/goodix-550a/repair-power.sh
```

Create a sanitized support report (service logs are omitted by default):

```sh
./diagnose.sh > diagnostic.txt
```

Review the report before attaching it to an issue. Never share enrolled
templates, biometric captures, passwords, or USB serial numbers.

For private troubleshooting only, `./diagnose.sh --include-logs` adds a
redacted recent service log. It still requires manual review before sharing.

## Recovery

The GUI and CLI simulate a single APT transaction that requests Kali Rolling's
libfprint and removes the two TOD packages. Unexpected package removals block
restoration. Keep the Kali Rolling repository enabled. The application stays
installed. Retained prints may be unusable until the driver is reinstalled.

Driver readiness requires USB `27c6:550a` and exactly one reader reported by
fprintd as **Goodix Fingerprint Sensor 550A**. Disconnect other readers before
enrollment, verification or reset.

Upgrading a legacy USB rule requires one reboot to revoke existing raw sensor
handles. After the reboot, rerun the installed installer to verify and resume
the driver. The application never reboots the computer automatically.

The installer pauses fprintd with a persistent systemd condition. If a
transaction fails, use password login and retry the installed helper or
restore Kali packages. Unsafe legacy entries move to private
.goodix-quarantine-* directories beside libfprint-2 for administrator review.
Additional TOD modules require manual review.

Always retain working password access. If a graphical session fails, recovery
can be run from a TTY:

```sh
sudo /usr/libexec/goodix-550a/uninstall.sh
```

## Testing

Run the local test suite:

```sh
./tests/test-static.sh
./tests/test-package.sh
./tests/test-recovery.sh
```

CI performs shell syntax and policy tests, recovery-safeguard tests, Python
backend unit tests, Python compilation, all-severity Bandit scanning, and
ShellCheck. A
weekly job verifies upstream hashes and reports stale TOD artifacts. The installer also has its own real-system
`--dry-run` transaction check.

## Building the application package

Build the root-owned GUI package without bundling the proprietary driver:

```sh
./packaging/build-deb.sh 0.1.0~beta4
(cd dist && sha256sum -c lenovo-e16-fingerprint-driver-app_0.1.0~beta4_amd64.deb.sha256)
```

The resulting package contains only this project's open-source application and
installer helpers. Driver artifacts remain hash-verified downloads from Lenovo
and Canonical at installation time.

## Licensing

Original project code and documentation are MIT licensed; see [LICENSE](LICENSE).
Goodix's proprietary module and Canonical's TOD-enabled packages are downloaded
at installation time, are not redistributed or relicensed by this project, and
remain subject to their respective terms. See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and the
[full disclosure](docs/FULL-DISCLOSURE.md).

## Upstream references

- Lenovo package DS560884 / `r1slg01w.zip`
- freedesktop.org libfprint
- Ubuntu's TOD-enabled libfprint packages
- `linux-fingerprint-drivers` device entry for `27c6:550a`

## Credits

Project creation, Kali compatibility direction, and target-hardware validation:
[@Gh0stlyKn1ght](https://github.com/Gh0stlyKn1ght).

See [CONTRIBUTORS.md](CONTRIBUTORS.md) for upstream and community attribution.
