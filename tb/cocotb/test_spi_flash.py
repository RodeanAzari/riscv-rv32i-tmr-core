"""SPI flash master (rtl/periph/spi_flash.sv) against a model of an SPI NOR flash.

The model is written from the flash's datasheet behaviour (the Arty's
S25FL128S / N25Q128, which agree on all of it), not from the RTL:
  - mode 0: SCK is low whenever CS# changes; the flash samples MOSI on SCK's
    rising edge, MSB first, and changes MISO after SCK's falling edge;
  - READ (0x03): a 24-bit address, then the bytes from it onward, the first
    bit driven after the falling edge that ends the address, wrapping at the
    end of the 16 MB array, for as long as CS# stays low;
  - CS# high ends any command; clocks with CS# high do nothing; any other
    command is ignored (the model drives garbage).
The model checks the master's side of each rule it relies on (SCK low at
CS# edges, MOSI steady from one SCK half period before the rising edge
to the next falling edge, each SCK phase exactly HALF clocks). MISO is
random garbage until the flash drives a bit and for D clock cycles after
each falling edge (its clock-to-output, scaled to cycles): the master must
sample the bit and never the garbage. The model's D can be pushed past the
sample point to show the check can fail.

Run at HALF from the entry (SPI_HALF): spi_flash 2 (the board's), _h1, _h3.
"""

import os
import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

HALF = int(os.environ.get("SPI_HALF", "2"))
FLASH_BYTES = 1 << 24
READ = 0x03


def flash_byte(a):
    """The flash's content: a fixed pseudo-random byte per address."""
    a &= FLASH_BYTES - 1
    return (a * 2654435761 >> 13 ^ a >> 7) & 0xFF


class Flash:
    """The flash, stepped once per clk_i cycle at the falling edge (mid-cycle)."""

    def __init__(self, dut, delay=0, seed=1):
        self.dut = dut
        self.delay = delay              # cycles from SCK's fall to valid MISO
        self.rng = random.Random(seed)
        self.mosi_bytes = []            # every byte the flash took, per command
        self.commands = []              # [(command, [bytes])] per CS# low period
        self.sck_runs = []              # (level, clocks) of each finished SCK phase
        self.reset_state()
        self.prev = None
        self.pending = None             # (cycles left, bit) for MISO
        self.drive = None
        dut.miso_i.value = self.rng.getrandbits(1)

    def reset_state(self):
        self.state = "cmd"
        self.shift = 0
        self.nbits = 0
        self.addr_bytes = []
        self.addr = 0
        self.out_bit = 0                # next bit (7..0) of the byte at addr

    async def run(self):
        dut = self.dut
        phase = 0
        while True:
            await FallingEdge(dut.clk_i)
            sck, cs_n, mosi = int(dut.sck_o.value), int(dut.cs_n_o.value), int(dut.mosi_o.value)
            if self.prev is None:
                self.prev = (sck, cs_n, mosi, 0)
            psck, pcs, pmosi, since_change = self.prev
            since_change = 0 if mosi != pmosi else since_change + 1
            if cs_n != pcs:
                assert sck == 0 and psck == 0, "CS# changed with SCK high (not mode 0)"
                if cs_n:
                    self.reset_state()
                else:
                    self.commands.append([None, []])
            if sck != psck:
                self.sck_runs.append((psck, phase))
                phase = 1
            else:
                phase += 1
            if sck and psck:
                assert mosi == pmosi, "MOSI changed while SCK was high"
            # MISO: garbage, or the bit once its delay has passed
            if self.pending is not None:
                left, bit = self.pending
                if left == 0:
                    self.drive = bit
                    self.pending = None
                else:
                    self.pending = (left - 1, bit)
            if not cs_n and sck and not psck:           # rising edge: sample MOSI
                assert since_change >= HALF, \
                    f"MOSI changed {since_change} cycles before SCK rose (needs a half period)"
                self.rising(mosi)
            if not cs_n and not sck and psck:           # falling edge: next MISO bit
                self.falling()
            if self.drive is None or cs_n:
                dut.miso_i.value = self.rng.getrandbits(1)
            else:
                dut.miso_i.value = self.drive
            self.prev = (sck, cs_n, mosi, since_change)

    def rising(self, mosi):
        self.shift = (self.shift << 1 | mosi) & 0xFF
        self.nbits += 1
        if self.nbits < 8:
            return
        b, self.nbits = self.shift, 0
        cmd = self.commands[-1]
        if self.state == "cmd":
            cmd[0] = b
            self.state = "addr" if b == READ else "other"
        else:
            cmd[1].append(b)
            if self.state == "addr":
                self.addr_bytes.append(b)
                if len(self.addr_bytes) == 3:
                    a = self.addr_bytes
                    self.addr = a[0] << 16 | a[1] << 8 | a[2]
                    self.state = "data"
                    self.out_bit = 7

    def falling(self):
        self.drive = None                               # old bit no longer held
        if self.state != "data":
            self.pending = None
            return
        bit = flash_byte(self.addr) >> self.out_bit & 1
        if self.out_bit == 0:
            self.out_bit = 7
            self.addr = (self.addr + 1) & (FLASH_BYTES - 1)
        else:
            self.out_bit -= 1
        if self.delay == 0:
            self.drive = bit
        else:
            self.pending = (self.delay - 1, bit)


async def start(dut, delay=0, seed=1):
    dut.rst_i.value = 1
    dut.valid_i.value = 0
    dut.data_i.value = 0
    cocotb.start_soon(Clock(dut.clk_i, 10, unit="ns").start())
    flash = Flash(dut, delay, seed)
    for _ in range(3):
        await RisingEdge(dut.clk_i)
    await FallingEdge(dut.clk_i)
    dut.rst_i.value = 0
    cocotb.start_soon(flash.run())
    return flash


async def xfer(dut, byte, select=True):
    """Send one byte, wait for it, return the byte received. Checks busy's length."""
    await FallingEdge(dut.clk_i)
    while int(dut.busy_o.value):
        await FallingEdge(dut.clk_i)
    dut.data_i.value = (0x100 if select else 0) | byte
    dut.valid_i.value = 1
    await RisingEdge(dut.clk_i)
    await FallingEdge(dut.clk_i)
    dut.valid_i.value = 0
    n = 0
    while int(dut.busy_o.value):
        n += 1
        await FallingEdge(dut.clk_i)
    assert n == 16 * HALF, f"busy for {n} cycles, not 8 SCK periods ({16 * HALF})"
    return int(dut.rdata_o.value)


async def read(dut, addr, n):
    for b in (READ, addr >> 16 & 0xFF, addr >> 8 & 0xFF, addr & 0xFF):
        await xfer(dut, b)
    data = [await xfer(dut, 0) for _ in range(n)]
    await xfer(dut, 0, select=False)                    # CS# high: ends the read
    return data


@cocotb.test()
async def test_reset_idle(dut):
    """Out of reset: deselected, SCK low, not busy, and nothing moves unasked."""
    flash = await start(dut)
    for _ in range(50):
        await FallingEdge(dut.clk_i)
        assert int(dut.cs_n_o.value) == 1 and int(dut.sck_o.value) == 0
        assert int(dut.busy_o.value) == 0
    assert flash.commands == [] and flash.sck_runs == []


async def reads(dut, delay):
    rng = random.Random(7 + delay)
    flash = await start(dut, delay, seed=delay + 3)
    cases = [(0, 4), (FLASH_BYTES - 3, 7), (0x800000, 16)]
    cases += [(rng.randrange(FLASH_BYTES), rng.randrange(1, 24)) for _ in range(12)]
    for addr, n in cases:
        got = await read(dut, addr, n)
        want = [flash_byte(addr + i) for i in range(n)]
        assert got == want, f"read {addr:#08x}+{n} (delay {delay}): {got} != {want}"
    # every command the flash saw was a READ with the address sent
    assert [c[0] for c in flash.commands] == [READ] * len(cases)
    for (addr, _), c in zip(cases, flash.commands):
        assert c[1][:3] == [addr >> 16 & 0xFF, addr >> 8 & 0xFF, addr & 0xFF]
    # SCK: high exactly HALF clocks; low at least HALF (longer between bytes)
    highs = [n for level, n in flash.sck_runs if level]
    lows = [n for level, n in flash.sck_runs[1:] if not level]
    assert highs and set(highs) == {HALF}, f"SCK high phases {sorted(set(highs))} not {HALF}"
    assert min(lows) == HALF, f"shortest SCK low phase {min(lows)}, not {HALF}"


@cocotb.test()
async def test_reads(dut):
    """Random reads, the array's start and its wrap included; MISO valid at once."""
    await reads(dut, 0)


@cocotb.test()
async def test_reads_late_miso(dut):
    """The same with MISO valid as late as the master allows: just before it samples."""
    await reads(dut, 2 * HALF - 1)


@cocotb.test()
async def test_late_miso_is_caught(dut):
    """MISO valid only after the sample point: the reads must come back wrong.

    Shows the timing check in test_reads can fail: with the flash's output a
    cycle later than the master's limit, the master samples garbage."""
    flash = await start(dut, 2 * HALF, seed=11)
    got = await read(dut, 0x1234, 16)
    want = [flash_byte(0x1234 + i) for i in range(16)]
    assert got != want, "late MISO went unnoticed"
    assert flash.commands[0][0] == READ


@cocotb.test()
async def test_busy_drops_and_deselect(dut):
    """A byte offered while busy is dropped; a deselected byte ends a command."""
    flash = await start(dut)
    # start a READ, then offer a second byte mid-transfer: it must not go out
    await FallingEdge(dut.clk_i)
    dut.data_i.value = 0x100 | READ
    dut.valid_i.value = 1
    await RisingEdge(dut.clk_i)
    await FallingEdge(dut.clk_i)
    dut.data_i.value = 0x1A5
    for _ in range(3 * HALF):
        await FallingEdge(dut.clk_i)
    dut.valid_i.value = 0
    while int(dut.busy_o.value):
        await FallingEdge(dut.clk_i)
    for b in (0x00, 0x00, 0x40):
        await xfer(dut, b)
    assert flash.commands[0][0] == READ and flash.commands[0][1] == [0, 0, 0x40], \
        f"dropped byte reached the flash: {flash.commands}"
    first = await xfer(dut, 0)
    assert first == flash_byte(0x40)
    # deselect mid-read; the next read starts from its own address
    assert await xfer(dut, 0, select=False) is not None
    assert int(dut.cs_n_o.value) == 1
    assert await read(dut, 0x77, 3) == [flash_byte(0x77 + i) for i in range(3)]
    assert len(flash.commands) == 2
    # a command that is not READ: the flash ignores it; the master still clocks
    await xfer(dut, 0x9F)
    await xfer(dut, 0)
    await xfer(dut, 0, select=False)
    assert flash.commands[-1][0] == 0x9F
