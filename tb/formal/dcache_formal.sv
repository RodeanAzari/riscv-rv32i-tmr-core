// Formal harness for the data cache (rtl/cache/dcache.sv, Doom step 3):
// whatever the core asks and however the AXI slave times its answers, a
// load returns the last value stored to its word, and the AXI master keeps
// the protocol.
//
// One tracked word A (anyconst: a proof for it is a proof for every word).
// The harness keeps ref, A's value as the core sees it: DDR's at reset, then
// each completed store's bytes. The slave holds only A's DDR value, ddr;
// every other word it returns is free. A write commits at its B response,
// the latest AXI allows, so a read of a line overtaking its write-back
// returns the old value. Under DCACHE_FORMAL the cache's RAMs are flops with a free
// word on a port A / port B same-word collision (dcache.sv), so nothing
// proven here leans on a block RAM's collision behaviour.
//
// Environment (assumptions):
//   core: any access every cycle (an access is taken at each edge ready_o
//     is high; the cache ignores the inputs otherwise), any address in the
//     cached region, any strobes
//   slave: takes AR, AW and W whenever it likes (W before AW too), one
//     transaction each way at a time; R beats only for a read it took, any
//     gaps, RLAST on the last; B only once it has AW and every W beat, held
//     until BREADY; any RRESP / BRESP
// Properties (assertions):
//   a completed load of A returns ref
//   AR, AW, W held and stable until READY; bursts of a line, INCR, 32-bit,
//     line-aligned, WLAST on the last beat, full strobes
//   one read and one write at a time
// The first cycle is a reset, and the only one.
//
// Data independence: nothing in the cache's control reads a data bit (hits
// come from the tag RAM; data only passes through muxes, registers and the
// per-byte merge), and every bit of a byte takes the same path. So a word
// that comes out wrong comes out wrong in bit 0 of some byte too, and the
// data properties compare only DMASK, bit 0 of each byte (the strobes keep
// their meaning). Yosys then drops the other 28 bits of every data flop: at
// 32 bits, BMC took 10 minutes to reach depth 16 and PDR did not close in 30.
module dcache_formal #(
    parameter  int unsigned WAYS   = 2,
    parameter  int unsigned BYTES  = 32,
    parameter  int unsigned LINE   = 8,
    parameter  int unsigned OFFS_W = 6,
    localparam int unsigned LWORDS = LINE / 4,
    localparam int unsigned SETS   = BYTES / (WAYS * LINE),
    localparam int unsigned BEAT_W = $clog2(LWORDS),
    localparam int unsigned SET_W  = $clog2(SETS),
    localparam int unsigned LINE_W = $clog2(LINE),
    localparam int unsigned TAG_W  = OFFS_W - SET_W - LINE_W,
    localparam int unsigned LN_W   = OFFS_W - LINE_W,       // a line's number
    localparam int unsigned WAY_W  = WAYS > 1 ? $clog2(WAYS) : 1
) (
    input logic        clk_i,
    input logic        rst_i,
    input logic        req_i,
    input logic        we_i,
    input logic [31:0] addr_i,
    input logic [31:0] wdata_i,
    input logic [3:0]  wstrb_i,
    input logic        err_clr_i,
    input logic        m_awready_i,
    input logic        m_wready_i,
    input logic [1:0]  m_bresp_i,
    input logic        m_bvalid_i,
    input logic        m_arready_i,
    input logic [31:0] m_rdata_free_i,          // every word but A
    input logic [1:0]  m_rresp_i,
    input logic        m_rvalid_i
);
  localparam logic [31:0] AXI_BASE = 32'h8000_0000;
  localparam logic [31:0] DMASK    = 32'h0101_0101;

  logic        ready_o, err_o;
  logic [31:0] rdata_o;
  logic [31:0] m_awaddr_o, m_wdata_o, m_araddr_o, m_rdata_i;
  logic [7:0]  m_awlen_o, m_arlen_o;
  logic [2:0]  m_awsize_o, m_arsize_o;
  logic [1:0]  m_awburst_o, m_arburst_o;
  logic        m_awvalid_o, m_wvalid_o, m_wlast_o, m_bready_o, m_arvalid_o, m_rready_o;
  logic        m_rlast_i;
  logic [3:0]  m_wstrb_o;

  // The cache's state. Its arrays arrive flat, [way][set][...] from the
  // top: Yosys indexes a flat vector by a variable reliably.
  localparam int unsigned TE_W = TAG_W + 1;                 // {valid, tag}
  logic [2:0]                       f_state;
  logic                             f_acc, f_we, f_aw_pend, f_b_pend, f_byp;
  logic [OFFS_W-1:2]                f_addr, f_byp_addr;
  logic [31:0]                      f_wdata;
  logic [3:0]                       f_wstrb;
  logic [SET_W-1:0]                 f_init;
  logic [BEAT_W-1:0]                f_beat;
  logic [WAY_W-1:0]                 f_vic;
  logic [TAG_W-1:0]                 f_vic_tag;
  logic [LN_W-1:0]                  f_b_line;
  logic [31:0]                      f_fill, f_byp_data, f_word;
  logic                             f_chk, f_hit, f_vdirty;
  logic [WAY_W-1:0]                 f_hway, f_victim;
  logic [TAG_W-1:0]                 f_vtag;
  logic [WAYS*SETS*LWORDS*32-1:0]   f_dmem;
  logic [WAYS*SETS*TE_W-1:0]        f_tmem;
  logic [WAYS*32-1:0]               f_da, f_db;
  logic [WAYS*TE_W-1:0]             f_ta;
  logic [WAYS*SETS-1:0]             f_dirty;
  logic [SETS-1:0]                  f_lru;

  dcache #(.BYTES(BYTES), .WAYS(WAYS), .LINE(LINE), .OFFS_W(OFFS_W), .AXI_BASE(AXI_BASE)) u_dut (
      .clk_i, .rst_i,
      .f_state_o (f_state), .f_acc_o (f_acc), .f_we_o (f_we), .f_addr_o (f_addr),
      .f_wdata_o (f_wdata), .f_wstrb_o (f_wstrb), .f_init_o (f_init),
      .f_beat_o (f_beat), .f_vic_o (f_vic), .f_vic_tag_o (f_vic_tag),
      .f_aw_pend_o (f_aw_pend), .f_b_pend_o (f_b_pend), .f_b_line_o (f_b_line),
      .f_fill_o (f_fill), .f_byp_o (f_byp), .f_byp_addr_o (f_byp_addr),
      .f_byp_data_o (f_byp_data), .f_chk_o (f_chk), .f_hit_o (f_hit), .f_hway_o (f_hway),
      .f_victim_o (f_victim), .f_vtag_o (f_vtag), .f_vdirty_o (f_vdirty), .f_word_o (f_word),
      .f_dmem_o (f_dmem), .f_tmem_o (f_tmem),
      .f_da_o (f_da), .f_db_o (f_db), .f_ta_o (f_ta), .f_dirty_o (f_dirty), .f_lru_o (f_lru),
      .req_i, .we_i, .addr_i, .wdata_i, .wstrb_i, .ready_o, .rdata_o, .err_o, .err_clr_i,
      .m_awaddr_o, .m_awlen_o, .m_awsize_o, .m_awburst_o, .m_awvalid_o, .m_awready_i,
      .m_wdata_o, .m_wstrb_o, .m_wlast_o, .m_wvalid_o, .m_wready_i,
      .m_bresp_i, .m_bvalid_i, .m_bready_o,
      .m_araddr_o, .m_arlen_o, .m_arsize_o, .m_arburst_o, .m_arvalid_o, .m_arready_i,
      .m_rdata_i, .m_rresp_i, .m_rlast_i, .m_rvalid_i, .m_rready_o
  );

  logic f_first = 1'b1;
  always_ff @(posedge clk_i) f_first <= 1'b0;
  always_comb assume (rst_i == f_first);

  function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] nu,
                                        input logic [3:0] strb);
    for (int i = 0; i < 4; i++) merge[8*i +: 8] = strb[i] ? nu[8*i +: 8] : old[8*i +: 8];
  endfunction

  // ---- the tracked word ----
  (* anyconst *) logic [OFFS_W-1:2] a_word;
  logic [LN_W-1:0]   a_line;
  logic [BEAT_W-1:0] a_beat;
  assign a_line = a_word[OFFS_W-1:LINE_W];
  assign a_beat = a_word[2 +: BEAT_W];

  // ---- the core: its access in MEM, and A's value as it sees it ----
  logic              h_acc, h_we;
  logic [OFFS_W-1:2] h_addr;
  logic [31:0]       h_wdata;
  logic [3:0]        h_wstrb;
  logic [31:0]       ref_q, ddr_q;
  logic              done, done_a;
  assign done   = ready_o && h_acc;                     // the access in MEM completes
  assign done_a = done && h_addr == a_word;

  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      h_acc <= 1'b0;
      ref_q <= ddr_q;
    end else begin
      if (ready_o) begin
        h_acc   <= req_i;
        h_we    <= we_i;
        h_addr  <= addr_i[OFFS_W-1:2];
        h_wdata <= wdata_i;
        h_wstrb <= wstrb_i;
      end
      if (done_a && h_we) ref_q <= merge(ref_q, h_wdata, h_wstrb);
    end
  end

  // ---- the slave ----
  // read: one burst at a time, its line and next beat
  logic              r_busy;
  logic [LN_W-1:0]   r_line;
  logic [BEAT_W-1:0] r_beat;
  // write: AW taken (and its line), W beats taken, A's beat as it came
  logic              aw_got;
  logic [LN_W-1:0]   aw_line;
  logic [BEAT_W:0]   w_cnt;
  logic [31:0]       w_a;
  logic              b_owed;
  assign b_owed = aw_got && w_cnt == (BEAT_W + 1)'(LWORDS);

  assign m_rlast_i = r_beat == BEAT_W'(LWORDS - 1);
  assign m_rdata_i = (r_line == a_line && r_beat == a_beat) ? ddr_q : m_rdata_free_i;

  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      r_busy <= 1'b0;
      r_beat <= '0;
      aw_got <= 1'b0;
      w_cnt  <= '0;
    end else begin
      if (m_arvalid_o && m_arready_i) begin
        r_busy <= 1'b1;
        r_line <= m_araddr_o[OFFS_W-1:LINE_W];
        r_beat <= '0;
      end else if (m_rvalid_i && m_rready_o) begin
        r_beat <= r_beat + 1'b1;
        if (m_rlast_i) r_busy <= 1'b0;
      end
      if (m_awvalid_o && m_awready_i) begin
        aw_got  <= 1'b1;
        aw_line <= m_awaddr_o[OFFS_W-1:LINE_W];
      end
      if (m_wvalid_o && m_wready_i) begin
        w_cnt <= w_cnt + 1'b1;
        if (w_cnt[BEAT_W-1:0] == a_beat) w_a <= m_wdata_o;
      end
      if (m_bvalid_i && m_bready_o) begin
        aw_got <= 1'b0;
        w_cnt  <= '0;
        if (aw_line == a_line) ddr_q <= w_a;
      end
    end
  end

  logic p_b;                                    // B waiting last cycle
  logic [1:0] p_bresp;
  always_ff @(posedge clk_i) begin
    p_b     <= !rst_i && m_bvalid_i && !m_bready_o;
    p_bresp <= m_bresp_i;
  end

  always_comb if (!rst_i) begin
    if (r_busy) assume (!m_arready_i);
    if (m_rvalid_i) assume (r_busy);
    if (aw_got) assume (!m_awready_i);
    if (w_cnt == (BEAT_W + 1)'(LWORDS)) assume (!m_wready_i);
    if (m_bvalid_i) assume (b_owed);
    if (p_b) assume (m_bvalid_i && m_bresp_i == p_bresp);
  end

  // ---- properties ----
  always_comb if (!rst_i && done_a && !h_we) assert ((rdata_o & DMASK) == (ref_q & DMASK));

  // the master's side of AXI
  logic        p_ar, p_aw, p_w;
  logic [31:0] p_araddr, p_awaddr, p_wdata;
  logic        p_wlast;
  always_ff @(posedge clk_i) begin
    p_ar     <= !rst_i && m_arvalid_o && !m_arready_i;
    p_aw     <= !rst_i && m_awvalid_o && !m_awready_i;
    p_w      <= !rst_i && m_wvalid_o && !m_wready_i;
    p_araddr <= m_araddr_o;
    p_awaddr <= m_awaddr_o;
    p_wdata  <= m_wdata_o;
    p_wlast  <= m_wlast_o;
  end
  always_comb if (!rst_i) begin
    if (p_ar) assert (m_arvalid_o && m_araddr_o == p_araddr);
    if (p_aw) assert (m_awvalid_o && m_awaddr_o == p_awaddr);
    if (p_w)  assert (m_wvalid_o && (m_wdata_o & DMASK) == (p_wdata & DMASK) && m_wlast_o == p_wlast);
    if (m_arvalid_o) assert (!r_busy && m_arlen_o == 8'(LWORDS - 1) && m_arsize_o == 3'd2
                             && m_arburst_o == 2'b01 && m_araddr_o[LINE_W-1:0] == '0
                             && m_araddr_o[31:OFFS_W] == AXI_BASE[31:OFFS_W]);
    if (m_awvalid_o) assert (!aw_got && m_awlen_o == 8'(LWORDS - 1) && m_awsize_o == 3'd2
                             && m_awburst_o == 2'b01 && m_awaddr_o[LINE_W-1:0] == '0
                             && m_awaddr_o[31:OFFS_W] == AXI_BASE[31:OFFS_W]);
    if (m_wvalid_o) assert (w_cnt < (BEAT_W + 1)'(LWORDS) && m_wstrb_o == 4'hF
                            && m_wlast_o == (w_cnt == (BEAT_W + 1)'(LWORDS - 1)));
    if (r_busy) assert (m_rready_o);
  end

  // ---- strengthening invariants ----
  // True from reset; k-induction needs them stated. Grouped: the harness's
  // copy of the access in MEM; the slave's progress against the cache's
  // state; tags and the port A words a lookup uses; then A's value wherever
  // it lives (a way, a refill, a write-back, DDR). Data compared on DMASK.
  function automatic logic eqm(input logic [31:0] a, input logic [31:0] b);
    eqm = ((a ^ b) & DMASK) == 32'd0;
  endfunction

  logic [SET_W-1:0]        a_set, q_set;
  logic [TAG_W-1:0]        a_tag, q_tag;
  logic [LN_W-1:0]         q_line;
  logic [SET_W+BEAT_W-1:0] a_idx, q_idx;
  assign a_set  = a_word[LINE_W +: SET_W];
  assign a_tag  = a_word[LINE_W + SET_W +: TAG_W];
  assign q_set  = f_addr[LINE_W +: SET_W];
  assign q_tag  = f_addr[LINE_W + SET_W +: TAG_W];
  assign q_line = f_addr[OFFS_W-1:LINE_W];
  assign a_idx  = {a_set, a_beat};
  assign q_idx  = {q_set, f_beat};

  logic st_init, st_idle, st_wbwait, st_wbrd, st_wbw, st_ar, st_r, st_done;
  assign st_init   = f_state == 3'd0;
  assign st_idle   = f_state == 3'd1;
  assign st_wbwait = f_state == 3'd2;
  assign st_wbrd   = f_state == 3'd3;
  assign st_wbw    = f_state == 3'd4;
  assign st_ar     = f_state == 3'd5;
  assign st_r      = f_state == 3'd6;
  assign st_done   = f_state == 3'd7;

  // A's value once the access in MEM completes
  logic [31:0] refp;
  assign refp = (h_acc && h_we && h_addr == a_word) ? merge(ref_q, h_wdata, h_wstrb) : ref_q;

  // per way: A's line present (by tag), its victim slot being refilled, its
  // dirty bit, A's word; the access's line present
  logic [WAYS-1:0]       pres_a, refil_a, dirty_a, pres_q;
  logic [WAYS-1:0][31:0] d_a_word;
  for (genvar w = 0; w < WAYS; w++) begin : g_w
    logic [TE_W-1:0] t_a, t_q;
    assign t_a          = f_tmem[(w * SETS + a_set) * TE_W +: TE_W];
    assign t_q          = f_tmem[(w * SETS + q_set) * TE_W +: TE_W];
    assign pres_a[w]    = t_a[TAG_W] && t_a[TAG_W-1:0] == a_tag;
    assign pres_q[w]    = t_q[TAG_W] && t_q[TAG_W-1:0] == q_tag;
    assign refil_a[w]   = st_r && f_vic == WAY_W'(w) && q_set == a_set;
    assign dirty_a[w]   = f_dirty[w * SETS + a_set];
    assign d_a_word[w]  = f_dmem[(w * SETS * LWORDS + a_idx) * 32 +: 32];
  end
  logic holds_a, dirty_held_a, wb_on, wb_a;
  assign holds_a      = |(pres_a & ~refil_a);
  assign dirty_held_a = |(pres_a & ~refil_a & dirty_a);
  assign wb_on        = f_aw_pend || aw_got || f_b_pend || st_wbrd || st_wbw;
  assign wb_a         = wb_on && f_b_line == a_line;

  // the victim's tag entry, dirty bit, A's word and port B's word in it
  logic [TE_W-1:0] t_vic;
  logic            dirty_vic;
  logic [31:0]     d_vic_a, d_vic_q, db_vic;
  assign t_vic     = f_tmem[(f_vic * SETS + q_set) * TE_W +: TE_W];
  assign dirty_vic = f_dirty[f_vic * SETS + q_set];
  assign d_vic_a   = f_dmem[(f_vic * SETS * LWORDS + a_idx) * 32 +: 32];
  assign d_vic_q   = f_dmem[(f_vic * SETS * LWORDS + q_idx) * 32 +: 32];
  assign db_vic    = f_db[f_vic * 32 +: 32];

  logic byp_a;
  assign byp_a = f_byp && f_byp_addr == a_word;

  // the registered victim's tag entry and dirty bit
  logic [TE_W-1:0] t_vq;
  logic            dirty_vq;
  assign t_vq     = f_tmem[(f_victim * SETS + q_set) * TE_W +: TE_W];
  assign dirty_vq = f_dirty[f_victim * SETS + q_set];

  always_comb if (!rst_i) begin
    // the access in MEM
    assert (h_acc == f_acc);
    if (h_acc) assert (h_we == f_we && h_addr == f_addr && eqm(h_wdata, f_wdata)
                       && h_wstrb == f_wstrb);
    if (!st_init && !st_idle) assert (f_acc);
    if (!st_init && !st_idle && !st_done) assert (pres_q == '0);   // a miss
    if (st_init) assert (!f_acc && !f_byp && eqm(ref_q, ddr_q));

    // the slave against the cache
    if (st_r) assert (r_busy && r_line == q_line && r_beat == f_beat);
    else assert (!r_busy);
    if (st_r || st_done) assert (!(f_b_pend && f_b_line == q_line));
    assert (!(f_aw_pend && aw_got) && !p_b);
    if (st_wbrd || st_wbw) assert (!f_b_pend && (f_aw_pend || aw_got)
                                   && w_cnt == {1'b0, f_beat}
                                   && f_b_line == {f_vic_tag, q_set});
    if (st_wbwait || st_ar) assert (f_beat == '0);
    if (f_b_pend) assert ((f_aw_pend || aw_got) && w_cnt == (BEAT_W + 1)'(LWORDS));
    if (!st_wbrd && !st_wbw && !f_b_pend) assert (!f_aw_pend && !aw_got && w_cnt == '0);
    if (aw_got) assert (aw_line == f_b_line);
    if (st_wbwait || st_wbrd || st_wbw) assert (t_vic == {1'b1, f_vic_tag} && dirty_vic);
    if (st_wbw) assert (eqm(db_vic, d_vic_q));
    // past the write-back: a dirty victim was the line it wrote
    if ((st_ar || st_r) && t_vic[TAG_W] && dirty_vic)
      assert (t_vic[TAG_W-1:0] == f_vic_tag && f_b_line == {f_vic_tag, q_set});

    // the bypass (port A's words a lookup uses: per way, below)
    if (f_byp) assert (st_idle);
    if (byp_a) assert (eqm(f_byp_data, ref_q));

    // the lookup's registered outcome, in the cycle after it: the tags and
    // dirty bits it read have not changed since (nothing writes them while
    // the access waits), so it still describes them
    if (f_chk) assert (st_idle && f_acc && !f_byp && f_hit == |pres_q);
    if (f_chk && f_hit) assert (pres_q[f_hway]);
    if (f_chk && f_hit && f_addr == a_word) assert (eqm(f_word, ref_q));
    if (f_chk && !f_hit) assert (f_vtag == t_vq[TAG_W-1:0] && f_vdirty == (t_vq[TAG_W] && dirty_vq));

    // A's value
    // A's line both held and being written back: only while this miss is
    // evicting it (its victim, before the refill overwrites it)
    if (!st_init && holds_a && wb_a) assert ((st_wbrd || st_wbw || st_ar) && q_set == a_set
                                             && f_vic_tag == a_tag && pres_a[f_vic]);
    if (!st_init && !dirty_held_a && !wb_a) assert (eqm(ddr_q, ref_q));
    // ... and A's dirty line as this miss's victim, its write-back's B in
    if (st_ar && q_set == a_set && f_vic_tag == a_tag && t_vic[TAG_W] && dirty_vic && !wb_a)
      assert (eqm(ddr_q, ref_q));
    if (wb_a && w_cnt > {1'b0, a_beat}) assert (eqm(w_a, ref_q));
    if (st_r && q_line == a_line && f_beat > a_beat) assert (eqm(d_vic_a, refp));
    if (((st_r && f_beat > a_beat) || st_done) && h_addr == a_word && !h_we)
      assert (eqm(f_fill, ref_q));
  end

  for (genvar w = 0; w < WAYS; w++) begin : g_inv_w
    always_comb if (!rst_i) begin
      if (!st_init && pres_a[w] && !refil_a[w])
        assert (eqm(d_a_word[w], st_done ? refp : ref_q));
      if (st_idle && f_acc && !f_chk)             // the lookup's cycle
        assert (f_ta[w * TE_W +: TE_W] == f_tmem[(w * SETS + q_set) * TE_W +: TE_W]);
      if (st_idle && f_acc && !f_chk && f_addr == a_word && !byp_a && pres_a[w])
        assert (eqm(f_da[w * 32 +: 32], d_a_word[w]));
    end
    for (genvar t = 0; t < SETS; t++) begin : g_inv_s
      always_comb if (!rst_i && st_init && SET_W'(t) < f_init)
        assert (!f_tmem[(w * SETS + t) * TE_W + TAG_W]);
    end
  end
  if (WAYS == 2) begin : g_inv_2w
    for (genvar t = 0; t < SETS; t++) begin : g_s
      logic [TE_W-1:0] e0, e1;
      assign e0 = f_tmem[t * TE_W +: TE_W];
      assign e1 = f_tmem[(SETS + t) * TE_W +: TE_W];
      always_comb if (!rst_i && !st_init) assert (!(e0[TAG_W] && e1[TAG_W] && e0 == e1));
    end
  end

  // ---- reachability ----
  logic byp_lk_q;                               // this access's lookup took A from the bypass
  always_ff @(posedge clk_i) byp_lk_q <= !rst_i && st_idle && f_acc && !f_chk && byp_a && f_addr == a_word;
  logic seen_wb_a;                              // A's line written back, B in
  always_ff @(posedge clk_i)
    if (rst_i) seen_wb_a <= 1'b0;
    else if (m_bvalid_i && m_bready_o && aw_line == a_line) seen_wb_a <= 1'b1;
  always_comb if (!rst_i) begin
    cover (done_a && !h_we && byp_lk_q);                            // load through the bypass
    cover (done_a && !h_we && seen_wb_a);                           // load after a write-back of A
    cover (f_state == 3'd5 && f_b_pend && f_b_line == f_addr[OFFS_W-1:LINE_W]); // AR waits for B
    cover (m_awvalid_o && m_wvalid_o && m_wready_i && m_wlast_o && !m_awready_i);
  end

endmodule
