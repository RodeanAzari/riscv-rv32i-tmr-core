// Simulation top for test_dcache through the AXI clock crossing (Doom step
// 3): the data cache on clk_i, rtl/bus/axi_cdc.sv, and the AXI master port
// on m_clk_i, where test_dcache's memory slave (axi_mem.py) answers it, as
// MIG will on its ui_clk. The m_* ports carry the cache's names, so the test
// drives either top unchanged. Resets: rst_i for the cache and the bridge's
// clk_i side, m_rst_i for its m_clk_i side; the test holds them together.
module dcache_cdc_tb #(
    parameter  int unsigned BYTES  = 32768,
    parameter  int unsigned WAYS   = 2,
    parameter  int unsigned LINE   = 64
) (
    input  logic        clk_i,
    input  logic        rst_i,
    input  logic        m_clk_i,
    input  logic        m_rst_i,

    input  logic        req_i,
    input  logic        we_i,
    input  logic [31:0] addr_i,
    input  logic [31:0] wdata_i,
    input  logic [3:0]  wstrb_i,
    output logic        ready_o,
    output logic [31:0] rdata_o,
    output logic        err_o,
    input  logic        err_clr_i,

    output logic [31:0] m_awaddr_o,
    output logic [7:0]  m_awlen_o,
    output logic [2:0]  m_awsize_o,
    output logic [1:0]  m_awburst_o,
    output logic        m_awvalid_o,
    input  logic        m_awready_i,
    output logic [31:0] m_wdata_o,
    output logic [3:0]  m_wstrb_o,
    output logic        m_wlast_o,
    output logic        m_wvalid_o,
    input  logic        m_wready_i,
    input  logic [1:0]  m_bresp_i,
    input  logic        m_bvalid_i,
    output logic        m_bready_o,
    output logic [31:0] m_araddr_o,
    output logic [7:0]  m_arlen_o,
    output logic [2:0]  m_arsize_o,
    output logic [1:0]  m_arburst_o,
    output logic        m_arvalid_o,
    input  logic        m_arready_i,
    input  logic [31:0] m_rdata_i,
    input  logic [1:0]  m_rresp_i,
    input  logic        m_rlast_i,
    input  logic        m_rvalid_i,
    output logic        m_rready_o
);

  // the cache's AXI master, in clk_i's domain
  logic [31:0] c_awaddr, c_wdata, c_araddr, c_rdata;
  logic [7:0]  c_awlen, c_arlen;
  logic [2:0]  c_awsize, c_arsize;
  logic [1:0]  c_awburst, c_arburst, c_bresp, c_rresp;
  logic [3:0]  c_wstrb;
  logic        c_awvalid, c_awready, c_wlast, c_wvalid, c_wready, c_bvalid, c_bready;
  logic        c_arvalid, c_arready, c_rlast, c_rvalid, c_rready;

  dcache #(.BYTES(BYTES), .WAYS(WAYS), .LINE(LINE)) u_cache (
      .clk_i, .rst_i,
      .req_i, .we_i, .addr_i, .wdata_i, .wstrb_i, .ready_o, .rdata_o, .err_o, .err_clr_i,
      .m_awaddr_o (c_awaddr), .m_awlen_o (c_awlen), .m_awsize_o (c_awsize),
      .m_awburst_o (c_awburst), .m_awvalid_o (c_awvalid), .m_awready_i (c_awready),
      .m_wdata_o (c_wdata), .m_wstrb_o (c_wstrb), .m_wlast_o (c_wlast),
      .m_wvalid_o (c_wvalid), .m_wready_i (c_wready),
      .m_bresp_i (c_bresp), .m_bvalid_i (c_bvalid), .m_bready_o (c_bready),
      .m_araddr_o (c_araddr), .m_arlen_o (c_arlen), .m_arsize_o (c_arsize),
      .m_arburst_o (c_arburst), .m_arvalid_o (c_arvalid), .m_arready_i (c_arready),
      .m_rdata_i (c_rdata), .m_rresp_i (c_rresp), .m_rlast_i (c_rlast),
      .m_rvalid_i (c_rvalid), .m_rready_o (c_rready)
  );

  axi_cdc #(.ADDR_W(32), .BURST_DEPTH(16)) u_cdc (
      .s_clk_i (clk_i), .s_rst_i (rst_i),
      .s_araddr_i (c_araddr), .s_arlen_i (c_arlen), .s_arsize_i (c_arsize),
      .s_arburst_i (c_arburst), .s_arvalid_i (c_arvalid), .s_arready_o (c_arready),
      .s_rdata_o (c_rdata), .s_rresp_o (c_rresp), .s_rlast_o (c_rlast),
      .s_rvalid_o (c_rvalid), .s_rready_i (c_rready),
      .s_awaddr_i (c_awaddr), .s_awlen_i (c_awlen), .s_awsize_i (c_awsize),
      .s_awburst_i (c_awburst), .s_awvalid_i (c_awvalid), .s_awready_o (c_awready),
      .s_wdata_i (c_wdata), .s_wstrb_i (c_wstrb), .s_wlast_i (c_wlast),
      .s_wvalid_i (c_wvalid), .s_wready_o (c_wready),
      .s_bresp_o (c_bresp), .s_bvalid_o (c_bvalid), .s_bready_i (c_bready),
      .m_clk_i, .m_rst_i,
      .m_araddr_o, .m_arlen_o, .m_arsize_o, .m_arburst_o, .m_arvalid_o, .m_arready_i,
      .m_rdata_i, .m_rresp_i, .m_rlast_i, .m_rvalid_i, .m_rready_o,
      .m_awaddr_o, .m_awlen_o, .m_awsize_o, .m_awburst_o, .m_awvalid_o, .m_awready_i,
      .m_wdata_o, .m_wstrb_o, .m_wlast_o, .m_wvalid_o, .m_wready_i,
      .m_bresp_i, .m_bvalid_i, .m_bready_o
  );

endmodule
