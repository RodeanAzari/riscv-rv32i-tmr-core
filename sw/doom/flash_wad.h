/* The WAD from the board's SPI flash into DDR (sw/doom/flash_wad.c). */
#ifndef FLASH_WAD_H
#define FLASH_WAD_H

/* Copies it to WAD_BASE and checks its CRC; prints a line either way.
 * 0 when the WAD is in DDR, -1 when the flash holds none or a bad one. */
int wad_from_flash(void);

#endif
