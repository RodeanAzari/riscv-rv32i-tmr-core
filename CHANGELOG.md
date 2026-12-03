# Changelog

Releases of the `soc` block (owner P1, `~/fpga-coord/dependencies.toml`).
Consume only at a tag, as a git submodule checked out at that tag.

## soc-v3.0 (2026-12-03)

The Doom finale: **DDR3 through Xilinx's MIG behind a data cache**, an SPI
flash master and UART FIFOs; the SoC that plays Doom on the board. Every
addition is a parameter, off by default: with them off the SoC is v2.1's
(`ACCEL_EN` defaults on, as before).

- **Release test** (dependencies.toml: "DDR3 (MIG) + cache: memory
  regression passes on hardware"): on the board, the current bitstream
  (`make impl DDR=1`), `ddrtest` 6/6 and `ddrtest_full` 7/7 (every word of
  the 256 MiB, a pattern and its inverse, 0 bad); `make lint`; the full
  regression and `make formal` in CI (the cache's proof `dcache.sby`, the
  crossing's `axi_cdc.sby` included).
- **Result:** all pass. On the same bitstream Doom's demo1 equals the golden
  model frame for frame (5,065 frames) and runs at 27.92 fps (20.49 without
  M); 100 MHz met, +0.108 ns.
- **Evidence:** [docs/reports/release_soc-v3.0.txt](docs/reports/release_soc-v3.0.txt),
  [docs/reports/summary_board_ddr.txt](docs/reports/summary_board_ddr.txt),
  [docs/reports/doom_board.txt](docs/reports/doom_board.txt).

**What consumers must change:** with every new parameter off, only tie the
new inputs (`clk_ddr_i`, `ddr_arready_i`, `ddr_rdata_i`, `ddr_rresp_i`,
`ddr_rlast_i`, `ddr_rvalid_i`, `ddr_awready_i`, `ddr_wready_i`,
`ddr_bresp_i`, `ddr_bvalid_i`, `flash_miso_i`) to 0 and leave the new
outputs open. Internal instance paths of the UART moved into generate
blocks (`g_uart_tx.u_uart_tx`, `g_uart_rx.u_uart_rx`): anything that names
them (constraints, scripts) must follow.

| Parameter (default) | What it adds | Ports, registers |
|---|---|---|
| `DDR_EN` (0) | 256 MB at **0x8000_0000** behind a 32 KiB, 2-way, 64 B-line write-back data cache (`rtl/cache/dcache.sv`; one stall cycle per hit, the core held on a miss), a crossbar slave (the DMA reaches DDR too; no coherency: software evicts), then an async AXI4 clock crossing (`rtl/bus/axi_cdc.sv`) | `clk_ddr_i` and `ddr_*`: an AXI4 master on `clk_ddr_i` (MIG's ui_clk), 32-bit, 28-bit address, INCR bursts, no IDs; its side resets from `rst_i` |
| `ACCEL_EN` (1) | With 0 the GEMM accelerator is left out (its windows answer DECERR, `wx_*` outputs 0): its block RAM goes elsewhere | — |
| `FLASH_EN` (0), `FLASH_HALF` (2) | An SPI flash master at **0x1000_0020** (address bit 5 decoded only then; `rtl/periph/spi_flash.sv`), SCK = clk / (2 × `FLASH_HALF`) | `flash_sck_o`, `flash_cs_n_o`, `flash_mosi_o`, `flash_miso_i`; `FLASH` in `sw/lib/soc.h` |
| `UART_TX_FIFO` (0), `UART_RX_FIFO` (0) | FIFOs of that many bytes (powers of two) on the UART; the registers keep their meaning (TX ready = room in the FIFO) | — |

## soc-v2.1 (2026-11-26)

fpga-coord 0014 (P4): an **external AXI4-Lite slave window** for a consumer's
own registers. `EXT_EN` defaults off; with it off the SoC is v2.0's (the
crossbar keeps its four slaves).

- **Release test:** `make lint`; `make -C tb/cocotb TEST_ONE=soc_ext:test_ext`;
  `sby -f axi_xbar.sby` (tasks prove, cover, prove5, cover5) and
  `sby -f axi_to_axil.sby` in `tb/formal/`; the full regression (`make sim`)
  and `make formal` with these changes; `make impl` and `make impl EXT=1`.
- **Result:** all pass. `test_ext` 11/11 against a slave that stalls every
  channel up to 200 cycles and takes AW/W in either order; full regression
  843 tests, 837 pass, 0 fail, 6 skipped by design; `make formal` all pass
  (the converter by k-induction at depth 12, the crossbar at 2 and 5 slaves);
  100 MHz met on the board build with and without the window (+0.296 /
  +0.075 ns). Not yet run on hardware.
- **Evidence:** [docs/reports/release_soc-v2.1.txt](docs/reports/release_soc-v2.1.txt),
  [docs/reports/summary_board_ext.txt](docs/reports/summary_board_ext.txt),
  [docs/reports/summary_board.txt](docs/reports/summary_board.txt).

**What consumers must change:** nothing at `EXT_EN = 0` except tying the new
inputs to 0 (`ext_awready_i`, `ext_wready_i`, `ext_bresp_i`, `ext_bvalid_i`,
`ext_arready_i`, `ext_rdata_i`, `ext_rresp_i`, `ext_rvalid_i`) and leaving the
new outputs open.

| Parameter (default) | What it adds | Ports, registers |
|---|---|---|
| `EXT_EN` (0) | Crossbar slave 4 at **0x2000_2000-0x2000_2FFF** (4 KiB) behind an `axi_to_axil`; everything else unmapped still answers DECERR (0x2000_3000 included) | `ext_aw{addr[11:0],valid,ready}`, `ext_w{data,strb,valid,ready}`, `ext_b{resp,valid,ready}`, `ext_ar{addr[11:0],valid,ready}`, `ext_r{data,resp,valid,ready}`, AXI4-Lite, 32-bit, on `clk_i`, the address the offset in the window; `SOC_EXT_BASE` in `sw/lib/soc.h` |

The slave may hold any READY low as long as it likes (the core waits) and
take AW and W in either order; SLVERR or DECERR sets BUSERR (0x1000_0018),
and a load that errs reads 0. One transaction at a time. The DMA can reach
the window too (its bursts become one AXI4-Lite transaction per beat).
`rtl/periph/axil_regfile.sv` is a minimal example slave (the board build's).

**Fixed:** `axi_to_axil` dropped AWVALID when its slave took W before AW,
hanging the store. v2.0's own slaves always take both together, so v2.0 never
showed it; a consumer's slave could. The converter now has a formal proof
of the AXI rules on both sides.

**Released interface for firmware** (consume from the submodule at the tag,
don't copy): `sw/lib/soc.h` (memory map, `REG`, BUSERR, CYCLE),
`sw/lib/io.{h,c}` (UART console, `printf_`), `sw/app/crt0.S` and
`sw/app/link.ld` (programs loaded by the bootloader at 0x1000, 32 KiB RAM,
1 KiB stack). `link.ld` assumes the default RAM size and the bootloader's
layout; a build with another `RAM_WORDS` needs its own (as `sw/llm/link.ld`).
Changing any of these is a new tag with a note here.

## soc-v2.0 (2026-11-25)

Phase H: the array on its own clock, reprogrammable by the core; the
weight-transform hook; the M extension. **Every addition is a parameter
that defaults off**, so a v1.0 consumer that sets none of them gets the
same SoC and the same cycle counts.

- **Release test:** `make lint`, `make accel-model`, `make aclk-check`,
  `make -C tb/cocotb TESTS="gemm_accel_cdc gemm_accel_4x4_cdc gemm_accel_4x4_wx
  gemm_accel_4x4_cdc_wx (test_gemm_accel); soc, soc_cdc, soc_tmr_cdc
  (test_gemm); soc_m, soc_tmr_m (test_coremark)"`; the full regression in CI
  (lint, sim, formal); on the board, `make impl CDC=1` and `gemmtest` with the
  array clock moved 100 → 80 → 100 MHz by the core over the DRP.
- **Result:** all pass. cocotb 9 builds, 0 failures; board 22/22 in each of
  5 runs, every job's CYCLES the golden model's at a phase the two clocks
  allow; `report_cdc` 0 warnings, 0 unsafe crossings; 100 MHz met on both
  clocks (+0.349 ns).
- **Evidence:** [docs/reports/release_soc-v2.0.txt](docs/reports/release_soc-v2.0.txt),
  [docs/reports/gemmtest_board_soc-v2.0.txt](docs/reports/gemmtest_board_soc-v2.0.txt),
  [docs/reports/cdc_board_cdc.rpt](docs/reports/cdc_board_cdc.rpt).

**What consumers must change:** tie the new input ports to 0 (`clk_array_i`,
`aclk_locked_i`, `drp_do_i`, `drp_drdy_i`, `wx_w_i`) and leave the new outputs
open; nothing else unless they set the new parameters. New ports on `soc`:

| Parameter (default) | What it adds | Ports, registers |
|---|---|---|
| `ARRAY_CDC` (0) | The systolic array on `clk_array_i`, async FIFOs both ways, reset synchronized into it; the sequencer and buffers stay on `clk_i` | `clk_array_i`. Board: a second `MMCME2_ADV` (`arty_a7_top`), crossings bounded per path in `constr/accel_cdc.xdc` (max-delay, not `set_clock_groups`) |
| (with `ARRAY_CDC`) | The array clock reprogrammed at run time over the MMCM's DRP (DCLK = `clk_i`) | `aclk_rst_o`, `aclk_locked_i`, `drp_*`; register **ACLK at `0x1000_001C`** (reads 0 without `ARRAY_CDC`); driver `sw/lib/aclk.{h,c}`, `aclk_set_divide(d)`; the accelerator must be idle, its registers reset afterwards |
| `WX_EXT` (0) | Weight-transform hook on the `clk_i` side, before the array's input FIFO (P5 0009, 0010): with 1 the array loads `wx_w_i` | `wx_start_o`, `wx_valid_o`, `wx_kt_o`, `wx_nt_o`, `wx_row_o`, `wx_pad_o`, `wx_w_o`, `wx_w_i`; contract in `rtl/accel/gemm_accel_seq.sv`'s header, load order = `weight_beats()` in `sw/model/accel_model.py` |
| `M_EXT` (0) | RV32IM: MUL/MULH* 2-3 cycles on DSPs, DIV/REM* fixed ~34 cycles | firmware with `-march=rv32im` (`make ... M=1`) |

**Limits consumers should know:** no interrupts (poll); every trap halts;
the array clock divider is reprogrammed only while the accelerator is idle;
`aclk_set_divide` gives up after 10 ms without LOCKED (on the board it
relocks in ~22 µs). The ASIC top (`asic_top`, LibreLane run #2) is the
default SoC and is not part of this block's interface.

## soc-v1.0 (2026-11-05)

Phase G: the RV32I core (single or TMR) with an AXI4 interconnect, a DMA
engine and a GEMM accelerator, all launched by software on the core.

- **Release test:** `make lint`, `make dma-model`,
  `make -C tb/cocotb TESTS="dmaeng_regs:test_dmaeng_regs dmaeng:test_dmaeng axi_xbar:test_axi_xbar soc:test_dma soc_tmr:test_dma"`,
  `sby -f tb/formal/axi_xbar.sby` (in `tb/formal/`).
- **Result:** all pass. cocotb 18/18; the crossbar's AXI properties (VALID
  held and payload stable, grant next edge, no combinational VALID→READY,
  outstanding ≤ 1, B only after WLAST) proven by k-induction at depth 8, all 4
  covers reached. Full regression on the same RTL green in CI (run 42103046882).
- **Evidence:** [docs/reports/release_soc-v1.0.txt](docs/reports/release_soc-v1.0.txt).

**Interface** (memory map in `rtl/top/soc.sv`'s header):

| Address | What |
|---|---|
| `0x0000_0000` | RAM, code and data (32 KiB) |
| `0x1000_0000`–`0x1000_0018` | LED, UART TX/ST/RX, CYCLE, TMR, BUSERR |
| `0x2000_0000`–`0x2000_0FFF` | DMA engine registers ([DMA-Engine](https://github.com/RodeanAzari/DMA-Engine)'s map; driver `sw/lib/dma.{h,c}`) |
| `0x2000_1000`–`0x2000_1FFF` | GEMM accelerator registers (driver `sw/lib/gemm.{h,c}`) |
| `0x2010_0000` / `_4000` / `_8000` | accelerator A / W / C buffers, 16 KiB each |

Rest of `0x2000_0000`–`0x2FFF_FFFF`: DECERR (load reads 0, BUSERR set).
Accesses there hold the core until the bus answers; RAM and I/O never do.

**Limits consumers should know:** RV32I only (no M; `*` `/` `%` are libgcc
calls); no interrupts (poll the DMA and the accelerator); every trap halts the
core; `clk_array` is the core clock (its own domain comes in `soc-v2.0`).
Board: 100 MHz met, single core and TMR. At the tag, `dmatest` and `gemmtest`
had run in simulation only. **Later the same day (no RTL change):** both pass on
the board, single core and TMR, with cycle counts equal to simulation's
([dmatest_board.txt](docs/reports/dmatest_board.txt),
[gemmtest_board.txt](docs/reports/gemmtest_board.txt)).
