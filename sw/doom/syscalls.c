/* newlib's system calls for Doom on the SoC: the console is the UART, the
 * heap is DDR, and the one file is the WAD in DDR (sw/doom/doom_soc.h).
 * Opening anything else, or opening the WAD to write, fails with ENOENT:
 * Doom then runs on its default settings and saves nothing. exit halts the
 * core (EBREAK, every trap halts) with the status in a0. The calls defined
 * nowhere here come from libnosys and fail with ENOSYS; mkdir, which
 * libnosys lacks, fails here.
 *
 * The heap is zeroed as it is handed out. Doom reads past the end of some
 * columns, across a zone block's header into the next block (frame 752 of
 * demo1, among others), and could read memory never written; DDR holds
 * garbage after power-up where the ISA model's holds zeros, so this makes
 * such reads see the same bytes on both.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#include "doom_soc.h"
#include "soc.h"

#define WAD_FD   3
#define WAD_NAME "doom1.wad"

extern char __heap_start[], __heap_end[];

static const uint8_t *const wad = (const uint8_t *)(WAD_BASE + 4);
static uint32_t wad_pos;
static int wad_open;

static uint32_t wad_len(void) { return REG(WAD_BASE); }

void *_sbrk(ptrdiff_t incr)
{
    static char *brk = __heap_start;
    if (incr > __heap_end - brk || incr < __heap_start - brk) {
        errno = ENOMEM;
        return (void *)-1;
    }
    char *old = brk;
    brk += incr;
    if (incr > 0)
        memset(old, 0, (size_t)incr);
    return old;
}

int _write(int fd, const void *buf, size_t n)
{
    if (fd != 1 && fd != 2) {
        errno = EBADF;
        return -1;
    }
    const char *p = buf;
    for (size_t i = 0; i < n; i++) {
        while (!(UART_ST & UART_TX_READY))
            ;
        UART_TX = (uint8_t)p[i];
    }
    return (int)n;
}

int _open(const char *path, int flags, int mode)
{
    (void)mode;
    const char *base = strrchr(path, '/');
    base = base ? base + 1 : path;
    if ((flags & O_ACCMODE) != O_RDONLY || strcmp(base, WAD_NAME) != 0 || wad_open) {
        errno = ENOENT;
        return -1;
    }
    wad_open = 1;
    wad_pos = 0;
    return WAD_FD;
}

int _close(int fd)
{
    if (fd == WAD_FD && wad_open) {
        wad_open = 0;
        return 0;
    }
    if (fd >= 0 && fd <= 2)
        return 0;
    errno = EBADF;
    return -1;
}

int _read(int fd, void *buf, size_t n)
{
    if (fd == 0)
        return 0;                       /* no console input through stdio */
    if (fd != WAD_FD || !wad_open) {
        errno = EBADF;
        return -1;
    }
    uint32_t left = wad_len() - wad_pos;
    if (n > left)
        n = left;
    memcpy(buf, wad + wad_pos, n);
    wad_pos += n;
    return (int)n;
}

off_t _lseek(int fd, off_t off, int whence)
{
    if (fd != WAD_FD || !wad_open) {
        errno = EBADF;
        return -1;
    }
    off_t base = whence == SEEK_SET ? 0 : whence == SEEK_CUR ? (off_t)wad_pos
               : whence == SEEK_END ? (off_t)wad_len() : -1;
    if (base < 0 || base + off < 0 || base + off > (off_t)wad_len()) {
        errno = EINVAL;
        return -1;
    }
    wad_pos = (uint32_t)(base + off);
    return (off_t)wad_pos;
}

int _fstat(int fd, struct stat *st)
{
    memset(st, 0, sizeof *st);
    if (fd == WAD_FD && wad_open) {
        st->st_mode = S_IFREG;
        st->st_size = (off_t)wad_len();
        return 0;
    }
    if (fd >= 0 && fd <= 2) {
        st->st_mode = S_IFCHR;
        return 0;
    }
    errno = EBADF;
    return -1;
}

int _isatty(int fd) { return fd >= 0 && fd <= 2; }

int mkdir(const char *path, mode_t mode)   /* Doom's config directory: none */
{
    (void)path;
    (void)mode;
    errno = EROFS;
    return -1;
}

void _exit(int status)
{
    register int a0 __asm__("a0") = status;
    for (;;)
        __asm__ volatile("ebreak" : : "r"(a0));
}
