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
 */
#include <stdint.h>
#include <stdio.h>

#include "dg_frame.h"
#include "flash_wad.h"
#include "doomgeneric.h"
#include "m_argv.h"
#include "soc.h"

#define CLK_HZ 100000000u

static uint32_t frames, vclock, use_vclock;

void DG_Init(void)
{
    use_vclock = M_CheckParm("-vclock") > 0;
}

void DG_DrawFrame(void)
{
    printf("frame %u %08x\n", (unsigned)frames++, (unsigned)dg_frame_crc());
    fflush(stdout);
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
        "doom", "-iwad", "doom1.wad", "-timedemo", "demo1", "-nosound", "-vclock", 0,
    };
    if (wad_from_flash() != 0)
        return 1;
    doomgeneric_Create(7, argv);
    for (;;)
        doomgeneric_Tick();
}
