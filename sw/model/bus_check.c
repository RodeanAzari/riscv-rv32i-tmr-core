/* The C model's handling of addresses outside its memory (rv32i_iss.h):
 * without a bus every such access fails cleanly, the top of the address
 * space included (an address + size that wraps past 2^32 must not reach the
 * memory array); with a bus, loads and stores reach it in byte lanes, as the
 * SoC's data port presents them, and a bus error stops the instruction.
 *
 *   bus_check     exit status: the number of failed checks
 */
#include <stdio.h>

#include "rv32i_iss.h"

#define INSN_ADDR 0x100u                 /* each check runs one program here */

static int fails;

static void check(int ok, const char *what)
{
    if (!ok) {
        printf("FAIL %s\n", what);
        fails++;
    }
}

/* Encodings of the few instructions the checks need. */
static uint32_t lui(uint32_t rd, uint32_t hi20) { return hi20 << 12 | rd << 7 | 0x37; }
static uint32_t addi(uint32_t rd, uint32_t rs1, int32_t imm)
{
    return ((uint32_t)imm & 0xFFF) << 20 | rs1 << 15 | rd << 7 | 0x13;
}
static uint32_t load(uint32_t f3, uint32_t rd, uint32_t rs1, int32_t imm)
{
    return ((uint32_t)imm & 0xFFF) << 20 | rs1 << 15 | f3 << 12 | rd << 7 | 0x03;
}
static uint32_t store(uint32_t f3, uint32_t rs2, uint32_t rs1, int32_t imm)
{
    uint32_t i = (uint32_t)imm & 0xFFF;
    return (i >> 5) << 25 | rs2 << 20 | rs1 << 15 | f3 << 12 | (i & 31) << 7 | 0x23;
}
static uint32_t jalr(uint32_t rd, uint32_t rs1, int32_t imm)
{
    return ((uint32_t)imm & 0xFFF) << 20 | rs1 << 15 | rd << 7 | 0x67;
}
enum { LB = 0, LH = 1, LW = 2, LBU = 4, LHU = 5, SB = 0, SH = 1, SW = 2 };

/* Run n instructions from INSN_ADDR; the status of the last one. */
static int run(const uint32_t *prog, int n)
{
    for (int i = 0; i < n; i++)
        rv_mem_write32(INSN_ADDR + 4u * (uint32_t)i, prog[i]);
    rv_reset(INSN_ADDR);
    rv_rec_t r;
    int s = RV_OK;
    for (int i = 0; i < n && s == RV_OK; i++)
        s = rv_step(&r);
    return s;
}

/* A one-word bus at BUS_ADDR that records what reached it. */
#define BUS_ADDR 0x80000000u
static uint32_t bus_word, bus_mask, bus_wr_addr, bus_rd_addr, bus_calls, bus_fail;

static int bus_rd(uint32_t a, uint32_t *w)
{
    bus_calls++;
    bus_rd_addr = a;
    *w = bus_word;
    return a != BUS_ADDR || bus_fail;
}

static int bus_wr(uint32_t a, uint32_t w, uint32_t mask)
{
    bus_calls++;
    bus_wr_addr = a;
    bus_word = w;
    bus_mask = mask;
    return a != BUS_ADDR || bus_fail;
}

static void without_bus(void)
{
    rv_set_bus(NULL, NULL);
    /* x1 = 0xFFFFFFFC: address + 4 wraps to 0, which is not past the memory */
    uint32_t lw_top[] = { addi(1, 0, -4), load(LW, 2, 1, 0) };
    check(run(lw_top, 2) == RV_BAD_ADDR, "lw at 0xFFFFFFFC, no bus: RV_BAD_ADDR");
    uint32_t lb_top[] = { addi(1, 0, -1), load(LB, 2, 1, 0) };
    check(run(lb_top, 2) == RV_BAD_ADDR, "lb at 0xFFFFFFFF, no bus: RV_BAD_ADDR");
    uint32_t sw_top[] = { addi(1, 0, -4), store(SW, 0, 1, 0) };
    check(run(sw_top, 2) == RV_BAD_ADDR, "sw at 0xFFFFFFFC, no bus: RV_BAD_ADDR");
    uint32_t jump_top[] = { addi(1, 0, -4), jalr(0, 1, 0), addi(0, 0, 0) };
    check(run(jump_top, 3) == RV_BAD_ADDR, "fetch at 0xFFFFFFFC: RV_BAD_ADDR");

    /* the first address past the memory, and the last word in it */
    uint32_t lw_end[] = { lui(1, RV_MEM_BYTES >> 12), load(LW, 2, 1, 0) };
    check(run(lw_end, 2) == RV_BAD_ADDR, "lw at RV_MEM_BYTES, no bus: RV_BAD_ADDR");
    rv_mem_write32(RV_MEM_BYTES - 4, 0x12345678u);
    uint32_t lw_last[] = { lui(1, RV_MEM_BYTES >> 12), load(LW, 2, 1, -4) };
    check(run(lw_last, 2) == RV_OK && rv_reg(2) == 0x12345678u, "lw of the last word");
    uint32_t sw_end[] = { lui(1, RV_MEM_BYTES >> 12), store(SW, 0, 1, 0) };
    check(run(sw_end, 2) == RV_BAD_ADDR, "sw at RV_MEM_BYTES, no bus: RV_BAD_ADDR");
}

static void with_bus(void)
{
    rv_set_bus(bus_rd, bus_wr);
    bus_fail = 0;

    /* stores: x1 = BUS_ADDR, x2 = 0x89ABCDEF */
    uint32_t sb3[] = { lui(1, BUS_ADDR >> 12), lui(2, 0x89ABD), addi(2, 2, -0x211),
                       store(SB, 2, 1, 3) };
    check(run(sb3, 4) == RV_OK && bus_wr_addr == BUS_ADDR && bus_mask == 0x8
          && (bus_word >> 24) == 0xEF, "sb to byte 3: lane 3, mask 1000");
    uint32_t sh2[] = { lui(1, BUS_ADDR >> 12), lui(2, 0x89ABD), addi(2, 2, -0x211),
                       store(SH, 2, 1, 2) };
    check(run(sh2, 4) == RV_OK && bus_mask == 0xC && (bus_word >> 16) == 0xCDEF,
          "sh to bytes 2-3: lanes 2-3, mask 1100");
    uint32_t sw0[] = { lui(1, BUS_ADDR >> 12), lui(2, 0x89ABD), addi(2, 2, -0x211),
                       store(SW, 2, 1, 0) };
    check(run(sw0, 4) == RV_OK && bus_mask == 0xF && bus_word == 0x89ABCDEFu,
          "sw: all lanes, mask 1111");

    /* loads from the word 0x80FF7F01 */
    struct { uint32_t f3; int32_t off; uint32_t want; const char *what; } ld[] = {
        { LB, 3, 0xFFFFFF80u, "lb byte 3 sign-extends" },
        { LBU, 3, 0x00000080u, "lbu byte 3 zero-extends" },
        { LB, 1, 0x0000007Fu, "lb byte 1" },
        { LH, 2, 0xFFFF80FFu, "lh bytes 2-3 sign-extend" },
        { LHU, 2, 0x000080FFu, "lhu bytes 2-3 zero-extend" },
        { LW, 0, 0x80FF7F01u, "lw" },
    };
    for (unsigned i = 0; i < sizeof ld / sizeof ld[0]; i++) {
        bus_word = 0x80FF7F01u;
        uint32_t p[] = { lui(1, BUS_ADDR >> 12), load(ld[i].f3, 2, 1, ld[i].off) };
        check(run(p, 2) == RV_OK && bus_rd_addr == BUS_ADDR && rv_reg(2) == ld[i].want,
              ld[i].what);
    }

    /* a bus error stops the instruction: no register write */
    bus_fail = 1;
    uint32_t lw_err[] = { lui(1, BUS_ADDR >> 12), addi(2, 0, 5), load(LW, 2, 1, 0) };
    check(run(lw_err, 3) == RV_BAD_ADDR && rv_reg(2) == 5, "lw, bus error: RV_BAD_ADDR, x2 kept");
    uint32_t sw_err[] = { lui(1, BUS_ADDR >> 12), store(SW, 0, 1, 0) };
    check(run(sw_err, 2) == RV_BAD_ADDR, "sw, bus error: RV_BAD_ADDR");
    bus_fail = 0;

    /* memory below RV_MEM_BYTES never reaches the bus */
    bus_calls = 0;
    uint32_t local[] = { addi(1, 0, 0x400), store(SW, 1, 1, 0), load(LW, 2, 1, 0) };
    check(run(local, 3) == RV_OK && rv_reg(2) == 0x400 && bus_calls == 0,
          "in-memory accesses do not use the bus");
    rv_set_bus(NULL, NULL);
}

int main(void)
{
    rv_mem_clear();
    without_bus();
    with_bus();
    printf("bus_check: %s (%d failed)\n", fails ? "FAIL" : "pass", fails);
    return fails;
}
