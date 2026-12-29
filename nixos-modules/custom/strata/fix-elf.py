#!/usr/bin/env python3
"""Repair the nightly wheel's broken PT_LOAD congruence.

The wheel's repack tool moved the program header table out of the ELF header
but left its LOAD segment describing the old placement, so p_offset is not
congruent to p_vaddr mod p_align and glibc's loader rejects the file. The
loader reads the phdr table via e_phoff anyway, so the segment can be dropped;
any other bad LOAD gets its file data moved to a congruent offset.
"""
import os
import struct
import sys
import tempfile


def patch(path):
    with open(path, "rb+") as f:
        buf = bytearray(f.read())
    if buf[:4] != b"\x7fELF":
        return False
    e_phoff = struct.unpack_from("<Q", buf, 0x20)[0]
    e_phentsize = struct.unpack_from("<H", buf, 0x36)[0]
    e_phnum = struct.unpack_from("<H", buf, 0x38)[0]
    if e_phoff + e_phnum * e_phentsize > len(buf):
        return False
    changed = False
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        p_type, p_flags = struct.unpack_from("<II", buf, off)
        p_offset, p_vaddr, p_paddr, p_filesz, p_memsz, p_align = struct.unpack_from(
            "<QQQQQQ", buf, off + 8
        )
        if p_type != 1 or not p_align:
            continue
        if p_offset % p_align == p_vaddr % p_align:
            continue
        if p_offset == e_phoff:
            # The phdr table's own LOAD: the loader iterates the phdrs in
            # memory, so the segment must stay — make it congruent by moving
            # its vaddr, and the PT_PHDR entry with it.
            new_va = (p_vaddr - p_vaddr % p_align) + p_offset % p_align
            struct.pack_into("<Q", buf, off + 16, new_va)
            for j in range(e_phnum):
                joff = e_phoff + j * e_phentsize
                if struct.unpack_from("<I", buf, joff)[0] == 6:
                    struct.pack_into("<Q", buf, joff + 16, new_va)
            changed = True
            continue
        # Move the segment's data so the offset lands in the congruence class.
        delta = (p_vaddr - p_offset) % p_align
        new_off = p_offset + delta
        data = bytes(buf[p_offset:p_offset + p_filesz])
        struct.pack_into("<Q", buf, off + 8, new_off)
        buf[new_off:new_off + p_filesz] = data
        changed = True
    if not changed:
        return False
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path))
    with os.fdopen(fd, "wb") as f:
        f.write(buf)
    os.replace(tmp, path)
    os.chmod(path, 0o555)
    return True


if __name__ == "__main__":
    for p in sys.argv[1:]:
        print(("patched " if patch(p) else "clean ") + p)
