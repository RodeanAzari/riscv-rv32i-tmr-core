// Doom on the whole SoC in simulation (Doom finale, buildplan section 7): the
// RTL as the board build makes it (soc.sv with DDR_EN, M_EXT, no accelerator,
// 384 KiB of RAM; rtl/top/arty_a7_ddr_top.sv), checked frame by frame against
// the ISA model's run (make doom-iss), which is the board's reference.
//
//   doom_sim <wad_flash.bin> <frames> [read latency]
//
// Built and run by make doom-sim. The RAM starts with the image (INIT_FILE,
// Verilator -G): a jump to 0x1000 at the reset vector, Doom's image at
// 0x1000, as the bootloader would leave it. Beside the SoC:
//   - the SPI flash on the SoC's flash pins (FLASH_EN), 16 MB, erased but
//     for the WAD's image (scripts/mkwad.py) at FLASH_WAD, which the
//     firmware copies into DDR (sw/doom/flash_wad.c). Mode 0 and READ
//     (0x03) only, as tb/cocotb/test_spi_flash.py's model, which checks the
//     master's timing; this one checks that CS# moves with SCK low.
//   - DDR: an AXI4 slave on its own clock at the board's ratio (MIG's ui_clk
//     81.25 MHz to the core's 100), 256 MB, zeros. Reads answer after a fixed latency in ui_clk cycles, then a beat per
//     cycle; a write lands at its B. Every AXI rule the model relies on is
//     checked, and a broken one stops the run. Its timing is a model's, not
//     MIG's: cycle counts here are not the board's.
//   - the UART's TX line, decoded; each line goes to stdout.
// Stops after <frames> "frame" lines, or when the core halts, or at a cycle
// limit. On stderr: core cycles to the end of each frame line and per frame.
// The exit status is 0 only when the frames were all seen.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <string>
#include <vector>

#include "Vsoc.h"
#include "verilated.h"

static const uint32_t DDR_BYTES   = 0x10000000u;
static const uint32_t FLASH_BYTES = 16u << 20;
static const uint32_t FLASH_WAD   = 0x00800000u;   // sw/doom/doom_soc.h
static const uint64_t CORE_PS     = 10000;         // 100 MHz
static const uint64_t DDR_PS      = 12308;         // 81.25 MHz
static const uint64_t DDR_PHASE   = 3141;          // no fixed phase to the core clock
static const int      CLKS_PER_BIT = UART_CLKS_PER_BIT;   // from the Makefile, with BAUD
static const uint64_t CYCLE_LIMIT = 4000000000ull;

static std::vector<uint8_t> ddr(DDR_BYTES);
static std::vector<uint8_t> flash(FLASH_BYTES, 0xFF);

static void fail(const char *what, uint64_t cyc)
{
    fprintf(stderr, "doom_sim: %s (core cycle %llu)\n", what, (unsigned long long)cyc);
    exit(2);
}

struct Burst { uint32_t addr; uint32_t len; };

int main(int argc, char **argv)
{
    if (argc < 3) {
        fprintf(stderr, "usage: doom_sim <wad_flash.bin> <frames> [read latency]\n");
        return 2;
    }
    const unsigned want = (unsigned)strtoul(argv[2], nullptr, 0);
    const unsigned rlat = argc > 3 ? (unsigned)strtoul(argv[3], nullptr, 0) : 20;

    FILE *f = fopen(argv[1], "rb");
    if (!f) { perror(argv[1]); return 2; }
    fseek(f, 0, SEEK_END);
    long wlen = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (wlen <= 0 || (uint64_t)wlen > FLASH_BYTES - FLASH_WAD) { fprintf(stderr, "bad WAD image\n"); return 2; }
    if (fread(&flash[FLASH_WAD], 1, (size_t)wlen, f) != (size_t)wlen) { perror("read WAD image"); return 2; }
    fclose(f);

    Verilated::commandArgs(argc, argv);
    Vsoc *top = new Vsoc;
    top->clk_i = 0; top->clk_ddr_i = 0; top->clk_array_i = 0;
    top->rst_i = 1; top->uart_rx_i = 1; top->aclk_locked_i = 1; top->flash_miso_i = 1;
    top->drp_do_i = 0; top->drp_drdy_i = 0;
    for (int i = 0; i < 4; i++) top->wx_w_i[i] = 0;
    top->ext_awready_i = 0; top->ext_wready_i = 0; top->ext_bvalid_i = 0; top->ext_bresp_i = 0;
    top->ext_arready_i = 0; top->ext_rvalid_i = 0; top->ext_rdata_i = 0; top->ext_rresp_i = 0;
    top->ddr_arready_i = 1; top->ddr_awready_i = 1; top->ddr_wready_i = 1;
    top->ddr_rvalid_i = 0; top->ddr_rdata_i = 0; top->ddr_rresp_i = 0; top->ddr_rlast_i = 0;
    top->ddr_bvalid_i = 0; top->ddr_bresp_i = 0;
    top->eval();

    // DDR slave state (ui_clk)
    std::deque<Burst> ar_q, aw_q;
    struct Beat { uint32_t data; uint8_t strb; bool last; };
    std::deque<Beat> w_q;
    unsigned r_wait = 0, r_beat = 0;
    bool r_on = false;
    unsigned b_pending = 0;                          // write bursts landed, B owed
    bool rvalid = false, rlast = false, bvalid = false;
    uint32_t rdata = 0;

    // SPI flash (core clock: its pins are the core's registers)
    int f_sck = 0, f_cs_n = 1, f_state = 0, f_nbits = 0, f_abytes = 0, f_outbit = 7;
    uint32_t f_shift = 0, f_addr = 0;

    // UART decoder (core clock)
    int u_state = 0, u_cnt = 0, u_bit = 0;
    uint8_t u_byte = 0;
    std::string line;
    unsigned frames = 0;
    uint64_t last_frame = 0;

    uint64_t t_core = CORE_PS / 2, t_ddr = DDR_PHASE + DDR_PS / 2;   // next edges
    uint64_t cyc = 0;
    int status = 1;

    while (true) {
        if (t_core <= t_ddr) {
            // ---- core clock edge ----
            top->clk_i = !top->clk_i;
            if (top->clk_i) {
                cyc++;
                if (cyc == 8) top->rst_i = 0;
                // UART TX, sampled before the edge's outputs settle
                int tx = top->uart_tx_o;
                switch (u_state) {
                case 0: if (!tx) { u_state = 1; u_cnt = CLKS_PER_BIT / 2; } break;
                case 1: if (--u_cnt == 0) { u_state = tx ? 0 : 2; u_cnt = CLKS_PER_BIT; u_bit = 0; u_byte = 0; } break;
                case 2:
                    if (--u_cnt == 0) {
                        u_cnt = CLKS_PER_BIT;
                        if (u_bit < 8) { u_byte |= (uint8_t)(tx << u_bit); u_bit++; }
                        else {
                            if (!tx) fail("UART stop bit low", cyc);
                            u_state = 0;
                            if (u_byte == '\n') {
                                printf("%s\n", line.c_str());
                                fflush(stdout);
                                if (line.compare(0, 6, "frame ") == 0) {
                                    fprintf(stderr, "frame %u: %llu cycles (%llu to here)\n", frames,
                                            (unsigned long long)(cyc - last_frame), (unsigned long long)cyc);
                                    last_frame = cyc;
                                    if (++frames == want) { status = 0; goto done; }
                                }
                                line.clear();
                            } else if (u_byte != '\r') {
                                line.push_back((char)u_byte);
                            }
                        }
                    }
                    break;
                }
                if (!top->rst_i && top->dbg_halt_o) {
                    fprintf(stderr, "doom_sim: the core halted, pc 0x%08x\n", top->dbg_mem_wb_pc_o);
                    goto done;
                }
                if (cyc >= CYCLE_LIMIT) { fprintf(stderr, "doom_sim: cycle limit\n"); goto done; }
            }
            top->eval();
            if (top->clk_i) {
                // the flash: MOSI in on SCK's rise, MISO out after its fall
                int sck = top->flash_sck_o, cs_n = top->flash_cs_n_o;
                if (cs_n != f_cs_n && (sck || f_sck)) fail("flash CS# moved with SCK high", cyc);
                if (cs_n) { f_state = 0; f_nbits = 0; }
                else if (sck && !f_sck) {
                    f_shift = (f_shift << 1 | top->flash_mosi_o) & 0xFF;
                    if (++f_nbits == 8) {
                        f_nbits = 0;
                        if (f_state == 0) { f_state = f_shift == 0x03 ? 1 : 3; f_abytes = 0; f_addr = 0; }
                        else if (f_state == 1) {
                            f_addr = f_addr << 8 | f_shift;
                            if (++f_abytes == 3) { f_state = 2; f_outbit = 7; f_addr &= FLASH_BYTES - 1; }
                        }
                    }
                } else if (!sck && f_sck && f_state == 2) {
                    top->flash_miso_i = flash[f_addr] >> f_outbit & 1;
                    if (f_outbit-- == 0) { f_outbit = 7; f_addr = (f_addr + 1) & (FLASH_BYTES - 1); }
                }
                f_sck = sck; f_cs_n = cs_n;
            }
            t_core += CORE_PS / 2;
        } else {
            // ---- DDR clock edge ----
            bool rise = !top->clk_ddr_i;
            if (rise) {
                // handshakes as they stand before the edge
                bool ar = top->ddr_arvalid_o && top->ddr_arready_i;
                bool aw = top->ddr_awvalid_o && top->ddr_awready_i;
                bool w  = top->ddr_wvalid_o && top->ddr_wready_i;
                bool r  = rvalid && top->ddr_rready_o;
                bool b  = bvalid && top->ddr_bready_o;
                if (ar) {
                    if (top->ddr_arsize_o != 2 || top->ddr_arburst_o != 1) fail("AR not INCR 32-bit", cyc);
                    ar_q.push_back({(uint32_t)top->ddr_araddr_o, (uint32_t)top->ddr_arlen_o + 1});
                }
                if (aw) {
                    if (top->ddr_awsize_o != 2 || top->ddr_awburst_o != 1) fail("AW not INCR 32-bit", cyc);
                    aw_q.push_back({(uint32_t)top->ddr_awaddr_o, (uint32_t)top->ddr_awlen_o + 1});
                }
                if (w) w_q.push_back({(uint32_t)top->ddr_wdata_o, (uint8_t)top->ddr_wstrb_o,
                                      (bool)top->ddr_wlast_o});
                // a write lands once its AW and all its beats are in
                if (!aw_q.empty() && w_q.size() >= aw_q.front().len) {
                    Burst bw = aw_q.front(); aw_q.pop_front();
                    for (uint32_t i = 0; i < bw.len; i++) {
                        uint32_t a = (bw.addr + 4 * i) & (DDR_BYTES - 1);
                        Beat bt = w_q.front(); w_q.pop_front();
                        if (bt.last != (i + 1 == bw.len)) fail("WLAST not on the burst's last beat", cyc);
                        for (int k = 0; k < 4; k++)
                            if (bt.strb >> k & 1) ddr[a + k] = (uint8_t)(bt.data >> 8 * k);
                    }
                    b_pending++;
                }
                if (b) { bvalid = false; }
                if (!bvalid && b_pending) { b_pending--; bvalid = true; }
                // reads: latency, then a beat per cycle
                if (r) {
                    r_beat++;
                    if (rlast) { ar_q.pop_front(); r_on = false; }
                    rvalid = false;
                }
                if (!r_on && !ar_q.empty()) { r_on = true; r_wait = rlat; r_beat = 0; }
                if (r_on && !rvalid) {
                    if (r_wait) r_wait--;
                    else {
                        const Burst &br = ar_q.front();
                        uint32_t a = (br.addr + 4 * r_beat) & (DDR_BYTES - 1);
                        memcpy(&rdata, &ddr[a], 4);
                        rvalid = true;
                        rlast = r_beat + 1 == br.len;
                    }
                }
            }
            top->clk_ddr_i = rise;
            top->eval();
            if (rise) {
                top->ddr_rvalid_i = rvalid; top->ddr_rdata_i = rdata; top->ddr_rlast_i = rlast;
                top->ddr_bvalid_i = bvalid;
                top->eval();
            }
            t_ddr += DDR_PS / 2;
        }
    }
done:
    fprintf(stderr, "doom_sim: %u frames in %llu core cycles\n", frames, (unsigned long long)cyc);
    top->final();
    delete top;
    return status;
}
