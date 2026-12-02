// Data cache for the core's data port, in front of DDR (the Doom finale,
// docs/buildplan.md section 7, step 3): set-associative (1 or 2 ways), LRU,
// write-back, write-allocate, with an AXI4 master for line refills and
// write-backs. Its shape was chosen from Doom's measured accesses
// (docs/measurements.md, "Data cache shape"); sw/doom/cache_model.c is its
// reference for hits and misses.
//
// Core side, as core_axil_bridge: req_i is the access in EX for this region,
// already gated by the core's hold (riscv_core dmem_re_o / dmem_we_o), so an
// access is taken at every edge it is seen. The cache answers in MEM: ready_o
// high with the load's word on rdata_o completes it, low holds the core.
//   - Lookup, the access's first cycle in MEM: the RAMs were read with the EX
//     address at the edge the access was taken; the tags are compared and
//     the outcome registered (hit, its way and word; on a miss the victim,
//     its tag and dirty bit). ready_o is low: the comparison never reaches
//     the core's hold, which fans out to the whole pipeline (on the board it
//     missed 100 MHz by 2.3 ns that way, docs/design-notes.md).
//   - Hit, the next cycle: ready_o high, from flops. One stall cycle per hit.
//     A store hit writes its bytes at the edge the core leaves MEM.
//   - Miss, the next cycle: ready_o low; the victim (an invalid way, else the
//     least recently used) is written back if dirty (one burst of the line),
//     the line is read (one burst; a store's bytes merged into its beat as it
//     lands, a load's word kept), then one cycle with ready_o high completes
//     the access.
//
// Memories, all ram_dp (port A reads with the EX address every cycle, port B
// reads and writes for the cache itself):
//   - per way, the data (SETS x LINE bytes);
//   - per way, the tags: {valid, tag}, written only by the reset sweep and at
//     the end of a refill, both while the core is held, so a tag read never
//     meets a tag write;
//   - dirty and LRU bits apart, in small arrays read only on a miss, so a
//     store hit setting dirty never writes the tag RAM.
// Store hit then access to the same word in the next cycle: that access's
// port A read happened at the edge the store wrote port B, which a block RAM
// does not order; a one-word bypass register holds the stored word for that
// cycle, so the next access never depends on the collision's outcome.
//
// After reset the cache sweeps every set invalid (SETS cycles, ready_o low).
//
// AXI4 master: INCR bursts of the line, 32-bit beats, one read and one write
// at a time: a write-back starts only once the last one's B is in. That B is
// waited for by a read of the same line only (AXI orders nothing between
// reads and writes; reads of other lines go ahead). The write's AW is held
// until taken, past the refill if the slave takes every W beat first (formal
// found it dropping there). Addresses are AXI_BASE's high bits over the
// cached offset. An SLVERR or DECERR sets err_o, sticky until err_clr_i; the data
// is used as it came (the core cannot take a bus error).
//
// Coherency: none with other AXI masters (the DMA). Software that must see
// DDR as the DMA left it, or show it the cache's data, evicts the cache by
// reading 2 x SIZE bytes of other DDR lines.
module dcache #(
    parameter  int unsigned BYTES    = 32768,
    parameter  int unsigned WAYS     = 2,          // 1 or 2
    parameter  int unsigned LINE     = 64,         // bytes
    parameter  int unsigned OFFS_W   = 28,         // cached address bits: 256 MB
    parameter  logic [31:0] AXI_BASE = 32'h8000_0000,
    localparam int unsigned LWORDS   = LINE / 4,
    localparam int unsigned SETS     = BYTES / (WAYS * LINE),
    localparam int unsigned BEAT_W   = $clog2(LWORDS),
    localparam int unsigned SET_W    = $clog2(SETS),
    localparam int unsigned LINE_W   = $clog2(LINE),
    localparam int unsigned TAG_W    = OFFS_W - SET_W - LINE_W,
    localparam int unsigned WIDX_W   = SET_W + BEAT_W,          // a word in a way
    localparam int unsigned WAY_W    = WAYS > 1 ? $clog2(WAYS) : 1
) (
    input  logic        clk_i,
    input  logic        rst_i,
`ifdef DCACHE_FORMAL
    // the state and the memories, for the harness's invariants
    // (tb/formal/dcache_formal.sv). Its own define, not FORMAL: simulation
    // defines FORMAL, and must keep ram_dp (block RAM timing, and no
    // flop-built RAMs in the SoC's builds).
    output logic [2:0]                             f_state_o,
    output logic                                   f_acc_o,
    output logic                                   f_we_o,
    output logic [OFFS_W-1:2]                      f_addr_o,
    output logic [31:0]                            f_wdata_o,
    output logic [3:0]                             f_wstrb_o,
    output logic [SET_W-1:0]                       f_init_o,
    output logic [BEAT_W-1:0]                      f_beat_o,
    output logic [WAY_W-1:0]                       f_vic_o,
    output logic [TAG_W-1:0]                       f_vic_tag_o,
    output logic                                   f_aw_pend_o,
    output logic                                   f_b_pend_o,
    output logic [OFFS_W-LINE_W-1:0]               f_b_line_o,
    output logic [31:0]                            f_fill_o,
    output logic                                   f_byp_o,
    output logic [OFFS_W-1:2]                      f_byp_addr_o,
    output logic [31:0]                            f_byp_data_o,
    output logic                                   f_chk_o,
    output logic                                   f_hit_o,
    output logic [WAY_W-1:0]                       f_hway_o,
    output logic [WAY_W-1:0]                       f_victim_o,
    output logic [TAG_W-1:0]                       f_vtag_o,
    output logic                                   f_vdirty_o,
    output logic [31:0]                            f_word_o,
    output logic [WAYS-1:0][SETS*LWORDS-1:0][31:0] f_dmem_o,
    output logic [WAYS-1:0][SETS-1:0][TAG_W:0]     f_tmem_o,
    output logic [WAYS-1:0][31:0]                  f_da_o,
    output logic [WAYS-1:0][31:0]                  f_db_o,
    output logic [WAYS-1:0][TAG_W:0]               f_ta_o,
    output logic [WAYS-1:0][SETS-1:0]              f_dirty_o,
    output logic [SETS-1:0]                        f_lru_o,
`endif

    // the core's access in EX, for this region
    input  logic        req_i,
    input  logic        we_i,
    input  logic [31:0] addr_i,
    input  logic [31:0] wdata_i,
    input  logic [3:0]  wstrb_i,
    output logic        ready_o,
    output logic [31:0] rdata_o,
    output logic        err_o,
    input  logic        err_clr_i,

    // AXI4 master, 32-bit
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

  if (WAYS != 1 && WAYS != 2) begin : g_bad_ways
    $error("dcache: WAYS must be 1 or 2");
  end
  if (TAG_W < 1 || TAG_W > 31 || LWORDS < 2 || LWORDS > 256) begin : g_bad_shape
    $error("dcache: tag must fit 1-31 bits, a line 2-256 words");
  end

  // ---- address fields ----
  // Only the cached offset's word address is kept: the region's high bits
  // are soc.sv's decode, the low two the strobes'.
  logic unused_addr_bits;
  assign unused_addr_bits = ^{addr_i[31:OFFS_W], addr_i[1:0]};
  logic unused_resp;                          // SLVERR or DECERR: both errors
  assign unused_resp = m_bresp_i[0] ^ m_rresp_i[0];

  function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] nu,
                                        input logic [3:0] strb);
    for (int i = 0; i < 4; i++) merge[8*i +: 8] = strb[i] ? nu[8*i +: 8] : old[8*i +: 8];
  endfunction

  // ---- the access in MEM ----
  logic              acc_q, we_q;
  logic [OFFS_W-1:2] addr_q;
  logic [31:0]       wdata_q;
  logic [3:0]        wstrb_q;

  logic [SET_W-1:0]  q_set;
  logic [TAG_W-1:0]  q_tag;
  logic [BEAT_W-1:0] q_beat;
  assign q_set  = addr_q[LINE_W +: SET_W];
  assign q_tag  = addr_q[LINE_W + SET_W +: TAG_W];
  assign q_beat = addr_q[2 +: BEAT_W];

  // ---- state ----
  typedef enum logic [2:0] {S_INIT, S_IDLE, S_WB_WAIT, S_WB_RD, S_WB_W, S_AR, S_R, S_DONE} state_t;
  state_t state_q;

  logic [SET_W-1:0]  init_q;          // the reset sweep's set
  logic [BEAT_W-1:0] beat_q;          // a burst's beat
  logic [WAY_W-1:0]  vic_q;           // the way being refilled
  logic [WAY_W-1:0]  vic;             // ... as an index: 0 when there is one way
  logic [TAG_W-1:0]  vic_tag_q;       // its old tag, for the write-back
  logic              aw_pend_q;       // the write-back's AW not yet taken
  logic              b_pend_q;        // a write-back's B not yet taken
  logic [OFFS_W-LINE_W-1:0] b_line_q; // the write-back's line, from its start
  logic [31:0]       fill_q;          // the access's word, from the refill
  logic              byp_q;           // the last edge's store hit, for one cycle
  logic [OFFS_W-1:2] byp_addr_q;
  logic [31:0]       byp_data_q;
  // the lookup's outcome, registered: chk_q marks the cycle after a lookup
  logic              chk_q, hit_q, vdirty_q;
  logic [WAY_W-1:0]  hway_q, victim_q;
  logic [TAG_W-1:0]  vtag_q;
  logic [31:0]       word_q;

  // ---- memories ----
  logic [WAYS-1:0][31:0] d_a, d_b, t_a;
  logic [WIDX_W-1:0]     d_b_addr;
  logic [WAYS-1:0][3:0]  d_b_we;
  logic [31:0]           d_b_wdata;
  logic [SET_W-1:0]      t_b_addr;
  logic [WAYS-1:0]       t_b_we;
  logic [31:0]           t_b_wdata;

  for (genvar w = 0; w < WAYS; w++) begin : g_way
`ifdef DCACHE_FORMAL
    // Formal: each RAM as flops, its words on the f_ ports, ram_dp's timing
    // (port B read-first). Port A's word is the solver's when port B writes
    // that word at the same edge: a block RAM does not order the two, so the
    // cache must never depend on it (the bypass register, the tag writes
    // only while held).
    logic [SETS*LWORDS*32-1:0] f_dmem;        // flat: Yosys indexes no 2-D vector here
    logic [SETS*32-1:0]        f_tmem;
    logic [31:0]               f_da_q, f_db_q, f_ta_q;
`ifdef VERILATOR
    logic [31:0] f_dcoll, f_tcoll;           // lint only: no solver to choose
    assign f_dcoll = '0;
    assign f_tcoll = '0;
`else
    (* anyseq *) logic [31:0] f_dcoll, f_tcoll;
`endif
    always_ff @(posedge clk_i) begin
      f_da_q <= (|d_b_we[w] && d_b_addr == addr_i[2 +: WIDX_W])
                ? f_dcoll : f_dmem[32*addr_i[2 +: WIDX_W] +: 32];
      f_db_q <= f_dmem[32*d_b_addr +: 32];
      f_ta_q <= (t_b_we[w] && t_b_addr == addr_i[LINE_W +: SET_W])
                ? f_tcoll : f_tmem[32*addr_i[LINE_W +: SET_W] +: 32];
      for (int i = 0; i < 4; i++)
        if (d_b_we[w][i]) f_dmem[32*d_b_addr + 8*i +: 8] <= d_b_wdata[8*i +: 8];
      if (t_b_we[w]) f_tmem[32*t_b_addr +: 32] <= t_b_wdata;
    end
    assign d_a[w] = f_da_q;
    assign d_b[w] = f_db_q;
    assign t_a[w] = f_ta_q;
    assign f_dmem_o[w] = f_dmem;
    assign f_da_o[w]   = f_da_q;
    assign f_db_o[w]   = f_db_q;
    assign f_ta_o[w]   = f_ta_q[TAG_W:0];
    for (genvar s = 0; s < SETS; s++) begin : g_set
      assign f_tmem_o[w][s] = f_tmem[32*s +: TAG_W + 1];
    end
`else
    logic [31:0] unused_t_b;
    ram_dp #(.WORDS(SETS * LWORDS)) u_data (
        .clk_i     (clk_i),
        .a_addr_i  (addr_i[2 +: WIDX_W]),
        .a_rdata_o (d_a[w]),
        .b_addr_i  (d_b_addr),
        .b_we_i    (d_b_we[w]),
        .b_wdata_i (d_b_wdata),
        .b_rdata_o (d_b[w])
    );
    ram_dp #(.WORDS(SETS)) u_tag (
        .clk_i     (clk_i),
        .a_addr_i  (addr_i[LINE_W +: SET_W]),
        .a_rdata_o (t_a[w]),
        .b_addr_i  (t_b_addr),
        .b_we_i    ({4{t_b_we[w]}}),
        .b_wdata_i (t_b_wdata),
        .b_rdata_o (unused_t_b)
    );
`endif
  end

  logic dirty_q [WAYS][SETS];
`ifdef DCACHE_FORMAL
  for (genvar w = 0; w < WAYS; w++) begin : g_f_dirty
    for (genvar s = 0; s < SETS; s++) begin : g_set
      assign f_dirty_o[w][s] = dirty_q[w][s];
    end
  end
`endif

  // ---- lookup, in MEM ----
  logic [WAYS-1:0] way_valid, way_hit;
  logic            hit;
  logic [WAY_W-1:0] hit_way;
  for (genvar w = 0; w < WAYS; w++) begin : g_cmp
    assign way_valid[w] = t_a[w][TAG_W];
    assign way_hit[w]   = way_valid[w] && t_a[w][TAG_W-1:0] == q_tag;
  end
  assign hit = |way_hit;
  if (WAYS == 2) begin : g_hw2
    assign hit_way = way_hit[1];
  end else begin : g_hw1
    assign hit_way = 1'b0;
  end

  logic        byp_hit;
  logic [31:0] hit_word;
  assign byp_hit  = byp_q && byp_addr_q == addr_q;
  assign hit_word = byp_hit ? byp_data_q : d_a[hit_way];

  // lookup: the access's first cycle in MEM (port A holds its words);
  // check: the next, deciding from the registered outcome
  logic lookup, check, store_hit, access_hit, miss;
  assign lookup     = state_q == S_IDLE && acc_q && !chk_q;
  assign check      = state_q == S_IDLE && chk_q;
  assign access_hit = check && hit_q;
  assign store_hit  = access_hit && we_q;
  assign miss       = check && !hit_q;

  assign ready_o = (state_q == S_IDLE && (!acc_q || (chk_q && hit_q))) || state_q == S_DONE;
  assign rdata_o = state_q == S_DONE ? fill_q : word_q;

  // the victim, on a miss: an invalid way, else the least recently used
  logic [WAY_W-1:0] victim;
  if (WAYS == 2) begin : g_lru
    logic lru_q [SETS];               // the way to evict next
    assign victim = !way_valid[0] ? 1'b0 : !way_valid[1] ? 1'b1 : lru_q[q_set];
    always_ff @(posedge clk_i) begin
      if (state_q == S_INIT)
        lru_q[init_q] <= 1'b0;
      else if (access_hit)
        lru_q[q_set] <= ~hway_q[0];
      else if (state_q == S_R && m_rvalid_i && m_rlast_i)
        lru_q[q_set] <= ~vic_q[0];
    end
`ifdef DCACHE_FORMAL
    for (genvar s = 0; s < SETS; s++) begin : g_f_lru
      assign f_lru_o[s] = lru_q[s];
    end
`endif
  end else begin : g_one_way
    assign victim = 1'b0;
`ifdef DCACHE_FORMAL
    assign f_lru_o = '0;
`endif
  end
  // vic_q can only hold 0 with one way, but as an index a 1 would name a way
  // that does not exist (an x in a formal model, where vic_q starts free)
  assign vic = WAYS > 1 ? vic_q : '0;
  logic vic_dirty;
  assign vic_dirty = way_valid[victim] && dirty_q[victim][q_set];

  // ---- AXI ----
  logic [OFFS_W-LINE_W-1:0] miss_line, wb_line;
  assign miss_line = addr_q[LINE_W +: OFFS_W - LINE_W];
  assign wb_line   = {vic_tag_q, q_set};

  assign m_awaddr_o  = {AXI_BASE[31:OFFS_W], b_line_q, {LINE_W{1'b0}}};
  assign m_awlen_o   = 8'(LWORDS - 1);
  assign m_awsize_o  = 3'd2;
  assign m_awburst_o = 2'b01;
  // Held until taken, whatever the state: a slave may take every W beat
  // before the AW, and the cache moves on to the refill when the last is in.
  assign m_awvalid_o = aw_pend_q;
  assign m_wdata_o   = d_b[vic];
  assign m_wstrb_o   = 4'hF;
  assign m_wlast_o   = beat_q == BEAT_W'(LWORDS - 1);
  assign m_wvalid_o  = state_q == S_WB_W;
  assign m_bready_o  = b_pend_q;

  assign m_araddr_o  = {AXI_BASE[31:OFFS_W], miss_line, {LINE_W{1'b0}}};
  assign m_arlen_o   = 8'(LWORDS - 1);
  assign m_arsize_o  = 3'd2;
  assign m_arburst_o = 2'b01;
  assign m_arvalid_o = state_q == S_AR && !(b_pend_q && b_line_q == miss_line);
  assign m_rready_o  = state_q == S_R;

  // the beat that lands, with a store's bytes merged into the access's word
  logic [31:0] r_word;
  logic        r_mine;
  assign r_mine = beat_q == q_beat;
  assign r_word = (r_mine && we_q) ? merge(m_rdata_i, wdata_q, wstrb_q) : m_rdata_i;

  // ---- port B and the side arrays ----
  always_comb begin
    d_b_addr  = {q_set, q_beat};
    d_b_we    = '0;
    d_b_wdata = wdata_q;
    t_b_addr  = q_set;
    t_b_we    = '0;
    t_b_wdata = '0;
    unique case (state_q)
      S_INIT: begin
        t_b_addr = init_q;
        t_b_we   = '1;                        // {valid 0, tag 0}
      end
      S_IDLE: if (store_hit) d_b_we[hway_q] = wstrb_q;
      S_WB_RD, S_WB_W: d_b_addr = {q_set, beat_q};
      S_R: begin
        d_b_addr  = {q_set, beat_q};
        d_b_wdata = r_word;
        if (m_rvalid_i) begin
          d_b_we[vic] = 4'hF;
          if (m_rlast_i) begin
            t_b_we[vic] = 1'b1;
            t_b_wdata     = 32'({1'b1, q_tag});
          end
        end
      end
      default: ;
    endcase
  end

  always_ff @(posedge clk_i) begin
    if (state_q == S_INIT)
      for (int w = 0; w < WAYS; w++) dirty_q[w][init_q] <= 1'b0;
    else if (store_hit)
      dirty_q[hway_q][q_set] <= 1'b1;
    else if (state_q == S_R && m_rvalid_i && m_rlast_i)
      dirty_q[vic][q_set] <= we_q;
  end

`ifdef DCACHE_FORMAL
  assign f_state_o    = state_q;
  assign f_acc_o      = acc_q;
  assign f_we_o       = we_q;
  assign f_addr_o     = addr_q;
  assign f_wdata_o    = wdata_q;
  assign f_wstrb_o    = wstrb_q;
  assign f_init_o     = init_q;
  assign f_beat_o     = beat_q;
  assign f_vic_o      = vic;               // as used: 0 with one way
  assign f_vic_tag_o  = vic_tag_q;
  assign f_aw_pend_o  = aw_pend_q;
  assign f_b_pend_o   = b_pend_q;
  assign f_b_line_o   = b_line_q;
  assign f_fill_o     = fill_q;
  assign f_byp_o      = byp_q;
  assign f_byp_addr_o = byp_addr_q;
  assign f_byp_data_o = byp_data_q;
  assign f_chk_o      = chk_q;
  assign f_hit_o      = hit_q;
  assign f_hway_o     = WAYS > 1 ? hway_q : '0;
  assign f_victim_o   = WAYS > 1 ? victim_q : '0;
  assign f_vtag_o     = vtag_q;
  assign f_vdirty_o   = vdirty_q;
  assign f_word_o     = word_q;
`endif

  // ---- control ----
  logic take;
  assign take = ready_o;                      // an access in EX moves to MEM

  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      state_q    <= S_INIT;
      init_q     <= '0;
      acc_q      <= 1'b0;
      we_q       <= 1'b0;
      addr_q     <= '0;
      wdata_q    <= '0;
      wstrb_q    <= '0;
      beat_q     <= '0;
      vic_q      <= '0;
      vic_tag_q  <= '0;
      aw_pend_q  <= 1'b0;
      b_pend_q   <= 1'b0;
      b_line_q   <= '0;
      fill_q     <= '0;
      byp_q      <= 1'b0;
      byp_addr_q <= '0;
      byp_data_q <= '0;
      chk_q      <= 1'b0;
      hit_q      <= 1'b0;
      hway_q     <= '0;
      word_q     <= '0;
      victim_q   <= '0;
      vtag_q     <= '0;
      vdirty_q   <= 1'b0;
      err_o      <= 1'b0;
    end else begin
      if (err_clr_i) err_o <= 1'b0;
      if (m_awvalid_o && m_awready_i) aw_pend_q <= 1'b0;
      if (m_bvalid_i && m_bready_o) begin
        b_pend_q <= 1'b0;
        if (m_bresp_i[1]) err_o <= 1'b1;
      end

      chk_q <= lookup;
      if (lookup) begin
        hit_q    <= hit;
        hway_q   <= hit_way;
        word_q   <= hit_word;
        victim_q <= victim;
        vtag_q   <= t_a[victim][TAG_W-1:0];
        vdirty_q <= vic_dirty;
      end

      byp_q <= store_hit;
      if (store_hit) begin
        byp_addr_q <= addr_q;
        byp_data_q <= merge(word_q, wdata_q, wstrb_q);
      end

      if (take) begin
        acc_q   <= req_i;
        we_q    <= we_i;
        addr_q  <= addr_i[OFFS_W-1:2];
        wdata_q <= wdata_i;
        wstrb_q <= wstrb_i;
      end

      unique case (state_q)
        S_INIT: begin
          init_q <= init_q + 1'b1;
          if (init_q == SET_W'(SETS - 1)) state_q <= S_IDLE;
        end
        S_IDLE: if (miss) begin
          vic_q     <= victim_q;
          vic_tag_q <= vtag_q;
          beat_q    <= '0;
          state_q   <= vdirty_q ? S_WB_WAIT : S_AR;
        end
        // One write-back at a time: b_line_q must name the only write a
        // refill can overtake. (The lookup above is good for one cycle only:
        // from the next, port A reads the next instruction's address.)
        S_WB_WAIT: if (!b_pend_q) begin
          aw_pend_q <= 1'b1;
          b_line_q  <= wb_line;
          state_q   <= S_WB_RD;
        end
        S_WB_RD: begin                         // port B reads the beat
          state_q <= S_WB_W;
        end
        S_WB_W: begin                          // ... and W holds it until taken
          if (m_wready_i) begin
            beat_q <= beat_q + 1'b1;
            if (m_wlast_o) begin
              b_pend_q <= 1'b1;
              state_q  <= S_AR;
            end else begin
              state_q <= S_WB_RD;
            end
          end
        end
        S_AR: if (m_arvalid_o && m_arready_i) begin
          beat_q  <= '0;
          state_q <= S_R;
        end
        S_R: if (m_rvalid_i) begin
          if (m_rresp_i[1]) err_o <= 1'b1;
          if (r_mine) fill_q <= r_word;
          beat_q <= beat_q + 1'b1;
          if (m_rlast_i) state_q <= S_DONE;
        end
        S_DONE: state_q <= S_IDLE;
        default: state_q <= S_IDLE;
      endcase
    end
  end

endmodule
