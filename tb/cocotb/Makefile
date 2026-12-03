# cocotb regression, driven from the repo root by `make sim`.
#
# Uses the venv at $(VENV) when it exists, otherwise whatever cocotb is on
# PATH -- CI installs cocotb directly rather than into a venv.
VENV ?= $(HOME)/cocotb-env

ifneq ($(wildcard $(VENV)/bin/cocotb-config),)
  export PATH := $(VENV)/bin:$(PATH)
endif
COCOTB_CONFIG := $(shell command -v cocotb-config)
ifeq ($(COCOTB_CONFIG),)
  $(error cocotb-config not found: activate $(VENV) or pip install -r tb/cocotb/requirements.txt)
endif

# CURDIR, not PWD: make sets CURDIR to this makefile's own directory, whereas
# PWD is inherited from the invoking shell and does not follow `make -C`.
REPO := $(CURDIR)/../..

# Recursive, for the same reason as the root Makefile: rtl/ is nested, and a
# one-level glob would drop whole subdirectories without saying so.
# DMA-Engine's register package first, as in the root Makefile.
RTL_SOURCES     := $(shell find $(REPO)/rtl -name '*.sv' | sort)
VERILOG_SOURCES := $(REPO)/sw/dma-engine/rtl/dmaeng_pkg.sv $(RTL_SOURCES)

ifeq ($(RTL_SOURCES),)
  $(error no .sv files found under $(REPO)/rtl)
endif

SIM           ?= verilator
TOPLEVEL_LANG := verilog
# Waveforms on demand: `make sim WAVES=1`. Off by default because the VCD costs
# build and run time on every regression and is only ever read once something
# has already failed.
#
# Delegated to cocotb's own VERILATOR_TRACE rather than hand-rolled, because
# tracing needs TWO flags that are easy to confuse: --trace at compile time to
# generate the trace code, and --trace again at run time to open the file.
# Setting only the compile flag builds a trace-capable binary that silently
# writes nothing. (Putting them in EXTRA_ARGS appears to work, because cocotb
# passes EXTRA_ARGS to both the compile and the simulation binary -- but it
# also drops --trace-structs onto the runtime command line, where it is not a
# valid argument.)
ifdef WAVES
  VERILATOR_TRACE := 1
endif

# The RVFI port exists only under RISCV_FORMAL (rtl/core/riscv_core.sv), and
# the core tests check every retirement through it. COMPILE_ARGS, not
# EXTRA_ARGS: a define belongs on the Verilator command line only, for the
# same reason as --trace-structs above.
#
# FORMAL compiles in the property blocks the formal proofs use, and --assert
# makes Verilator evaluate them: every test then checks every property on
# every cycle it runs. A failing assertion stops the simulation with the
# file and line of the property, which the test reports as a failure.
COMPILE_ARGS += -DRISCV_FORMAL -DFORMAL --assert $(REPO)/tb/lint/waivers.vlt

# One entry per elaboration, <toplevel module>:<python test modules>.
#
# Submodules get their own toplevel rather than being poked through the core's
# hierarchy: a unit test that reaches into dut.u_regfile.mem breaks the moment
# the hierarchy is refactored, and it cannot drive a port the core does not
# expose. Each entry elaborates separately, so each needs its own build
# directory and results file or they overwrite each other. Several modules
# against one toplevel share an entry, comma-separated: test_riscv_tests runs
# the official suite on the same core build as test_core. riscv_core_tmr
# runs both again on the triplicated core, which has the core's ports.
TESTS ?= riscv_core:test_core,test_riscv_tests \
         riscv_core_tmr:test_core,test_riscv_tests \
         riscv_core_tmr:test_tmr_faults \
         riscv_core_wait:test_core,test_riscv_tests \
         riscv_core_tmr_wait:test_core,test_riscv_tests \
         riscv_core_m:test_core,test_riscv_tests,test_core_m \
         riscv_core_m_wait:test_core,test_riscv_tests,test_core_m \
         riscv_core_tmr_m:test_core,test_riscv_tests,test_core_m \
         riscv_core_tmr_m:test_tmr_faults \
         riscv_alu:test_alu \
         riscv_muldiv:test_muldiv \
         riscv_regfile:test_regfile \
         riscv_decoder:test_decoder \
         riscv_mem_align:test_mem_align \
         riscv_hazard:test_hazard \
         riscv_branch:test_branch \
         cdc_async_fifo:test_cdc_async_fifo \
         cdc_async_fifo_small:test_cdc_async_fifo \
         cdc_pulse:test_cdc_pulse \
         cdc_pulse_s3:test_cdc_pulse \
         cdc_reset_sync:test_cdc_reset_sync \
         uart_tx:test_uart_tx \
         uart_rx:test_uart_rx \
         sync_fifo:test_sync_fifo \
         sync_fifo_d2:test_sync_fifo \
         uart_rx_fifo:test_uart_rx \
         uart_tx_fifo:test_uart_tx_fifo \
         spi_flash:test_spi_flash \
         spi_flash_h1:test_spi_flash \
         spi_flash_h3:test_spi_flash \
         systolic_pe:test_systolic_pe \
         systolic_pe_pair:test_systolic_pe_pair \
         systolic_array:test_systolic_array \
         systolic_array_16x16:test_systolic_array \
         systolic_array_4x8:test_systolic_array \
         dmaeng_regs:test_dmaeng_regs \
         dmaeng:test_dmaeng \
         axi_xbar:test_axi_xbar \
         dcache:test_dcache \
         dcache_small:test_dcache \
         dcache_dm:test_dcache \
         dcache_cdc:test_dcache \
         dcache_cdc_fast:test_dcache \
         gemm_accel_4x4:test_gemm_accel \
         gemm_accel_4x8:test_gemm_accel \
         gemm_accel:test_gemm_accel \
         gemm_accel_4x4_cdc:test_gemm_accel \
         gemm_accel_cdc:test_gemm_accel \
         gemm_accel_4x4_wx:test_gemm_accel \
         gemm_accel_4x4_cdc_wx:test_gemm_accel \
         soc:test_soc \
         soc:test_coremark \
         soc:test_boot \
         soc:test_demo \
         soc:test_dma \
         soc:test_gemm \
         soc_cdc:test_soc \
         soc_cdc:test_coremark \
         soc_cdc:test_boot \
         soc_cdc:test_demo \
         soc_cdc:test_dma \
         soc_cdc:test_gemm \
         soc_tmr_cdc:test_gemm \
         soc_tmr:test_soc \
         soc_tmr:test_coremark \
         soc_tmr:test_boot \
         soc_tmr:test_demo \
         soc_tmr:test_dma \
         soc_tmr:test_gemm \
         soc_m:test_coremark \
         soc_tmr_m:test_coremark \
         soc_llm:test_llm \
         soc_llm:test_llm_demo \
         soc_ext:test_ext \
         soc_ddr:test_ddr \
         soc_fifo:test_boot

# The SoC runs a firmware simulation image from sw/build/, built by `make fw`
# and `make bench` (the regression below builds both first; a TEST_ONE run of
# soc needs them built): first light for test_soc, CoreMark for
# test_coremark, the bootloader for test_boot (with sw/build/apps/ for the
# programs it sends; `make boot apps`), the tiny-LLM image for test_llm
# (`make llm`, which fetches the weights once). The image path is a compile-time parameter, so each gets its
# own build directory and results file. Read by $readmemh when the
# simulation starts, so a rebuilt image needs no recompile.
ifdef TEST_ONE
  TOPLEVEL              := $(word 1,$(subst :, ,$(TEST_ONE)))
  MODULE                := $(word 2,$(subst :, ,$(TEST_ONE)))
  BUILD_TAG             := $(TOPLEVEL)
  # soc_tmr: the same SoC built with TMR = 1 (three voted cores); the tests
  # then also require the mismatch counter to stay at zero.
  TMR_SUFFIX            :=
  # soc_m / soc_tmr_m: the SoC with RV32IM core(s) (M_EXT, Phase H); CoreMark
  # then runs its -march=rv32im image. Stripped first, so the rest is soc's.
  M_SUFFIX              :=
  # soc_cdc / soc_tmr_cdc: the SoC with the array on its own clock
  # (ARRAY_CDC, Phase H). test_gemm drives clk_array_i through the ACLK
  # register and takes CYCLES from accel_cdc_model; every other SoC test
  # starts the array MMCM stand-in at /10 (25 ns against the core's 20; 80
  # MHz against 100 on the board), so the whole SoC regression also runs
  # with clk_array != the core clock (buildplan Phase H, slice 5).
  # Stripped first, so the rest is soc's or soc_tmr's.
  CDC_SUFFIX            :=
  ifneq ($(filter soc_cdc soc_tmr_cdc,$(TOPLEVEL)),)
    TOPLEVEL            := $(patsubst %_cdc,%,$(TOPLEVEL))
    CDC_SUFFIX          := _cdc
    COMPILE_ARGS        += -GARRAY_CDC=1
  endif
  # soc_llm: the LLM build (Phase H demo, sw/llm/): RV32IM, 384 KiB of RAM,
  # running the LLM simulation image (make llm). Stripped to soc_m first.
  LLM_SUFFIX            :=
  ifeq ($(TOPLEVEL),soc_llm)
    TOPLEVEL            := soc_m
    LLM_SUFFIX          := _llm
    COMPILE_ARGS        += -GRAM_WORDS=98304
  endif
  # soc_ext: the SoC with the external window (EXT_EN, fpga-coord 0014),
  # its ext_* ports driven by test_ext's register model.
  ifeq ($(TOPLEVEL),soc_ext)
    TOPLEVEL            := soc
    COMPILE_ARGS        += -GEXT_EN=1
  endif
  # soc_ddr: the SoC with DDR behind the data cache (DDR_EN, the Doom
  # finale) and without the accelerator (ACCEL_EN = 0), as Doom's build;
  # test_ddr serves its ddr_* port from a memory model on a second clock.
  # It has the board's flash master and UART FIFOs too (FLASH_EN,
  # UART_TX_FIFO, UART_RX_FIFO; the flash's pins idle here).
  ifeq ($(TOPLEVEL),soc_ddr)
    TOPLEVEL            := soc
    COMPILE_ARGS        += -GDDR_EN=1 -GACCEL_EN=0 -GFLASH_EN=1 -GUART_TX_FIFO=32768 -GUART_RX_FIFO=16
  endif
  # soc_fifo: the plain SoC with the UART FIFOs (as the Doom build's, the
  # RX FIFO small so the bootloader's noise fills it): test_boot sends its
  # programs through the RX FIFO and reads every reply through the TX one.
  FIFO_SUFFIX           :=
  ifeq ($(TOPLEVEL),soc_fifo)
    TOPLEVEL            := soc
    FIFO_SUFFIX         := _fifo
    COMPILE_ARGS        += -GUART_TX_FIFO=32768 -GUART_RX_FIFO=4
  endif
  ifneq ($(filter soc_m soc_tmr_m,$(TOPLEVEL)),)
    TOPLEVEL            := $(patsubst %_m,%,$(TOPLEVEL))
    M_SUFFIX            := _m
    COMPILE_ARGS        += -GM_EXT=1
    export M_EXT        := 1
  endif
  ifeq ($(TOPLEVEL),soc_tmr)
    TOPLEVEL            := soc
    TMR_SUFFIX          := _tmr
    COMPILE_ARGS        += -GTMR=1
  endif
  ifeq ($(TOPLEVEL),soc)
    SOC_IMAGE           := $(if $(filter test_coremark,$(MODULE)),coremark$(M_SUFFIX)_sim,$(if $(filter test_boot,$(MODULE)),boot,$(if $(filter test_demo,$(MODULE)),boot_demo_sim,$(if $(filter test_dma,$(MODULE)),boot_dma_sim,$(if $(filter test_gemm,$(MODULE)),boot_gemm_sim,$(if $(filter test_llm,$(MODULE)),boot_llm_sim,$(if $(filter test_llm_demo,$(MODULE)),boot_llm_demo_sim,$(if $(filter test_ext,$(MODULE)),boot_ext_sim,$(if $(filter test_ddr,$(MODULE)),boot_ddr_sim,hello_sim)))))))))
    BUILD_TAG           := soc_$(SOC_IMAGE)$(TMR_SUFFIX)$(if $(filter coremark%,$(SOC_IMAGE)),,$(M_SUFFIX))$(CDC_SUFFIX)$(FIFO_SUFFIX)
    # The demo, DMA and GEMM tests run the UART at CLK/16: their output is
    # thousands of characters.
    ifneq ($(filter test_demo test_dma test_gemm test_llm test_llm_demo test_ext test_ddr,$(MODULE)),)
      COMPILE_ARGS      += -GBAUD=3125000
    endif
    ifeq ($(MODULE),test_demo)
      # On TMR, the fault-injection demo only: the other six are the plain
      # SoC's tests, and would add twenty minutes for nothing TMR-specific.
      # It injects faults, so no in-RTL assertions (see test_tmr_faults below).
      ifeq ($(TMR_SUFFIX),_tmr)
        export COCOTB_TEST_FILTER := test_tmr
        COMPILE_ARGS    := $(filter-out -DFORMAL --assert,$(COMPILE_ARGS))
      endif
    endif
    COMPILE_ARGS        += -GINIT_FILE='"$(abspath $(REPO)/sw/build/$(SOC_IMAGE).hex)"'
  endif
  # systolic_array_<ROWS>x<COLS>: the array at another size than its default
  # 4x4. The test reads the shape from the port widths.
  ifneq ($(filter systolic_array_%,$(TOPLEVEL)),)
    ARRAY_SHAPE         := $(subst x, ,$(patsubst systolic_array_%,%,$(TOPLEVEL)))
    COMPILE_ARGS        += -GROWS=$(word 1,$(ARRAY_SHAPE)) -GCOLS=$(word 2,$(ARRAY_SHAPE))
    TOPLEVEL            := systolic_array
  endif
  # gemm_accel*_wx: built with WX_EXT = 1 (Phase H, the weight-transform
  # hook), the array loading wx_w_i, which the bench drives (identity, or a
  # transform in test_weight_transform). Stripped first, then as without.
  ifneq ($(filter gemm_accel%_wx,$(TOPLEVEL)),)
    TOPLEVEL            := $(patsubst %_wx,%,$(TOPLEVEL))
    COMPILE_ARGS        += -GWX_EXT=1
  endif
  # gemm_accel[_<ROWS>x<COLS>]_cdc: built with ARRAY_CDC = 1 (Phase H), the
  # array on clk_array_i; the tests then take CYCLES from accel_cdc_model.
  # gemm_accel_cdc has the SoC's FIFOs (16 in, 32 out), whose credits never
  # run out; the small ones have 2 in (fewer than ROWS, so the sequencer
  # stalls in LOAD too, not only from SWAP on) and 4 out (the credits bind).
  ifneq ($(filter gemm_accel%_cdc,$(TOPLEVEL)),)
    ifneq ($(TOPLEVEL),gemm_accel_cdc)
      COMPILE_ARGS      += -GARRAY_IN_DEPTH=2 -GARRAY_OUT_DEPTH=4
    endif
    TOPLEVEL            := $(patsubst %_cdc,%,$(TOPLEVEL))
    COMPILE_ARGS        += -GARRAY_CDC=1
  endif
  # gemm_accel_<ROWS>x<COLS>: the accelerator at a small array, 2 KiB
  # buffers, so the tests reach every buffer limit quickly. Plain gemm_accel
  # is the SoC's 16x16 with 16 KiB.
  ifneq ($(filter gemm_accel_%,$(TOPLEVEL)),)
    ACCEL_SHAPE         := $(subst x, ,$(patsubst gemm_accel_%,%,$(TOPLEVEL)))
    COMPILE_ARGS        += -GROWS=$(word 1,$(ACCEL_SHAPE)) -GCOLS=$(word 2,$(ACCEL_SHAPE)) -GBUF_BYTES=2048
    TOPLEVEL            := gemm_accel
  endif
  # <core>_wait: the core built with MEM_WAIT = 1 (the data-port wait,
  # Phase G), its data port held low a random DMEM_WAIT of the cycles. Only
  # the tests that judge by retirements run: the golden-model random
  # programs, the official suite and the hold tests. The rest count cycles
  # or step the pipeline by hand, which a random hold would break.
  ifneq ($(filter %_wait,$(TOPLEVEL)),)
    TOPLEVEL            := $(patsubst %_wait,%,$(TOPLEVEL))
    COMPILE_ARGS        += -GMEM_WAIT=1
    export DMEM_WAIT    ?= 0.3
    # quoted: cocotb puts it on a shell command line as is
    export COCOTB_TEST_FILTER := 'test_hold|test_random|test_rv32u|test_m_directed'
  endif
  # <core>_m: built with M_EXT = 1 (Phase H). After _wait, so <core>_m_wait
  # is both. M_EXT tells the tests (test_rv32um runs only there).
  ifneq ($(filter %_m,$(TOPLEVEL)),)
    TOPLEVEL            := $(patsubst %_m,%,$(TOPLEVEL))
    COMPILE_ARGS        += -GM_EXT=1
    export M_EXT        := 1
  endif
  # CDC primitives (array clock domain, Phase H). cdc_async_fifo is 8 bits by
  # 16 with 2 synchronizer flops; _small is 4 deep with 3, so the stream
  # sits at full and empty far more often. cdc_pulse_s3: 3 flops.
  # CDC_SYNC_STAGES tells the tests, which check latencies in edges.
  export CDC_SYNC_STAGES ?= 2
  ifeq ($(TOPLEVEL),cdc_async_fifo_small)
    TOPLEVEL            := cdc_async_fifo
    COMPILE_ARGS        += -GDEPTH=4 -GSYNC_STAGES=3
    CDC_SYNC_STAGES     := 3
  endif
  ifeq ($(TOPLEVEL),cdc_pulse_s3)
    TOPLEVEL            := cdc_pulse
    COMPILE_ARGS        += -GSYNC_STAGES=3
    CDC_SYNC_STAGES     := 3
  endif
  # The crossbar at the test's map: 3 masters, slave 0 at 0x0xxx_xxxx (the
  # RAM's region), slave 1 at 0x2000_0000-0x2000_0FFF; the rest DECERR.
  ifeq ($(TOPLEVEL),axi_xbar)
    COMPILE_ARGS        += -GN=3 -GM=2 -GS_BASE=64\'h2000000000000000 -GS_MASK=64\'hFFFFF000F0000000
  endif
  # The UART FIFOs (Doom finale, step 4): sync_fifo at 16 and 2 entries;
  # uart_rx_fifo runs uart_rx's own test with a 4-byte FIFO (6 bytes kept);
  # uart_tx_fifo with 8 bytes, so the test fills it.
  export SYNC_FIFO_DEPTH ?= 16
  ifeq ($(TOPLEVEL),sync_fifo_d2)
    TOPLEVEL            := sync_fifo
    SYNC_FIFO_DEPTH     := 2
  endif
  ifeq ($(TOPLEVEL),sync_fifo)
    COMPILE_ARGS        += -GDEPTH=$(SYNC_FIFO_DEPTH)
  endif
  export UART_RX_KEEP ?= 1
  ifeq ($(TOPLEVEL),uart_rx_fifo)
    COMPILE_ARGS        += -GDEPTH=4 -GCLK_HZ=50000000 -GBAUD=115200
    UART_RX_KEEP        := 6
  endif
  ifeq ($(TOPLEVEL),uart_tx_fifo)
    COMPILE_ARGS        += -GDEPTH=8 -GCLK_HZ=50000000 -GBAUD=115200
  endif
  # The SPI flash master (Doom finale, step 4): spi_flash at the board's
  # HALF (SCK = clk / 4), _h1 and _h3 at the shortest and an odd half period.
  export SPI_HALF ?= 2
  ifneq ($(filter spi_flash_h%,$(TOPLEVEL)),)
    SPI_HALF            := $(patsubst spi_flash_h%,%,$(TOPLEVEL))
    TOPLEVEL            := spi_flash
    COMPILE_ARGS        += -GHALF=$(SPI_HALF)
  endif
  # The data cache (Doom finale, step 3): dcache is the SoC's shape (32 KiB,
  # 2 ways, 64 B lines); _small is 1 KiB, 2 ways, 32 B lines (16 sets) and
  # _dm 512 B direct-mapped with 16 B lines, which evict on far more
  # accesses. DCACHE_* tell the test the shape.
  export DCACHE_BYTES ?= 32768
  export DCACHE_WAYS  ?= 2
  export DCACHE_LINE  ?= 64
  ifeq ($(TOPLEVEL),dcache_small)
    TOPLEVEL            := dcache
    COMPILE_ARGS        += -GBYTES=1024 -GWAYS=2 -GLINE=32
    DCACHE_BYTES        := 1024
    DCACHE_LINE         := 32
  endif
  ifeq ($(TOPLEVEL),dcache_dm)
    TOPLEVEL            := dcache
    COMPILE_ARGS        += -GBYTES=512 -GWAYS=1 -GLINE=16
    DCACHE_BYTES        := 512
    DCACHE_WAYS         := 1
    DCACHE_LINE         := 16
  endif
  # The same cache through the AXI clock crossing (rtl/bus/axi_cdc.sv), its
  # memory on a second clock (tb/cdc/dcache_cdc_tb.sv): _cdc at MIG's ui_clk
  # (81.25 MHz, slower than the cache's 100), _cdc_fast at ~164 MHz.
  export DCACHE_M_PERIOD_PS ?= 12308
  ifneq ($(filter dcache_cdc dcache_cdc_fast,$(TOPLEVEL)),)
    ifeq ($(TOPLEVEL),dcache_cdc_fast)
      DCACHE_M_PERIOD_PS := 6100
    endif
    TOPLEVEL            := dcache_cdc_tb
    VERILOG_SOURCES     += $(REPO)/tb/cdc/dcache_cdc_tb.sv
  endif
  # aclk_tb: the array clock control driving AMD's MMCME2_ADV model from the
  # Vivado install (Phase H box 4). Icarus, not Verilator (the unisim is
  # timed Verilog), and local only: make aclk-check, not in make sim.
  ifeq ($(TOPLEVEL),aclk_tb)
    UNISIM              ?= $(HOME)/Xilinx/2025.2/data/verilog/src
    SIM                 := icarus
    ICARUS_BIN_DIR      := $(REPO)/tb/aclk/icarus
    VERILOG_SOURCES     := $(REPO)/tb/aclk/aclk_tb.sv $(REPO)/rtl/periph/array_clk_ctl.sv \
                           $(REPO)/rtl/cdc/cdc_sync.sv $(UNISIM)/unisims/MMCME2_ADV.v $(UNISIM)/glbl.v
    COMPILE_ARGS        := -DFORMAL -s glbl
  endif
  # The fault campaign breaks the pipeline's invariants on purpose, so the
  # core's in-RTL properties (FORMAL, --assert) would stop it at the first
  # flip: its build leaves them out, and has a build directory of its own.
  ifeq ($(MODULE),test_tmr_faults)
    COMPILE_ARGS        := $(filter-out -DFORMAL --assert,$(COMPILE_ARGS))
    BUILD_TAG           := $(BUILD_TAG)_faults
  endif
  SIM_BUILD             := sim_build/$(BUILD_TAG)
  COCOTB_RESULTS_FILE   := results_$(BUILD_TAG).xml
  include $(shell $(COCOTB_CONFIG) --makefiles)/Makefile.sim
else

# SHARD=1..4 runs one part of TESTS, so CI can run the four in parallel
# jobs (one job ran 2-4 h against GitHub's 6 h limit). Split by measured
# wall time per entry in CI, Verilator build included (run 46034758950,
# 2026-11-27): about 50, 50, 45 and 42 min; soc_llm:test_llm_demo (2026-11-30,
# ~25 min locally) joined shard 4, the lightest. Shard 3 is everything not in
# 1, 2 or 4, so a new entry is never left out of CI.
SHARD_1 := soc_cdc:test_demo
SHARD_2 := soc:test_demo soc_llm:test_llm soc_cdc:test_boot soc_cdc:test_coremark
SHARD_4 := soc_tmr:test_demo soc_tmr:test_boot soc_tmr_cdc:test_gemm soc:test_boot \
           soc_cdc:test_gemm soc_llm:test_llm_demo
SHARD_3 := $(filter-out $(SHARD_1) $(SHARD_2) $(SHARD_4),$(TESTS))
ifneq ($(filter-out $(TESTS),$(SHARD_1) $(SHARD_2) $(SHARD_4)),)
  $(error SHARD_1/2/4 name entries not in TESTS: $(filter-out $(TESTS),$(SHARD_1) $(SHARD_2) $(SHARD_4)))
endif
ifeq ($(SHARD),)
  RUN_TESTS := $(TESTS)
else ifneq ($(filter $(SHARD),1 2 3 4),)
  RUN_TESTS := $(SHARD_$(SHARD))
else
  $(error SHARD must be 1, 2, 3 or 4, not '$(SHARD)')
endif

# Run every entry even if an earlier one fails, then fail if any did -- a
# regression should report all the broken things in one pass, not just the
# first.
.PHONY: all
all:
	$(MAKE) --no-print-directory -C $(REPO) fw bench boot apps llm
	@rc=0; \
	for t in $(RUN_TESTS); do \
	  echo "=== $$t ==="; \
	  $(MAKE) --no-print-directory TEST_ONE=$$t || rc=1; \
	done; \
	if [ $$rc -ne 0 ]; then echo "REGRESSION FAILED"; fi; \
	exit $$rc

.PHONY: clean
clean::
	rm -rf sim_build results_*.xml __pycache__ dump.vcd

endif
