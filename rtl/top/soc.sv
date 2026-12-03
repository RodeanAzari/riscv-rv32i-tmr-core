// First-light SoC: the core, one dual-port RAM, four LEDs, a UART
// (transmitter and receiver) and a cycle counter. Board-independent -- clock and reset arrive ready to use --
// so cocotb can run it whole with the real program; arty_a7_top.sv adds the
// clocking and the pins.
//
// Memory map (decoded on address bits [31:28] and [4:2] only, so each region
// aliases through its window):
//
//   0x0000_0000  RAM, RAM_WORDS x 32 bits, code and data (ram_dp.sv)
//   0x1000_0000  LED      W: bits [3:0] drive the LEDs    R: their value
//   0x1000_0004  UART TX  W: bits [7:0] are sent           R: 0
//   0x1000_0008  UART ST  R: bit 0 = TX ready for a byte   W: ignored
//                            bit 1 = RX byte waiting
//                            bit 2 = RX overrun (a byte arrived unread; dropped)
//                            bit 3 = RX framing error (a byte dropped)
//   0x1000_000C  UART RX  R: bits [7:0] the waiting byte   W: acknowledge --
//                            clears bits 1-3 of UART ST, ready for the next
//   0x1000_0010  CYCLE    R: cycles since reset, mod 2^32     W: ignored
//   0x1000_0014  TMR      R: TMR mismatches since reset (0 without TMR)
//                            W: fault injection -- the word's set bits are
//                            flipped in copy B's pc, once (ignored without TMR)
//   0x1000_0018  BUSERR   R: bit 0 = an AXI access answered SLVERR/DECERR
//                            (sticky; a load from it read 0)   W: clears it
//   0x1000_001C  ACLK     the array MMCM's DRP, RST and LOCKED
//                            (rtl/periph/array_clk_ctl.sv; word stores
//                            only); reads 0 without ARRAY_CDC
//   0x1000_0020  FLASH    with FLASH_EN only (the Doom finale; address bit 5
//                            then decoded too): the SPI flash master
//                            (rtl/periph/spi_flash.sv)
//                            W: bits [7:0] a byte to shift out, bit 8 =
//                               chip select for it; dropped while busy
//                               (word stores: a byte store repeats its byte
//                               in every lane, bit 8 included)
//                            R: bits [7:0] the bytes shifted in by the last
//                               transfer, bit 8 = busy
//   0x2000_0000  AXI      the AXI4-Lite region (Phase G): the DMA engine's
//                            registers at 0x2000_0000-0x2000_0FFF (DMA-Engine's
//                            map, rtl/bus/dmaeng.sv); the GEMM accelerator's
//                            registers at 0x2000_1000-0x2000_1FFF and its
//                            buffers at 0x2010_0000 (A), 0x2010_4000 (W),
//                            0x2010_8000 (C) (rtl/accel/gemm_accel.sv; the
//                            DMA fills and empties them); with EXT_EN, an
//                            external AXI4-Lite slave at 0x2000_2000-
//                            0x2000_2FFF (the ext_* ports). Loads and stores
//                            here hold the core until the bus answers
//                            (core_axil_bridge.sv); RAM and I/O never do.
//   0x8000_0000  DDR      with DDR_EN only (the Doom finale): 256 MB behind
//                            the data cache (rtl/cache/dcache.sv), which
//                            holds the core on a miss; the cache and the DMA
//                            reach it through the crossbar, then the clock
//                            crossing (rtl/bus/axi_cdc.sv) to the ddr_* AXI4
//                            master on clk_ddr_i (MIG's ui_clk). No coherency:
//                            software evicts the cache around DMA copies
//                            (dcache.sv). Without DDR_EN nothing answers
//                            there, as anywhere unmapped.
//
// The DMA engine's AXI4 master reaches the RAM through the core's data port
// (port B) in the cycles the core issues no load or store: the core keeps
// fixed priority and never waits for the DMA (axi_ram_port.sv). Its
// interrupt is not connected: the core has none; software polls.
//
// The cycle counter is how software times itself (the core has no CSRs, so
// rdcycle is an illegal instruction). 32 bits wrap after 43 s at 100 MHz;
// the difference of two reads is exact for any interval shorter than that.
//
// A byte written to UART TX while it is not ready is dropped: software polls
// UART ST first. Receiving is read, then acknowledge with a write: reading
// UART RX changes nothing, because the core's data port has no read enable
// and so the SoC cannot tell a load from an address merely passing by. Byte
// stores (sb) work on every register: the core puts a byte in every lane and
// raises its strobe, and the registers read lane 0.
//
// The core's data port is BRAM-timed: the address is taken at the end of EX
// and the load data is expected during MEM. The I/O read path matches it with
// one register, so a load from I/O lands exactly like a load from RAM.
module soc #(
    parameter int unsigned CLK_HZ    = 50_000_000,
    parameter int unsigned BAUD      = 115_200,
    parameter int unsigned RAM_WORDS = 8192,
    parameter string       INIT_FILE = "",
    // Triple modular redundancy: three voted copies of the core
    // (rtl/tmr/riscv_core_tmr.sv) instead of one. Either way the core is at
    // g_cpu.u_core.
    parameter bit          TMR       = 1'b0,
    // M extension (riscv_core M_EXT, Phase H): RV32IM, each copy with its unit.
    parameter bit          M_EXT     = 1'b0,
    // The systolic array on clk_array_i (gemm_accel ARRAY_CDC, Phase H).
    // With 0, clk_array_i is unused.
    parameter bit          ARRAY_CDC = 1'b0,
    // Weight-transform hook (gemm_accel WX_EXT, Phase H): with 1 the array
    // loads wx_w_i; with 0 (identity) wx_w_i is unused.
    parameter bit          WX_EXT    = 1'b0,
    // An external AXI4-Lite slave window at 0x2000_2000-0x2000_2FFF on the
    // ext_* ports (fpga-coord 0014, P4's registers). With 0 the window
    // answers DECERR like any unmapped address, the outputs are 0 and the
    // inputs unused: the SoC is the one without the parameter.
    parameter bit          EXT_EN    = 1'b0,
    // DDR at 0x8000_0000 behind the data cache, on the ddr_* ports (Doom
    // finale). With 0 the ports are 0 / unused and nothing is added.
    parameter bit          DDR_EN    = 1'b0,
    // The GEMM accelerator. With 0 (the Doom build: its block RAM goes to
    // the image) its two slaves are left out, their windows answer DECERR,
    // and the wx_* outputs are 0.
    parameter bit          ACCEL_EN  = 1'b1,
    // The SPI flash master at 0x1000_0020 on the flash_* ports (Doom finale:
    // the WAD). With 0 the outputs idle (deselected) and the input is unused.
    parameter bit          FLASH_EN  = 1'b0,
    parameter int unsigned FLASH_HALF = 2,     // spi_flash HALF: SCK = clk_i / 4
    // UART FIFOs (Doom finale: frames out, keys in), bytes, powers of two;
    // 0 = none, the one-byte uart_tx / uart_rx. With a TX FIFO, UART ST's TX
    // ready means room in it (rtl/periph/uart_tx_fifo.sv); with an RX FIFO
    // the receiver keeps UART_RX_FIFO + 2 bytes (rtl/periph/uart_rx_fifo.sv).
    // The registers are the same either way.
    parameter int unsigned UART_TX_FIFO = 0,
    parameter int unsigned UART_RX_FIFO = 0
) (
    input  logic       clk_i,
    input  logic       rst_i,
    input  logic       clk_array_i,
    // the array MMCM's reset, lock and DRP (ACLK; DCLK is clk_i). With
    // ARRAY_CDC = 0 the outputs are 0 and the inputs unused.
    output logic        aclk_rst_o,
    input  logic        aclk_locked_i,
    output logic        drp_den_o,
    output logic        drp_dwe_o,
    output logic [6:0]  drp_daddr_o,
    output logic [15:0] drp_di_o,
    input  logic [15:0] drp_do_i,
    input  logic        drp_drdy_i,
    // the accelerator's weight-transform hook, on clk_i (contract in
    // rtl/accel/gemm_accel_seq.sv); a 16x16 array
    output logic         wx_start_o,
    output logic         wx_valid_o,
    output logic [15:0]  wx_kt_o,
    output logic [15:0]  wx_nt_o,
    output logic [3:0]   wx_row_o,
    output logic [15:0]  wx_pad_o,
    output logic [127:0] wx_w_o,
    input  logic [127:0] wx_w_i,
    output logic [3:0] led_o,
    output logic       uart_tx_o,
    input  logic       uart_rx_i,
    // the SPI flash (FLASH_EN), on clk_i
    output logic       flash_sck_o,
    output logic       flash_cs_n_o,
    output logic       flash_mosi_o,
    input  logic       flash_miso_i,
    // the external window (EXT_EN), an AXI4-Lite master on clk_i: the
    // address is the offset in the window. A slave may hold READY low as
    // long as it likes (the core waits); SLVERR or DECERR sets BUSERR.
    output logic [11:0] ext_awaddr_o,
    output logic        ext_awvalid_o,
    input  logic        ext_awready_i,
    output logic [31:0] ext_wdata_o,
    output logic [3:0]  ext_wstrb_o,
    output logic        ext_wvalid_o,
    input  logic        ext_wready_i,
    input  logic [1:0]  ext_bresp_i,
    input  logic        ext_bvalid_i,
    output logic        ext_bready_o,
    output logic [11:0] ext_araddr_o,
    output logic        ext_arvalid_o,
    input  logic        ext_arready_i,
    input  logic [31:0] ext_rdata_i,
    input  logic [1:0]  ext_rresp_i,
    input  logic        ext_rvalid_i,
    output logic        ext_rready_o,
    // DDR (DDR_EN): an AXI4 master on clk_ddr_i, unrelated to clk_i; the
    // address is the offset in DDR. No IDs: one read and one write at a
    // time. Its side of the crossing is reset from rst_i (synchronized), so
    // the board holds rst_i until the controller is ready and never resets
    // the controller without it.
    input  logic        clk_ddr_i,
    output logic [27:0] ddr_araddr_o,
    output logic [7:0]  ddr_arlen_o,
    output logic [2:0]  ddr_arsize_o,
    output logic [1:0]  ddr_arburst_o,
    output logic        ddr_arvalid_o,
    input  logic        ddr_arready_i,
    input  logic [31:0] ddr_rdata_i,
    input  logic [1:0]  ddr_rresp_i,
    input  logic        ddr_rlast_i,
    input  logic        ddr_rvalid_i,
    output logic        ddr_rready_o,
    output logic [27:0] ddr_awaddr_o,
    output logic [7:0]  ddr_awlen_o,
    output logic [2:0]  ddr_awsize_o,
    output logic [1:0]  ddr_awburst_o,
    output logic        ddr_awvalid_o,
    input  logic        ddr_awready_i,
    output logic [31:0] ddr_wdata_o,
    output logic [3:0]  ddr_wstrb_o,
    output logic        ddr_wlast_o,
    output logic        ddr_wvalid_o,
    input  logic        ddr_wready_i,
    input  logic [1:0]  ddr_bresp_i,
    input  logic        ddr_bvalid_i,
    output logic        ddr_bready_o,

    // The core's pipeline registers and writeback, for the board top's ILA
    // (make impl ILA=1). Left open otherwise, and then trimmed.
    output logic [31:0] dbg_if_id_pc_o,
    output logic [31:0] dbg_if_id_instr_o,
    output logic [31:0] dbg_id_ex_pc_o,
    output logic [31:0] dbg_id_ex_instr_o,
    output logic [31:0] dbg_ex_mem_pc_o,
    output logic [31:0] dbg_ex_mem_instr_o,
    output logic [31:0] dbg_ex_mem_alu_result_o,
    output logic [31:0] dbg_mem_wb_pc_o,
    output logic [31:0] dbg_mem_wb_instr_o,
    output logic        dbg_wb_rd_we_o,
    output logic [4:0]  dbg_wb_rd_addr_o,
    output logic [31:0] dbg_wb_rd_wdata_o,
    output logic        dbg_halt_o
);

  localparam int unsigned RAM_AW = $clog2(RAM_WORDS);

  localparam logic [3:0] REGION_RAM = 4'h0;
  localparam logic [3:0] REGION_IO  = 4'h1;
  localparam logic [2:0] IO_LED     = 3'd0;
  localparam logic [2:0] IO_UART_TX = 3'd1;
  localparam logic [2:0] IO_UART_ST = 3'd2;
  localparam logic [2:0] IO_UART_RX = 3'd3;
  localparam logic [2:0] IO_CYCLE   = 3'd4;
  localparam logic [2:0] IO_TMR     = 3'd5;
  localparam logic [2:0] IO_BUSERR  = 3'd6;
  localparam logic [2:0] IO_ACLK    = 3'd7;
  localparam logic [3:0] REGION_AXI = 4'h2;
  localparam logic [3:0] REGION_DDR = 4'h8;
  localparam int unsigned DMA_OFF_W = 12;      // the DMA's 4 KiB register window
  localparam int unsigned ACC_OFF_W = 12;      // the accelerator's, likewise
  localparam int unsigned ACC_BUF   = 16384;   // bytes per buffer (A, W, C)
  localparam int unsigned EXT_OFF_W = 12;      // the external window, 4 KiB

  logic [31:0] imem_addr, imem_rdata;
  logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;
  logic [3:0]  dmem_wstrb;
  logic        dmem_we;

  // The core, single or triplicated. Its remaining debug outputs (operand
  // values, RVFI) are left open on purpose: not needed by this top. Waived
  // here only.
  logic [31:0] tmr_mismatches;
  logic        io_we;
  logic        dmem_re, dmem_ready;

  /* verilator lint_off PINCONNECTEMPTY */
  if (TMR) begin : g_cpu
    // The injection, registered: a pulse a cycle after the store, so the
    // store's decode does not reach copy B's pc in the same cycle.
    logic [31:0] inject_q;

    always_ff @(posedge clk_i) begin
      if (rst_i) inject_q <= '0;
      else       inject_q <= (io_we && (dmem_addr[4:2] == IO_TMR)) ? dmem_wdata : '0;
    end

    riscv_core_tmr #(.MEM_WAIT(1'b1), .M_EXT(M_EXT)) u_core (
        .clk_i               (clk_i),
        .rst_i               (rst_i),
        .imem_addr_o         (imem_addr),
        .imem_rdata_i        (imem_rdata),
        .dmem_addr_o         (dmem_addr),
        .dmem_wdata_o        (dmem_wdata),
        .dmem_wstrb_o        (dmem_wstrb),
        .dmem_we_o           (dmem_we),
        .dmem_re_o           (dmem_re),
        .dmem_rdata_i        (dmem_rdata),
        .dmem_ready_i        (dmem_ready),
        .wb_rd_we_o          (dbg_wb_rd_we_o),
        .wb_rd_addr_o        (dbg_wb_rd_addr_o),
        .wb_rd_wdata_o       (dbg_wb_rd_wdata_o),
        .halt_o              (dbg_halt_o),
        .mismatch_o          (),
        .disagree_o          (),
        .mismatch_count_o    (tmr_mismatches),
        .inject_pc_i         (inject_q),
  `ifdef RISCV_FORMAL
        .rvfi_valid_o        (),
        .rvfi_order_o        (),
        .rvfi_insn_o         (),
        .rvfi_trap_o         (),
        .rvfi_halt_o         (),
        .rvfi_intr_o         (),
        .rvfi_rs1_addr_o     (),
        .rvfi_rs2_addr_o     (),
        .rvfi_rs1_rdata_o    (),
        .rvfi_rs2_rdata_o    (),
        .rvfi_rd_addr_o      (),
        .rvfi_rd_wdata_o     (),
        .rvfi_pc_rdata_o     (),
        .rvfi_pc_wdata_o     (),
        .rvfi_mem_addr_o     (),
        .rvfi_mem_rmask_o    (),
        .rvfi_mem_wmask_o    (),
        .rvfi_mem_rdata_o    (),
        .rvfi_mem_wdata_o    (),
  `endif
        .if_id_pc_o          (dbg_if_id_pc_o),
        .if_id_instr_o       (dbg_if_id_instr_o),
        .id_ex_pc_o          (dbg_id_ex_pc_o),
        .id_ex_instr_o       (dbg_id_ex_instr_o),
        .id_ex_rs1_addr_o    (),
        .id_ex_rs2_addr_o    (),
        .id_ex_rs1_rdata_o   (),
        .id_ex_rs2_rdata_o   (),
        .id_ex_imm_o         (),
        .id_ex_rd_addr_o     (),
        .ex_mem_pc_o         (dbg_ex_mem_pc_o),
        .ex_mem_instr_o      (dbg_ex_mem_instr_o),
        .ex_mem_alu_result_o (dbg_ex_mem_alu_result_o),
        .ex_mem_rd_addr_o    (),
        .ex_mem_rd_we_o      (),
        .mem_wb_pc_o         (dbg_mem_wb_pc_o),
        .mem_wb_instr_o      (dbg_mem_wb_instr_o)
    );
  end else begin : g_cpu
    riscv_core #(.MEM_WAIT(1'b1), .M_EXT(M_EXT)) u_core (
        .clk_i               (clk_i),
        .rst_i               (rst_i),
  `ifdef FORMAL
        .f_regs_o            (),
        .f_mlive_o           (),
        .f_mok_o             (),
  `endif
        .imem_addr_o         (imem_addr),
        .imem_rdata_i        (imem_rdata),
        .dmem_addr_o         (dmem_addr),
        .dmem_wdata_o        (dmem_wdata),
        .dmem_wstrb_o        (dmem_wstrb),
        .dmem_we_o           (dmem_we),
        .dmem_re_o           (dmem_re),
        .dmem_rdata_i        (dmem_rdata),
        .dmem_ready_i        (dmem_ready),
        .wb_rd_we_o          (dbg_wb_rd_we_o),
        .wb_rd_addr_o        (dbg_wb_rd_addr_o),
        .wb_rd_wdata_o       (dbg_wb_rd_wdata_o),
        .halt_o              (dbg_halt_o),
        // Not voted: VOTED = 0, so the vote inputs are ignored.
        .halt_next_o         (),
        .vote_pc_i           ('0),
        .vote_halt_i         ('0),
        .vote_rd_we_i        (1'b0),
        .vote_rd_addr_i      ('0),
        .vote_rd_wdata_i     ('0),
  `ifdef RISCV_FORMAL
        .rvfi_valid_o        (),
        .rvfi_order_o        (),
        .rvfi_insn_o         (),
        .rvfi_trap_o         (),
        .rvfi_halt_o         (),
        .rvfi_intr_o         (),
        .rvfi_rs1_addr_o     (),
        .rvfi_rs2_addr_o     (),
        .rvfi_rs1_rdata_o    (),
        .rvfi_rs2_rdata_o    (),
        .rvfi_rd_addr_o      (),
        .rvfi_rd_wdata_o     (),
        .rvfi_pc_rdata_o     (),
        .rvfi_pc_wdata_o     (),
        .rvfi_mem_addr_o     (),
        .rvfi_mem_rmask_o    (),
        .rvfi_mem_wmask_o    (),
        .rvfi_mem_rdata_o    (),
        .rvfi_mem_wdata_o    (),
  `endif
        .if_id_pc_o          (dbg_if_id_pc_o),
        .if_id_instr_o       (dbg_if_id_instr_o),
        .id_ex_pc_o          (dbg_id_ex_pc_o),
        .id_ex_instr_o       (dbg_id_ex_instr_o),
        .id_ex_rs1_addr_o    (),
        .id_ex_rs2_addr_o    (),
        .id_ex_rs1_rdata_o   (),
        .id_ex_rs2_rdata_o   (),
        .id_ex_imm_o         (),
        .id_ex_rd_addr_o     (),
        .ex_mem_pc_o         (dbg_ex_mem_pc_o),
        .ex_mem_instr_o      (dbg_ex_mem_instr_o),
        .ex_mem_alu_result_o (dbg_ex_mem_alu_result_o),
        .ex_mem_rd_addr_o    (),
        .ex_mem_rd_we_o      (),
        .mem_wb_pc_o         (dbg_mem_wb_pc_o),
        .mem_wb_instr_o      (dbg_mem_wb_instr_o)
    );
    assign tmr_mismatches = '0;
  end
  /* verilator lint_on PINCONNECTEMPTY */

  // ---- decode ----
  // Partial decode, so the bits between the region nibble and the RAM index
  // are ignored (regions alias), as are the byte offsets, which the strobes
  // carry. Named unused_* so lint knows it is deliberate.
  logic unused_addr_bits;
  assign unused_addr_bits = ^{imem_addr[31:RAM_AW+2], imem_addr[1:0],
                              dmem_addr[27:RAM_AW+2], dmem_addr[1:0]};

  logic io_sel, ram_sel, axi_sel, ddr_sel, flash_sel;
  assign io_sel  = (dmem_addr[31:28] == REGION_IO);
  assign flash_sel = FLASH_EN && dmem_addr[5];   // within the I/O region
  assign ram_sel = (dmem_addr[31:28] == REGION_RAM);
  assign axi_sel = (dmem_addr[31:28] == REGION_AXI);
  assign ddr_sel = DDR_EN && (dmem_addr[31:28] == REGION_DDR);

  // ---- AXI region: the core's bridge, the crossbar, the DMA engine ----
  // The core waits on whichever of the bridge and the data cache holds its
  // access; each is ready whenever it holds none, so the AND is the one
  // that does. After reset the cache sweeps its tags (dcache.sv): with
  // DDR_EN the core starts that many cycles later.
  logic        axi_req, bus_err, bridge_ready, bridge_err;
  logic        ddr_ready, ddr_err;
  logic [31:0] axi_rdata, ddr_rdata;
  assign axi_req    = axi_sel && (dmem_re || dmem_we);
  assign dmem_ready = bridge_ready && ddr_ready;
  assign bus_err    = bridge_err || ddr_err;

  logic [31:0] lite_awaddr, lite_araddr, lite_wdata, lite_rdata;
  logic [3:0]  lite_wstrb;
  logic [1:0]  lite_bresp, lite_rresp;
  logic        lite_awvalid, lite_awready, lite_wvalid, lite_wready;
  logic        lite_bvalid, lite_bready, lite_arvalid, lite_arready;
  logic        lite_rvalid, lite_rready;

  core_axil_bridge u_bridge (
      .clk_i       (clk_i),
      .rst_i       (rst_i),
      .req_i       (axi_req),
      .we_i        (dmem_we),
      .addr_i      (dmem_addr),
      .wdata_i     (dmem_wdata),
      .wstrb_i     (dmem_wstrb),
      .ready_o     (bridge_ready),
      .rdata_o     (axi_rdata),
      .err_o       (bridge_err),
      .err_clr_i   (io_we && (dmem_addr[4:2] == IO_BUSERR)),
      .m_awaddr_o  (lite_awaddr),
      .m_awvalid_o (lite_awvalid),
      .m_awready_i (lite_awready),
      .m_wdata_o   (lite_wdata),
      .m_wstrb_o   (lite_wstrb),
      .m_wvalid_o  (lite_wvalid),
      .m_wready_i  (lite_wready),
      .m_bresp_i   (lite_bresp),
      .m_bvalid_i  (lite_bvalid),
      .m_bready_o  (lite_bready),
      .m_araddr_o  (lite_araddr),
      .m_arvalid_o (lite_arvalid),
      .m_arready_i (lite_arready),
      .m_rdata_i   (lite_rdata),
      .m_rresp_i   (lite_rresp),
      .m_rvalid_i  (lite_rvalid),
      .m_rready_o  (lite_rready)
  );

  logic [31:0] dma_araddr, dma_awaddr, dma_rdata, dma_wdata;
  logic [7:0]  dma_arlen, dma_awlen;
  logic [2:0]  dma_arsize, dma_awsize;
  logic [1:0]  dma_arburst, dma_awburst, dma_rresp, dma_bresp;
  logic [3:0]  dma_wstrb;
  logic        dma_arvalid, dma_arready, dma_rlast, dma_rvalid, dma_rready;
  logic        dma_awvalid, dma_awready, dma_wlast, dma_wvalid, dma_wready;
  logic        dma_bvalid, dma_bready, dma_irq;

  // ---- the AXI4 interconnect ----
  // masters: 0 the core's bridge (single beats), 1 the DMA engine,
  //          2 with DDR_EN only: the data cache (line bursts)
  // slaves:  0 the RAM, through port B (0x0xxx_xxxx, aliasing as above)
  //          1 the DMA's registers (0x2000_0000-0x2000_0FFF), AXI4-Lite
  //            behind axi_to_axil
  //          2 the accelerator's registers (0x2000_1000-0x2000_1FFF), likewise
  //          3 the accelerator's buffers (0x2010_0000, four ACC_BUF slots)
  //            (2 and 3 match nothing without ACCEL_EN: the slots stay, so
  //            the numbers below do not move)
  //          4 with EXT_EN only: the external window (0x2000_2000-
  //            0x2000_2FFF), AXI4-Lite behind axi_to_axil, on ext_*
  //          4, or 5 with EXT_EN, with DDR_EN only: DDR (0x8000_0000-
  //            0x8FFF_FFFF) through the clock crossing, on ddr_*
  // anything else in the AXI region answers DECERR, and BUSERR shows it
  localparam int unsigned  XN        = DDR_EN ? 3 : 2;   // the crossbar's masters
  localparam int unsigned  XM        = 4 + int'(EXT_EN) + int'(DDR_EN);   // its slaves
  localparam int unsigned  XS_EXT    = 4;                // slot of the external window
  localparam int unsigned  XS_DDR    = 4 + int'(EXT_EN); // slot of DDR
  // a mask of 0 with a base not 0 matches no address: an absent slave
  localparam logic [31:0]  ACC_REG_MASK = ACCEL_EN ? 32'hFFFF_F000 : 32'h0;
  localparam logic [31:0]  ACC_BUF_MASK = ACCEL_EN ? ~(32'(4 * ACC_BUF) - 32'd1) : 32'h0;
  localparam logic [127:0] XBAR_BASE4 = {32'h2010_0000, 32'h2000_1000,
                                         32'h2000_0000, 32'h0000_0000};
  localparam logic [127:0] XBAR_MASK4 = {ACC_BUF_MASK, ACC_REG_MASK,
                                         32'hFFFF_F000, 32'hF000_0000};
  // the full map, the optional slots packed down; the crossbar takes the
  // first XM
  localparam logic [191:0] XBAR_BASE6 = EXT_EN ? {32'h8000_0000, 32'h2000_2000, XBAR_BASE4}
                                               : {32'h0, 32'h8000_0000, XBAR_BASE4};
  localparam logic [191:0] XBAR_MASK6 = EXT_EN ? {32'hF000_0000, 32'hFFFF_F000, XBAR_MASK4}
                                               : {32'h0, 32'hF000_0000, XBAR_MASK4};
  localparam logic [XM*32-1:0] XBAR_BASE = XBAR_BASE6[XM*32-1:0];
  localparam logic [XM*32-1:0] XBAR_MASK = XBAR_MASK6[XM*32-1:0];

  // the crossbar's master side, slot m for master m
  logic [XN-1:0][31:0] xm_araddr, xm_awaddr, xm_wdata;
  logic [XN-1:0][7:0]  xm_arlen, xm_awlen;
  logic [XN-1:0][2:0]  xm_arsize, xm_awsize;
  logic [XN-1:0][1:0]  xm_arburst, xm_awburst;
  logic [XN-1:0][3:0]  xm_wstrb;
  logic [XN-1:0]       xm_arvalid, xm_awvalid, xm_wlast, xm_wvalid, xm_rready, xm_bready;
  logic [XN-1:0]       xm_arready, xm_awready, xm_wready, xm_rvalid, xm_rlast, xm_bvalid;
  logic [XN-1:0][31:0] xm_rdata;
  logic [XN-1:0][1:0]  xm_rresp, xm_bresp;

  // master 0, the bridge: AXI4-Lite, so single full-width INCR beats, WLAST high
  assign xm_araddr[0]  = lite_araddr;
  assign xm_arlen[0]   = 8'd0;
  assign xm_arsize[0]  = 3'd2;
  assign xm_arburst[0] = 2'b01;
  assign xm_arvalid[0] = lite_arvalid;
  assign xm_rready[0]  = lite_rready;
  assign xm_awaddr[0]  = lite_awaddr;
  assign xm_awlen[0]   = 8'd0;
  assign xm_awsize[0]  = 3'd2;
  assign xm_awburst[0] = 2'b01;
  assign xm_awvalid[0] = lite_awvalid;
  assign xm_wdata[0]   = lite_wdata;
  assign xm_wstrb[0]   = lite_wstrb;
  assign xm_wlast[0]   = 1'b1;
  assign xm_wvalid[0]  = lite_wvalid;
  assign xm_bready[0]  = lite_bready;
  // master 1, the DMA engine
  assign xm_araddr[1]  = dma_araddr;
  assign xm_arlen[1]   = dma_arlen;
  assign xm_arsize[1]  = dma_arsize;
  assign xm_arburst[1] = dma_arburst;
  assign xm_arvalid[1] = dma_arvalid;
  assign xm_rready[1]  = dma_rready;
  assign xm_awaddr[1]  = dma_awaddr;
  assign xm_awlen[1]   = dma_awlen;
  assign xm_awsize[1]  = dma_awsize;
  assign xm_awburst[1] = dma_awburst;
  assign xm_awvalid[1] = dma_awvalid;
  assign xm_wdata[1]   = dma_wdata;
  assign xm_wstrb[1]   = dma_wstrb;
  assign xm_wlast[1]   = dma_wlast;
  assign xm_wvalid[1]  = dma_wvalid;
  assign xm_bready[1]  = dma_bready;
  // master 2 (DDR_EN), the data cache: assigned in g_ddr below

  logic [31:0] xram_araddr, xram_awaddr, xram_wdata, xram_rdata;
  logic [7:0]  xram_arlen, xram_awlen;
  logic [2:0]  xram_arsize, xram_awsize;
  logic [1:0]  xram_arburst, xram_awburst, xram_rresp, xram_bresp;
  logic [3:0]  xram_wstrb;
  logic        xram_arvalid, xram_arready, xram_rlast, xram_rvalid, xram_rready;
  logic        xram_awvalid, xram_awready, xram_wlast, xram_wvalid, xram_wready;
  logic        xram_bvalid, xram_bready;

  logic [31:0] xreg_araddr, xreg_awaddr, xreg_wdata, xreg_rdata;
  logic [7:0]  xreg_arlen, xreg_awlen;
  logic [2:0]  xreg_arsize, xreg_awsize;
  logic [1:0]  xreg_arburst, xreg_awburst, xreg_rresp, xreg_bresp;
  logic [3:0]  xreg_wstrb;
  logic        xreg_arvalid, xreg_arready, xreg_rlast, xreg_rvalid, xreg_rready;
  logic        xreg_awvalid, xreg_awready, xreg_wlast, xreg_wvalid, xreg_wready;
  logic        xreg_bvalid, xreg_bready;

  logic [31:0] xacc_araddr, xacc_awaddr, xacc_wdata, xacc_rdata;
  logic [7:0]  xacc_arlen, xacc_awlen;
  logic [2:0]  xacc_arsize, xacc_awsize;
  logic [1:0]  xacc_arburst, xacc_awburst, xacc_rresp, xacc_bresp;
  logic [3:0]  xacc_wstrb;
  logic        xacc_arvalid, xacc_arready, xacc_rlast, xacc_rvalid, xacc_rready;
  logic        xacc_awvalid, xacc_awready, xacc_wlast, xacc_wvalid, xacc_wready;
  logic        xacc_bvalid, xacc_bready;

  logic [31:0] xbuf_araddr, xbuf_awaddr, xbuf_wdata, xbuf_rdata;
  logic [7:0]  xbuf_arlen, xbuf_awlen;
  logic [2:0]  xbuf_arsize, xbuf_awsize;
  logic [1:0]  xbuf_arburst, xbuf_awburst, xbuf_rresp, xbuf_bresp;
  logic [3:0]  xbuf_wstrb;
  logic        xbuf_arvalid, xbuf_arready, xbuf_rlast, xbuf_rvalid, xbuf_rready;
  logic        xbuf_awvalid, xbuf_awready, xbuf_wlast, xbuf_wvalid, xbuf_wready;
  logic        xbuf_bvalid, xbuf_bready;

  // the crossbar's slave side, slot s for slave s
  logic [XM-1:0][31:0] xs_araddr, xs_awaddr, xs_wdata, xs_rdata;
  logic [XM-1:0][7:0]  xs_arlen, xs_awlen;
  logic [XM-1:0][2:0]  xs_arsize, xs_awsize;
  logic [XM-1:0][1:0]  xs_arburst, xs_awburst, xs_rresp, xs_bresp;
  logic [XM-1:0][3:0]  xs_wstrb;
  logic [XM-1:0]       xs_arvalid, xs_arready, xs_rlast, xs_rvalid, xs_rready;
  logic [XM-1:0]       xs_awvalid, xs_awready, xs_wlast, xs_wvalid, xs_wready;
  logic [XM-1:0]       xs_bvalid, xs_bready;

  // its formal-only ports serve tb/formal/axi_xbar_formal.sv, not this top
  /* verilator lint_off PINCONNECTEMPTY */
  axi_xbar #(
      .N      (XN),
      .M      (XM),
      .S_BASE (XBAR_BASE),
      .S_MASK (XBAR_MASK)
  ) u_xbar (
      .clk_i       (clk_i),
      .rst_i       (rst_i),
`ifdef FORMAL
      .f_rb_o      (),
      .f_wb_o      (),
      .f_wl_o      (),
`endif
      .m_araddr_i  (xm_araddr),
      .m_arlen_i   (xm_arlen),
      .m_arsize_i  (xm_arsize),
      .m_arburst_i (xm_arburst),
      .m_arvalid_i (xm_arvalid),
      .m_arready_o (xm_arready),
      .m_rdata_o   (xm_rdata),
      .m_rresp_o   (xm_rresp),
      .m_rlast_o   (xm_rlast),
      .m_rvalid_o  (xm_rvalid),
      .m_rready_i  (xm_rready),
      .m_awaddr_i  (xm_awaddr),
      .m_awlen_i   (xm_awlen),
      .m_awsize_i  (xm_awsize),
      .m_awburst_i (xm_awburst),
      .m_awvalid_i (xm_awvalid),
      .m_awready_o (xm_awready),
      .m_wdata_i   (xm_wdata),
      .m_wstrb_i   (xm_wstrb),
      .m_wlast_i   (xm_wlast),
      .m_wvalid_i  (xm_wvalid),
      .m_wready_o  (xm_wready),
      .m_bresp_o   (xm_bresp),
      .m_bvalid_o  (xm_bvalid),
      .m_bready_i  (xm_bready),
      .s_araddr_o  (xs_araddr),
      .s_arlen_o   (xs_arlen),
      .s_arsize_o  (xs_arsize),
      .s_arburst_o (xs_arburst),
      .s_arvalid_o (xs_arvalid),
      .s_arready_i (xs_arready),
      .s_rdata_i   (xs_rdata),
      .s_rresp_i   (xs_rresp),
      .s_rlast_i   (xs_rlast),
      .s_rvalid_i  (xs_rvalid),
      .s_rready_o  (xs_rready),
      .s_awaddr_o  (xs_awaddr),
      .s_awlen_o   (xs_awlen),
      .s_awsize_o  (xs_awsize),
      .s_awburst_o (xs_awburst),
      .s_awvalid_o (xs_awvalid),
      .s_awready_i (xs_awready),
      .s_wdata_o   (xs_wdata),
      .s_wstrb_o   (xs_wstrb),
      .s_wlast_o   (xs_wlast),
      .s_wvalid_o  (xs_wvalid),
      .s_wready_i  (xs_wready),
      .s_bresp_i   (xs_bresp),
      .s_bvalid_i  (xs_bvalid),
      .s_bready_o  (xs_bready)
  );
  /* verilator lint_on PINCONNECTEMPTY */

  // slots 0-3, the four slaves every build has
  assign {xbuf_araddr, xacc_araddr, xreg_araddr, xram_araddr} = xs_araddr[3:0];
  assign {xbuf_arlen, xacc_arlen, xreg_arlen, xram_arlen} = xs_arlen[3:0];
  assign {xbuf_arsize, xacc_arsize, xreg_arsize, xram_arsize} = xs_arsize[3:0];
  assign {xbuf_arburst, xacc_arburst, xreg_arburst, xram_arburst} = xs_arburst[3:0];
  assign {xbuf_arvalid, xacc_arvalid, xreg_arvalid, xram_arvalid} = xs_arvalid[3:0];
  // Without ACCEL_EN the accelerator's two slots answer nothing (their
  // windows match no address, so the crossbar never selects them) and
  // nothing reads its outputs, so synthesis trims it whole. The instance
  // stays, so its hierarchical name (u_accel) is the same in every build.
  localparam bit AE = ACCEL_EN;
  assign xs_arready[3:0] = {xbuf_arready & AE, xacc_arready & AE, xreg_arready, xram_arready};
  assign xs_rdata[3:0] = {xbuf_rdata & {32{AE}}, xacc_rdata & {32{AE}}, xreg_rdata, xram_rdata};
  assign xs_rresp[3:0] = {xbuf_rresp & {2{AE}}, xacc_rresp & {2{AE}}, xreg_rresp, xram_rresp};
  assign xs_rlast[3:0] = {xbuf_rlast & AE, xacc_rlast & AE, xreg_rlast, xram_rlast};
  assign xs_rvalid[3:0] = {xbuf_rvalid & AE, xacc_rvalid & AE, xreg_rvalid, xram_rvalid};
  assign {xbuf_rready, xacc_rready, xreg_rready, xram_rready} = xs_rready[3:0];
  assign {xbuf_awaddr, xacc_awaddr, xreg_awaddr, xram_awaddr} = xs_awaddr[3:0];
  assign {xbuf_awlen, xacc_awlen, xreg_awlen, xram_awlen} = xs_awlen[3:0];
  assign {xbuf_awsize, xacc_awsize, xreg_awsize, xram_awsize} = xs_awsize[3:0];
  assign {xbuf_awburst, xacc_awburst, xreg_awburst, xram_awburst} = xs_awburst[3:0];
  assign {xbuf_awvalid, xacc_awvalid, xreg_awvalid, xram_awvalid} = xs_awvalid[3:0];
  assign xs_awready[3:0] = {xbuf_awready & AE, xacc_awready & AE, xreg_awready, xram_awready};
  assign {xbuf_wdata, xacc_wdata, xreg_wdata, xram_wdata} = xs_wdata[3:0];
  assign {xbuf_wstrb, xacc_wstrb, xreg_wstrb, xram_wstrb} = xs_wstrb[3:0];
  assign {xbuf_wlast, xacc_wlast, xreg_wlast, xram_wlast} = xs_wlast[3:0];
  assign {xbuf_wvalid, xacc_wvalid, xreg_wvalid, xram_wvalid} = xs_wvalid[3:0];
  assign xs_wready[3:0] = {xbuf_wready & AE, xacc_wready & AE, xreg_wready, xram_wready};
  assign xs_bresp[3:0] = {xbuf_bresp & {2{AE}}, xacc_bresp & {2{AE}}, xreg_bresp, xram_bresp};
  assign xs_bvalid[3:0] = {xbuf_bvalid & AE, xacc_bvalid & AE, xreg_bvalid, xram_bvalid};
  assign {xbuf_bready, xacc_bready, xreg_bready, xram_bready} = xs_bready[3:0];

  assign lite_arready = xm_arready[0];
  assign lite_awready = xm_awready[0];
  assign lite_wready  = xm_wready[0];
  assign lite_rvalid  = xm_rvalid[0];
  assign lite_rdata   = xm_rdata[0];
  assign lite_rresp   = xm_rresp[0];
  assign lite_bvalid  = xm_bvalid[0];
  assign lite_bresp   = xm_bresp[0];
  assign dma_arready  = xm_arready[1];
  assign dma_awready  = xm_awready[1];
  assign dma_wready   = xm_wready[1];
  assign dma_rvalid   = xm_rvalid[1];
  assign dma_rdata    = xm_rdata[1];
  assign dma_rresp    = xm_rresp[1];
  assign dma_rlast    = xm_rlast[1];
  assign dma_bvalid   = xm_bvalid[1];
  assign dma_bresp    = xm_bresp[1];
  // master 0 is AXI4-Lite: no RLAST
  logic unused_lite_rlast;
  assign unused_lite_rlast = xm_rlast[0];

  // slave 1: the DMA's AXI4-Lite registers
  logic [31:0] reg_awaddr, reg_araddr, reg_wdata, reg_rdata;
  logic [3:0]  reg_wstrb;
  logic [1:0]  reg_bresp, reg_rresp;
  logic        reg_awvalid, reg_awready, reg_wvalid, reg_wready;
  logic        reg_bvalid, reg_bready, reg_arvalid, reg_arready;
  logic        reg_rvalid, reg_rready;

  axi_to_axil u_reg_conv (
      .clk_i       (clk_i),
      .rst_i       (rst_i),
`ifdef FORMAL
      // formal-only, for tb/formal/axi_to_axil_formal.sv
      /* verilator lint_off PINCONNECTEMPTY */
      .f_state_o   (),
      .f_left_o    (),
      .f_aw_done_o (),
      .f_w_done_o  (),
      /* verilator lint_on PINCONNECTEMPTY */
`endif
      .s_araddr_i  (xreg_araddr),
      .s_arlen_i   (xreg_arlen),
      .s_arsize_i  (xreg_arsize),
      .s_arburst_i (xreg_arburst),
      .s_arvalid_i (xreg_arvalid),
      .s_arready_o (xreg_arready),
      .s_rdata_o   (xreg_rdata),
      .s_rresp_o   (xreg_rresp),
      .s_rlast_o   (xreg_rlast),
      .s_rvalid_o  (xreg_rvalid),
      .s_rready_i  (xreg_rready),
      .s_awaddr_i  (xreg_awaddr),
      .s_awlen_i   (xreg_awlen),
      .s_awsize_i  (xreg_awsize),
      .s_awburst_i (xreg_awburst),
      .s_awvalid_i (xreg_awvalid),
      .s_awready_o (xreg_awready),
      .s_wdata_i   (xreg_wdata),
      .s_wstrb_i   (xreg_wstrb),
      .s_wlast_i   (xreg_wlast),
      .s_wvalid_i  (xreg_wvalid),
      .s_wready_o  (xreg_wready),
      .s_bresp_o   (xreg_bresp),
      .s_bvalid_o  (xreg_bvalid),
      .s_bready_i  (xreg_bready),
      .m_awaddr_o  (reg_awaddr),
      .m_awvalid_o (reg_awvalid),
      .m_awready_i (reg_awready),
      .m_wdata_o   (reg_wdata),
      .m_wstrb_o   (reg_wstrb),
      .m_wvalid_o  (reg_wvalid),
      .m_wready_i  (reg_wready),
      .m_bresp_i   (reg_bresp),
      .m_bvalid_i  (reg_bvalid),
      .m_bready_o  (reg_bready),
      .m_araddr_o  (reg_araddr),
      .m_arvalid_o (reg_arvalid),
      .m_arready_i (reg_arready),
      .m_rdata_i   (reg_rdata),
      .m_rresp_i   (reg_rresp),
      .m_rvalid_i  (reg_rvalid),
      .m_rready_o  (reg_rready)
  );

  dmaeng u_dma (
      .clk_i       (clk_i),
      .rst_i       (rst_i),
      .s_awaddr_i  (reg_awaddr[DMA_OFF_W-1:0]),
      .s_awvalid_i (reg_awvalid),
      .s_awready_o (reg_awready),
      .s_wdata_i   (reg_wdata),
      .s_wstrb_i   (reg_wstrb),
      .s_wvalid_i  (reg_wvalid),
      .s_wready_o  (reg_wready),
      .s_bresp_o   (reg_bresp),
      .s_bvalid_o  (reg_bvalid),
      .s_bready_i  (reg_bready),
      .s_araddr_i  (reg_araddr[DMA_OFF_W-1:0]),
      .s_arvalid_i (reg_arvalid),
      .s_arready_o (reg_arready),
      .s_rdata_o   (reg_rdata),
      .s_rresp_o   (reg_rresp),
      .s_rvalid_o  (reg_rvalid),
      .s_rready_i  (reg_rready),
      .m_araddr_o  (dma_araddr),
      .m_arlen_o   (dma_arlen),
      .m_arsize_o  (dma_arsize),
      .m_arburst_o (dma_arburst),
      .m_arvalid_o (dma_arvalid),
      .m_arready_i (dma_arready),
      .m_rdata_i   (dma_rdata),
      .m_rresp_i   (dma_rresp),
      .m_rlast_i   (dma_rlast),
      .m_rvalid_i  (dma_rvalid),
      .m_rready_o  (dma_rready),
      .m_awaddr_o  (dma_awaddr),
      .m_awlen_o   (dma_awlen),
      .m_awsize_o  (dma_awsize),
      .m_awburst_o (dma_awburst),
      .m_awvalid_o (dma_awvalid),
      .m_awready_i (dma_awready),
      .m_wdata_o   (dma_wdata),
      .m_wstrb_o   (dma_wstrb),
      .m_wlast_o   (dma_wlast),
      .m_wvalid_o  (dma_wvalid),
      .m_wready_i  (dma_wready),
      .m_bresp_i   (dma_bresp),
      .m_bvalid_i  (dma_bvalid),
      .m_bready_o  (dma_bready),
      .irq_o       (dma_irq)
  );

  // The register window is the address's [11:0] (the crossbar decoded the
  // rest); the bridge's single beats need no RLAST. The interrupt is unused:
  // the core has none.
  logic unused_axi;
  assign unused_axi = ^{reg_awaddr[31:DMA_OFF_W], reg_araddr[31:DMA_OFF_W], dma_irq};

  // slaves 2 and 3: the GEMM accelerator, registers (AXI4-Lite, behind its
  // own converter) and buffers (AXI4)
  logic [31:0] acc_awaddr, acc_araddr, acc_wdata, acc_rdata;
  logic [3:0]  acc_wstrb;
  logic [1:0]  acc_bresp, acc_rresp;
  logic        acc_awvalid, acc_awready, acc_wvalid, acc_wready;
  logic        acc_bvalid, acc_bready, acc_arvalid, acc_arready;
  logic        acc_rvalid, acc_rready;

  axi_to_axil u_acc_conv (
      .clk_i       (clk_i),
      .rst_i       (rst_i),
`ifdef FORMAL
      // formal-only, for tb/formal/axi_to_axil_formal.sv
      /* verilator lint_off PINCONNECTEMPTY */
      .f_state_o   (),
      .f_left_o    (),
      .f_aw_done_o (),
      .f_w_done_o  (),
      /* verilator lint_on PINCONNECTEMPTY */
`endif
      .s_araddr_i  (xacc_araddr),
      .s_arlen_i   (xacc_arlen),
      .s_arsize_i  (xacc_arsize),
      .s_arburst_i (xacc_arburst),
      .s_arvalid_i (xacc_arvalid),
      .s_arready_o (xacc_arready),
      .s_rdata_o   (xacc_rdata),
      .s_rresp_o   (xacc_rresp),
      .s_rlast_o   (xacc_rlast),
      .s_rvalid_o  (xacc_rvalid),
      .s_rready_i  (xacc_rready),
      .s_awaddr_i  (xacc_awaddr),
      .s_awlen_i   (xacc_awlen),
      .s_awsize_i  (xacc_awsize),
      .s_awburst_i (xacc_awburst),
      .s_awvalid_i (xacc_awvalid),
      .s_awready_o (xacc_awready),
      .s_wdata_i   (xacc_wdata),
      .s_wstrb_i   (xacc_wstrb),
      .s_wlast_i   (xacc_wlast),
      .s_wvalid_i  (xacc_wvalid),
      .s_wready_o  (xacc_wready),
      .s_bresp_o   (xacc_bresp),
      .s_bvalid_o  (xacc_bvalid),
      .s_bready_i  (xacc_bready),
      .m_awaddr_o  (acc_awaddr),
      .m_awvalid_o (acc_awvalid),
      .m_awready_i (acc_awready),
      .m_wdata_o   (acc_wdata),
      .m_wstrb_o   (acc_wstrb),
      .m_wvalid_o  (acc_wvalid),
      .m_wready_i  (acc_wready),
      .m_bresp_i   (acc_bresp),
      .m_bvalid_i  (acc_bvalid),
      .m_bready_o  (acc_bready),
      .m_araddr_o  (acc_araddr),
      .m_arvalid_o (acc_arvalid),
      .m_arready_i (acc_arready),
      .m_rdata_i   (acc_rdata),
      .m_rresp_i   (acc_rresp),
      .m_rvalid_i  (acc_rvalid),
      .m_rready_o  (acc_rready)
  );

  // ---- array clock control (ACLK) ----
  // The accelerator is held in reset while the array MMCM is in reset or
  // not locked (array_clk_ctl.sv), so it never runs on an unlocked clock.
  logic        accel_rst, aclk_hold;
  logic [31:0] aclk_rdata;

  if (ARRAY_CDC) begin : g_aclk
    array_clk_ctl u_aclk (
        .clk_i         (clk_i),
        .rst_i         (rst_i),
        .we_i          (io_we && (dmem_addr[4:2] == IO_ACLK)),
        .wdata_i       (dmem_wdata),
        .rdata_o       (aclk_rdata),
        .array_rst_o   (aclk_hold),
        .mmcm_rst_o    (aclk_rst_o),
        .mmcm_locked_i (aclk_locked_i),
        .drp_den_o     (drp_den_o),
        .drp_dwe_o     (drp_dwe_o),
        .drp_daddr_o   (drp_daddr_o),
        .drp_di_o      (drp_di_o),
        .drp_do_i      (drp_do_i),
        .drp_drdy_i    (drp_drdy_i)
    );
  end else begin : g_aclk_none
    assign aclk_rdata  = '0;
    assign aclk_hold   = 1'b0;
    assign aclk_rst_o  = 1'b0;
    assign drp_den_o   = 1'b0;
    assign drp_dwe_o   = 1'b0;
    assign drp_daddr_o = '0;
    assign drp_di_o    = '0;
    logic unused_aclk;
    assign unused_aclk = ^{aclk_locked_i, drp_do_i, drp_drdy_i};
  end

  assign accel_rst = rst_i || aclk_hold;

  logic         wx_start, wx_valid;
  logic [15:0]  wx_kt, wx_nt, wx_pad;
  logic [3:0]   wx_row;
  logic [127:0] wx_w;

  gemm_accel #(
      .ROWS      (16),
      .COLS      (16),
      .BUF_BYTES (ACC_BUF),
      .OFF_W     (ACC_OFF_W),
      .ARRAY_CDC (ARRAY_CDC),
      .WX_EXT    (WX_EXT)
  ) u_accel (
      .clk_i       (clk_i),
      .rst_i       (accel_rst),
      .clk_array_i (clk_array_i),
      .s_awaddr_i  (acc_awaddr[ACC_OFF_W-1:0]),
      .s_awvalid_i (acc_awvalid),
      .s_awready_o (acc_awready),
      .s_wdata_i   (acc_wdata),
      .s_wstrb_i   (acc_wstrb),
      .s_wvalid_i  (acc_wvalid),
      .s_wready_o  (acc_wready),
      .s_bresp_o   (acc_bresp),
      .s_bvalid_o  (acc_bvalid),
      .s_bready_i  (acc_bready),
      .s_araddr_i  (acc_araddr[ACC_OFF_W-1:0]),
      .s_arvalid_i (acc_arvalid),
      .s_arready_o (acc_arready),
      .s_rdata_o   (acc_rdata),
      .s_rresp_o   (acc_rresp),
      .s_rvalid_o  (acc_rvalid),
      .s_rready_i  (acc_rready),
      .d_araddr_i  (xbuf_araddr),
      .d_arlen_i   (xbuf_arlen),
      .d_arsize_i  (xbuf_arsize),
      .d_arburst_i (xbuf_arburst),
      .d_arvalid_i (xbuf_arvalid),
      .d_arready_o (xbuf_arready),
      .d_rdata_o   (xbuf_rdata),
      .d_rresp_o   (xbuf_rresp),
      .d_rlast_o   (xbuf_rlast),
      .d_rvalid_o  (xbuf_rvalid),
      .d_rready_i  (xbuf_rready),
      .d_awaddr_i  (xbuf_awaddr),
      .d_awlen_i   (xbuf_awlen),
      .d_awsize_i  (xbuf_awsize),
      .d_awburst_i (xbuf_awburst),
      .d_awvalid_i (xbuf_awvalid),
      .d_awready_o (xbuf_awready),
      .d_wdata_i   (xbuf_wdata),
      .d_wstrb_i   (xbuf_wstrb),
      .d_wlast_i   (xbuf_wlast),
      .d_wvalid_i  (xbuf_wvalid),
      .d_wready_o  (xbuf_wready),
      .d_bresp_o   (xbuf_bresp),
      .d_bvalid_o  (xbuf_bvalid),
      .d_bready_i  (xbuf_bready),
      .wx_start_o  (wx_start),
      .wx_valid_o  (wx_valid),
      .wx_kt_o     (wx_kt),
      .wx_nt_o     (wx_nt),
      .wx_row_o    (wx_row),
      .wx_pad_o    (wx_pad),
      .wx_w_o      (wx_w),
      .wx_w_i      (wx_w_i)
  );

  assign wx_start_o = wx_start & AE;
  assign wx_valid_o = wx_valid & AE;
  assign wx_kt_o    = wx_kt & {16{AE}};
  assign wx_nt_o    = wx_nt & {16{AE}};
  assign wx_row_o   = wx_row & {4{AE}};
  assign wx_pad_o   = wx_pad & {16{AE}};
  assign wx_w_o     = wx_w & {128{AE}};

  logic unused_acc;
  assign unused_acc = ^{acc_awaddr[31:ACC_OFF_W], acc_araddr[31:ACC_OFF_W]};

  // slave 4 (EXT_EN): the external window, AXI4-Lite on the ext_* ports,
  // the address its offset ([11:0]; the crossbar decoded the rest)
  if (EXT_EN) begin : g_ext
    logic [31:0] ext_awaddr, ext_araddr;

    axi_to_axil u_ext_conv (
        .clk_i       (clk_i),
        .rst_i       (rst_i),
`ifdef FORMAL
        // formal-only, for tb/formal/axi_to_axil_formal.sv
        /* verilator lint_off PINCONNECTEMPTY */
        .f_state_o   (),
        .f_left_o    (),
        .f_aw_done_o (),
        .f_w_done_o  (),
        /* verilator lint_on PINCONNECTEMPTY */
`endif
        .s_araddr_i  (xs_araddr[XS_EXT]),
        .s_arlen_i   (xs_arlen[XS_EXT]),
        .s_arsize_i  (xs_arsize[XS_EXT]),
        .s_arburst_i (xs_arburst[XS_EXT]),
        .s_arvalid_i (xs_arvalid[XS_EXT]),
        .s_arready_o (xs_arready[XS_EXT]),
        .s_rdata_o   (xs_rdata[XS_EXT]),
        .s_rresp_o   (xs_rresp[XS_EXT]),
        .s_rlast_o   (xs_rlast[XS_EXT]),
        .s_rvalid_o  (xs_rvalid[XS_EXT]),
        .s_rready_i  (xs_rready[XS_EXT]),
        .s_awaddr_i  (xs_awaddr[XS_EXT]),
        .s_awlen_i   (xs_awlen[XS_EXT]),
        .s_awsize_i  (xs_awsize[XS_EXT]),
        .s_awburst_i (xs_awburst[XS_EXT]),
        .s_awvalid_i (xs_awvalid[XS_EXT]),
        .s_awready_o (xs_awready[XS_EXT]),
        .s_wdata_i   (xs_wdata[XS_EXT]),
        .s_wstrb_i   (xs_wstrb[XS_EXT]),
        .s_wlast_i   (xs_wlast[XS_EXT]),
        .s_wvalid_i  (xs_wvalid[XS_EXT]),
        .s_wready_o  (xs_wready[XS_EXT]),
        .s_bresp_o   (xs_bresp[XS_EXT]),
        .s_bvalid_o  (xs_bvalid[XS_EXT]),
        .s_bready_i  (xs_bready[XS_EXT]),
        .m_awaddr_o  (ext_awaddr),
        .m_awvalid_o (ext_awvalid_o),
        .m_awready_i (ext_awready_i),
        .m_wdata_o   (ext_wdata_o),
        .m_wstrb_o   (ext_wstrb_o),
        .m_wvalid_o  (ext_wvalid_o),
        .m_wready_i  (ext_wready_i),
        .m_bresp_i   (ext_bresp_i),
        .m_bvalid_i  (ext_bvalid_i),
        .m_bready_o  (ext_bready_o),
        .m_araddr_o  (ext_araddr),
        .m_arvalid_o (ext_arvalid_o),
        .m_arready_i (ext_arready_i),
        .m_rdata_i   (ext_rdata_i),
        .m_rresp_i   (ext_rresp_i),
        .m_rvalid_i  (ext_rvalid_i),
        .m_rready_o  (ext_rready_o)
    );
    assign ext_awaddr_o = ext_awaddr[EXT_OFF_W-1:0];
    assign ext_araddr_o = ext_araddr[EXT_OFF_W-1:0];

    logic unused_ext;
    assign unused_ext = ^{ext_awaddr[31:EXT_OFF_W], ext_araddr[31:EXT_OFF_W]};
  end else begin : g_ext_none
    assign ext_awaddr_o  = '0;
    assign ext_awvalid_o = 1'b0;
    assign ext_wdata_o   = '0;
    assign ext_wstrb_o   = '0;
    assign ext_wvalid_o  = 1'b0;
    assign ext_bready_o  = 1'b0;
    assign ext_araddr_o  = '0;
    assign ext_arvalid_o = 1'b0;
    assign ext_rready_o  = 1'b0;

    logic unused_ext;
    assign unused_ext = ^{ext_awready_i, ext_wready_i, ext_bresp_i, ext_bvalid_i,
                          ext_arready_i, ext_rdata_i, ext_rresp_i, ext_rvalid_i};
  end

  // ---- DDR (DDR_EN): the data cache (master 2), DDR (slave XS_DDR) ----
  if (DDR_EN) begin : g_ddr
    logic ddr_req;
    assign ddr_req = ddr_sel && (dmem_re || dmem_we);

    // the shape chosen from Doom's misses (docs/measurements.md)
    dcache #(
        .BYTES    (32768),
        .WAYS     (2),
        .LINE     (64),
        .OFFS_W   (28),
        .AXI_BASE (32'h8000_0000)
    ) u_dcache (
        .clk_i       (clk_i),
        .rst_i       (rst_i),
        .req_i       (ddr_req),
        .we_i        (dmem_we),
        .addr_i      (dmem_addr),
        .wdata_i     (dmem_wdata),
        .wstrb_i     (dmem_wstrb),
        .ready_o     (ddr_ready),
        .rdata_o     (ddr_rdata),
        .err_o       (ddr_err),
        .err_clr_i   (io_we && (dmem_addr[4:2] == IO_BUSERR)),
        .m_awaddr_o  (xm_awaddr[2]),
        .m_awlen_o   (xm_awlen[2]),
        .m_awsize_o  (xm_awsize[2]),
        .m_awburst_o (xm_awburst[2]),
        .m_awvalid_o (xm_awvalid[2]),
        .m_awready_i (xm_awready[2]),
        .m_wdata_o   (xm_wdata[2]),
        .m_wstrb_o   (xm_wstrb[2]),
        .m_wlast_o   (xm_wlast[2]),
        .m_wvalid_o  (xm_wvalid[2]),
        .m_wready_i  (xm_wready[2]),
        .m_bresp_i   (xm_bresp[2]),
        .m_bvalid_i  (xm_bvalid[2]),
        .m_bready_o  (xm_bready[2]),
        .m_araddr_o  (xm_araddr[2]),
        .m_arlen_o   (xm_arlen[2]),
        .m_arsize_o  (xm_arsize[2]),
        .m_arburst_o (xm_arburst[2]),
        .m_arvalid_o (xm_arvalid[2]),
        .m_arready_i (xm_arready[2]),
        .m_rdata_i   (xm_rdata[2]),
        .m_rresp_i   (xm_rresp[2]),
        .m_rlast_i   (xm_rlast[2]),
        .m_rvalid_i  (xm_rvalid[2]),
        .m_rready_o  (xm_rready[2])
    );

    // Resets of the crossing, as gemm_accel's (ARRAY_CDC): the clk_ddr_i
    // side from rst_i through a synchronizer, and the clk_i side held until
    // that one has been in reset, so both sides take their reset before
    // either runs (cdc_async_fifo). While the clk_i side outlasts rst_i
    // its READYs are held low, so nothing is pushed into a FIFO in reset.
    logic rst_q, rst_m, rst_back, rst_s;
    always_ff @(posedge clk_i) rst_q <= rst_i;
    cdc_reset_sync u_rst_m (
        .clk_i  (clk_ddr_i),
        .arst_i (rst_q),
        .rst_o  (rst_m)
    );
    cdc_reset_sync u_rst_s (
        .clk_i  (clk_i),
        .arst_i (rst_m),
        .rst_o  (rst_back)
    );
    assign rst_s = rst_i || rst_back;

    logic s_arready, s_awready, s_wready;
    assign xs_arready[XS_DDR] = s_arready && !rst_s;
    assign xs_awready[XS_DDR] = s_awready && !rst_s;
    assign xs_wready[XS_DDR]  = s_wready && !rst_s;

    axi_cdc #(
        .ADDR_W      (28),
        .BURST_DEPTH (16)
    ) u_ddr_cdc (
        .s_clk_i     (clk_i),
        .s_rst_i     (rst_s),
        .s_araddr_i  (xs_araddr[XS_DDR][27:0]),
        .s_arlen_i   (xs_arlen[XS_DDR]),
        .s_arsize_i  (xs_arsize[XS_DDR]),
        .s_arburst_i (xs_arburst[XS_DDR]),
        .s_arvalid_i (xs_arvalid[XS_DDR]),
        .s_arready_o (s_arready),
        .s_rdata_o   (xs_rdata[XS_DDR]),
        .s_rresp_o   (xs_rresp[XS_DDR]),
        .s_rlast_o   (xs_rlast[XS_DDR]),
        .s_rvalid_o  (xs_rvalid[XS_DDR]),
        .s_rready_i  (xs_rready[XS_DDR]),
        .s_awaddr_i  (xs_awaddr[XS_DDR][27:0]),
        .s_awlen_i   (xs_awlen[XS_DDR]),
        .s_awsize_i  (xs_awsize[XS_DDR]),
        .s_awburst_i (xs_awburst[XS_DDR]),
        .s_awvalid_i (xs_awvalid[XS_DDR]),
        .s_awready_o (s_awready),
        .s_wdata_i   (xs_wdata[XS_DDR]),
        .s_wstrb_i   (xs_wstrb[XS_DDR]),
        .s_wlast_i   (xs_wlast[XS_DDR]),
        .s_wvalid_i  (xs_wvalid[XS_DDR]),
        .s_wready_o  (s_wready),
        .s_bresp_o   (xs_bresp[XS_DDR]),
        .s_bvalid_o  (xs_bvalid[XS_DDR]),
        .s_bready_i  (xs_bready[XS_DDR]),
        .m_clk_i     (clk_ddr_i),
        .m_rst_i     (rst_m),
        .m_araddr_o  (ddr_araddr_o),
        .m_arlen_o   (ddr_arlen_o),
        .m_arsize_o  (ddr_arsize_o),
        .m_arburst_o (ddr_arburst_o),
        .m_arvalid_o (ddr_arvalid_o),
        .m_arready_i (ddr_arready_i),
        .m_rdata_i   (ddr_rdata_i),
        .m_rresp_i   (ddr_rresp_i),
        .m_rlast_i   (ddr_rlast_i),
        .m_rvalid_i  (ddr_rvalid_i),
        .m_rready_o  (ddr_rready_o),
        .m_awaddr_o  (ddr_awaddr_o),
        .m_awlen_o   (ddr_awlen_o),
        .m_awsize_o  (ddr_awsize_o),
        .m_awburst_o (ddr_awburst_o),
        .m_awvalid_o (ddr_awvalid_o),
        .m_awready_i (ddr_awready_i),
        .m_wdata_o   (ddr_wdata_o),
        .m_wstrb_o   (ddr_wstrb_o),
        .m_wlast_o   (ddr_wlast_o),
        .m_wvalid_o  (ddr_wvalid_o),
        .m_wready_i  (ddr_wready_i),
        .m_bresp_i   (ddr_bresp_i),
        .m_bvalid_i  (ddr_bvalid_i),
        .m_bready_o  (ddr_bready_o)
    );

    // the crossbar decoded the high nibble
    logic unused_ddr;
    assign unused_ddr = ^{xs_araddr[XS_DDR][31:28], xs_awaddr[XS_DDR][31:28]};
  end else begin : g_ddr_none
    assign ddr_ready     = 1'b1;
    assign ddr_rdata     = '0;
    assign ddr_err       = 1'b0;
    assign ddr_araddr_o  = '0;
    assign ddr_arlen_o   = '0;
    assign ddr_arsize_o  = '0;
    assign ddr_arburst_o = '0;
    assign ddr_arvalid_o = 1'b0;
    assign ddr_rready_o  = 1'b0;
    assign ddr_awaddr_o  = '0;
    assign ddr_awlen_o   = '0;
    assign ddr_awsize_o  = '0;
    assign ddr_awburst_o = '0;
    assign ddr_awvalid_o = 1'b0;
    assign ddr_wdata_o   = '0;
    assign ddr_wstrb_o   = '0;
    assign ddr_wlast_o   = 1'b0;
    assign ddr_wvalid_o  = 1'b0;
    assign ddr_bready_o  = 1'b0;

    logic unused_ddr;
    assign unused_ddr = ^{clk_ddr_i, ddr_arready_i, ddr_rdata_i, ddr_rresp_i, ddr_rlast_i,
                          ddr_rvalid_i, ddr_awready_i, ddr_wready_i, ddr_bresp_i,
                          ddr_bvalid_i, ddr_sel};
  end

  // the DMA's way into RAM: port B when the core leaves it free
  logic              core_port_busy, dma_ram_en;
  logic [RAM_AW-1:0] dma_ram_addr;
  logic [3:0]        dma_ram_we;
  logic [31:0]       dma_ram_wdata;
  assign core_port_busy = dmem_re || dmem_we;

  // ---- RAM ----
  logic [31:0] ram_rdata;

  ram_dp #(
      .WORDS     (RAM_WORDS),
      .INIT_FILE (INIT_FILE)
  ) u_ram (
      .clk_i     (clk_i),
      .a_addr_i  (imem_addr[RAM_AW+1:2]),
      .a_rdata_o (imem_rdata),
      // The DMA's port only in a cycle it uses it (dma_ram_en already means
      // the core does not): selecting on core_port_busy instead put the
      // TMR core's voted dmem_we on ~50 mux selects and cost the TMR board
      // its 100 MHz (WNS -0.047 ns on the I/O write path; +0.073 this way).
      .b_addr_i  (dma_ram_en ? dma_ram_addr  : dmem_addr[RAM_AW+1:2]),
      .b_we_i    ((dmem_wstrb & {4{dmem_we && ram_sel}}) | dma_ram_we),
      .b_wdata_i (dma_ram_en ? dma_ram_wdata : dmem_wdata),
      .b_rdata_o (ram_rdata)
  );

  axi_ram_port #(
      .WORDS (RAM_WORDS)
  ) u_dma_port (
      .clk_i       (clk_i),
      .rst_i       (rst_i),
      .s_araddr_i  (xram_araddr),
      .s_arlen_i   (xram_arlen),
      .s_arsize_i  (xram_arsize),
      .s_arburst_i (xram_arburst),
      .s_arvalid_i (xram_arvalid),
      .s_arready_o (xram_arready),
      .s_rdata_o   (xram_rdata),
      .s_rresp_o   (xram_rresp),
      .s_rlast_o   (xram_rlast),
      .s_rvalid_o  (xram_rvalid),
      .s_rready_i  (xram_rready),
      .s_awaddr_i  (xram_awaddr),
      .s_awlen_i   (xram_awlen),
      .s_awsize_i  (xram_awsize),
      .s_awburst_i (xram_awburst),
      .s_awvalid_i (xram_awvalid),
      .s_awready_o (xram_awready),
      .s_wdata_i   (xram_wdata),
      .s_wstrb_i   (xram_wstrb),
      .s_wlast_i   (xram_wlast),
      .s_wvalid_i  (xram_wvalid),
      .s_wready_o  (xram_wready),
      .s_bresp_o   (xram_bresp),
      .s_bvalid_o  (xram_bvalid),
      .s_bready_i  (xram_bready),
      .core_busy_i (core_port_busy),
      .ram_en_o    (dma_ram_en),
      .ram_addr_o  (dma_ram_addr),
      .ram_we_o    (dma_ram_we),
      .ram_wdata_o (dma_ram_wdata),
      .ram_rdata_i (ram_rdata)
  );


  // ---- I/O writes ----
  logic uart_ready;
  assign io_we = dmem_we && io_sel && dmem_wstrb[0] && !flash_sel;

  always_ff @(posedge clk_i) begin
    if (rst_i)                                   led_o <= '0;
    else if (io_we && (dmem_addr[4:2] == IO_LED)) led_o <= dmem_wdata[3:0];
  end

  if (UART_TX_FIFO > 0) begin : g_uart_tx_fifo
    uart_tx_fifo #(
        .CLK_HZ (CLK_HZ),
        .BAUD   (BAUD),
        .DEPTH  (UART_TX_FIFO)
    ) u_uart_tx (
        .clk_i   (clk_i),
        .rst_i   (rst_i),
        .data_i  (dmem_wdata[7:0]),
        .valid_i (io_we && (dmem_addr[4:2] == IO_UART_TX)),
        .ready_o (uart_ready),
        .tx_o    (uart_tx_o)
    );
  end else begin : g_uart_tx
    uart_tx #(
        .CLK_HZ (CLK_HZ),
        .BAUD   (BAUD)
    ) u_uart_tx (
        .clk_i   (clk_i),
        .rst_i   (rst_i),
        .data_i  (dmem_wdata[7:0]),
        .valid_i (io_we && (dmem_addr[4:2] == IO_UART_TX)),
        .ready_o (uart_ready),
        .tx_o    (uart_tx_o)
    );
  end

  logic [7:0] rx_data;
  logic       rx_valid, rx_overrun, rx_frame_err;

  if (UART_RX_FIFO > 0) begin : g_uart_rx_fifo
    uart_rx_fifo #(
        .CLK_HZ (CLK_HZ),
        .BAUD   (BAUD),
        .DEPTH  (UART_RX_FIFO)
    ) u_uart_rx (
        .clk_i       (clk_i),
        .rst_i       (rst_i),
        .rx_i        (uart_rx_i),
        .data_o      (rx_data),
        .valid_o     (rx_valid),
        .overrun_o   (rx_overrun),
        .frame_err_o (rx_frame_err),
        .ack_i       (io_we && (dmem_addr[4:2] == IO_UART_RX))
    );
  end else begin : g_uart_rx
    uart_rx #(
        .CLK_HZ (CLK_HZ),
        .BAUD   (BAUD)
    ) u_uart_rx (
        .clk_i       (clk_i),
        .rst_i       (rst_i),
        .rx_i        (uart_rx_i),
        .data_o      (rx_data),
        .valid_o     (rx_valid),
        .overrun_o   (rx_overrun),
        .frame_err_o (rx_frame_err),
        .ack_i       (io_we && (dmem_addr[4:2] == IO_UART_RX))
    );
  end

  // ---- SPI flash ----
  logic       flash_busy;
  logic [7:0] flash_rdata;

  if (FLASH_EN) begin : g_flash
    spi_flash #(
        .HALF (FLASH_HALF)
    ) u_flash (
        .clk_i   (clk_i),
        .rst_i   (rst_i),
        .data_i  (dmem_wdata[8:0]),
        .valid_i (dmem_we && io_sel && dmem_wstrb[0] && flash_sel),
        .busy_o  (flash_busy),
        .rdata_o (flash_rdata),
        .sck_o   (flash_sck_o),
        .cs_n_o  (flash_cs_n_o),
        .mosi_o  (flash_mosi_o),
        .miso_i  (flash_miso_i)
    );
  end else begin : g_no_flash
    assign flash_busy   = 1'b0;
    assign flash_rdata  = '0;
    assign flash_sck_o  = 1'b0;
    assign flash_cs_n_o = 1'b1;
    assign flash_mosi_o = 1'b0;
    logic unused_flash;
    assign unused_flash = flash_miso_i;
  end

  // ---- cycle counter ----
  logic [31:0] cycle_q;

  always_ff @(posedge clk_i) begin
    if (rst_i) cycle_q <= '0;
    else       cycle_q <= cycle_q + 32'd1;
  end

  // ---- I/O reads: registered, to arrive in WB like a block RAM's data ----
  // The selects follow the access the core takes into MEM, so they move only
  // at an edge where the core advances (dmem_ready): while an AXI access
  // holds it in MEM, EX's address is the next instruction's.
  logic        io_rsel_q, axi_rsel_q, ddr_rsel_q;
  logic [31:0] io_rdata_q;

  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      io_rsel_q  <= 1'b0;
      axi_rsel_q <= 1'b0;
      ddr_rsel_q <= 1'b0;
      io_rdata_q <= '0;
    end else if (dmem_ready) begin
      io_rsel_q  <= io_sel;
      axi_rsel_q <= axi_sel;
      ddr_rsel_q <= ddr_sel;
      if (flash_sel) io_rdata_q <= {23'b0, flash_busy, flash_rdata};
      else case (dmem_addr[4:2])
        IO_LED:     io_rdata_q <= {28'b0, led_o};
        IO_UART_ST: io_rdata_q <= {28'b0, rx_frame_err, rx_overrun, rx_valid, uart_ready};
        IO_UART_RX: io_rdata_q <= {24'b0, rx_data};
        IO_CYCLE:   io_rdata_q <= cycle_q;
        IO_TMR:     io_rdata_q <= tmr_mismatches;
        IO_BUSERR:  io_rdata_q <= {31'b0, bus_err};
        IO_ACLK:    io_rdata_q <= aclk_rdata;
        default:    io_rdata_q <= '0;
      endcase
    end
  end

  assign dmem_rdata = axi_rsel_q ? axi_rdata : ddr_rsel_q ? ddr_rdata
                    : io_rsel_q ? io_rdata_q : ram_rdata;

endmodule
