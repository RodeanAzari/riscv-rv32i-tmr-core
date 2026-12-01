/* Doom on the SoC (sw/doom/doom_soc.h): code and read-only data in block RAM
 * from 0x1000 (above the bootloader), everything written in DDR.
 *
 * The image is code, read-only data and a pristine copy of .data, in that
 * order, as for sw/app/link.ld: crt0 copies .data to DDR and zeroes .bss.
 * The heap runs from the end of .bss up to STACK_BYTES below the stack's top,
 * which is the WAD's base: the stack grows down from there.
 *
 * BRAM's length here is the ISA model's memory (1 MiB less the bootloader's
 * 4 KiB), not the board's: how much block RAM the board gives the image is
 * decided with the DDR controller (buildplan section 7) from the size this
 * build measures.
 */
OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY
{
  BRAM (rx) : ORIGIN = 0x00001000, LENGTH = 0x000FF000
  DDR  (rw) : ORIGIN = 0x80000000, LENGTH = 0x0F000000   /* below WAD_BASE */
}

STACK_BYTES = 0x100000;

SECTIONS
{
  .text : {
    KEEP(*(.text.start))
    *(.text .text.*)
  } > BRAM

  .rodata : {
    *(.rodata .rodata.* .srodata .srodata.*)
    KEEP(*(.init_array .init_array.* .fini_array .fini_array.*))
    *(.eh_frame .eh_frame.*)
  } > BRAM

  .data : {
    . = ALIGN(4);
    __data_start = .;
    *(.data .data.* .sdata .sdata.*)
    . = ALIGN(4);
    __data_end = .;
  } > DDR AT > BRAM
  __data_load = LOADADDR(.data);
  __image_end = __data_load + SIZEOF(.data);

  .bss (NOLOAD) : {
    . = ALIGN(4);             /* crt0 zeroes it a word at a time */
    __bss_start = .;
    *(.bss .bss.* .sbss .sbss.* COMMON)
    . = ALIGN(4);
    __bss_end = .;
  } > DDR

  __heap_start = ALIGN(__bss_end, 16);
  __stack_top  = ORIGIN(DDR) + LENGTH(DDR);
  __heap_end   = __stack_top - STACK_BYTES;
}
