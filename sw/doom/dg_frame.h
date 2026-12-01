/* A finished frame's checksum, shared by the host (dg_host.c) and SoC
 * (dg_soc.c) builds: the CRC-32 (zlib's) of the 64,000 palette-indexed
 * pixels of DG_ScreenBuffer, then of the 768-byte palette (the screen's
 * meaning). Each build prints one line per frame, "frame <n> <crc>".
 */
#ifndef DG_FRAME_H
#define DG_FRAME_H

#include <stdint.h>

uint32_t dg_frame_crc(void);

#endif
