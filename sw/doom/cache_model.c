/* See cache_model.h. */
#include "cache_model.h"

#include <stdlib.h>
#include <string.h>

static int pow2(uint32_t v) { return v && !(v & (v - 1)); }

static uint32_t log2u(uint32_t v)
{
    uint32_t n = 0;
    while (v >>= 1)
        n++;
    return n;
}

int cache_init(cache_t *c, uint32_t bytes, uint32_t ways, uint32_t line)
{
    memset(c, 0, sizeof *c);
    if (!pow2(bytes) || !pow2(ways) || !pow2(line) || line < 4 || bytes < ways * line)
        return -1;
    c->bytes = bytes;
    c->ways = ways;
    c->line = line;
    c->sets = bytes / (ways * line);
    c->line_shift = log2u(line);
    c->set_bits = log2u(c->sets);
    c->set_mask = c->sets - 1;
    uint32_t n = c->sets * ways;
    c->tag = calloc(n, sizeof *c->tag);
    c->valid = calloc(n, 1);
    c->dirty = calloc(n, 1);
    c->used = calloc(n, sizeof *c->used);
    if (!c->tag || !c->valid || !c->dirty || !c->used) {
        cache_free(c);
        return -1;
    }
    return 0;
}

void cache_free(cache_t *c)
{
    free(c->tag);
    free(c->valid);
    free(c->dirty);
    free(c->used);
    memset(c, 0, sizeof *c);
}

int cache_access(cache_t *c, uint32_t addr, int store)
{
    uint32_t lineno = addr >> c->line_shift;
    uint32_t set = lineno & c->set_mask, tag = lineno >> c->set_bits;
    uint32_t base = set * c->ways;
    c->now++;
    if (store)
        c->stores++;
    else
        c->loads++;

    for (uint32_t w = 0; w < c->ways; w++) {
        uint32_t i = base + w;
        if (c->valid[i] && c->tag[i] == tag) {
            c->used[i] = c->now;
            c->dirty[i] |= (uint8_t)(store != 0);
            return CACHE_HIT;
        }
    }

    /* Miss: the victim is an invalid way if there is one (the lowest),
     * else the least recently used. */
    uint32_t v = base;
    for (uint32_t w = 0; w < c->ways; w++) {
        uint32_t i = base + w;
        if (!c->valid[i]) {
            v = i;
            break;
        }
        if (c->used[i] < c->used[v])
            v = i;
    }
    int r = CACHE_MISS;
    if (c->valid[v] && c->dirty[v]) {
        c->writebacks++;
        r = CACHE_MISS_WB;
    }
    if (store)
        c->store_misses++;
    else
        c->load_misses++;
    c->valid[v] = 1;
    c->tag[v] = tag;
    c->dirty[v] = (uint8_t)(store != 0);
    c->used[v] = c->now;
    return r;
}
