#!/usr/bin/env python3
"""Verify APK load-time imports against packaged libraries and Android API 24."""
import argparse
import os
from pathlib import Path
import re
import struct
import subprocess
import zipfile

ABIS = {
    # NDK sysroot triple, ELF class, e_machine
    "arm64-v8a": ("aarch64-linux-android", 2, 183),
    "armeabi-v7a": ("arm-linux-androideabi", 1, 40),
    "x86_64": ("x86_64-linux-android", 2, 62),
}
APP = "libhuginn_mobile.so"
CXX = "libc++_shared.so"


def inspect(llvm, abi, data):
    _, elf_class, machine = ABIS[abi]
    if (len(data) < 64 or data[:6] != b"\x7fELF" + bytes([elf_class, 1])
            or struct.unpack_from("<HH", data, 16) != (3, machine)):
        raise ValueError(f"{abi}: invalid ELF shared object or wrong architecture")
    output = subprocess.check_output(
        [llvm / "llvm-readelf", "-W", "-d", "--dyn-syms", "-"], input=data
    ).decode()
    needed = set(re.findall(r"\(NEEDED\).*\[([^\]]+)\]", output))
    imports, exports = set(), set()
    for row in output.splitlines():
        fields = row.split()
        if len(fields) < 8 or fields[4] not in ("GLOBAL", "WEAK"):
            continue
        name = fields[7]
        if fields[6] == "UND":
            if fields[4] != "WEAK":
                imports.add(name)
        elif fields[5] in ("DEFAULT", "PROTECTED"):
            # A default version also resolves an unversioned reference.
            exports.add(name.replace("@@", "@"))
            if "@@" in name:
                exports.add(name.split("@@")[0])
    if not exports:
        raise ValueError(f"{abi}: missing dynamic exports")
    return needed, imports, exports


def verify(archive, llvm, abis):
    bundled = {abi: {} for abi in abis}
    for entry in archive.infolist():
        if not entry.filename.endswith(".so"):
            continue
        match = re.fullmatch(r"lib/([^/]+)/([^/]+)", entry.filename)
        if not match or match[1] not in bundled or match[2] not in (APP, CXX):
            raise ValueError(f"Unexpected library {entry.filename}")
        abi, name = match.groups()
        if name in bundled[abi] or entry.compress_type != zipfile.ZIP_STORED:
            raise ValueError(f"Duplicate or compressed library {entry.filename}")
        bundled[abi][name] = inspect(llvm, abi, archive.read(entry))

    errors = []
    for abi, libraries in bundled.items():
        if APP not in libraries or "ANativeActivity_onCreate" not in libraries[APP][2]:
            raise ValueError(f"{abi}: missing {APP} or NativeActivity entry point")
        stubs = llvm.parent / "sysroot/usr/lib" / ABIS[abi][0] / "24"
        for name, (needed, imports, _) in libraries.items():
            available = set()
            for dep in needed:
                if dep in libraries:
                    available.update(libraries[dep][2])
                elif re.fullmatch(r"lib[\w.+-]+\.so", dep) and (stubs / dep).is_file():
                    available.update(inspect(llvm, abi, (stubs / dep).read_bytes())[2])
                else:
                    raise ValueError(f"{abi}/{name}: missing dependency {dep}")
            missing = sorted(imports - available)
            if missing:
                errors.append(f"{abi}/{name}: unresolved imports {', '.join(missing)}")
            else:
                print(f"{abi}/{name}: {len(imports)} required imports resolved")
    if errors:
        raise ValueError("\n".join(errors))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("--debug-arm64", action="store_true")
    args = parser.parse_args()
    if not os.environ.get("LLVM_BIN"):
        parser.error("Set LLVM_BIN by sourcing env.sh with ANDROID_NDK_HOME configured")
    try:
        with zipfile.ZipFile(args.apk) as archive:
            verify(archive, Path(os.environ["LLVM_BIN"]), ["arm64-v8a"] if args.debug_arm64 else ABIS)
    except (ValueError, OSError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error)) from None
