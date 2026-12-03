/* doomgeneric's platform layer for the SoC, RV32IM (sw/doom/link.ld).
 *
 * The same frames as the host build (dg_host.c): one line per frame over the
 * UART, "frame <n> <crc>" (dg_frame.h). The arguments are fixed for now, the
 * run that the host's make doom-host makes: -timedemo demo1 with -vclock,
 * a clock that advances 1 ms per reading. Without -vclock the clock is the
 * cycle counter at CLK_HZ, read often enough (every frame reads it several
 * times) that a wrap of its 32 bits, every 43 s at 100 MHz, is counted.
 * On the ISA model (doom_iss.c) the cycle counter counts instructions.
 * First, the WAD is copied from the flash into DDR (flash_wad.c).
 *
 * DOOM_BENCH (doom_bench.bin, make doom-fps): the SoC's own speed. The same
 * timedemo on the real clock (no -vclock), no CRCs and no lines per frame:
 * frames are counted and timed with the cycle counter, from the end of
 * frame 0 (start-up excluded) to the last, and one line at exit gives the
 * frames per second at CLK_HZ. Built RV32IM and RV32I, to measure M.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "dg_frame.h"
#include "flash_wad.h"
#include "doomgeneric.h"
#include "m_argv.h"
#include "soc.h"

#define CLK_HZ 100000000u

static uint32_t frames, vclock, use_vclock;

#ifdef DOOM_BENCH
static uint32_t bench_last;
static uint64_t bench_cycles;           /* frame 0's end to the last frame's */

static void bench_report(void)
{
    uint32_t ms = (uint32_t)(bench_cycles / (CLK_HZ / 1000u));
    uint32_t n = frames - 1;            /* intervals after frame 0 */
    uint32_t centi = ms ? (uint32_t)((uint64_t)n * 100000u / ms) : 0;
    printf("bench: %u frames after frame 0 in %u ms at %u MHz: %u.%02u fps\n",
           (unsigned)n, (unsigned)ms, (unsigned)(CLK_HZ / 1000000u),
           (unsigned)(centi / 100u), (unsigned)(centi % 100u));
    fflush(stdout);
}
#endif

void DG_Init(void)
{
    use_vclock = M_CheckParm("-vclock") > 0;
}

void DG_DrawFrame(void)
{
#ifdef DOOM_BENCH
    uint32_t now = CYCLE;
    if (frames > 0)
        bench_cycles += now - bench_last;   /* mod 2^32: frames are far under 43 s */
    else
        atexit(bench_report);
    bench_last = now;
    frames++;
#else
    printf("frame %u %08x\n", (unsigned)frames++, (unsigned)dg_frame_crc());
    fflush(stdout);
#endif
}

void DG_SleepMs(uint32_t ms) { (void)ms; }

uint32_t DG_GetTicksMs(void)
{
    static uint32_t last;
    static uint64_t cycles;
    if (use_vclock)
        return vclock++;
    uint32_t now = CYCLE;
    cycles += now - last;               /* mod 2^32: one wrap between reads */
    last = now;
    return (uint32_t)(cycles / (CLK_HZ / 1000u));
}

int DG_GetKey(int *pressed, unsigned char *key) { (void)pressed; (void)key; return 0; }

void DG_SetWindowTitle(const char *title) { (void)title; }

int main(void)
{
    static char *argv[] = {
        "doom", "-iwad", "doom1.wad", "-timedemo", "demo1", "-nosound",
#ifndef DOOM_BENCH
        "-vclock",                      /* the reference's clock; the bench runs on the real one */
#endif
        0,
    };
    if (wad_from_flash() != 0)
        return 1;
    doomgeneric_Create((int)(sizeof argv / sizeof argv[0]) - 1, argv);
    for (;;)
        doomgeneric_Tick();
}
