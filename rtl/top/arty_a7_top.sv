// Board-level top for the Digilent Arty A7-100T: clocking, reset and pins
// around soc.sv. Pin assignments are in constr/arty_a7.xdc.
//
// Clock: the board's 100 MHz oscillator through an MMCM to 100 MHz (VCO
// 1000 MHz: x10, /10). First light ran at 50 MHz (/20), when a load's data
// went from the block RAM's output to the next instruction's branch
// comparator in one cycle; accessing data memory from EX took that path out
// (riscv_core.sv). The MMCM stays, rather than the oscillator directly: it
// is where the clock is chosen, and its deskew is part of the timing.
//
// Array clock (ARRAY_CDC = 1, make impl CDC=1; Phase H): the systolic array
// runs on clk_array, from a second MMCM, 100 MHz at configuration. Its own
// MMCM, not a second output of the core's: software reprograms it through
// its DRP (the SoC's ACLK register, rtl/periph/array_clk_ctl.sv), which
// holds it in reset and would stop the core's clock too. VCO 800 MHz (x8),
// so CLKOUT0's integer divide alone gives 100 MHz (/8) and 80 (/10) without
// touching the VCO, lock or filter settings. DCLK is the core clock. The
// SoC holds the accelerator in reset while this MMCM is unlocked; the
// SoC's own reset does not wait for it. With ARRAY_CDC = 0 there is no
// second MMCM and clk_array is clk.
//
// Reset: held while the red RESET button (active low) is pressed or the
// core's MMCM is not locked, and for RST_HOLD clocks after all clear. The request is
// synchronised first -- both sources are asynchronous to the core clock --
// and the release then shifts in a 1 per clock. Out of configuration the
// chain is all zeros (a Xilinx flop powers up to its INIT value, 0), so the
// core starts in reset with no initial value written in RTL.
//
// ILA: with ILA = 1 (make impl ILA=1) the core's pipeline registers and
// writeback, brought out by soc.sv, are marked for debug here, and
// syn/impl_arty.tcl attaches an Integrated Logic Analyzer to them. With
// ILA = 0, the default, they are left unconnected and trimmed, so the timing
// and utilization the reports track are the design's own.
//
// MMCME2_BASE, MMCME2_ADV and BUFG are Xilinx primitives. Lint reads stand-in models of
// them from tb/models/; Vivado uses the real ones. Simulation runs soc.sv,
// not this module.
module arty_a7_top #(
    parameter string INIT_FILE = "",
    parameter bit    ILA       = 1'b0,
    parameter bit    TMR       = 1'b0,    // three voted cores: soc.sv, make impl TMR=1
    parameter bit    M_EXT     = 1'b0,    // RV32IM core(s): make impl M=1
    parameter bit    ARRAY_CDC = 1'b0,    // the array on clk_array: make impl CDC=1
    parameter int unsigned RAM_WORDS = 8192, // 32 KiB; 98304 (384 KiB): make impl LLM=1
    parameter bit    EXT_EN    = 1'b0     // the external window, here axil_regfile: make impl EXT=1
) (
    input  logic       clk100_i,     // CLK100MHZ, E3
    input  logic       rst_ni,       // ck_rst, the RESET button, C2
    output logic [3:0] led_o,        // led[3:0], LD4-LD7
    output logic       uart_tx_o,    // uart_rxd_out, to the USB-UART bridge
    input  logic       uart_rx_i     // uart_txd_in, from the USB-UART bridge
);

  localparam int unsigned CLK_HZ   = 100_000_000;
  localparam int unsigned RST_HOLD = 4;

  // ---- clock ----
  logic clk_fb, clk_mmcm, clk, locked;

  MMCME2_BASE #(
      .CLKIN1_PERIOD    (10.0),
      .DIVCLK_DIVIDE    (1),
      .CLKFBOUT_MULT_F  (10.0),
      .CLKOUT0_DIVIDE_F (10.0)
  ) u_mmcm (
      .CLKIN1   (clk100_i),
      .CLKFBIN  (clk_fb),
      .CLKFBOUT (clk_fb),
      .CLKOUT0  (clk_mmcm),
      /* verilator lint_off PINCONNECTEMPTY */
      .CLKOUT1  (),                  // arty_a7_ddr_top's MIG reference
      /* verilator lint_on PINCONNECTEMPTY */
      .LOCKED   (locked),
      .PWRDWN   (1'b0),
      .RST      (1'b0)
  );

  BUFG u_bufg (
      .I (clk_mmcm),
      .O (clk)
  );

  logic        clk_array, locked_array, aclk_rst, drp_den, drp_dwe, drp_drdy;
  logic [6:0]  drp_daddr;
  logic [15:0] drp_di, drp_do;
  if (ARRAY_CDC) begin : g_array_clk
    logic clk_fb_a, clk_mmcm_a;

    // sw/model/mmcm_drp.py's MULT, DIVCLK, OUT0_DIV
    MMCME2_ADV #(
        .CLKIN1_PERIOD    (10.0),
        .DIVCLK_DIVIDE    (1),
        .CLKFBOUT_MULT_F  (8.0),
        .CLKOUT0_DIVIDE_F (8.0)
    ) u_mmcm_array (
        .CLKIN1   (clk100_i),
        .CLKIN2   (1'b0),
        .CLKINSEL (1'b1),
        .CLKFBIN  (clk_fb_a),
        .CLKFBOUT (clk_fb_a),
        .CLKOUT0  (clk_mmcm_a),
        .LOCKED   (locked_array),
        .DCLK     (clk),
        .DADDR    (drp_daddr),
        .DEN      (drp_den),
        .DWE      (drp_dwe),
        .DI       (drp_di),
        .DO       (drp_do),
        .DRDY     (drp_drdy),
        .PSCLK    (1'b0),
        .PSEN     (1'b0),
        .PSINCDEC (1'b0),
        .PWRDWN   (1'b0),
        .RST      (aclk_rst)
    );

    BUFG u_bufg_array (
        .I (clk_mmcm_a),
        .O (clk_array)
    );
  end else begin : g_array_clk_none
    assign clk_array    = clk;
    assign locked_array = 1'b1;
    assign drp_do       = '0;
    assign drp_drdy     = 1'b0;
    logic unused_drp;
    assign unused_drp = ^{aclk_rst, drp_den, drp_dwe, drp_daddr, drp_di};
  end

  // ---- reset ----
  (* ASYNC_REG = "TRUE" *) logic [1:0] rst_req_q;    // synchroniser
  logic [RST_HOLD-1:0] rst_n_q;      // release delay; all zero = in reset
  logic                rst;

  always_ff @(posedge clk) begin
    rst_req_q <= {rst_req_q[0], !rst_ni || !locked};
    if (rst_req_q[1]) rst_n_q <= '0;
    else              rst_n_q <= {rst_n_q[RST_HOLD-2:0], 1'b1};
  end

  assign rst = !rst_n_q[RST_HOLD-1];

  // ---- the SoC ----
  // Unread in RTL: only the ILA reads them, and only when ILA = 1. The
  // waiver runs to the end of the probe block below.
  /* verilator lint_off UNUSEDSIGNAL */
  logic [31:0] if_id_pc, if_id_instr, id_ex_pc, id_ex_instr;
  logic [31:0] ex_mem_pc, ex_mem_instr, ex_mem_alu_result;
  logic [31:0] mem_wb_pc, mem_wb_instr, wb_rd_wdata;
  logic [4:0]  wb_rd_addr;
  logic        wb_rd_we, halt;
  // The weight-transform hook: identity here (soc's WX_EXT = 0), so its
  // outputs are open; P5 plugs its own unit in at its own top.
  logic         wx_start, wx_valid;
  logic [15:0]  wx_kt, wx_nt, wx_pad;
  logic [3:0]   wx_row;
  logic [127:0] wx_w;

  // the SoC's external window (EXT_EN): with it, a 16-word register file
  logic [11:0] ext_awaddr, ext_araddr;
  logic [31:0] ext_wdata, ext_rdata;
  logic [3:0]  ext_wstrb;
  logic [1:0]  ext_bresp, ext_rresp;
  logic        ext_awvalid, ext_awready, ext_wvalid, ext_wready, ext_bvalid, ext_bready;
  logic        ext_arvalid, ext_arready, ext_rvalid, ext_rready;

  // DDR: not yet on the board (soc DDR_EN = 0; MIG joins in the Doom
  // build, docs/buildplan.md section 7)
  logic [27:0] soc_ddr_araddr, soc_ddr_awaddr;
  logic [7:0]  soc_ddr_arlen, soc_ddr_awlen;
  logic [2:0]  soc_ddr_arsize, soc_ddr_awsize;
  logic [1:0]  soc_ddr_arburst, soc_ddr_awburst;
  logic [31:0] soc_ddr_wdata;
  logic [3:0]  soc_ddr_wstrb;
  logic        soc_ddr_arvalid, soc_ddr_rready, soc_ddr_awvalid, soc_ddr_wlast, soc_ddr_wvalid, soc_ddr_bready;
  logic unused_ddr;
  assign unused_ddr = ^{soc_ddr_araddr, soc_ddr_awaddr, soc_ddr_arlen, soc_ddr_awlen, soc_ddr_arsize, soc_ddr_awsize, soc_ddr_arburst, soc_ddr_awburst, soc_ddr_wdata, soc_ddr_wstrb, soc_ddr_arvalid, soc_ddr_rready, soc_ddr_awvalid, soc_ddr_wlast, soc_ddr_wvalid, soc_ddr_bready};

  soc #(
      .CLK_HZ    (CLK_HZ),
      .INIT_FILE (INIT_FILE),
      .TMR       (TMR),
      .M_EXT     (M_EXT),
      .ARRAY_CDC (ARRAY_CDC),
      .RAM_WORDS (RAM_WORDS),
      .EXT_EN    (EXT_EN)
  ) u_soc (
      .clk_i                   (clk),
      .rst_i                   (rst),
      .clk_array_i             (clk_array),
      .aclk_rst_o              (aclk_rst),
      .aclk_locked_i           (locked_array),
      .drp_den_o               (drp_den),
      .drp_dwe_o               (drp_dwe),
      .drp_daddr_o             (drp_daddr),
      .drp_di_o                (drp_di),
      .drp_do_i                (drp_do),
      .drp_drdy_i              (drp_drdy),
      .wx_start_o              (wx_start),
      .wx_valid_o              (wx_valid),
      .wx_kt_o                 (wx_kt),
      .wx_nt_o                 (wx_nt),
      .wx_row_o                (wx_row),
      .wx_pad_o                (wx_pad),
      .wx_w_o                  (wx_w),
      .wx_w_i                  ('0),
      .led_o                   (led_o),
      .uart_tx_o               (uart_tx_o),
      .uart_rx_i               (uart_rx_i),
      /* verilator lint_off PINCONNECTEMPTY */
      .flash_sck_o             (),             // FLASH_EN is 0: idle
      .flash_cs_n_o            (),
      .flash_mosi_o            (),
      /* verilator lint_on PINCONNECTEMPTY */
      .flash_miso_i            (1'b0),
      .ext_awaddr_o            (ext_awaddr),
      .ext_awvalid_o           (ext_awvalid),
      .ext_awready_i           (ext_awready),
      .ext_wdata_o             (ext_wdata),
      .ext_wstrb_o             (ext_wstrb),
      .ext_wvalid_o            (ext_wvalid),
      .ext_wready_i            (ext_wready),
      .ext_bresp_i             (ext_bresp),
      .ext_bvalid_i            (ext_bvalid),
      .ext_bready_o            (ext_bready),
      .ext_araddr_o            (ext_araddr),
      .ext_arvalid_o           (ext_arvalid),
      .ext_arready_i           (ext_arready),
      .ext_rdata_i             (ext_rdata),
      .ext_rresp_i             (ext_rresp),
      .ext_rvalid_i            (ext_rvalid),
      .ext_rready_o            (ext_rready),
      .clk_ddr_i               (1'b0),
      .ddr_araddr_o            (soc_ddr_araddr),
      .ddr_arlen_o             (soc_ddr_arlen),
      .ddr_arsize_o            (soc_ddr_arsize),
      .ddr_arburst_o           (soc_ddr_arburst),
      .ddr_arvalid_o           (soc_ddr_arvalid),
      .ddr_arready_i           (1'b0),
      .ddr_rdata_i             ('0),
      .ddr_rresp_i             (2'b00),
      .ddr_rlast_i             (1'b0),
      .ddr_rvalid_i            (1'b0),
      .ddr_rready_o            (soc_ddr_rready),
      .ddr_awaddr_o            (soc_ddr_awaddr),
      .ddr_awlen_o             (soc_ddr_awlen),
      .ddr_awsize_o            (soc_ddr_awsize),
      .ddr_awburst_o           (soc_ddr_awburst),
      .ddr_awvalid_o           (soc_ddr_awvalid),
      .ddr_awready_i           (1'b0),
      .ddr_wdata_o             (soc_ddr_wdata),
      .ddr_wstrb_o             (soc_ddr_wstrb),
      .ddr_wlast_o             (soc_ddr_wlast),
      .ddr_wvalid_o            (soc_ddr_wvalid),
      .ddr_wready_i            (1'b0),
      .ddr_bresp_i             (2'b00),
      .ddr_bvalid_i            (1'b0),
      .ddr_bready_o            (soc_ddr_bready),
      .dbg_if_id_pc_o          (if_id_pc),
      .dbg_if_id_instr_o       (if_id_instr),
      .dbg_id_ex_pc_o          (id_ex_pc),
      .dbg_id_ex_instr_o       (id_ex_instr),
      .dbg_ex_mem_pc_o         (ex_mem_pc),
      .dbg_ex_mem_instr_o      (ex_mem_instr),
      .dbg_ex_mem_alu_result_o (ex_mem_alu_result),
      .dbg_mem_wb_pc_o         (mem_wb_pc),
      .dbg_mem_wb_instr_o      (mem_wb_instr),
      .dbg_wb_rd_we_o          (wb_rd_we),
      .dbg_wb_rd_addr_o        (wb_rd_addr),
      .dbg_wb_rd_wdata_o       (wb_rd_wdata),
      .dbg_halt_o              (halt)
  );

  if (EXT_EN) begin : g_ext
    axil_regfile #(
        .WORDS  (16),
        .ADDR_W (12)
    ) u_ext_regs (
        .clk_i       (clk),
        .rst_i       (rst),
        .s_awaddr_i  (ext_awaddr),
        .s_awvalid_i (ext_awvalid),
        .s_awready_o (ext_awready),
        .s_wdata_i   (ext_wdata),
        .s_wstrb_i   (ext_wstrb),
        .s_wvalid_i  (ext_wvalid),
        .s_wready_o  (ext_wready),
        .s_bresp_o   (ext_bresp),
        .s_bvalid_o  (ext_bvalid),
        .s_bready_i  (ext_bready),
        .s_araddr_i  (ext_araddr),
        .s_arvalid_i (ext_arvalid),
        .s_arready_o (ext_arready),
        .s_rdata_o   (ext_rdata),
        .s_rresp_o   (ext_rresp),
        .s_rvalid_o  (ext_rvalid),
        .s_rready_i  (ext_rready)
    );
  end else begin : g_ext_none
    assign ext_awready = 1'b0;
    assign ext_wready  = 1'b0;
    assign ext_bresp   = 2'b00;
    assign ext_bvalid  = 1'b0;
    assign ext_arready = 1'b0;
    assign ext_rdata   = '0;
    assign ext_rresp   = 2'b00;
    assign ext_rvalid  = 1'b0;
    logic unused_ext;
    assign unused_ext = ^{ext_awaddr, ext_araddr, ext_wdata, ext_wstrb, ext_awvalid,
                          ext_wvalid, ext_bready, ext_arvalid, ext_rready};
  end

  // The probe nets. Their names are the probe names Hardware Manager shows
  // (prefixed g_ila.), so they are named after the pipeline register.
  if (ILA) begin : g_ila
    (* mark_debug = "true" *) logic [31:0] if_id_pc_p, if_id_instr_p;
    (* mark_debug = "true" *) logic [31:0] id_ex_pc_p, id_ex_instr_p;
    (* mark_debug = "true" *) logic [31:0] ex_mem_pc_p, ex_mem_instr_p, ex_mem_alu_result_p;
    (* mark_debug = "true" *) logic [31:0] mem_wb_pc_p, mem_wb_instr_p;
    (* mark_debug = "true" *) logic [31:0] wb_rd_wdata_p;
    (* mark_debug = "true" *) logic [4:0]  wb_rd_addr_p;
    (* mark_debug = "true" *) logic        wb_rd_we_p, halt_p;
    assign if_id_pc_p          = if_id_pc;
    assign if_id_instr_p       = if_id_instr;
    assign id_ex_pc_p          = id_ex_pc;
    assign id_ex_instr_p       = id_ex_instr;
    assign ex_mem_pc_p         = ex_mem_pc;
    assign ex_mem_instr_p      = ex_mem_instr;
    assign ex_mem_alu_result_p = ex_mem_alu_result;
    assign mem_wb_pc_p         = mem_wb_pc;
    assign mem_wb_instr_p      = mem_wb_instr;
    assign wb_rd_wdata_p       = wb_rd_wdata;
    assign wb_rd_addr_p        = wb_rd_addr;
    assign wb_rd_we_p          = wb_rd_we;
    assign halt_p              = halt;
  end
  /* verilator lint_on UNUSEDSIGNAL */

endmodule
