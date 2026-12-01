/* A data cache, modelled by hits and misses only (no timing): set-associative,
 * least-recently-used replacement, write-back, write-allocate. It sees the
 * core's word accesses to DDR (sw/doom/doom_iss.c) and chooses, by Doom's
 * measured miss rates, the cache the SoC gets (buildplan section 7, step 3);
 * the RTL cache is then checked against it.
 *
 * A load or a store that misses fetches its whole line (write-allocate),
 * first writing back the victim if dirty; a store marks its line dirty.
 */
#ifndef CACHE_MODEL_H
#define CACHE_MODEL_H

#include <stdint.h>

typedef struct {
    uint32_t bytes, ways, line;          /* total size, ways, line length */
    uint32_t sets, line_shift, set_bits, set_mask;
    uint32_t *tag;                       /* [set * ways + way] */
    uint8_t  *valid, *dirty;
    uint64_t *used;                      /* last use, for LRU */
    uint64_t now;
    uint64_t loads, stores, load_misses, store_misses, writebacks;
} cache_t;

enum { CACHE_HIT = 0, CACHE_MISS = 1, CACHE_MISS_WB = 2 };

/* 0 on success; -1 if the sizes are not powers of two, or line < 4, or the
 * cache is smaller than one set. */
int  cache_init(cache_t *c, uint32_t bytes, uint32_t ways, uint32_t line);
void cache_free(cache_t *c);
int  cache_access(cache_t *c, uint32_t addr, int store);   /* a CACHE_* */

#endif
