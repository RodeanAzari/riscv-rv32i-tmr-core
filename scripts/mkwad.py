#!/usr/bin/env python3
"""The WAD's flash image (sw/doom/doom_soc.h): its length and CRC-32, then its bytes.

Usage: scripts/mkwad.py <doom1.wad> <wad_flash.bin>

Written at FLASH_WAD in the board's flash by make flash-wad, read back into
DDR by the firmware (sw/doom/flash_wad.c). The ISA model and the RTL
simulation (make doom-iss, make doom-sim) read the same image.
"""
import struct
import sys
import zlib

FLASH_BYTES = 16 << 20
FLASH_WAD = 0x00800000

wad = open(sys.argv[1], "rb").read()
if not wad or FLASH_WAD + 8 + len(wad) > FLASH_BYTES:
    sys.exit(f"mkwad: {len(wad)} bytes do not fit the flash after {FLASH_WAD:#x}")
with open(sys.argv[2], "wb") as f:
    f.write(struct.pack("<II", len(wad), zlib.crc32(wad)) + wad)
