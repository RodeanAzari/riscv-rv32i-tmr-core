"""UART transmitter with a FIFO (rtl/periph/uart_tx_fifo.sv), 8 bytes deep here.

What matters: every byte handed over goes out, in order, each frame with
uart_tx's exact bit timing (test_uart_tx.receive checks each bit's length to
the clock); a burst leaves back to back, so the line runs at its full rate
(at most a few clocks between a stop bit and the next start bit); ready_o
is room in the FIFO, low only when full; a byte offered while full is
dropped and nothing else is lost.
"""

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

from test_uart_tx import CLK_PERIOD_NS, CLKS_PER_BIT, receive

DEPTH = 8


async def start(dut):
    dut.valid_i.value = 0
    dut.data_i.value = 0
    dut.rst_i.value = 1
    cocotb.start_soon(Clock(dut.clk_i, CLK_PERIOD_NS, unit="ns").start())
    for _ in range(2):
        await RisingEdge(dut.clk_i)
    await FallingEdge(dut.clk_i)
    dut.rst_i.value = 0


async def collect(dut, n, gaps):
    got = []
    for _ in range(n):
        idle = 0
        while dut.tx_o.value:
            await RisingEdge(dut.clk_i)
            idle += 1
        if got:
            gaps.append(idle)
        got.append(await receive(dut))
    return got


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def test_burst_back_to_back(dut):
    """Bytes offered as fast as ready_o allows: all out, in order, no idle between frames."""
    await start(dut)
    assert int(dut.ready_o.value) == 1 and int(dut.tx_o.value) == 1
    data = [random.randrange(256) for _ in range(5 * DEPTH)] + [0x00, 0xFF]
    gaps = []
    rx = cocotb.start_soon(collect(dut, len(data), gaps))
    saw_full = False
    for b in data:
        while not dut.ready_o.value:
            saw_full = True
            await FallingEdge(dut.clk_i)
        dut.data_i.value, dut.valid_i.value = b, 1
        await FallingEdge(dut.clk_i)
        dut.valid_i.value = 0
    got = await rx
    assert got == data
    assert saw_full, "the burst never filled the FIFO"
    # receive() returns at the stop bit's end; the next start bit follows at once
    assert max(gaps) <= 3, f"idle clocks between frames: {sorted(set(gaps))}"
    await FallingEdge(dut.clk_i)
    assert int(dut.ready_o.value) == 1


@cocotb.test(timeout_time=20, timeout_unit="ms")
async def test_full_drops_offered_byte(dut):
    """While full, an offered byte is dropped; the bytes already taken all go out."""
    await start(dut)
    got = []

    async def listen():
        while True:
            while dut.tx_o.value:
                await RisingEdge(dut.clk_i)
            got.append(await receive(dut))

    rx = cocotb.start_soon(listen())
    taken = []
    while dut.ready_o.value:                  # fill: the line takes one, the FIFO DEPTH
        dut.data_i.value, dut.valid_i.value = 0x40 + len(taken), 1
        taken.append(0x40 + len(taken))
        await FallingEdge(dut.clk_i)
    assert DEPTH <= len(taken) <= DEPTH + 1, f"took {len(taken)} before full"
    dut.data_i.value = 0xEE                   # offered while full, for several cycles
    for _ in range(5):
        assert not dut.ready_o.value
        await FallingEdge(dut.clk_i)
    dut.valid_i.value = 0
    for _ in range((len(taken) + 2) * 10 * CLKS_PER_BIT):
        await RisingEdge(dut.clk_i)
    rx.cancel()
    assert got == taken, f"{[hex(x) for x in got]} != {[hex(x) for x in taken]}"
