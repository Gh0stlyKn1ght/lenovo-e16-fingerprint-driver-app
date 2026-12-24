# Security

This project integrates a proprietary fingerprint driver into an authentication
stack. The Goodix module cannot be audited by this project. It is downloaded
from Lenovo over HTTPS and accepted only when its SHA-256 matches the reviewed
manifest.

The complete public trust, modification, privacy, recovery, and licensing
disclosure is maintained in [docs/FULL-DISCLOSURE.md](docs/FULL-DISCLOSURE.md).

Do not report biometric data, enrolled templates, passwords, or full system
logs in public issues. Report installer vulnerabilities privately to the
maintainers once a repository security contact is configured.

Fingerprint authentication must remain a convenience factor. Keep a working
password and recovery path. The installer never enables PAM automatically.

## Biometric data handling

- Enrollment and verification are performed locally by `fprintd` and the
  Goodix TOD module. This project contains no upload or telemetry feature.
- User templates are stored below `/var/lib/fprint/`. The systemd unit
  creates `/var/lib/fprint` as root-owned mode `0700`, preventing ordinary
  users from traversing or reading the template path.
- The `fprintd` systemd sandbox restricts address families to local IPC and
  netlink. The proprietary module is loaded inside that process and cannot
  create an Internet socket under this policy.
- The template is not a password and should not be treated as secret material
  that can be changed after exposure. Fingerprint login should supplement, not
  replace, a strong password and recovery method.
- libfprint serialization is not documented as application-level encryption.
  Protect templates at rest with full-disk encryption. File permissions alone
  do not protect against an attacker who can remove or boot the storage device.

## Repository safeguards

- Proprietary binaries and biometric artifacts are not stored in Git.
- Diagnostic reports, captures, templates, and `.fprint` files are ignored.
- Rollback retains fingerprints. Use the separate reset action while the
  driver is working to request deletion for the signed-in account.
- The installer performs HTTPS downloads only from reviewed Lenovo and
  Canonical locations and verifies pinned SHA-256 hashes before extraction.
- A weekly workflow re-downloads every artifact, verifies its hash, and checks
  the pinned TOD package against the current Ubuntu Noble update metadata.
- A late, device-specific udev rule limits raw `27c6:550a` access to root-run
  `fprintd` instead of granting desktop users direct sensor access.
- The GUI has no network code. The installer downloads packages but never
  uploads files.
- Issue templates explicitly prohibit attaching templates, captures,
  passwords, USB serial numbers, or other biometric material.

Before publishing, inspect `git remote -v`, `git status`, and `git ls-files`.
Adding a Git remote does not upload anything; only an explicit push does.

## Residual trust and installation risk

- Hash verification proves that an artifact matches the reviewed manifest; it
  does not make the proprietary Goodix module auditable or harmless.
- Administrative operations require the installed package. Verify the staged
  package against an independent trusted build digest before installation.
  Never authorize scripts in a user-writable checkout.
- Download size limits, timeouts and exact SHA-256 checks apply before unpacking.
- During repair a persistent systemd condition blocks fprintd activation. The
  installer quarantines unsafe legacy paths and verifies installed payloads
  before releasing the service. Interrupted repairs require password login
  and a successful retry or rollback.
- The foreign TOD stack requires periodic review against newer Canonical and
  Kali packages. Pinned versions reduce accidental ABI breakage but also mean
  security and maintenance updates are not inherited automatically.
- The rebuilt vendor rule removes the plugdev grant. A root-only rule is
  installed before APT runs. The helper checks device ownership and mode,
  clears extended ACLs and attempts to deauthorize an unsafe sensor.
