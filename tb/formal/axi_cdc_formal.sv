// Formal harness for axi_cdc (rtl/bus/axi_cdc.sv): five channels across two
// free clocks, each checked by axi_cdc_chan_check (handshake rules on both
// sides, no phantom beats, a tracked beat out unchanged).
//
// Two clocks, both free (multiclock: either may rise on any global step,
// together or apart, at any ratio); synchronizers are tb/formal/
// cdc_sync_meta.sv (metastable first flops). Reset: both sides, until each
// has had SYNC_STAGES + 1 edges of its own clock in it, then never again, as
// in cdc_async_fifo_formal.sv. Every other input is free, within the AXI
// rule assumed per channel; READYs into the bridge are free.
//
// Small shape: 2-bit addresses, W and R FIFOs of 2 (the proof of the FIFO
// itself covers depth); data at full width, so a field put in the wrong
// place of an entry cannot hide.
module axi_cdc_formal #(
    parameter  int unsigned ADDR_W      = 2,
    parameter  int unsigned BURST_DEPTH = 2,
    parameter  int unsigned SYNC_STAGES = 2,
    // channels whose properties are asserted, bit per channel (AR, AW, W, R,
    // B): one proof task each, so a solver sees one channel's FIFO
    parameter  logic [4:0]  CHECK       = 5'b11111,
    localparam int unsigned AX_W        = ADDR_W + 13,
    localparam int unsigned CW          = $clog2(BURST_DEPTH) + 2
) (
    input logic              s_clk_i,
    input logic              m_clk_i,
    input logic [ADDR_W-1:0] s_araddr_i, s_awaddr_i,
    input logic [7:0]        s_arlen_i, s_awlen_i,
    input logic [2:0]        s_arsize_i, s_awsize_i,
    input logic [1:0]        s_arburst_i, s_awburst_i,
    input logic              s_arvalid_i, s_awvalid_i,
    input logic [31:0]       s_wdata_i,
    input logic [3:0]        s_wstrb_i,
    input logic              s_wlast_i, s_wvalid_i,
    input logic              s_rready_i, s_bready_i,
    input logic              m_arready_i, m_awready_i, m_wready_i,
    input logic [31:0]       m_rdata_i,
    input logic [1:0]        m_rresp_i, m_bresp_i,
    input logic              m_rlast_i, m_rvalid_i, m_bvalid_i,
    input logic [4:0]        pick_i      // per channel: track this beat
);
  logic              s_arready_o, s_awready_o, s_wready_o, s_rvalid_o, s_rlast_o, s_bvalid_o;
  logic [31:0]       s_rdata_o, m_wdata_o;
  logic [1:0]        s_rresp_o, s_bresp_o;
  logic [ADDR_W-1:0] m_araddr_o, m_awaddr_o;
  logic [7:0]        m_arlen_o, m_awlen_o;
  logic [2:0]        m_arsize_o, m_awsize_o;
  logic [1:0]        m_arburst_o, m_awburst_o;
  logic              m_arvalid_o, m_awvalid_o, m_wvalid_o, m_wlast_o, m_rready_o, m_bready_o;
  logic [3:0]        m_wstrb_o;

  localparam int unsigned RST_EDGES = SYNC_STAGES + 1;
  int unsigned f_sn = 0, f_mn = 0;
  logic rst;
  assign rst = !(f_sn >= RST_EDGES && f_mn >= RST_EDGES);
  always_ff @(posedge s_clk_i) if (rst && f_sn < RST_EDGES) f_sn <= f_sn + 1;
  always_ff @(posedge m_clk_i) if (rst && f_mn < RST_EDGES) f_mn <= f_mn + 1;

  axi_cdc #(.ADDR_W(ADDR_W), .BURST_DEPTH(BURST_DEPTH), .SYNC_STAGES(SYNC_STAGES)) u_dut (
      .s_clk_i, .s_rst_i (rst),
      .s_araddr_i, .s_arlen_i, .s_arsize_i, .s_arburst_i, .s_arvalid_i, .s_arready_o,
      .s_rdata_o, .s_rresp_o, .s_rlast_o, .s_rvalid_o, .s_rready_i,
      .s_awaddr_i, .s_awlen_i, .s_awsize_i, .s_awburst_i, .s_awvalid_i, .s_awready_o,
      .s_wdata_i, .s_wstrb_i, .s_wlast_i, .s_wvalid_i, .s_wready_o,
      .s_bresp_o, .s_bvalid_o, .s_bready_i,
      .m_clk_i, .m_rst_i (rst),
      .m_araddr_o, .m_arlen_o, .m_arsize_o, .m_arburst_o, .m_arvalid_o, .m_arready_i,
      .m_rdata_i, .m_rresp_i, .m_rlast_i, .m_rvalid_i, .m_rready_o,
      .m_awaddr_o, .m_awlen_o, .m_awsize_o, .m_awburst_o, .m_awvalid_o, .m_awready_i,
      .m_wdata_o, .m_wstrb_o, .m_wlast_o, .m_wvalid_o, .m_wready_i,
      .m_bresp_i, .m_bvalid_i, .m_bready_o
  );

  axi_cdc_chan_check #(.W(AX_W), .DEPTH(2), .CW(CW), .CHECK(CHECK[0])) u_ar (
      .rst_i (rst), .pick_i (pick_i[0]),
      .src_clk_i (s_clk_i), .src_valid_i (s_arvalid_i), .src_ready_i (s_arready_o),
      .src_data_i ({s_araddr_i, s_arlen_i, s_arsize_i, s_arburst_i}),
      .dst_clk_i (m_clk_i), .dst_valid_i (m_arvalid_o), .dst_ready_i (m_arready_i),
      .dst_data_i ({m_araddr_o, m_arlen_o, m_arsize_o, m_arburst_o}));
  axi_cdc_chan_check #(.W(AX_W), .DEPTH(2), .CW(CW), .CHECK(CHECK[1])) u_aw (
      .rst_i (rst), .pick_i (pick_i[1]),
      .src_clk_i (s_clk_i), .src_valid_i (s_awvalid_i), .src_ready_i (s_awready_o),
      .src_data_i ({s_awaddr_i, s_awlen_i, s_awsize_i, s_awburst_i}),
      .dst_clk_i (m_clk_i), .dst_valid_i (m_awvalid_o), .dst_ready_i (m_awready_i),
      .dst_data_i ({m_awaddr_o, m_awlen_o, m_awsize_o, m_awburst_o}));
  axi_cdc_chan_check #(.W(37), .DEPTH(BURST_DEPTH), .CW(CW), .CHECK(CHECK[2])) u_w (
      .rst_i (rst), .pick_i (pick_i[2]),
      .src_clk_i (s_clk_i), .src_valid_i (s_wvalid_i), .src_ready_i (s_wready_o),
      .src_data_i ({s_wdata_i, s_wstrb_i, s_wlast_i}),
      .dst_clk_i (m_clk_i), .dst_valid_i (m_wvalid_o), .dst_ready_i (m_wready_i),
      .dst_data_i ({m_wdata_o, m_wstrb_o, m_wlast_o}));
  axi_cdc_chan_check #(.W(35), .DEPTH(BURST_DEPTH), .CW(CW), .CHECK(CHECK[3])) u_r (
      .rst_i (rst), .pick_i (pick_i[3]),
      .src_clk_i (m_clk_i), .src_valid_i (m_rvalid_i), .src_ready_i (m_rready_o),
      .src_data_i ({m_rdata_i, m_rresp_i, m_rlast_i}),
      .dst_clk_i (s_clk_i), .dst_valid_i (s_rvalid_o), .dst_ready_i (s_rready_i),
      .dst_data_i ({s_rdata_o, s_rresp_o, s_rlast_o}));
  axi_cdc_chan_check #(.W(2), .DEPTH(2), .CW(CW), .CHECK(CHECK[4])) u_b (
      .rst_i (rst), .pick_i (pick_i[4]),
      .src_clk_i (m_clk_i), .src_valid_i (m_bvalid_i), .src_ready_i (m_bready_o),
      .src_data_i (m_bresp_i),
      .dst_clk_i (s_clk_i), .dst_valid_i (s_bvalid_o), .dst_ready_i (s_bready_i),
      .dst_data_i (s_bresp_o));

endmodule
