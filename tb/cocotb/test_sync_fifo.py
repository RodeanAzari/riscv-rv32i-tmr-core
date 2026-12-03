"""Single-clock FIFO (rtl/periph/sync_fifo.sv) against a Python deque.

What matters: entries leave in the order they came, none lost or doubled;
full and empty are exact (a FIFO that says full holds DEPTH entries, one
that says empty holds none); a push while full and a pop while empty change
nothing; push and pop in one cycle work at every fill level, empty and full
included (a push while full is dropped even with a pop beside it: full_o
is what the caller saw); the read is registered (the popped entry is on rdata_o the next
cycle and stays there until the next pop); reset empties it.

Entries: sync_fifo (DEPTH 16), sync_fifo_d2 (DEPTH 2), from SYNC_FIFO_DEPTH.
"""

import os
import random
from collections import deque

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

DEPTH = int(os.environ.get("SYNC_FIFO_DEPTH", "16"))


async def start(dut):
    dut.rst_i.value = 1
    dut.push_i.value = 0
    dut.pop_i.value = 0
    dut.wdata_i.value = 0
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    for _ in range(2):
        await RisingEdge(dut.clk_i)
    await FallingEdge(dut.clk_i)
    dut.rst_i.value = 0


async def run(dut, rng, cycles, p_push, p_pop, model, last):
    """Random pushes and pops for some cycles, every cycle checked against the model."""
    for _ in range(cycles):
        assert int(dut.empty_o.value) == (len(model) == 0), f"empty_o wrong at {len(model)}"
        assert int(dut.full_o.value) == (len(model) == DEPTH), f"full_o wrong at {len(model)}"
        push, pop = rng.random() < p_push, rng.random() < p_pop
        data = rng.randrange(256)
        dut.push_i.value, dut.pop_i.value, dut.wdata_i.value = push, pop, data
        await RisingEdge(dut.clk_i)
        accept = push and len(model) < DEPTH       # full as it stood before the edge
        popped = model.popleft() if pop and model else None
        if accept:
            model.append(data)
        await FallingEdge(dut.clk_i)
        if popped is not None:
            last[0] = popped
        if last[0] is not None:
            assert int(dut.rdata_o.value) == last[0], \
                f"rdata_o {int(dut.rdata_o.value):#x}, expected {last[0]:#x}"


@cocotb.test()
async def test_random(dut):
    """Long random runs at fill rates that keep it near empty, near full, and between."""
    await start(dut)
    rng = random.Random(int(os.environ.get("SEED", "1")))
    model, last = deque(), [None]
    for p_push, p_pop in ((0.3, 0.7), (0.9, 0.2), (0.5, 0.5), (1.0, 1.0), (0.8, 0.8), (0.1, 0.9)):
        await run(dut, rng, 40 * DEPTH, p_push, p_pop, model, last)


@cocotb.test()
async def test_fill_drain_and_reset(dut):
    """Fill to full (pushes past it are dropped), drain to empty in order, reset empties."""
    await start(dut)
    for i in range(DEPTH + 3):
        dut.push_i.value, dut.wdata_i.value = 1, i
        await FallingEdge(dut.clk_i)
    dut.push_i.value = 0
    assert int(dut.full_o.value) == 1 and int(dut.empty_o.value) == 0
    got = []
    for _ in range(DEPTH + 2):
        dut.pop_i.value = 1
        await FallingEdge(dut.clk_i)
        dut.pop_i.value = 0
        got.append(int(dut.rdata_o.value))
        await FallingEdge(dut.clk_i)
        assert int(dut.rdata_o.value) == got[-1], "rdata_o moved without a pop"
    assert got[:DEPTH] == list(range(DEPTH)), f"drained {got[:DEPTH]}"
    assert got[DEPTH:] == [DEPTH - 1] * 2, "a pop while empty changed rdata_o"
    assert int(dut.empty_o.value) == 1
    # half fill, then reset
    for i in range(DEPTH // 2):
        dut.push_i.value, dut.wdata_i.value = 1, i
        await FallingEdge(dut.clk_i)
    dut.push_i.value = 0
    dut.rst_i.value = 1
    await FallingEdge(dut.clk_i)
    dut.rst_i.value = 0
    assert int(dut.empty_o.value) == 1 and int(dut.full_o.value) == 0, "reset left entries"
