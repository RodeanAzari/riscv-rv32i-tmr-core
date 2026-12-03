// Single-clock FIFO, DEPTH entries of WIDTH bits, with a registered read: a
// pop on one edge puts the entry on rdata_o for the next cycle (and keeps
// it there until the next pop). That is block RAM's read, so a deep FIFO
// maps to block RAM (Vivado's simple dual-port template: one write port,
// one read port with an enable) and a shallow one to LUTs with an output
// register; nothing here resets the storage.
//
// push_i while full_o and pop_i while empty_o are ignored: the caller looks
// first, and the flags are the state before the edge: a push in the same
// cycle as a pop is taken unless the FIFO is full (then it is dropped and
// the pop leaves room), and a pop with a push into an empty FIFO is ignored.
// DEPTH is a power of two; the pointers carry one bit more than the address
// to tell full from empty.
module sync_fifo #(
    parameter int unsigned WIDTH = 8,
    parameter int unsigned DEPTH = 16
) (
    input  logic             clk_i,
    input  logic             rst_i,

    input  logic [WIDTH-1:0] wdata_i,
    input  logic             push_i,
    output logic             full_o,

    input  logic             pop_i,
    output logic [WIDTH-1:0] rdata_o,
    output logic             empty_o
);

  localparam int unsigned AW = $clog2(DEPTH);

  if (DEPTH < 2 || (1 << AW) != DEPTH) begin : gen_depth_check
    $error("sync_fifo: DEPTH must be a power of two, at least 2");
  end

  logic [WIDTH-1:0] mem [DEPTH];
  logic [AW:0]      wptr_q, rptr_q;
  logic [WIDTH-1:0] rdata_q;
  logic             do_push, do_pop;

  assign empty_o = wptr_q == rptr_q;
  assign full_o  = wptr_q[AW] != rptr_q[AW] && wptr_q[AW-1:0] == rptr_q[AW-1:0];
  assign do_push = push_i && !full_o;
  assign do_pop  = pop_i && !empty_o;

  always_ff @(posedge clk_i) begin
    if (do_push) mem[wptr_q[AW-1:0]] <= wdata_i;
    if (do_pop)  rdata_q <= mem[rptr_q[AW-1:0]];
  end

  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      wptr_q <= '0;
      rptr_q <= '0;
    end else begin
      if (do_push) wptr_q <= wptr_q + 1'b1;
      if (do_pop)  rptr_q <= rptr_q + 1'b1;
    end
  end

  assign rdata_o = rdata_q;

endmodule
