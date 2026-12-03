/* The frame code (sw/doom/stream.c) against the viewer's decoder
 * (scripts/doom_viewer.py --check), natively: make doom-stream-check.
 *
 *   stream_check <frames out>   > packets
 *
 * Writes a run of test frames, raw, to <frames out>, and to stdout what the
 * board would send for them: a palette, then each frame as a packet ('K'
 * for the first and every eighth, 'F' against the frame before otherwise),
 * with console text between packets as Doom's printf puts it. The decoder
 * must give back every frame exactly, and the text.
 *
 * The frames are made to reach every case of the code: no change at all,
 * everything changed; runs of unchanged pairs, of equal-pixel pairs (Doom's
 * low detail) and of plain pairs, each shorter than, equal to and longer
 * than one operation holds (128, 64, 64), and broken by a single pair of
 * another kind; changes at the first and the last pair; pixel values 0x00,
 * 0x7F, 0x80 and 0xFF (the packet marker) everywhere; and the code's worst
 * case, equal and plain pairs alternating (80,000 bytes, under
 * STREAM_MAX_CODE), as an 'F' frame and as a 'K' one (frame 16).
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "stream.h"

static uint32_t rng = 12345;
static uint32_t rnd(void)
{
    rng ^= rng << 13;
    rng ^= rng >> 17;
    rng ^= rng << 5;
    return rng;
}

static uint8_t pix(void)
{
    static const uint8_t special[] = { 0x00, 0x7F, 0x80, 0xFF };
    return rnd() % 4 == 0 ? special[rnd() % 4] : (uint8_t)rnd();
}

static void put(uint8_t b) { putchar(b); }

/* Change n pairs from pair i: kind 0 equal pixels, 1 plain, 2 mixed. */
static void change(uint8_t *f, unsigned i, unsigned n, int kind)
{
    for (unsigned k = i; k < i + n && k < STREAM_PAIRS; k++) {
        uint8_t a = pix(), b = pix();
        int eq = kind == 0 || (kind == 2 && rnd() % 2);
        if (eq)
            b = a;
        else if (b == a)
            b = (uint8_t)(a + 1);
        if (f[2 * k] == a && f[2 * k + 1] == b)   /* make it a change */
            a = b = (uint8_t)(a + 3);
        f[2 * k] = a;
        f[2 * k + 1] = b;
    }
}

int main(int argc, char **argv)
{
    if (argc != 2) {
        fprintf(stderr, "usage: stream_check <frames out> > packets\n");
        return 2;
    }
    FILE *ff = fopen(argv[1], "wb");
    if (!ff) {
        perror(argv[1]);
        return 2;
    }
    static uint8_t cur[STREAM_PIXELS] __attribute__((aligned(4)));
    static uint8_t prev[STREAM_PIXELS] __attribute__((aligned(4)));
    static uint8_t code[STREAM_MAX_CODE];
    uint8_t pal[768];
    for (int i = 0; i < 768; i++)
        pal[i] = (uint8_t)(i * 7);
    stream_packet('P', pal, sizeof pal, put);

    const unsigned lens[] = { 1, 2, 63, 64, 65, 127, 128, 129, 300, STREAM_PAIRS };
    const unsigned nframes = 48;
    size_t max_code = 0;
    for (unsigned f = 0; f < nframes; f++) {
        if (f == 0) {
            change(cur, 0, STREAM_PAIRS, 2);
        } else if (f % 12 == 5) {
            /* nothing changes */
        } else if (f == 13 || f == 16) {
            /* the worst case: equal and plain pairs alternating, all changed */
            for (unsigned k = 0; k < STREAM_PAIRS; k++) {
                uint8_t a = (uint8_t)(cur[2 * k] + 1);
                cur[2 * k] = a;
                cur[2 * k + 1] = k % 2 ? (uint8_t)(a + 1) : a;
            }
        } else if (f % 12 == 9) {
            change(cur, 0, STREAM_PAIRS, f % 2);            /* everything */
        } else {
            for (int r = 0; r < 6; r++) {
                unsigned n = lens[rnd() % 10], i = rnd() % STREAM_PAIRS;
                change(cur, i, n, (int)(rnd() % 3));
                if (rnd() % 2)                               /* break a run with one pair */
                    change(cur, i + n / 2, 1, (int)(rnd() % 3));
            }
            change(cur, 0, 1, (int)(f % 3));
            change(cur, STREAM_PAIRS - 1, 1, (int)((f + 1) % 3));
        }
        int key = f % 8 == 0;
        size_t n = stream_encode(cur, prev, key, code);
        if (memcmp(prev, cur, sizeof cur) != 0) {
            fprintf(stderr, "stream_check: frame %u: the reference was not left equal to it\n", f);
            return 1;
        }
        if (n > STREAM_MAX_CODE) {
            fprintf(stderr, "stream_check: frame %u coded to %zu bytes, over %d\n", f, n, STREAM_MAX_CODE);
            return 1;
        }
        if (n > max_code)
            max_code = n;
        stream_packet(key ? 'K' : 'F', code, n, put);
        printf("text after frame %u\n", f);
        fwrite(cur, 1, sizeof cur, ff);
    }
    fclose(ff);
    fprintf(stderr, "stream_check: %u frames, largest code %zu bytes (limit %d)\n",
            nframes, max_code, STREAM_MAX_CODE);
    return 0;
}
