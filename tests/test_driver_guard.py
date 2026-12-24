import os
from pathlib import Path
import tempfile
import unittest

from lib.driver_guard import MODULE, check_tree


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
