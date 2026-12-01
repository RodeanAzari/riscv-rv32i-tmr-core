/* doomgeneric's platform layer for the host: the golden run for the SoC.
 *
 * Doom draws into an 8-bit, 320x200 palette-indexed screen (doomgeneric
 * built with CMAP256 and its output size equal to Doom's, so no scaling).
 * Each finished frame prints one line, "frame <n> <crc>": the CRC-32 of the
 * 64,000 pixels, then the 768-byte palette (the screen's meaning). Under
 * -timedemo Doom runs exactly one game tic per frame, so the sequence of
 * frames does not depend on how fast the machine is: the SoC, built from
 * the same sources, must print the same lines.
 *
 * Except where Doom reads the clock: the screen wipe (the melt between
 * screens) takes as many steps as real time allows. So -vclock replaces the
 * clock with one that advances 1 ms per reading: the frames then depend on
 * nothing but the code and the WAD. Without it the clock is real, for
 * timing (Doom prints "timed N gametics in M realtics" at the end).
 *
 *   doom_host -iwad doom1.wad -timedemo demo1 -nosound -vclock
 *
 * One frame is not repeatable even so: frame 4518 of demo1 differs in one
 * or two pixels at (200, 115) from run to run on the host, and only with
 * address randomisation on (setarch -R makes every run identical). Doom
 * draws a column there from past the end of its data, into whatever the
 * memory holds next: here a pointer. The SoC has no randomisation, so its
 * own runs repeat; its reference is the same RISC-V binary on the ISA model
 * (same memory layout), and this host run is a cross-check of the port.
 * -dump N writes frame N's pixels to frame<N>.raw, for such comparisons.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

#include "doomgeneric.h"
#include "m_argv.h"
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

static uint32_t frames, vclock, use_vclock;
static int dump = -1;          /* -dump N: write frame N's pixels to frame<N>.raw */

void DG_Init(void)
{
    use_vclock = M_CheckParm("-vclock") > 0;
    int i = M_CheckParmWithArgs("-dump", 1);
    if (i > 0)
        dump = atoi(myargv[i + 1]);
}

void DG_DrawFrame(void)
{
    uint8_t pal[768];
    for (int i = 0; i < 256; i++) {
        pal[3 * i] = colors[i].r;
        pal[3 * i + 1] = colors[i].g;
        pal[3 * i + 2] = colors[i].b;
    }
    if ((int)frames == dump) {
        char name[32];
        snprintf(name, sizeof name, "frame%u.raw", frames);
        FILE *f = fopen(name, "wb");
        fwrite(DG_ScreenBuffer, 1, DOOMGENERIC_RESX * DOOMGENERIC_RESY, f);
        fclose(f);
    }
    uint32_t c = crc32(0, DG_ScreenBuffer, DOOMGENERIC_RESX * DOOMGENERIC_RESY);
    printf("frame %u %08x\n", frames++, crc32(c, pal, sizeof pal));
    fflush(stdout);
}

void DG_SleepMs(uint32_t ms) { (void)ms; }

uint32_t DG_GetTicksMs(void)
{
    if (use_vclock)
        return vclock++;
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint32_t)(t.tv_sec * 1000u + t.tv_nsec / 1000000u);
}

int DG_GetKey(int *pressed, unsigned char *key) { (void)pressed; (void)key; return 0; }

void DG_SetWindowTitle(const char *title) { (void)title; }

int main(int argc, char **argv)
{
    doomgeneric_Create(argc, argv);
    for (;;)
        doomgeneric_Tick();
}
