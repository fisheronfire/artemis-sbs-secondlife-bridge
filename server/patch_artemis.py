#!/usr/bin/env python3
"""Patch Artemis.exe startup race under Wine/Xvfb (guarded NetEngine check at 0x423160 & 0x4231ba)."""
import shutil
import struct
import sys
from pathlib import Path


def patch_exe(exe_path: Path) -> None:
    backup = exe_path.with_suffix(".exe.orig")
    if not backup.exists():
        shutil.copy2(exe_path, backup)

    data = bytearray(backup.read_bytes())
    pe_off = struct.unpack_from("<I", data, 0x3C)[0]
    num_sec = struct.unpack_from("<H", data, pe_off + 6)[0]
    opt_sz = struct.unpack_from("<H", data, pe_off + 20)[0]
    sec_off = pe_off + 24 + opt_sz
    secs = [struct.unpack_from("<8sIIII", data, sec_off + i * 40) for i in range(num_sec)]

    def va_to_foff(va: int) -> int:
        rva = va - 0x400000
        for _, _, sva, rsz, rptr in secs:
            if sva <= rva < sva + rsz:
                return rptr + (rva - sva)
        raise ValueError(f"VA out of range: {hex(va)}")

    for va in (0x423160, 0x4231BA):
        fo = va_to_foff(va)
        insn = bytes(data[fo : fo + 7])
        if insn != b"\x83\x3d\x00\xe8\x5d\x00\x00":
            raise RuntimeError(f"Unexpected bytes at {hex(va)}: {insn.hex()} (unsupported Artemis.exe build)")
        data[fo : fo + 7] = b"\x83\x3d\xd8\xe8\x5d\x00\x00"

    exe_path.write_bytes(data)
    print(f"Patched {exe_path} successfully (backup at {backup}).")


if __name__ == "__main__":
    target = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/opt/artemis-base/Artemis.exe")
    patch_exe(target)
