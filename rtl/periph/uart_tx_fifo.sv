// UART transmitter with a FIFO: uart_tx.sv's ports, but ready_o means room
// in a DEPTH-byte FIFO rather than an idle line, so software can hand over
// a burst (a Doom frame) at a few cycles a byte and get on with its work
// while the line sends it. Bytes leave in order, back to back, each frame
// exactly as uart_tx sends it.
//
// A byte offered while the FIFO is full is dropped, as uart_tx drops one
// offered while busy: software polls ready_o first.
module uart_tx_fifo #(
    parameter int unsigned CLK_HZ = 50_000_000,
    parameter int unsigned BAUD   = 115_200,
    parameter int unsigned DEPTH  = 32768
) (
    input  logic       clk_i,
    input  logic       rst_i,

    input  logic [7:0] data_i,
    input  logic       valid_i,
    output logic       ready_o,

    output logic       tx_o
);

  logic [7:0] fifo_rdata;
  logic       fifo_full, fifo_empty, fifo_pop, tx_ready, pend_q;

  sync_fifo #(
      .WIDTH (8),
      .DEPTH (DEPTH)
  ) u_fifo (
      .clk_i   (clk_i),
      .rst_i   (rst_i),
      .wdata_i (data_i),
      .push_i  (valid_i),
      .full_o  (fifo_full),
      .pop_i   (fifo_pop),
      .rdata_o (fifo_rdata),
      .empty_o (fifo_empty)
  );

  // A pop while the line is idle; the byte reaches uart_tx the next cycle,
  // when the line is still idle (nothing else feeds it).
  assign fifo_pop = tx_ready && !pend_q && !fifo_empty;

  always_ff @(posedge clk_i) begin
    if (rst_i) pend_q <= 1'b0;
    else       pend_q <= fifo_pop;
  end

  uart_tx #(
      .CLK_HZ (CLK_HZ),
      .BAUD   (BAUD)
  ) u_tx (
      .clk_i   (clk_i),
      .rst_i   (rst_i),
      .data_i  (fifo_rdata),
      .valid_i (pend_q),
      .ready_o (tx_ready),
      .tx_o    (tx_o)
  );

  assign ready_o = !fifo_full;

endmodule
