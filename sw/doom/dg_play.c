/* doomgeneric's platform layer for playing Doom on the board: frames to the
 * PC's viewer and keys back, over the UART (sw/doom/stream.h,
 * scripts/doom_viewer.py). The timedemo build that the frames are checked
 * with is dg_soc.c; this one plays, on the real clock.
 *
 *   - The clock is the cycle counter at CLK_HZ, read often enough (every
 *     frame reads it) that a wrap of its 32 bits, every 43 s, is counted.
 *   - Each frame Doom draws goes out as a packet, coded against the last one
 *     sent; the palette goes out when it changes (damage and pickup flashes).
 *     The UART's FIFO (soc.sv UART_TX_FIFO) takes the packet while the
 *     next frame is drawn; when the line falls behind, writing waits, which
 *     paces the game's drawing to the line (its tics follow the clock).
 *   - Keys arrive as bytes (stream.h) into the UART's receive FIFO and are
 *     read whenever Doom asks for events.
 *   - Low detail (every column drawn twice) to start with: half the bytes
 *     on the line and less drawing; F5 in the game switches to high.
 *   - Every STATS_FRAMES frames a console line: frames per second and where
 *     the time went (drawing and the game, coding, waiting for the line).
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "doomgeneric.h"
#include "flash_wad.h"
#include "i_video.h"
#include "soc.h"
#include "stream.h"

#define CLK_HZ       100000000u
#define STATS_FRAMES 128u

extern int detailLevel;                  /* m_menu.c: 0 high, 1 low */

static uint8_t prev[STREAM_PIXELS] __attribute__((aligned(4)));
static uint8_t code[STREAM_MAX_CODE];
static uint8_t pal[768], pal_sent[768];
static int have_prev, have_pal, want_key;

static uint32_t t_frame_end;             /* cycles: end of the last frame's send */
static uint64_t s_draw, s_code, s_send, s_bytes;
static uint32_t s_frames, s_t0;

#ifndef STREAM_KBPS
#define STREAM_KBPS 0                    /* 0: as fast as the line takes it */
#endif

static void put(uint8_t b)
{
#if STREAM_KBPS
    /* experiment: hold the average rate to STREAM_KBPS kB/s */
    static uint32_t n, t0;
    if ((++n & 1023u) == 0) {
        while (CYCLE - t0 < 1024u * (CLK_HZ / 1000u) / STREAM_KBPS)
            ;
        t0 = CYCLE;
    }
#endif
    while (!(UART_ST & UART_TX_READY))
        ;
    UART_TX = b;
}

/* ---- keys ---- */
#define KEYQ 32u
static uint8_t keyq[KEYQ];
static unsigned keyq_head, keyq_tail;

static void poll_keys(void)
{
    uint32_t st;
    while ((st = UART_ST) & (UART_RX_VALID | UART_RX_OVERRUN | UART_RX_FRAME_ERR)) {
        if (st & UART_RX_VALID) {
            uint8_t b = (uint8_t)UART_RX;
            if (b == 0)
                want_key = 1;
            else if (keyq_head - keyq_tail < KEYQ)
                keyq[keyq_head++ % KEYQ] = b;
        }
        UART_RX = 0;                     /* acknowledge (errors too) */
    }
}

int DG_GetKey(int *pressed, unsigned char *key)
{
    poll_keys();
    while (keyq_tail != keyq_head) {
        uint8_t b = keyq[keyq_tail++ % KEYQ];
        unsigned char k = stream_doom_key(b);
        if (k) {
            *pressed = b >> 7;
            *key = k;
            return 1;
        }
    }
    return 0;
}

/* ---- time ---- */
uint32_t DG_GetTicksMs(void)
{
    static uint32_t last;
    static uint64_t cycles;
    uint32_t now = CYCLE;
    cycles += now - last;               /* mod 2^32: one wrap between reads */
    last = now;
    return (uint32_t)(cycles / (CLK_HZ / 1000u));
}

void DG_SleepMs(uint32_t ms)
{
    uint32_t t0 = DG_GetTicksMs();
    while (DG_GetTicksMs() - t0 < ms)
        poll_keys();
}

/* ---- frames ---- */
void DG_DrawFrame(void)
{
    uint32_t t0 = CYCLE;
    for (int i = 0; i < 256; i++) {
        pal[3 * i] = colors[i].r;
        pal[3 * i + 1] = colors[i].g;
        pal[3 * i + 2] = colors[i].b;
    }
    if (!have_pal || memcmp(pal, pal_sent, sizeof pal) != 0) {
        stream_packet('P', pal, sizeof pal, put);
        memcpy(pal_sent, pal, sizeof pal);
        have_pal = 1;
    }
    poll_keys();
    int key = !have_prev || want_key;
    size_t n = stream_encode(DG_ScreenBuffer, prev, key, code);
    have_prev = 1;
    want_key = 0;
    uint32_t t1 = CYCLE;
    stream_packet(key ? 'K' : 'F', code, n, put);
    uint32_t t2 = CYCLE;

    s_draw += t0 - t_frame_end;
    s_code += t1 - t0;
    s_send += t2 - t1;
    s_bytes += n;
    t_frame_end = t2;
    if (++s_frames == STATS_FRAMES) {
        uint32_t ms = (t2 - s_t0) / (CLK_HZ / 1000u) + 1u;   /* never 0 */
        unsigned per = (unsigned)STATS_FRAMES * (CLK_HZ / 1000u);   /* cycles to ms per frame */
        printf("stream: %u frames in %u ms, %u.%u fps; per frame: draw %u ms, code %u ms, "
               "send %u ms, %u bytes\n",
               (unsigned)STATS_FRAMES, (unsigned)ms, (unsigned)(STATS_FRAMES * 1000u / ms),
               (unsigned)(STATS_FRAMES * 10000u / ms % 10u),
               (unsigned)(s_draw / per), (unsigned)(s_code / per), (unsigned)(s_send / per),
               (unsigned)(s_bytes / STATS_FRAMES));
        s_frames = 0;
        s_draw = s_code = s_send = s_bytes = 0;
        s_t0 = t2;
    }
}

void DG_Init(void) {}

void DG_SetWindowTitle(const char *title) { (void)title; }

int main(void)
{
    static char *argv[] = { "doom", "-iwad", "doom1.wad", "-nosound", 0 };
    if (wad_from_flash() != 0)
        return 1;
    detailLevel = 1;
    s_t0 = t_frame_end = CYCLE;
    doomgeneric_Create(4, argv);
    for (;;)
        doomgeneric_Tick();
}
