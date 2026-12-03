/* The WAD from the board's SPI flash into DDR (sw/doom/doom_soc.h: where it
 * is in each), through the SoC's SPI master (sw/lib/soc.h FLASH), with the
 * flash's plain READ command (0x03): one command, then a byte per transfer
 * for as long as chip select stays low.
 *
 * The copy keeps the master busy: the next byte's transfer starts as soon
 * as the last one ends, and the byte just received is checked (CRC-32) and
 * stored while the next one shifts in, so the flash's clock sets the pace
 * (8 SCK cycles a byte; 25 MHz on the board).
 *
 * On the board the flash's clock leaves through STARTUPE2, which swallows
 * its first three cycles after configuration: a deselected byte goes first.
 */
#include <stdint.h>
#include <stdio.h>

#include "doom_soc.h"
#include "flash_wad.h"
#include "soc.h"

#define CMD_READ 0x03u

static uint32_t crc_table[256];

static void crc_init(void)
{
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t c = i;
        for (int k = 0; k < 8; k++)
            c = (c >> 1) ^ (0xEDB88320u & -(c & 1u));
        crc_table[i] = c;
    }
}

/* Wait for the master; return the byte its last transfer received. */
static uint32_t spi_wait(void)
{
    uint32_t v;
    while ((v = FLASH) & FLASH_BUSY)
        ;
    return v & 0xFFu;
}

static uint32_t spi(uint32_t v)
{
    spi_wait();
    FLASH = v;
    return spi_wait();
}

static uint32_t read_u32(void)
{
    uint32_t w = 0;
    for (int i = 0; i < 32; i += 8)
        w |= spi(FLASH_SEL) << i;
    return w;
}

int wad_from_flash(void)
{
    uint32_t t0 = CYCLE;
    crc_init();
    spi(0);                                       /* STARTUPE2's lost clocks */
    spi(FLASH_SEL | CMD_READ);
    spi(FLASH_SEL | (FLASH_WAD >> 16 & 0xFFu));
    spi(FLASH_SEL | (FLASH_WAD >> 8 & 0xFFu));
    spi(FLASH_SEL | (FLASH_WAD & 0xFFu));
    uint32_t len = read_u32(), want = read_u32();
    if (len == 0 || len > WAD_MAX) {
        spi(0);
        printf("wad: no WAD in flash at %#x (length %#x); make flash-wad writes it\n",
               (unsigned)FLASH_WAD, (unsigned)len);
        return -1;
    }

    volatile uint32_t *dst = (volatile uint32_t *)(WAD_BASE + 4);
    uint32_t crc = 0xFFFFFFFFu, word = 0;
    spi_wait();
    FLASH = FLASH_SEL;                            /* the first byte */
    for (uint32_t i = 0; i < len; i++) {
        uint32_t b = spi_wait();
        if (i + 1 < len)
            FLASH = FLASH_SEL;                    /* the next, while this one is used */
        crc = crc_table[(crc ^ b) & 0xFFu] ^ (crc >> 8);
        word |= b << (8 * (i & 3u));
        if ((i & 3u) == 3u) {
            *dst++ = word;
            word = 0;
        }
    }
    if (len & 3u)
        *dst = word;
    spi(0);                                       /* deselect */
    crc = ~crc;
    uint32_t ms = (CYCLE - t0) / 100000u;         /* at 100 MHz */
    if (crc != want) {
        printf("wad: CRC %08x, flash says %08x: the copy is bad\n", (unsigned)crc, (unsigned)want);
        return -1;
    }
    REG(WAD_BASE) = len;
    printf("wad: %u bytes from flash, CRC %08x, %u ms\n", (unsigned)len, (unsigned)crc, (unsigned)ms);
    return 0;
}
