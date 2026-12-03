/* The Doom build's memory layout, shared by the firmware (sw/doom/syscalls.c)
 * and the ISA-model runner that stands in for the SoC (sw/doom/doom_iss.c).
 *
 *   0x0000_1000  block RAM: code, read-only data, a pristine copy of .data
 *   0x8000_0000  DDR, 256 MB: .data, .bss, the heap, the stack, then the WAD
 *
 * The WAD is a word holding its length in bytes, then the bytes, at WAD_BASE:
 * the top 16 MB of DDR, where the boot code will copy it from flash. Keep
 * DDR_BASE and WAD_BASE equal to sw/doom/link.ld's.
 *
 * In the board's SPI flash (16 MB; the bitstream takes its first ~3.7 MB),
 * at FLASH_WAD: the WAD's length in bytes, its CRC-32 (zlib's), then its
 * bytes, all little-endian (scripts/mkwad.py makes the image, make
 * flash-wad writes it). The firmware copies it into DDR at start-up
 * (sw/doom/flash_wad.c).
 */
#ifndef DOOM_SOC_H
#define DOOM_SOC_H

#define DDR_BASE  0x80000000u
#define DDR_BYTES 0x10000000u
#define WAD_BASE  0x8F000000u
#define WAD_MAX   (DDR_BYTES - (WAD_BASE - DDR_BASE) - 4u)
#define FLASH_WAD 0x00800000u

#endif
