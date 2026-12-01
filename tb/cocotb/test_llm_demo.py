"""The interactive tiny-LLM demo (sw/llm/llm_demo.c) on the whole SoC: the
LLM build's 384 KiB RAM, RV32IM core, the accelerator on the core clock
(soc_llm in the Makefile).

The RAM starts with the LLM build's bootloader and the demo's simulation
image saved (sw/build/boot_llm_demo_sim.hex, six-position stories), reached
with r. The test presses s for a random story, which starts on the array,
then a while the story is being told, as a person at the board would.

What matters and why:
  - the streamed text equals the golden model's story for the seed and
    temperature the firmware printed (generate_sampled in
    sw/model/llm_model.py): the sampler on the core draws what the model
    draws, and a story can be replayed from its printed seed;
  - pressing a mid-story moves the remaining positions to the core without
    changing a token: the array's sums are the core's;
  - each engine's position count adds up to the story's, both are used,
    and there is no bus error or gemm_run failure.
"""

from pathlib import Path
import re
import sys

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge

from mmcm_bfm import start_array_clock
from test_demo import CLK_PERIOD_NS, CLKS_PER_BIT, uart_out

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "sw" / "model"))
import llm_model  # noqa: E402

DEMO_POS = 6                 # llm_demo_sim.elf's LLM_DEMO_POS (Makefile)
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")


@cocotb.test()
async def test_llm_demo(dut):
    out = []
    cocotb.start_soon(Clock(dut.clk_i, CLK_PERIOD_NS, unit="ns").start())
    start_array_clock(dut)
    dut.uart_rx_i.value = 1
    dut.rst_i.value = 1
    await ClockCycles(dut.clk_i, 5)
    await FallingEdge(dut.clk_i)
    dut.rst_i.value = 0
    cocotb.start_soon(uart_out(dut, out))

    async def send(key):
        for bit in [0] + [(ord(key) >> i) & 1 for i in range(8)] + [1]:
            dut.uart_rx_i.value = bit
            await ClockCycles(dut.clk_i, CLKS_PER_BIT)

    async def expect(text, cycles, after=0):
        for _ in range(0, cycles, 10_000):
            got = "".join(out)[after:]
            if text in got:
                return got
            await ClockCycles(dut.clk_i, 10_000)
        raise AssertionError(f"waited for {text!r}; output was {''.join(out)[-800:]!r}")

    await expect("or r to rerun the last one\r\n", 200_000)
    await send("r")
    await expect("+ - temperature", 40_000_000)    # r re-checks the image's CRC first
    start = len(out)
    await send("s")
    await expect("upon", 10_000_000, start)
    await send("a")
    text = await expect("tokens/s\r\n  ", 60_000_000, start)       # the second engine's line
    text = await expect("tokens/s\r\n", 2_000_000, start + text.index("tokens/s\r\n  ") + 10)
    text = "".join(out)[start:]
    dut._log.info("\n" + ANSI.sub("", text))
    assert "FAIL" not in text, text

    seed = int(re.search(r"seed ([0-9a-f]{8})\]", text).group(1), 16)
    t10 = llm_model.DEMO_T10
    assert f"[T {t10 // 10}.{t10 % 10}, seed" in text, "not the default temperature"
    # the colour switches once, green (array) to yellow (core)
    head = text.index("]\r\n") + 3
    body = text[head:text.index("\x1b[0m", head)]    # up to the plain-text end
    assert "\x1b[32m" in body and "\x1b[33m" in body, "both engines told part of it"
    assert body.rindex("\x1b[32m") < body.index("\x1b[33m"), "array first, then core"
    story = ANSI.sub("", body)                       # six positions: shorter than a line

    w = llm_model.load(REPO / "sw" / "build" / "llm")
    toks, _ = llm_model.generate_sampled(llm_model.IntModel(w), w, DEMO_POS + 1, t10, seed)
    full = toks[-1] != 1             # no BOS drawn: the story ran to the limit
    if not full:
        toks = toks[:-1]
    assert (f"[context full: {DEMO_POS + 1} tokens]" in text) == full, "end marker"
    want = b"".join(llm_model.decode(w, a, b) for a, b in zip(toks, toks[1:]))
    assert story == want.decode(), f"story {story!r}, model {want.decode()!r}"

    plain = ANSI.sub("", text)
    counts = {e: int(n) for e, n in re.findall(r"(array|core) +(\d+) positions", plain)}
    assert set(counts) == {"array", "core"}, plain
    assert counts["array"] + counts["core"] == DEMO_POS, counts
    assert counts["array"] >= 2, "a was pressed after 'upon' (position 1)"
