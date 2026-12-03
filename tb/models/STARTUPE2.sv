// Lint stand-in for the Xilinx STARTUPE2 primitive (configuration logic
// access; rtl/top/arty_a7_ddr_top.sv drives the flash's clock pin through
// USRCCLKO), so `make lint` can check the board top. Never read by Vivado.
/* verilator lint_off UNUSEDSIGNAL */
/* verilator lint_off UNUSEDPARAM */
module STARTUPE2 #(
    parameter string PROG_USR      = "FALSE",
    parameter real   SIM_CCLK_FREQ = 0.0
) (
    output logic CFGCLK,
    output logic CFGMCLK,
    output logic EOS,
    output logic PREQ,
    input  logic CLK,
    input  logic GSR,
    input  logic GTS,
    input  logic KEYCLEARB,
    input  logic PACK,
    input  logic USRCCLKO,
    input  logic USRCCLKTS,
    input  logic USRDONEO,
    input  logic USRDONETS
);
  assign CFGCLK  = 1'b0;
  assign CFGMCLK = 1'b0;
  assign EOS     = 1'b1;
  assign PREQ    = 1'b0;
endmodule
/* verilator lint_on UNUSEDPARAM */
/* verilator lint_on UNUSEDSIGNAL */
