/* The SoC's memory map (rtl/top/soc.sv), for the bootloader and programs.
 *
 *   0x0000_0000  RAM, 32 KiB: the bootloader below BOOT_END, programs above
 *   0x1000_0000  I/O registers
 *   0x2000_0000  AXI region: the DMA engine, the GEMM accelerator
 *   0x8000_0000  DDR, 256 MB, behind the data cache (soc DDR_EN builds only)
 */
#ifndef SOC_H
#define SOC_H

#include <stdint.h>

#define REG(a) (*(volatile uint32_t *)(a))

#define LED      REG(0x10000000u)    /* W: bits [3:0] drive LD4-LD7 */
#define UART_TX  REG(0x10000004u)    /* W: a byte to send */
#define UART_ST  REG(0x10000008u)    /* R: the status bits below */
#define UART_RX  REG(0x1000000Cu)    /* R: the waiting byte; W: acknowledge */
#define CYCLE    REG(0x10000010u)    /* R: core cycles since reset, mod 2^32 */
#define TMR      REG(0x10000014u)    /* R: TMR mismatches since reset (0 without TMR)
                                        W: bits to flip in copy B's pc, once */
#define BUSERR   REG(0x10000018u)    /* R: bit 0 = an AXI access failed (sticky)
                                        W: clears it */
#define FLASH    REG(0x10000020u)    /* the SPI flash master (soc FLASH_EN builds only)
                                        W: bits [7:0] a byte to send, FLASH_SEL
                                           = chip select for it (word stores)
                                        R: bits [7:0] the last bytes received,
                                           FLASH_BUSY while sending */

/* The AXI4-Lite region: loads and stores here wait for the bus. */
#define DMA_BASE 0x20000000u         /* the DMA engine's registers (sw/lib/dma.h) */
#define GEMM_BASE 0x20001000u        /* the GEMM accelerator's registers (sw/lib/gemm.h) */
#define SOC_EXT_BASE 0x20002000u     /* the external window, 4 KiB (soc EXT_EN; DECERR without) */
#define GEMM_BUF  0x20100000u        /* its buffers: A, W, C */
#define DDR_BASE  0x80000000u        /* DDR (soc DDR_EN; sw/doom/doom_soc.h the same) */

#define UART_TX_READY 1u
#define UART_RX_VALID 2u
#define UART_RX_OVERRUN 4u
#define UART_RX_FRAME_ERR 8u
#define FLASH_SEL  0x100u
#define FLASH_BUSY 0x100u

/* RAM layout, shared with sw/boot/link.ld and sw/app/link.ld. The last words
 * below BOOT_END hold the last good image's length and CRC, so RESET can
 * rerun it; nothing else touches them. */
#ifndef RAM_END                      /* the LLM build passes 0x60000u */
#define RAM_END     0x8000u
#endif
#define BOOT_END    0x1000u
#define APP_BASE    BOOT_END
#define APP_MAX     (RAM_END - APP_BASE)
#define SAVED_MAGIC REG(0x0FF4u)
#define SAVED_LEN   REG(0x0FF8u)
#define SAVED_CRC   REG(0x0FFCu)

#endif /* SOC_H */
