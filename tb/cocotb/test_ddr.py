"""DDR on the whole SoC (soc DDR_EN, the Doom finale's step 3).

The RAM starts with the bootloader and sw/apps/ddrtest.c saved
(sw/build/boot_ddr_sim.hex), reached with r. The SoC is built with DDR_EN
and without the accelerator (ACCEL_EN = 0), the memory system Doom runs on.
Its ddr_* AXI4 master is served by axi_mem.py on a clock of its own,
unrelated to the core's, where MIG will be.

What matters and why:
  - the path core -> data cache -> crossbar -> clock crossing -> DDR works
    end to end, with the core held on every miss: ddrtest checks every word
    it reads back, and this test independently reads the walk's 128 KiB out
    of the memory model once ddrtest has evicted the cache, so a cache that
    returned the right data but never wrote it back still fails;
  - the DMA engine reaches DDR through the same crossbar slave;
  - every address line: a word at each power of two up to 128 MB, read back
    from DDR after an eviction (the memory model is sparse, so 256 MB costs
    nothing here);
  - the slave is a hard one: random stalls on every channel, writes
    committed only at B (a read that overtakes a write sees old data), B
    delayed, and axi_mem.py checks the AXI rules the cache and DMA must keep.
"""

import os
import random
import re

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, Timer

from axi_mem import AxiMem, init_ports
from test_demo import CLK_PERIOD_NS, CLKS_PER_BIT, uart_out

# The board's ratio, MIG's ui_clk 81.25 MHz to the core's 100, kept at the
# simulation's 50 MHz core clock (rounded to even picoseconds: cocotb
# splits the period in two halves).
DDR_PERIOD_PS = 2 * round(CLK_PERIOD_NS * 1000 * 100 / 81.25 / 2)
DDR_BASE = 0x8000_0000
WALK_BYTES = 0x20000      # sw/apps/ddrtest.c, WALK_OFF = 0


def pattern(a):
    """ddrtest.c's walk word at DDR address a."""
    rot = ((a << 13) | (a >> 19)) & 0xFFFF_FFFF
    return a ^ rot ^ 0x5A5A_0F0F


class Mem:
    def __init__(self):
        self.bytes = {}


@cocotb.test()
async def test_ddrtest(dut):
    seed = int(os.environ.get("SEED", "1"))
    dut._log.info(f"random seed {seed} (rerun with SEED={seed})")
    mem = Mem()
    axi = AxiMem(dut, mem, random.Random(seed), stall=0.3, commit_at_b=True, b_delay=8,
                 clk=dut.clk_ddr_i, prefix="ddr_")
    init_ports(dut, prefix="ddr_")

    out = []
    cocotb.start_soon(Clock(dut.clk_i, CLK_PERIOD_NS, unit="ns").start())

    async def ddr_clock():
        await Timer(3141, unit="ps")      # no fixed phase to clk_i
        await Clock(dut.clk_ddr_i, DDR_PERIOD_PS, unit="ps").start()

    cocotb.start_soon(ddr_clock())
    cocotb.start_soon(axi.run())
    dut.uart_rx_i.value = 1
    dut.rst_i.value = 1
    await ClockCycles(dut.clk_i, 5)
    await FallingEdge(dut.clk_i)
    dut.rst_i.value = 0
    cocotb.start_soon(uart_out(dut, out))

    async def expect(text, cycles=20_000_000):
        for _ in range(0, cycles, 2000):
            if text in "".join(out):
                return "".join(out)
            assert not axi.errors, f"AXI rule broken: {axi.errors[:3]}"
            await ClockCycles(dut.clk_i, 2000)
        raise AssertionError(f"waited for {text!r}; output was {''.join(out)[-800:]!r}")

    await expect("or r to rerun the last one\r\n")
    for bit in [0] + [(ord("r") >> i) & 1 for i in range(8)] + [1]:
        dut.uart_rx_i.value = bit
        await ClockCycles(dut.clk_i, CLKS_PER_BIT)
    text = await expect(" ok\r\n")
    dut._log.info("\n" + text[text.index("ddrtest:"):])

    summary = re.search(r"ddrtest: (\d+)/(\d+) ok", text)
    assert summary and summary[1] == summary[2], f"ddrtest failed:\n{text}"
    assert int(summary[2]) == 6, "ddrtest ran a different number of checks than it has"
    assert "FAIL" not in text
    assert not axi.errors, f"AXI rule broken: {axi.errors[:3]}"

    # ddrtest ends with the cache evicted: DDR itself holds the walk
    bad = []
    for o in range(0, WALK_BYTES, 4):
        word = int.from_bytes(bytes(mem.bytes.get(o + i, 0) for i in range(4)), "little")
        if word != pattern(DDR_BASE + o):
            bad.append(o)
    assert not bad, (f"{len(bad)} walk words wrong in DDR, first at offset 0x{bad[0]:x}")
    dut._log.info(f"DDR traffic: {axi.stats}")
