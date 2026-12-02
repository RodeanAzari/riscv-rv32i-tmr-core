// AXI4 clock-domain crossing (Doom finale, step 3): a slave port on s_clk_i
// (the SoC's crossbar, 100 MHz) and a master port on m_clk_i (MIG's ui_clk,
// 81.25 MHz), the two clocks unrelated.
//
// One cdc_async_fifo per channel: AR, AW and W towards the master side, R
// and B back. On each channel VALID out is "FIFO not empty" and READY out is
// "FIFO not full", so a beat is taken at every edge both are high and no
// READY depends on a VALID across the bridge. Order within a channel is the
// FIFO's (proven: the k-th pop returns the k-th write); across channels the
// bridge orders nothing, as AXI requires nothing.
//
// No IDs: the crossbar keeps one read and one write per slave outstanding,
// so responses come back in order without them; the SoC ties MIG's to 0.
// Depths: W and R hold a whole burst (BURST_DEPTH beats, a cache line), so a
// line crosses without stalling on the far side; AR, AW and B one
// transaction plus one (2).
//
// Resets: one per side, synchronous to its clock, from one source through
// cdc_reset_sync (the FIFO's rule: both sides take their reset before either
// runs again). A reset mid-transaction drops what is in flight; the SoC
// resets both sides with the whole system.
module axi_cdc #(
    parameter  int unsigned ADDR_W      = 32,
    parameter  int unsigned BURST_DEPTH = 16,    // W and R entries, a power of two
    parameter  int unsigned SYNC_STAGES = 2,
    localparam int unsigned AX_W        = ADDR_W + 8 + 3 + 2,  // addr, len, size, burst
    localparam int unsigned W_W         = 32 + 4 + 1,          // data, strb, last
    localparam int unsigned R_W         = 32 + 2 + 1           // data, resp, last
) (
    // slave side, from the crossbar
    input  logic              s_clk_i,
    input  logic              s_rst_i,
    input  logic [ADDR_W-1:0] s_araddr_i,
    input  logic [7:0]        s_arlen_i,
    input  logic [2:0]        s_arsize_i,
    input  logic [1:0]        s_arburst_i,
    input  logic              s_arvalid_i,
    output logic              s_arready_o,
    output logic [31:0]       s_rdata_o,
    output logic [1:0]        s_rresp_o,
    output logic              s_rlast_o,
    output logic              s_rvalid_o,
    input  logic              s_rready_i,
    input  logic [ADDR_W-1:0] s_awaddr_i,
    input  logic [7:0]        s_awlen_i,
    input  logic [2:0]        s_awsize_i,
    input  logic [1:0]        s_awburst_i,
    input  logic              s_awvalid_i,
    output logic              s_awready_o,
    input  logic [31:0]       s_wdata_i,
    input  logic [3:0]        s_wstrb_i,
    input  logic              s_wlast_i,
    input  logic              s_wvalid_i,
    output logic              s_wready_o,
    output logic [1:0]        s_bresp_o,
    output logic              s_bvalid_o,
    input  logic              s_bready_i,

    // master side, to MIG
    input  logic              m_clk_i,
    input  logic              m_rst_i,
    output logic [ADDR_W-1:0] m_araddr_o,
    output logic [7:0]        m_arlen_o,
    output logic [2:0]        m_arsize_o,
    output logic [1:0]        m_arburst_o,
    output logic              m_arvalid_o,
    input  logic              m_arready_i,
    input  logic [31:0]       m_rdata_i,
    input  logic [1:0]        m_rresp_i,
    input  logic              m_rlast_i,
    input  logic              m_rvalid_i,
    output logic              m_rready_o,
    output logic [ADDR_W-1:0] m_awaddr_o,
    output logic [7:0]        m_awlen_o,
    output logic [2:0]        m_awsize_o,
    output logic [1:0]        m_awburst_o,
    output logic              m_awvalid_o,
    input  logic              m_awready_i,
    output logic [31:0]       m_wdata_o,
    output logic [3:0]        m_wstrb_o,
    output logic              m_wlast_o,
    output logic              m_wvalid_o,
    input  logic              m_wready_i,
    input  logic [1:0]        m_bresp_i,
    input  logic              m_bvalid_i,
    output logic              m_bready_o
);

  localparam int unsigned AX_DEPTH = 2;

  logic ar_full, ar_empty, aw_full, aw_empty, w_full, w_empty;
  logic r_full, r_empty, b_full, b_empty;
  logic [AX_W-1:0] ar_out, aw_out;
  logic [W_W-1:0]  w_out;
  logic [R_W-1:0]  r_out;
  logic [1:0]      b_out;

  // the occupancy counts are not used: VALID and READY are empty and full
  logic [$clog2(AX_DEPTH):0]    unused_ar_used, unused_aw_used, unused_b_used;
  logic [$clog2(BURST_DEPTH):0] unused_w_used, unused_r_used;

  // ---- towards the master side
  assign s_arready_o = !ar_full;
  assign m_arvalid_o = !ar_empty;
  assign {m_araddr_o, m_arlen_o, m_arsize_o, m_arburst_o} = ar_out;

  assign s_awready_o = !aw_full;
  assign m_awvalid_o = !aw_empty;
  assign {m_awaddr_o, m_awlen_o, m_awsize_o, m_awburst_o} = aw_out;

  assign s_wready_o = !w_full;
  assign m_wvalid_o = !w_empty;
  assign {m_wdata_o, m_wstrb_o, m_wlast_o} = w_out;

  // ---- back to the slave side
  assign m_rready_o = !r_full;
  assign s_rvalid_o = !r_empty;
  assign {s_rdata_o, s_rresp_o, s_rlast_o} = r_out;

  assign m_bready_o = !b_full;
  assign s_bvalid_o = !b_empty;
  assign s_bresp_o  = b_out;

`ifdef FORMAL
  // the FIFOs' observation ports, unused here
  logic [$clog2(AX_DEPTH):0]              f_ar_wp, f_ar_rp, f_aw_wp, f_aw_rp, f_b_wp, f_b_rp;
  logic [$clog2(BURST_DEPTH):0]           f_w_wp, f_w_rp, f_r_wp, f_r_rp;
  logic [AX_DEPTH-1:0][AX_W-1:0]          f_ar_mem, f_aw_mem;
  logic [AX_DEPTH-1:0][1:0]               f_b_mem;
  logic [BURST_DEPTH-1:0][W_W-1:0]        f_w_mem;
  logic [BURST_DEPTH-1:0][R_W-1:0]        f_r_mem;
  logic unused_f;
  assign unused_f = ^{f_ar_wp, f_ar_rp, f_aw_wp, f_aw_rp, f_b_wp, f_b_rp, f_w_wp, f_w_rp,
                      f_r_wp, f_r_rp, f_ar_mem, f_aw_mem, f_b_mem, f_w_mem, f_r_mem};
`endif

  cdc_async_fifo #(.WIDTH(AX_W), .DEPTH(AX_DEPTH), .SYNC_STAGES(SYNC_STAGES)) u_ar (
      .wr_clk_i (s_clk_i), .wr_rst_i (s_rst_i),
      .wr_en_i  (s_arvalid_i), .wr_data_i ({s_araddr_i, s_arlen_i, s_arsize_i, s_arburst_i}),
      .wr_full_o (ar_full), .wr_used_o (unused_ar_used),
      .rd_clk_i (m_clk_i), .rd_rst_i (m_rst_i),
      .rd_en_i  (m_arready_i), .rd_data_o (ar_out), .rd_empty_o (ar_empty)
`ifdef FORMAL
      , .f_wptr_o (f_ar_wp), .f_rptr_o (f_ar_rp), .f_mem_o (f_ar_mem)
`endif
  );

  cdc_async_fifo #(.WIDTH(AX_W), .DEPTH(AX_DEPTH), .SYNC_STAGES(SYNC_STAGES)) u_aw (
      .wr_clk_i (s_clk_i), .wr_rst_i (s_rst_i),
      .wr_en_i  (s_awvalid_i), .wr_data_i ({s_awaddr_i, s_awlen_i, s_awsize_i, s_awburst_i}),
      .wr_full_o (aw_full), .wr_used_o (unused_aw_used),
      .rd_clk_i (m_clk_i), .rd_rst_i (m_rst_i),
      .rd_en_i  (m_awready_i), .rd_data_o (aw_out), .rd_empty_o (aw_empty)
`ifdef FORMAL
      , .f_wptr_o (f_aw_wp), .f_rptr_o (f_aw_rp), .f_mem_o (f_aw_mem)
`endif
  );

  cdc_async_fifo #(.WIDTH(W_W), .DEPTH(BURST_DEPTH), .SYNC_STAGES(SYNC_STAGES)) u_w (
      .wr_clk_i (s_clk_i), .wr_rst_i (s_rst_i),
      .wr_en_i  (s_wvalid_i), .wr_data_i ({s_wdata_i, s_wstrb_i, s_wlast_i}),
      .wr_full_o (w_full), .wr_used_o (unused_w_used),
      .rd_clk_i (m_clk_i), .rd_rst_i (m_rst_i),
      .rd_en_i  (m_wready_i), .rd_data_o (w_out), .rd_empty_o (w_empty)
`ifdef FORMAL
      , .f_wptr_o (f_w_wp), .f_rptr_o (f_w_rp), .f_mem_o (f_w_mem)
`endif
  );

  cdc_async_fifo #(.WIDTH(R_W), .DEPTH(BURST_DEPTH), .SYNC_STAGES(SYNC_STAGES)) u_r (
      .wr_clk_i (m_clk_i), .wr_rst_i (m_rst_i),
      .wr_en_i  (m_rvalid_i), .wr_data_i ({m_rdata_i, m_rresp_i, m_rlast_i}),
      .wr_full_o (r_full), .wr_used_o (unused_r_used),
      .rd_clk_i (s_clk_i), .rd_rst_i (s_rst_i),
      .rd_en_i  (s_rready_i), .rd_data_o (r_out), .rd_empty_o (r_empty)
`ifdef FORMAL
      , .f_wptr_o (f_r_wp), .f_rptr_o (f_r_rp), .f_mem_o (f_r_mem)
`endif
  );

  cdc_async_fifo #(.WIDTH(2), .DEPTH(AX_DEPTH), .SYNC_STAGES(SYNC_STAGES)) u_b (
      .wr_clk_i (m_clk_i), .wr_rst_i (m_rst_i),
      .wr_en_i  (m_bvalid_i), .wr_data_i (m_bresp_i),
      .wr_full_o (b_full), .wr_used_o (unused_b_used),
      .rd_clk_i (s_clk_i), .rd_rst_i (s_rst_i),
      .rd_en_i  (s_bready_i), .rd_data_o (b_out), .rd_empty_o (b_empty)
`ifdef FORMAL
      , .f_wptr_o (f_b_wp), .f_rptr_o (f_b_rp), .f_mem_o (f_b_mem)
`endif
  );

endmodule
