// SPI master for the Arty's configuration flash (Doom finale, step 4): one
// byte at a time, single-bit, mode 0, software driving every command. Enough
// to read the WAD with the flash's plain READ (0x03), which every SPI NOR
// flash has and which reads the whole array from one address onward.
//
// Handshake: a byte on data_i[7:0] is taken on a cycle where valid_i is high
// and busy_o low; data_i[8] is chip select for that byte (1 = selected,
// cs_n_o low). The byte goes out MSB first on mosi_o over eight SCK cycles
// while eight bits come in on miso_i; busy_o is high until the last one is
// in, and rdata_o then holds them, MSB first received in bit 7. A byte
// offered while busy is dropped: software polls busy first.
//
// Chip select changes only when a byte is taken, half an SCK period before
// its first rising edge, and holds after its last one. So a command is: its
// bytes with data_i[8] set, then a byte with data_i[8] clear, which raises
// cs_n_o and ends the command (its clocks reach a deselected flash and do
// nothing). The flash's other pins, WP# and HOLD#, are the top's to tie high.
//
// Timing, SCK = clk_i / (2 * HALF): mosi_o and cs_n_o change with SCK's
// falling edge (or at the byte's start, SCK low); the flash samples MOSI on
// SCK's rising edge, then drives its next MISO bit after SCK's falling edge.
// miso_i is sampled at the end of SCK's high phase, the latest point before
// the falling edge that releases it: HALF clk_i cycles after the rising
// edge. On the Arty SCK leaves through STARTUPE2 (the configuration clock
// pin), a few ns late; sampling late in the period is what leaves room for
// that delay plus the flash's clock-to-output (constr/arty_a7_ddr.xdc).
module spi_flash #(
    parameter int unsigned HALF = 2       // clk_i cycles per SCK half period, >= 1
) (
    input  logic       clk_i,
    input  logic       rst_i,

    input  logic [8:0] data_i,            // [8] select, [7:0] the byte to send
    input  logic       valid_i,
    output logic       busy_o,
    output logic [7:0] rdata_o,           // the bytes received by the last transfer

    output logic       sck_o,
    output logic       cs_n_o,
    output logic       mosi_o,
    input  logic       miso_i
);

  if (HALF < 1) begin : gen_half_check
    $error("spi_flash: HALF must be at least 1");
  end

  localparam int unsigned CNT_W = HALF > 1 ? $clog2(HALF) : 1;
  // no size casts in RTL (Yosys, see uart_tx.sv): a part-select instead
  localparam int unsigned      HALF_M1  = HALF - 1;
  localparam logic [CNT_W-1:0] CNT_LAST = HALF_M1[CNT_W-1:0];

  logic             busy_q, sck_q, cs_n_q;
  logic [2:0]       bits_q;          // bits after the current one
  logic [CNT_W-1:0] cnt_q;           // clk_i cycles into the current half period
  logic [7:0]       out_q, in_q;

  always_ff @(posedge clk_i) begin
    if (rst_i) begin
      busy_q <= 1'b0;
      sck_q  <= 1'b0;
      cs_n_q <= 1'b1;
      bits_q <= '0;
      cnt_q  <= '0;
      out_q  <= '0;
      in_q   <= '0;
    end else if (!busy_q) begin
      if (valid_i) begin
        busy_q <= 1'b1;
        cs_n_q <= !data_i[8];
        out_q  <= data_i[7:0];
        bits_q <= 3'd7;
        cnt_q  <= '0;
      end
    end else if (cnt_q != CNT_LAST) begin
      cnt_q <= cnt_q + 1'b1;
    end else begin
      cnt_q <= '0;
      sck_q <= !sck_q;
      if (sck_q) begin                       // end of the high phase: falling edge
        in_q <= {in_q[6:0], miso_i};
        if (bits_q == '0) busy_q <= 1'b0;
        else begin
          bits_q <= bits_q - 1'b1;
          out_q  <= {out_q[6:0], 1'b0};
        end
      end
    end
  end

  assign busy_o  = busy_q;
  assign rdata_o = in_q;
  assign sck_o   = sck_q;
  assign cs_n_o  = cs_n_q;
  assign mosi_o  = out_q[7];

endmodule
