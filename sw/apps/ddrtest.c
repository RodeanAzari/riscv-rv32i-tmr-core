/* DDR self-test (Doom finale, step 3): the core's loads and stores to DDR
 * through the data cache (rtl/cache/dcache.sv), and the DMA engine's copies
 * to and from DDR, on a SoC built with DDR_EN. Run by tb/cocotb/test_ddr.py
 * with a memory model behind the clock crossing, and on the board as its
 * memory test.
 *
 *   1. address lines: a distinct word at offset 0 and at every power of
 *      two up to 128 MB, through DDR (the cache evicted between), so a
 *      stuck, shorted or missing address bit shows as a word overwritten;
 *      the parts below overwrite the low ones afterwards
 *   2. walk: a word pattern over 128 KiB (4 x the cache) written, then read
 *      back; every line is missed, half of them evicted dirty
 *   3. bytes: byte stores over 48 KiB, half-word stores over part of it,
 *      read back as words (the strobes, merged into refilled lines)
 *   4. conflict: four lines of one set (two ways), stored and loaded in
 *      turn, and a store followed at once by a load of the same word
 *   5. DMA: RAM -> DDR, DDR -> DDR, DDR -> RAM, with the cache evicted
 *      around each (no coherency: software's job, dcache.sv)
 *   6. with DDRTEST_FULL (the board's build, ddrtest_full.bin; too slow
 *      to simulate): every word of the 256 MB, a pattern then its inverse
 *   7. BUSERR still clear
 *
 * Prints one line per part and "ddrtest: N/N ok". Ends with the cache
 * evicted, so DDR holds every word written: the test reads the walk's
 * region back from its memory model.
 */
#include "dma.h"
#include "io.h"

#define DDR_W(off)  (*(volatile uint32_t *)(DDR_BASE + (off)))
#define DDR_H(off)  (*(volatile uint16_t *)(DDR_BASE + (off)))
#define DDR_B(off)  (*(volatile uint8_t *)(DDR_BASE + (off)))

#define CACHE_BYTES 32768u
#define WAY_BYTES   16384u           /* two ways: lines this far apart share a set */

#define WALK_OFF    0x000000u
#define WALK_BYTES  0x20000u
#define BYTE_OFF    0x040000u
#define BYTE_BYTES  0xC000u
#define HALF_BYTES  0x4000u
#define CONF_OFF    0x080000u        /* + k x WAY_BYTES, k = 0..3 */
#define DMA_OFF     0x0C0000u        /* written by the DMA from RAM */
#define DMA2_OFF    0x0D0000u        /* written by the DMA from DDR */
#define EVICT_OFF   0x110000u        /* read only, to evict the cache; not a
                                        * power of two: lines() must miss there */
#define COPY        2048u
#define DDR_BITS    28u              /* 256 MB */
#define DDR_BYTES   (1u << DDR_BITS)

#define RING_SIZE 4
static volatile struct dma_desc ring[RING_SIZE] __attribute__((aligned(DMAENG_RING_ALIGN)));
static uint32_t ram_buf[COPY / 4];
static struct dma dma;
static uint32_t passed, total;

static void check(int ok, const char *what)
{
    total++;
    if (ok)
        passed++;
    else
        printf_("ddrtest: FAIL %s\r\n", what);
}

/* the walk's word at a DDR address; test_ddr.py computes the same */
static uint32_t pattern(uint32_t a)
{
    return a ^ ((a << 13) | (a >> 19)) ^ 0x5A5A0F0Fu;
}

/* the byte part's expected byte at offset i: the half-word pass's where it
 * wrote (every other half-word below HALF_BYTES), else the byte pass's */
static uint8_t byte_pass(uint32_t i) { return (uint8_t)((i ^ (i >> 8)) + 3u); }
static uint16_t half_pass(uint32_t i) { return (uint16_t)((i << 3) ^ 0xBEEFu); }
static uint8_t byte_expected(uint32_t i)
{
    if (i < HALF_BYTES && (i & 2u)) {
        uint16_t h = half_pass(i & ~1u);
        return (i & 1u) ? (uint8_t)(h >> 8) : (uint8_t)h;
    }
    return byte_pass(i);
}

/* read 2 x the cache's size of lines nothing else uses: every set's ways
 * are replaced, dirty lines written back (dcache.sv, coherency) */
static uint32_t evict(void)
{
    uint32_t sum = 0;
    for (uint32_t o = 0; o < 2u * CACHE_BYTES; o += 64u)
        sum += DDR_W(EVICT_OFF + o);
    return sum;
}

static void lines(void)
{
    DDR_W(0) = 0xA0000000u;
    for (uint32_t b = 2; b < DDR_BITS; b++)
        DDR_W(1u << b) = 0xA0000000u | b;
    evict();
    uint32_t bad = DDR_W(0) != 0xA0000000u;
    for (uint32_t b = 2; b < DDR_BITS; b++)
        if (DDR_W(1u << b) != (0xA0000000u | b))
            bad++;
    check(bad == 0, "lines");
    printf_("ddrtest: address lines 2-%u, %u bad\r\n", DDR_BITS - 1u, bad);
}

#ifdef DDRTEST_FULL
/* every word: pattern(a), then its inverse (each bit both ways) */
static void full(void)
{
    uint32_t bad = 0;
    for (uint32_t inv = 0; inv < 2u; inv++) {
        uint32_t x = inv ? 0xFFFFFFFFu : 0u;
        uint32_t t0 = CYCLE;
        for (uint32_t o = 0; o < DDR_BYTES; o += 4u)
            DDR_W(o) = pattern(DDR_BASE + o) ^ x;
        uint32_t t_wr = CYCLE - t0;
        t0 = CYCLE;
        for (uint32_t o = 0; o < DDR_BYTES; o += 4u)
            if (DDR_W(o) != (pattern(DDR_BASE + o) ^ x))
                bad++;
        printf_("ddrtest: full %u MiB%s, write %u cycles, read %u cycles\r\n",
                DDR_BYTES >> 20, inv ? " inverted" : "", t_wr, CYCLE - t0);
    }
    check(bad == 0, "full");
    printf_("ddrtest: full, %u bad\r\n", bad);
}
#endif

static void walk(void)
{
    uint32_t t0 = CYCLE;
    for (uint32_t o = 0; o < WALK_BYTES; o += 4u)
        DDR_W(WALK_OFF + o) = pattern(DDR_BASE + WALK_OFF + o);
    uint32_t t_wr = CYCLE - t0;

    uint32_t bad = 0;
    t0 = CYCLE;
    for (uint32_t o = 0; o < WALK_BYTES; o += 4u)
        if (DDR_W(WALK_OFF + o) != pattern(DDR_BASE + WALK_OFF + o))
            bad++;
    uint32_t t_rd = CYCLE - t0;
    check(bad == 0, "walk");
    printf_("ddrtest: walk %u KiB, %u bad, write %u cycles, read %u cycles\r\n",
            WALK_BYTES / 1024u, bad, t_wr, t_rd);
}

static void bytes(void)
{
    for (uint32_t i = 0; i < BYTE_BYTES; i++)
        DDR_B(BYTE_OFF + i) = byte_pass(i);
    for (uint32_t i = 2; i < HALF_BYTES; i += 4u)
        DDR_H(BYTE_OFF + i) = half_pass(i);

    uint32_t bad = 0;
    for (uint32_t i = 0; i < BYTE_BYTES; i += 4u) {
        uint32_t want = (uint32_t)byte_expected(i)
                      | (uint32_t)byte_expected(i + 1u) << 8
                      | (uint32_t)byte_expected(i + 2u) << 16
                      | (uint32_t)byte_expected(i + 3u) << 24;
        if (DDR_W(BYTE_OFF + i) != want)
            bad++;
    }
    check(bad == 0, "bytes");
    printf_("ddrtest: bytes %u KiB, %u bad\r\n", BYTE_BYTES / 1024u, bad);
}

static void conflict(void)
{
    uint32_t bad = 0;
    for (uint32_t r = 0; r < 64u; r++) {
        /* four lines of one set, each stored then the set's others loaded */
        for (uint32_t k = 0; k < 4u; k++) {
            uint32_t o = CONF_OFF + k * WAY_BYTES + ((r & 15u) << 2);
            DDR_W(o) = (r << 8) | k;
            if (DDR_W(o) != ((r << 8) | k))       /* the next access: the bypass */
                bad++;
        }
        for (uint32_t k = 0; k < 4u; k++) {
            uint32_t o = CONF_OFF + k * WAY_BYTES + ((r & 15u) << 2);
            if (DDR_W(o) != ((r << 8) | k))
                bad++;
        }
        /* a byte store, then the whole word at once */
        uint32_t o = CONF_OFF + ((r & 15u) << 2);
        DDR_B(o + (r & 3u)) = 0xA5;
        uint32_t want = ((r << 8) & ~(0xFFu << (8u * (r & 3u)))) | (0xA5u << (8u * (r & 3u)));
        if (DDR_W(o) != want)
            bad++;
    }
    check(bad == 0, "conflict");
    printf_("ddrtest: conflict 64 rounds, %u bad\r\n", bad);
}

static int copy(const void *src, void *dst, uint32_t len)
{
    int slot = dma_submit(&dma, src, dst, len, DMAENG_DESC_LAST);
    dma_ring(&dma);
    return dma_wait(&dma, slot) == DMAENG_ERR_OK;
}

static void dma_part(void)
{
    uint32_t bad = 0, ok = 1;

    /* RAM -> DDR, then read through the cache, which never held those lines */
    for (uint32_t i = 0; i < COPY / 4u; i++)
        ram_buf[i] = ~pattern(i);
    evict();
    ok &= copy(ram_buf, (void *)(DDR_BASE + DMA_OFF), COPY);
    evict();
    for (uint32_t i = 0; i < COPY / 4u; i++)
        if (DDR_W(DMA_OFF + 4u * i) != ~pattern(i))
            bad++;

    /* DDR -> DDR: the walk's first lines, written back by the eviction */
    evict();
    ok &= copy((void *)(DDR_BASE + WALK_OFF), (void *)(DDR_BASE + DMA2_OFF), COPY);
    evict();
    for (uint32_t o = 0; o < COPY; o += 4u)
        if (DDR_W(DMA2_OFF + o) != pattern(DDR_BASE + WALK_OFF + o))
            bad++;

    /* DDR -> RAM */
    for (uint32_t i = 0; i < COPY / 4u; i++)
        ram_buf[i] = 0;
    ok &= copy((void *)(DDR_BASE + DMA2_OFF), ram_buf, COPY);
    for (uint32_t i = 0; i < COPY / 4u; i++)
        if (ram_buf[i] != pattern(DDR_BASE + WALK_OFF + 4u * i))
            bad++;

    check(ok && bad == 0, "dma");
    printf_("ddrtest: dma 3 copies of %u B, status %s, %u bad\r\n", COPY, ok ? "ok" : "ERR", bad);
}

int main(void)
{
    printf_("ddrtest: DDR at 0x%x\r\n", DDR_BASE);
    if (dma_init(&dma, ring, RING_SIZE) != 0) {
        printf_("ddrtest: no DMA engine\r\n");
        return 1;
    }
    lines();
    walk();
    bytes();
    conflict();
    dma_part();
#ifdef DDRTEST_FULL
    full();
#endif
    check(BUSERR == 0, "buserr");
    evict();
    printf_("ddrtest: %u/%u ok\r\n", passed, total);
    return 0;
}
