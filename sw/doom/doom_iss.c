/* Doom's RV32IM firmware on the project's C ISA model (sw/model/), standing
 * in for the SoC: the reference the board's frames must equal.
 *
 *   doom_iss [-cache <bytes>:<ways>:<line>[,...]] <doom.bin> <doom1.wad>
 *
 * The flat image loads at 0x1000 into model memory (block RAM); DDR is an
 * array behind the model's bus (sw/doom/doom_soc.h), with the WAD at
 * WAD_BASE. Of the I/O registers (sw/lib/soc.h): UART TX goes to stdout,
 * UART status always reads TX ready, CYCLE reads the instructions retired so
 * far (mod 2^32), LED writes are ignored. Any other access outside the two
 * memories stops the run.
 *
 * At the end, on stderr: the instructions retired in all, and per frame
 * (counted from one "frame" line's end to the next), and how the run ended.
 * The exit status is 0 only for the firmware's exit (EBREAK, status in a0).
 *
 * -cache feeds every load and store to DDR to each cache listed
 * (cache_model.h) and prints, per cache, its misses and write-backs over the
 * whole run and over frames 1 onward (start-up excluded).
 */
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "cache_model.h"
#include "doom_soc.h"
#include "rv32i_iss.h"
#include "soc.h"

#define LOAD_ADDR    0x1000u
#define INSN_EBREAK  0x00100073u
#define ADDR(reg)    ((uint32_t)(uintptr_t)&(reg))   /* a register's address, from soc.h */

static uint8_t *ddr;
static uint64_t instret;

#define MAX_CACHES 64
static cache_t caches[MAX_CACHES], at_frame1[MAX_CACHES];  /* at_frame1: counts at frame 0's end */
static int ncaches;
static uint64_t instret_frame1;

static void caches_see(uint32_t a, int store)
{
    for (int i = 0; i < ncaches; i++)
        cache_access(&caches[i], a, store);
}

/* Frame accounting from the console's lines. */
static char line[64];
static unsigned line_len;
static uint64_t frames, first_frame_end, last_frame_end, max_frame;

static void console(uint8_t c)
{
    putchar(c);
    if (c != '\n') {
        if (line_len < sizeof line - 1)
            line[line_len++] = (char)c;
        return;
    }
    line[line_len] = 0;
    line_len = 0;
    if (strncmp(line, "frame ", 6) == 0) {
        uint64_t n = instret - last_frame_end;
        if (frames == 0) {                  /* frame 0 carries the start-up */
            first_frame_end = instret;
            for (int i = 0; i < ncaches; i++)
                at_frame1[i] = caches[i];   /* the counters; the arrays are shared */
            instret_frame1 = instret;
        }
        else if (n > max_frame)
            max_frame = n;
        frames++;
        last_frame_end = instret;
    }
}

static int in_ddr(uint32_t a) { return a >= DDR_BASE && a - DDR_BASE < DDR_BYTES; }

static int bus_rd(uint32_t a, uint32_t *w)
{
    if (in_ddr(a)) {
        caches_see(a, 0);
        memcpy(w, ddr + (a - DDR_BASE), 4);     /* little-endian host */
        return 0;
    }
    if (a == ADDR(UART_ST))
        *w = UART_TX_READY;
    else if (a == ADDR(CYCLE))
        *w = (uint32_t)instret;
    else if (a == ADDR(UART_TX) || a == ADDR(LED))
        *w = 0;
    else
        return 1;
    return 0;
}

static int bus_wr(uint32_t a, uint32_t w, uint32_t mask)
{
    if (in_ddr(a)) {
        caches_see(a, 1);
        for (int i = 0; i < 4; i++)
            if (mask >> i & 1)
                ddr[a - DDR_BASE + i] = (uint8_t)(w >> (8 * i));
        return 0;
    }
    if (a == ADDR(UART_TX)) {
        if (mask & 1)
            console((uint8_t)w);
        return 0;
    }
    return a == ADDR(LED) ? 0 : 1;
}

static long load(const char *path, uint8_t *dst, long max)
{
    FILE *f = fopen(path, "rb");
    if (!f) {
        fprintf(stderr, "doom_iss: cannot open %s\n", path);
        exit(2);
    }
    long n = (long)fread(dst, 1, (size_t)max + 1, f);
    fclose(f);
    if (n > max) {
        fprintf(stderr, "doom_iss: %s is over %ld bytes\n", path, max);
        exit(2);
    }
    return n;
}

static void parse_caches(const char *list)
{
    for (const char *p = list; *p; ) {
        unsigned b, w, l;
        int n;
        if (ncaches == MAX_CACHES || sscanf(p, "%u:%u:%u%n", &b, &w, &l, &n) != 3
            || cache_init(&caches[ncaches], b, w, l)) {
            fprintf(stderr, "doom_iss: bad cache in -cache list at \"%s\"\n", p);
            exit(2);
        }
        ncaches++;
        p += n;
        if (*p == ',')
            p++;
    }
}

static void report_caches(void)
{
    for (int i = 0; i < ncaches; i++) {
        const cache_t *c = &caches[i], *f = &at_frame1[i];
        uint64_t acc = c->loads + c->stores, miss = c->load_misses + c->store_misses;
        uint64_t facc = acc - (f->loads + f->stores);
        uint64_t fmiss = miss - (f->load_misses + f->store_misses);
        fprintf(stderr, "cache %u:%u:%u  run: %" PRIu64 " accesses (%" PRIu64 " stores), "
                "%" PRIu64 " misses (%" PRIu64 " stores), %" PRIu64 " write-backs  "
                "frames 1+: %" PRIu64 " accesses, %" PRIu64 " misses, %" PRIu64
                " write-backs, %" PRIu64 " instructions\n",
                c->bytes, c->ways, c->line, acc, c->stores, miss, c->store_misses,
                c->writebacks, facc, fmiss, c->writebacks - f->writebacks,
                instret - instret_frame1);
    }
}

int main(int argc, char **argv)
{
    if (argc == 5 && strcmp(argv[1], "-cache") == 0) {
        parse_caches(argv[2]);
        argv += 2;
        argc -= 2;
    }
    if (argc != 3) {
        fprintf(stderr, "usage: doom_iss [-cache <bytes>:<ways>:<line>[,...]] <doom.bin> <doom1.wad>\n");
        return 2;
    }
    ddr = calloc(DDR_BYTES, 1);
    uint8_t *img = calloc(RV_MEM_BYTES, 1);
    if (!ddr || !img) {
        fprintf(stderr, "doom_iss: out of memory\n");
        return 2;
    }

    long n = load(argv[1], img, RV_MEM_BYTES - LOAD_ADDR);
    rv_mem_clear();
    for (long i = 0; i < n; i += 4) {
        uint32_t w;
        memcpy(&w, img + i, 4);
        rv_mem_write32(LOAD_ADDR + (uint32_t)i, w);
    }
    uint32_t wad_off = WAD_BASE - DDR_BASE;
    uint32_t wad_len = (uint32_t)load(argv[2], ddr + wad_off + 4, DDR_BYTES - wad_off - 4);
    memcpy(ddr + wad_off, &wad_len, 4);

    rv_set_m(1);
    rv_set_bus(bus_rd, bus_wr);
    rv_reset(LOAD_ADDR);
    rv_rec_t r;
    int s;
    while ((s = rv_step(&r)) == RV_OK)
        instret++;
    fflush(stdout);

    int ok = s == RV_HALTED && r.insn == INSN_EBREAK;
    if (ok) {
        instret++;
        fprintf(stderr, "doom_iss: exit(%d) after %" PRIu64 " instructions\n",
                (int32_t)rv_reg(10), instret);
    } else {
        fprintf(stderr, "doom_iss: stopped, status %d at pc %#x insn %#010x "
                "(rs1 %#x), after %" PRIu64 " instructions\n",
                s, r.pc_rdata, r.insn, r.rs1_rdata, instret);
    }
    if (frames > 1)
        fprintf(stderr, "doom_iss: %" PRIu64 " frames; frames 1-%" PRIu64 ": %.0f "
                "instructions per frame on average, %" PRIu64 " at most\n",
                frames, frames - 1,
                (double)(last_frame_end - first_frame_end) / (double)(frames - 1), max_frame);
    report_caches();
    return ok ? 0 : 1;
}
