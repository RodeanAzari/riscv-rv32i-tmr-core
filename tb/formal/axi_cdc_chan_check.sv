// One channel of the AXI clock crossing (tb/formal/axi_cdc_formal.sv): a
// VALID/READY channel entering on src_clk_i and leaving on dst_clk_i.
//
// Assumed of the source (AXI's rule for whoever drives VALID): once VALID is
// up at a source edge without READY, the next source edge sees it still up
// with the same payload. Asserted of the bridge's output, the same rule at
// destination edges, and:
//   C1  no phantom beat: VALID out only while a beat is in flight
//   C2  in flight never exceeds DEPTH
//   C3  the tracked beat (the solver's choice, so every beat) leaves with the
//       payload it entered with, when its turn comes: no loss, duplication,
//       reordering or field mix-up
module axi_cdc_chan_check #(
    parameter int unsigned W     = 8,
    parameter int unsigned DEPTH = 2,
    parameter int unsigned CW    = 4,     // counter bits, more than log2(DEPTH)
    parameter bit          CHECK = 1'b1   // assert this channel's properties
) (
    input logic         rst_i,
    input logic         src_clk_i,
    input logic         src_valid_i,
    input logic         src_ready_i,
    input logic [W-1:0] src_data_i,
    input logic         dst_clk_i,
    input logic         dst_valid_i,
    input logic         dst_ready_i,
    input logic [W-1:0] dst_data_i,
    input logic         pick_i
);
  logic src_do, dst_do;
  assign src_do = !rst_i && src_valid_i && src_ready_i;
  assign dst_do = !rst_i && dst_valid_i && dst_ready_i;

  // source held until taken (assumption); output held until taken (property)
  logic         p_src, p_dst;
  logic [W-1:0] p_src_d, p_dst_d;
  always_ff @(posedge src_clk_i) begin
    p_src   <= !rst_i && src_valid_i && !src_ready_i;
    p_src_d <= src_data_i;
  end
  always_ff @(posedge dst_clk_i) begin
    p_dst   <= !rst_i && dst_valid_i && !dst_ready_i;
    p_dst_d <= dst_data_i;
  end

  // beats in and out, and one tracked beat
  logic [CW-1:0] in_cnt = '0, out_cnt = '0, tag;
  logic          armed = 1'b0, done = 1'b0;
  logic [W-1:0]  val;
  always_ff @(posedge src_clk_i) if (src_do) begin
    in_cnt <= in_cnt + 1'b1;
    if (pick_i && !armed) begin
      armed <= 1'b1;
      tag   <= in_cnt;
      val   <= src_data_i;
    end
  end
  always_ff @(posedge dst_clk_i) if (dst_do) begin
    out_cnt <= out_cnt + 1'b1;
    if (armed && out_cnt == tag) done <= 1'b1;
  end

  always_comb if (!rst_i) begin
    if (p_src) assume (src_valid_i && src_data_i == p_src_d);
    if (CHECK) begin
      if (p_dst) assert (dst_valid_i && dst_data_i == p_dst_d);
      assert (in_cnt - out_cnt <= CW'(DEPTH));                   // C2
      if (dst_valid_i) assert (in_cnt != out_cnt);               // C1
      if (armed && !done && dst_valid_i && out_cnt == tag)
        assert (dst_data_i == val);                              // C3
    end
    cover (armed && done);
  end

endmodule
