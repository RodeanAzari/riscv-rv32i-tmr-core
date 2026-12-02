"""The data cache (rtl/cache/dcache.sv), alone, against its references.

Driven as the core drives it: an access is presented only in a cycle where
ready_o is high (the core gates dmem_re_o / dmem_we_o with its hold), and
completes in the next cycle with ready_o high; while ready_o is low the
request drops and the address stays. DDR is tb/cocotb/axi_mem.py's AXI4
slave, which checks the master's protocol every cycle and stalls at random.

What matters and why:
  - every load returns what the program last stored there (a shadow
    memory), DDR filled with random bytes first so a wrong line cannot pass
    as zeros: the core trusts the data port;
  - every access does what the reference cache (sw/doom/cache_model.c, the
    same code that chose the shape from Doom's accesses, loaded here) says:
    a hit takes exactly one stall cycle (the lookup, registered so it never
    reaches the core's hold: timing) and no bus traffic, a miss exactly one
    line read,
    a dirty victim exactly one line write first: the measured shape only
    holds if the RTL is that cache;
  - store then access to the same word back to back (the bypass register:
    the block RAM does not order the two);
  - a line's refill waits for its own write-back's B (DDR here commits a
    write only when it answers B, as AXI allows, so a read that overtakes
    it reads stale data);
  - write-backs reach DDR: reading 2 x the cache's size of other lines
    evicts everything (the software flush), and DDR then equals the shadow;
  - a second reset empties the cache (ready_o low one cycle per set, then
    every line misses), whatever the RAMs still hold;
  - an SLVERR sets err_o, err_clr_i clears it.

Shape from the environment (tb/cocotb/Makefile): DCACHE_BYTES, DCACHE_WAYS,
DCACHE_LINE; SEED reruns a seed.
"""

import ctypes
import os
import random
import subprocess
import tempfile

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer

from axi_mem import AxiMem, init_ports

BYTES = int(os.environ.get("DCACHE_BYTES", "32768"))
WAYS = int(os.environ.get("DCACHE_WAYS", "2"))
LINE = int(os.environ.get("DCACHE_LINE", "64"))
SETS = BYTES // (WAYS * LINE)
# Simulated time per test: about 4x the longest (test_random, 2.55 ms at the
# SoC's shape), so a cache or crossing that stops answering fails the test
# instead of hanging the run.
TIMEOUT_MS = 10
# dcache_cdc_tb only: the far clock's period (MIG's ui_clk, 81.25 MHz)
M_PERIOD_PS = int(os.environ.get("DCACHE_M_PERIOD_PS", "12308"))
BASE = 0x8000_0000
OFFS = 1 << 28
REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
HIT, MISS, MISS_WB = 0, 1, 2


class RefCache:
    """sw/doom/cache_model.c through ctypes: one compiled model, two users."""

    _lib = None

    def __init__(self):
        if RefCache._lib is None:
            so = os.path.join(tempfile.mkdtemp(), "libcache_model.so")
            subprocess.run(["cc", "-std=c11", "-O2", "-shared", "-fPIC", "-o", so,
                            os.path.join(REPO, "sw/doom/cache_model.c")], check=True)
            RefCache._lib = ctypes.CDLL(so)
        self.c = ctypes.create_string_buffer(4096)       # > sizeof(cache_t)
        assert RefCache._lib.cache_init(self.c, BYTES, WAYS, LINE) == 0

    def access(self, addr, store):
        return RefCache._lib.cache_access(self.c, ctypes.c_uint32(addr - BASE), int(store))


class Mem:
    def __init__(self):
        self.bytes = {}


def rng_for(dut):
    seed = int(os.environ.get("SEED", "1"))
    dut._log.info(f"random seed {seed} (rerun with SEED={seed})")
    return random.Random(seed)


def merge(old, new, strb):
    for i in range(4):
        if strb >> i & 1:
            old = (old & ~(0xFF << 8 * i)) | (new & (0xFF << 8 * i))
    return old


class Bench:
    def __init__(self, dut, rng, stall, b_delay=0, aw_last=False):
        self.dut, self.rng = dut, rng
        self.mem = Mem()
        # dcache_cdc_tb: the slave on the far side of the clock crossing
        self.cdc = hasattr(dut, "m_clk_i")
        self.axi = AxiMem(dut, self.mem, rng, stall=stall, commit_at_b=True,
                          b_delay=b_delay, aw_last=aw_last,
                          clk=dut.m_clk_i if self.cdc else None)
        self.shadow = {}                 # byte address -> value
        self.ref = RefCache()
        self.pending = None              # the access in MEM
        self.counts = dict(hit=0, miss=0, miss_wb=0, loads=0, stores=0, bypass=0)

    async def start(self):
        d = self.dut
        init_ports(d)
        d.req_i.value = 0
        d.we_i.value = 0
        d.addr_i.value = 0
        d.wdata_i.value = 0
        d.wstrb_i.value = 0
        d.err_clr_i.value = 0
        cocotb.start_soon(Clock(d.clk_i, 10, unit="ns").start())
        if self.cdc:
            cocotb.start_soon(self.far_clock())
        cocotb.start_soon(self.axi.run())
        await self.reset()

    async def far_clock(self):
        """The crossing's far clock (MIG's ui_clk, 81.25 MHz, by default),
        started off any edge of clk_i: no fixed phase between the two."""
        await Timer(3141, unit="ps")
        await Clock(self.dut.m_clk_i, M_PERIOD_PS, unit="ps").start()

    async def reset(self):
        """Reset, then count the cycles ready_o stays low: the set sweep.
        Through the crossing both its sides are reset, overlapping for
        several edges of each clock, as the FIFOs require."""
        d = self.dut
        d.rst_i.value = 1
        d.req_i.value = 0
        if self.cdc:
            d.m_rst_i.value = 1
            for _ in range(4):
                await RisingEdge(d.m_clk_i)
            await FallingEdge(d.m_clk_i)
            d.m_rst_i.value = 0
        for _ in range(2):
            await RisingEdge(d.clk_i)
        d.rst_i.value = 0
        self.pending = None
        low = 0
        while True:
            await FallingEdge(d.clk_i)
            if int(d.ready_o.value):
                break
            low += 1
        assert low == SETS, f"ready_o low {low} cycles after reset, expected {SETS} (one per set)"
        self.ref = RefCache()            # both empty

    def prefill(self, addrs):
        """Random bytes in DDR for every line an access touches."""
        for a in {a & ~(LINE - 1) for a in addrs}:
            for i in range(LINE):
                if a + i not in self.shadow:
                    v = self.rng.randrange(256)
                    self.mem.bytes[a + i] = v
                    self.shadow[a + i] = v

    def word(self, addr):
        return int.from_bytes(bytes(self.shadow.get(addr + i, 0) for i in range(4)), "little")

    async def run(self, accesses, idle=0.2):
        """accesses: (addr, store, data, strb) in program order."""
        d = self.dut
        todo = list(accesses)
        while todo or self.pending:
            await FallingEdge(d.clk_i)
            if not int(d.ready_o.value):
                d.req_i.value = 0         # the core holds: no request, same address
                d.we_i.value = 0
                d.wstrb_i.value = 0
                if self.pending:
                    self.pending["stall"] += 1
                continue
            if self.pending:
                self.complete(self.pending)
                self.pending = None
            if todo and self.rng.random() >= idle:
                addr, store, data, strb = todo.pop(0)
                d.req_i.value = 1
                d.we_i.value = int(store)
                d.addr_i.value = addr
                d.wdata_i.value = data if store else 0
                d.wstrb_i.value = strb if store else 0
                self.pending = dict(addr=addr, store=store, data=data, strb=strb, stall=0,
                                    want=self.ref.access(addr, store),
                                    ar=self.axi.stats["ar"], aw=self.axi.stats["aw"])
            else:
                d.req_i.value = 0         # EX holds something else: any address
                d.we_i.value = 0
                d.wstrb_i.value = 0
                d.addr_i.value = self.rng.randrange(1 << 32) & ~3

    def complete(self, p):
        d = self.dut
        ar = self.axi.stats["ar"] - p["ar"]
        aw = self.axi.stats["aw"] - p["aw"]
        what = f"{'store' if p['store'] else 'load'} 0x{p['addr']:08x}"
        want = p["want"]
        if want == HIT:
            assert p["stall"] == 1 and ar == 0 and aw == 0, \
                f"{what}: the reference hits, the cache stalled {p['stall']} cycles (1 expected), {ar} reads, {aw} writes"
            self.counts["hit"] += 1
        else:
            assert ar == 1, f"{what}: the reference misses, the cache read {ar} lines"
            assert aw == (1 if want == MISS_WB else 0), \
                f"{what}: the reference {'writes back' if want == MISS_WB else 'writes nothing'}, the cache wrote {aw} lines"
            self.counts["miss_wb" if want == MISS_WB else "miss"] += 1
        if p["store"]:
            new = merge(self.word(p["addr"]), p["data"], p["strb"])
            for i in range(4):
                self.shadow[p["addr"] + i] = new >> 8 * i & 0xFF
            self.counts["stores"] += 1
        else:
            got = int(d.rdata_o.value)
            exp = self.word(p["addr"])
            assert got == exp, f"{what}: read 0x{got:08x}, expected 0x{exp:08x}"
            self.counts["loads"] += 1
        assert not self.axi.errors, self.axi.errors[:3]

    def program(self, n, hot_tags=WAYS + 2, hot_sets=4, p_same=0.15, p_far=0.05):
        """Random loads and stores. Most fall on a few sets with more tags
        than ways (evictions, dirty and clean); some repeat the last word
        (the bypass); a few anywhere in the 256 MB."""
        rng = self.rng
        way_bytes = BYTES // WAYS
        tags = rng.sample(range(OFFS // way_bytes), hot_tags)
        sets = rng.sample(range(SETS), min(hot_sets, SETS))
        strbs = [0x1, 0x2, 0x4, 0x8, 0x3, 0xC, 0xF, 0xF]
        out, last = [], None
        for _ in range(n):
            r = rng.random()
            if last is not None and r < p_same:
                addr = last
                self.counts["bypass"] += 1
            elif r < p_same + p_far:
                addr = BASE + rng.randrange(OFFS) & ~3
            else:
                addr = (BASE + rng.choice(tags) * way_bytes + rng.choice(sets) * LINE
                        + rng.randrange(LINE // 4) * 4)
            store = rng.random() < 0.45
            out.append((addr, store, rng.randrange(1 << 32), rng.choice(strbs)))
            last = addr
        self.prefill(a for a, *_ in out)
        return out

    def evict_all(self):
        """Load one word of each of 2 x BYTES of other lines: with LRU every
        line of every set is replaced (the software flush)."""
        far = BASE + OFFS // 2
        accs = [(far + i * LINE, False, 0, 0) for i in range(2 * BYTES // LINE)]
        self.prefill(a for a, *_ in accs)
        return accs

    async def check_ddr(self):
        while not self.axi.idle():          # the last write-backs' B, and commit
            await FallingEdge(self.dut.clk_i)
        bad = [a for a, v in self.shadow.items() if self.mem.bytes.get(a, 0) != v]
        assert not bad, f"{len(bad)} bytes differ in DDR after eviction, first 0x{bad[0]:08x}"


@cocotb.test(timeout_time=TIMEOUT_MS, timeout_unit="ms")
async def test_random(dut):
    """Random programs, data and per-access behaviour checked, then flushed."""
    rng = rng_for(dut)
    b = Bench(dut, rng, stall=0.3)
    await b.start()
    await b.run(b.program(6000))
    await b.run(b.evict_all())
    await b.check_ddr()
    await b.run(b.program(3000, hot_tags=WAYS + 1, hot_sets=1), idle=0.0)
    await b.run(b.evict_all())
    await b.check_ddr()
    dut._log.info(f"{b.counts}, AXI {b.axi.stats}")
    assert b.counts["miss_wb"] > 50 and b.counts["miss"] > 50 and b.counts["hit"] > 1000, \
        f"the program did not exercise every outcome: {b.counts}"


@cocotb.test(timeout_time=TIMEOUT_MS, timeout_unit="ms")
async def test_slow_b(dut):
    """Write responses up to 200 cycles late, DDR written only then: a line
    evicted and wanted again soon must wait for its own B. Hot set, more
    tags than ways, so that happens often."""
    rng = rng_for(dut)
    b = Bench(dut, rng, stall=0.1, b_delay=200)
    await b.start()
    await b.run(b.program(3000, hot_tags=WAYS + 1, hot_sets=1, p_far=0.0), idle=0.0)
    await b.run(b.evict_all())
    await b.check_ddr()


@cocotb.test(timeout_time=TIMEOUT_MS, timeout_unit="ms")
async def test_aw_after_w(dut):
    """A slave that takes every W beat of a write-back before its AW: the
    cache is on to the refill by then, and AW must stay up until taken
    (formal found it dropping). Hot set, so write-backs are frequent."""
    rng = rng_for(dut)
    b = Bench(dut, rng, stall=0.2, aw_last=True)
    await b.start()
    await b.run(b.program(3000, hot_tags=WAYS + 1, hot_sets=1, p_far=0.0), idle=0.0)
    await b.run(b.evict_all())
    await b.check_ddr()
    assert b.counts["miss_wb"] > 50, f"too few write-backs: {b.counts}"


@cocotb.test(timeout_time=TIMEOUT_MS, timeout_unit="ms")
async def test_no_stall_slave(dut):
    """The same with a slave that never stalls: back-to-back beats."""
    rng = rng_for(dut)
    b = Bench(dut, rng, stall=0.0)
    await b.start()
    await b.run(b.program(4000), idle=0.0)
    await b.run(b.evict_all())
    await b.check_ddr()


@cocotb.test(timeout_time=TIMEOUT_MS, timeout_unit="ms")
async def test_reset_empties(dut):
    """After a second reset every line misses again, though the RAMs keep
    their contents."""
    rng = rng_for(dut)
    b = Bench(dut, rng, stall=0.2)
    await b.start()
    prog = [(BASE + i * LINE, False, 0, 0) for i in range(WAYS * SETS)]
    b.prefill(a for a, *_ in prog)
    await b.run(prog)
    await b.run(prog)                    # all hits now: checked per access
    assert b.counts["hit"] == len(prog)
    await b.reset()                      # the sweep's length is checked here
    b.counts["miss"] = 0
    await b.run(prog)
    assert b.counts["miss"] == len(prog), f"{b.counts['miss']} of {len(prog)} missed after reset"


@cocotb.test(timeout_time=TIMEOUT_MS, timeout_unit="ms")
async def test_bus_error(dut):
    """A refill from a failing page sets err_o; err_clr_i clears it."""
    rng = rng_for(dut)
    b = Bench(dut, rng, stall=0.1)
    await b.start()
    good = BASE + 0x1000
    b.prefill([good])
    await b.run([(good, False, 0, 0)])
    assert not int(dut.err_o.value), "err_o set by a good access"
    # A failing page: AxiMem answers SLVERR (and junk data, which the cache
    # keeps, as documented; the shadow is not checked for this load).
    d = dut
    bad = BASE + 0x0123_4000
    b.axi.holes.add(bad // 4096)
    await FallingEdge(d.clk_i)
    while not int(d.ready_o.value):
        await FallingEdge(d.clk_i)
    d.req_i.value, d.we_i.value, d.addr_i.value = 1, 0, bad
    await FallingEdge(d.clk_i)
    d.req_i.value = 0
    while not int(d.ready_o.value):
        await FallingEdge(d.clk_i)
    assert int(d.err_o.value), "err_o not set after an SLVERR refill"
    d.err_clr_i.value = 1
    await FallingEdge(d.clk_i)
    d.err_clr_i.value = 0
    await FallingEdge(d.clk_i)
    assert not int(d.err_o.value), "err_clr_i did not clear err_o"
