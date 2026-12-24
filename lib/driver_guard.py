"""Validate the root-loaded TOD tree without following untrusted links."""

import os
from pathlib import Path
import stat
import sys
import tempfile

BASE = Path("/usr/lib/x86_64-linux-gnu")
RULE = Path("/usr/lib/udev/rules.d/60-libfprint-2-tod1-goodix.rules")
MODULE = "libfprint-tod-goodix-550a-0.0.9.so"


def trusted(path, directory, uid=0, gid=0):
    meta = path.lstat()
    correct_type = stat.S_ISDIR(meta.st_mode) if directory else (
        stat.S_ISREG(meta.st_mode) and meta.st_nlink == 1
    )
    return (correct_type and meta.st_uid == uid and meta.st_gid == gid
            and not meta.st_mode & 0o022)


def check_parents(path):
    for parent in reversed(path.parents):
        if not trusted(parent, True):
            raise PermissionError(f"Unsafe system directory: {parent}")


def check_tree(root, prepare, uid=0, gid=0):
    directory = root / "tod-1"
    for path in (root, directory, directory / MODULE):
        is_dir = path != directory / MODULE
        if os.path.lexists(path) and not trusted(path, is_dir, uid, gid):
            if not prepare:
                raise PermissionError(f"Unsafe driver path: {path}")
            # Move the inode itself, never traverse or change ownership of it.
            quarantine = Path(tempfile.mkdtemp(prefix=".goodix-quarantine-", dir=root.parent))
            path.rename(quarantine / path.name)
            print(f"Quarantined unsafe driver entry in {quarantine}", file=sys.stderr)
        if is_dir and prepare and not path.exists():
            path.mkdir()
            path.chmod(0o755)
        if not prepare and not path.exists():
            raise FileNotFoundError(path)
    if any(entry.name != MODULE for entry in directory.iterdir()):
        raise PermissionError("Additional TOD entries require administrator review")


def prepare_state(root, uid=0, gid=0):
    """Never repair permissions in place on an inherited, untrusted tree."""
    def safe(directory):
        if not trusted(directory, True, uid, gid) or directory.stat().st_mode & 0o077:
            return False
        for entry in directory.iterdir():
            if directory == root and entry.name == "packages":
                if not safe(entry):
                    return False
            elif not trusted(entry, False, uid, gid):
                return False
        return True

    if os.path.lexists(root) and not safe(root):
        quarantine = Path(tempfile.mkdtemp(prefix=".goodix-state-", dir=root.parent))
        root.rename(quarantine / root.name)
        print(f"Unsafe old state isolated in {quarantine}", file=sys.stderr)
    root.mkdir(mode=0o700, exist_ok=True)
    (root / "packages").mkdir(mode=0o700, exist_ok=True)


def main():
    action = sys.argv[1]
    if action == "state":
        state = Path("/var/lib/goodix-550a-kali")
        check_parents(state)
        prepare_state(state)
        return
    root = BASE / "libfprint-2"
    check_parents(root)
    check_parents(RULE)
    if Path("/lib").resolve(strict=True) != Path("/usr/lib"):
        raise PermissionError("Expected merged /usr on Kali")
    if os.path.lexists(RULE) and not trusted(RULE, False):
        raise PermissionError("Unsafe vendor rule")
    if action == "prepare":
        check_tree(root, True)
    elif action == "verify":
        check_tree(root, False)
        payload = Path(sys.argv[2])
        for installed, source in (
            (root / "tod-1" / MODULE, payload / root.relative_to("/") / "tod-1" / MODULE),
            (RULE, payload / "lib/udev/rules.d" / RULE.name),
        ):
            if installed.read_bytes() != source.read_bytes():
                raise PermissionError(f"Installed payload mismatch: {installed}")
    else:
        raise ValueError("Unknown guard operation")


if __name__ == "__main__":
    main()
