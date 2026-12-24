"""Regression cases for native library resolution at APK startup."""
from importlib.util import module_from_spec, spec_from_file_location
from io import BytesIO
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

spec = spec_from_file_location("linkage", Path(__file__).with_name("verify-android-linkage.py"))
linkage = module_from_spec(spec)
spec.loader.exec_module(linkage)


class LinkageTests(unittest.TestCase):
    def test_strong_import_requires_a_provider(self):
        # Android 85 used Skia archives that needed a newer NDK C++ runtime.
        symbol = "_ZNSt6__ndk113__hash_memoryEPKvm"
        elf = bytearray(64)
        elf[:6] = b"\x7fELF\x02\x01"
        struct.pack_into("<HH", elf, 16, 3, 183)
        app = f"""
            0x1 (NEEDED) Shared library: [libandroid.so]
            1: 00000000 0 FUNC GLOBAL DEFAULT UND {symbol}
            2: 00000000 0 FUNC WEAK DEFAULT UND optional
            3: 00000020 4 FUNC GLOBAL DEFAULT 12 ANativeActivity_onCreate
        """.encode()
        stub = b"1: 00000000 4 FUNC GLOBAL DEFAULT 12 ALooper_pollOnce\n"
        with tempfile.TemporaryDirectory() as tmp, ZipFile(BytesIO(), 'w') as archive:
            llvm = Path(tmp) / 'bin'
            api = llvm.parent / "sysroot/usr/lib/aarch64-linux-android/24"
            api.mkdir(parents=True)
            (api / 'libandroid.so').write_bytes(elf)
            archive.writestr('lib/arm64-v8a/libhuginn_mobile.so', elf)
            with patch.object(linkage.subprocess, "check_output", side_effect=[app, stub]):
                with self.assertRaisesRegex(ValueError, "__hash_memory"):
                    linkage.verify(archive, llvm, ['arm64-v8a'])
            fixed = app.replace(b"DEFAULT UND " + symbol.encode(), b"DEFAULT 12 " + symbol.encode())
            with patch.object(linkage.subprocess, "check_output", side_effect=[fixed, stub]):
                linkage.verify(archive, llvm, ['arm64-v8a'])

    def test_missing_abi_is_rejected(self):
        with ZipFile(BytesIO(), 'w') as archive, self.assertRaisesRegex(ValueError, "missing"):
            linkage.verify(archive, Path("bin"), linkage.ABIS)
