/* See dg_frame.h. */
#include "dg_frame.h"

#include <stddef.h>

#include "doomgeneric.h"
#include "i_video.h"

extern struct color colors[256];

static uint32_t crc32(uint32_t crc, const uint8_t *p, size_t n)   /* zlib's */
{
    crc = ~crc;
    while (n--) {
        crc ^= *p++;
        for (int k = 0; k < 8; k++)
            crc = (crc >> 1) ^ (0xEDB88320u & -(crc & 1u));
    }
    return ~crc;
}

uint32_t dg_frame_crc(void)
{
    uint8_t pal[768];
    for (int i = 0; i < 256; i++) {
        pal[3 * i] = colors[i].r;
        pal[3 * i + 1] = colors[i].g;
        pal[3 * i + 2] = colors[i].b;
    }
    uint32_t c = crc32(0, DG_ScreenBuffer, DOOMGENERIC_RESX * DOOMGENERIC_RESY);
    return crc32(c, pal, sizeof pal);
}
