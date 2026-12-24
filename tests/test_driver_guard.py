import os
from pathlib import Path
import tempfile
import unittest

from lib.driver_guard import MODULE, check_tree, prepare_state


class GuardTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name) / "libfprint-2"
        self.directory = self.root / "tod-1"
        self.module = self.directory / MODULE
        self.check(True)
        self.module.write_bytes(b"fixture")
        self.module.chmod(0o644)

    def check(self, prepare=False):
        check_tree(self.root, prepare, os.getuid(), os.getgid())

    def test_trusted_tree(self):
        self.check()

    def test_legacy_directory_is_replaced(self):
        original = self.directory.stat().st_ino
        self.directory.chmod(0o775)
        with self.assertRaises(PermissionError):
            self.check()
        self.check(True)
        self.assertNotEqual(original, self.directory.stat().st_ino)
        self.assertFalse(self.module.exists())

    def test_link_is_not_followed(self):
        sibling = self.root.parent / "sibling"
        self.directory.rename(sibling)
        self.directory.symlink_to(sibling)
        self.check(True)
        self.assertFalse(self.directory.is_symlink())
        self.assertEqual((sibling / MODULE).read_bytes(), b"fixture")

    def test_rejects_extra_module(self):
        (self.directory / "other.so").touch()
        with self.assertRaises(PermissionError):
            self.check(True)

    def test_rejects_writable_file(self):
        self.module.chmod(0o666)
        with self.assertRaises(PermissionError):
            self.check()

    def test_legacy_state_links_quarantined(self):
        state = self.root.parent / "state"
        canary = self.root.parent / "canary"
        canary.write_text("unchanged")
        prepare_state(state, os.getuid(), os.getgid())
        for leaf in ("packages-before.tsv", "device-test.log", "holds-before.txt",
                     "packages/driver-kali.deb"):
            (state / leaf).symlink_to(canary)
            prepare_state(state, os.getuid(), os.getgid())
            self.assertFalse((state / leaf).exists())
        self.assertEqual(canary.read_text(), "unchanged")

    def test_safe_state_preserves_original_holds(self):
        state = self.root.parent / "state"
        prepare_state(state, os.getuid(), os.getgid())
        holds = state / "holds-before.txt"
        holds.write_text("libfprint-2-2")
        holds.chmod(0o600)
        prepare_state(state, os.getuid(), os.getgid())
        self.assertEqual(holds.read_text(), "libfprint-2-2")
