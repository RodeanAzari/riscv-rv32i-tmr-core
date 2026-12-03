// UART receiver with a FIFO: uart_rx.sv's ports and behaviour, but DEPTH + 2
// bytes of buffer instead of one, so a sender may run ahead of the software
// by that much (the Doom build's keys, sent whenever they are pressed).
//
// Bytes go from uart_rx into a sync_fifo as they arrive, and from the FIFO
// into a holding register that is what data_o and valid_o show; ack_i
// empties it, and the next byte follows a few cycles later. When the FIFO
// is full, uart_rx keeps its byte unacknowledged, so the buffer is the
// holding register, the FIFO and uart_rx's own byte. A frame arriving with
// all of them full is dropped and sets overrun_o (uart_rx's overrun); a bad
// stop bit sets frame_err_o. Both flags stay set until ack_i, as uart_rx's
// do: uart_rx's own are latched here, because each byte the FIFO takes
// acknowledges uart_rx, which clears them.
module uart_rx_fifo #(
    parameter int unsigned CLK_HZ = 50_000_000,
    parameter int unsigned BAUD   = 115_200,
    parameter int unsigned DEPTH  = 16
) (
    input  logic       clk_i,
    input  logic       rst_i,

    input  logic       rx_i,

    output logic [7:0] data_o,
    output logic       valid_o,
    output logic       overrun_o,
    output logic       frame_err_o,
    input  logic       ack_i
);

  logic [7:0] rx_data, fifo_rdata;
  logic       rx_valid, rx_overrun, rx_frame_err, rx_ack;
  logic       fifo_full, fifo_empty, fifo_pop;
  logic       pend_q, hold_valid_q, overrun_q, frame_err_q, rx_overrun_q, rx_frame_err_q;
  logic [7:0] hold_q;

  // Acknowledge uart_rx for each byte the FIFO takes, and for an error
  // flag once it is latched (never while it holds a byte not yet taken).
  assign rx_ack = (rx_valid && !fifo_full) || (!rx_valid && (rx_overrun || rx_frame_err));

  uart_rx #(
      .CLK_HZ (CLK_HZ),
      .BAUD   (BAUD)
  ) u_rx (
      .clk_i       (clk_i),
      .rst_i       (rst_i),
      .rx_i        (rx_i),
      .data_o      (rx_data),
      .valid_o     (rx_valid),
      .overrun_o   (rx_overrun),
      .frame_err_o (rx_frame_err),
      .ack_i       (rx_ack)
  );

  sync_fifo #(
      .WIDTH (8),
      .DEPTH (DEPTH)
  ) u_fifo (
      .clk_i   (clk_i),
      .rst_i   (rst_i),
      .wdata_i (rx_data),
      .push_i  (rx_valid),
      .full_o  (fifo_full),
      .pop_i   (fifo_pop),
      .rdata_o (fifo_rdata),
      .empty_o (fifo_empty)
  );

  // One pop in flight at a time, only into an empty holding register.
  assign fifo_pop = !hold_valid_q && !pend_q && !fifo_empty;

  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      pend_q       <= 1'b0;
      hold_valid_q <= 1'b0;
      hold_q       <= '0;
      overrun_q    <= 1'b0;
      frame_err_q  <= 1'b0;
      rx_overrun_q   <= 1'b0;
      rx_frame_err_q <= 1'b0;
    end else begin
      pend_q <= fifo_pop;
      if (pend_q) begin
        hold_q       <= fifo_rdata;
        hold_valid_q <= 1'b1;
      end else if (ack_i) begin
        hold_valid_q <= 1'b0;
      end
      // Each of uart_rx's flags latched as it rises (it can stay up a few
      // cycles, until its byte is taken); ack_i clears what was latched
      // before it, and an error rising with it stays.
      rx_overrun_q   <= rx_overrun;
      rx_frame_err_q <= rx_frame_err;
      overrun_q   <= (overrun_q && !ack_i) || (rx_overrun && !rx_overrun_q);
      frame_err_q <= (frame_err_q && !ack_i) || (rx_frame_err && !rx_frame_err_q);
    end
  end

  assign data_o      = hold_q;
  assign valid_o     = hold_valid_q;
  assign overrun_o   = overrun_q;
  assign frame_err_o = frame_err_q;

endmodule
