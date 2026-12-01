/* Checks of the cache model (cache_model.h) on access sequences whose
 * outcome follows from the definitions alone: set-associative, LRU,
 * write-back, write-allocate.
 *
 *   cache_check     exit status: the number of failed checks
 */
#include <stdio.h>

#include "cache_model.h"

static int fails;

static void expect(cache_t *c, uint32_t addr, int store, int want, const char *what)
{
    int got = cache_access(c, addr, store);
    if (got != want) {
        printf("FAIL %s: %s %#x gave %d, expected %d\n",
               what, store ? "store" : "load", addr, got, want);
        fails++;
    }
}

static void check(int ok, const char *what)
{
    if (!ok) {
        printf("FAIL %s\n", what);
        fails++;
    }
}

enum { H = CACHE_HIT, M = CACHE_MISS, MW = CACHE_MISS_WB, LD = 0, ST = 1 };

int main(void)
{
    cache_t c;

    /* Direct-mapped, 64 B, 16 B lines: 4 sets; addresses 64 B apart conflict. */
    check(cache_init(&c, 64, 1, 16) == 0 && c.sets == 4, "1-way init: 4 sets");
    expect(&c, 0x00, LD, M, "dm cold");
    expect(&c, 0x0C, LD, H, "dm same line, last word");
    expect(&c, 0x10, LD, M, "dm next line, next set");
    expect(&c, 0x40, LD, M, "dm conflict evicts set 0");
    expect(&c, 0x00, LD, M, "dm evicted line misses");
    expect(&c, 0x10, LD, H, "dm set 1 untouched");
    expect(&c, 0x00, ST, H, "dm store hit");
    expect(&c, 0x40, LD, MW, "dm dirty victim written back");
    expect(&c, 0x00, LD, M, "dm clean victim (after write-back) not written back again");
    check(c.loads == 8 && c.stores == 1 && c.load_misses == 6 && c.store_misses == 0
          && c.writebacks == 1, "dm counters");
    cache_free(&c);

    /* 2-way, 64 B, 16 B lines: 2 sets; 0x00, 0x20, 0x40 all map to set 0. */
    check(cache_init(&c, 64, 2, 16) == 0 && c.sets == 2, "2-way init: 2 sets");
    expect(&c, 0x00, LD, M, "2w A");
    expect(&c, 0x20, LD, M, "2w B");
    expect(&c, 0x00, LD, H, "2w A again: B is now LRU");
    expect(&c, 0x40, LD, M, "2w C evicts B");
    expect(&c, 0x00, LD, H, "2w A kept");
    expect(&c, 0x20, LD, M, "2w B was evicted; evicts C (LRU)");
    expect(&c, 0x40, LD, M, "2w C was evicted");
    cache_free(&c);

    /* Write-allocate: a store miss brings the line in, dirty. */
    check(cache_init(&c, 64, 2, 16) == 0, "2-way init again");
    expect(&c, 0x04, ST, M, "wa store miss allocates");
    expect(&c, 0x08, LD, H, "wa then the line hits");
    expect(&c, 0x20, LD, M, "wa B");
    expect(&c, 0x40, LD, MW, "wa C evicts the dirty store line (LRU), written back");
    check(c.store_misses == 1 && c.writebacks == 1, "wa counters");
    cache_free(&c);

    /* 4-way LRU order: touch A B C D, then A, then E evicts B. */
    check(cache_init(&c, 256, 4, 16) == 0 && c.sets == 4, "4-way init: 4 sets");
    const uint32_t A = 0x000, B = 0x040, C = 0x080, D = 0x0C0, E = 0x100;
    expect(&c, A, LD, M, "4w A"); expect(&c, B, LD, M, "4w B");
    expect(&c, C, LD, M, "4w C"); expect(&c, D, LD, M, "4w D");
    expect(&c, A, LD, H, "4w A hit");
    expect(&c, E, LD, M, "4w E evicts B");
    expect(&c, A, LD, H, "4w A kept"); expect(&c, C, LD, H, "4w C kept");
    expect(&c, D, LD, H, "4w D kept"); expect(&c, E, LD, H, "4w E in");
    expect(&c, B, LD, M, "4w B gone");
    cache_free(&c);

    /* Bad shapes are refused. */
    check(cache_init(&c, 96, 1, 16) == -1, "size not a power of two refused");
    check(cache_init(&c, 64, 3, 16) == -1, "ways not a power of two refused");
    check(cache_init(&c, 64, 1, 2) == -1, "line under a word refused");
    check(cache_init(&c, 32, 4, 16) == -1, "smaller than one set refused");

    printf("cache_check: %s (%d failed)\n", fails ? "FAIL" : "pass", fails);
    return fails;
}
