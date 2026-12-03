/* Doom's frames to the PC and its keys back, over the UART (Doom finale,
 * buildplan section 7): the board's side; scripts/doom_viewer.py is the PC's.
 *
 * Board to PC: text (the console, bytes below 0x80) and packets:
 *
 *   0xFF  type  length (3 bytes, little-endian)  payload  sum (2 bytes, LE)
 *
 * sum is the payload's bytes added mod 2^16. Types:
 *   'P'  the palette: 256 x (r, g, b)
 *   'K'  a whole frame, coded as below with no reference
 *   'F'  a frame coded against the last frame sent
 * A frame is 320 x 200 palette indices, row by row, taken as 32,000 pairs
 * of neighbouring pixels. The code is a run of operations, each a byte:
 *   0x00-0x7F  n = byte + 1:          n pairs as in the last frame ('F' only)
 *   0x80-0xBF  n = (byte & 0x3F) + 1: n pairs of two equal pixels, a byte each
 *   0xC0-0xFF  n = (byte & 0x3F) + 1: n pairs, two bytes each (left, right)
 * Equal pairs are what Doom's low detail draws (every column twice), so a
 * frame that changes everywhere costs about half its 64,000 bytes.
 *
 * PC to board, a byte per event: 0x00 asks for a 'K' frame next (the
 * viewer's start, or a packet whose sum was wrong); otherwise bit 7 is set
 * for a key press, clear for a release, and bits 6:0 are the key: one of
 * the STREAM_KEY_* codes below, or else Doom's own key code (doomkeys.h:
 * ASCII, below 0x80).
 */
#ifndef STREAM_H
#define STREAM_H

#include <stddef.h>
#include <stdint.h>

#define STREAM_W      320
#define STREAM_H_PX   200
#define STREAM_PIXELS (STREAM_W * STREAM_H_PX)
#define STREAM_PAIRS  (STREAM_PIXELS / 2)
/* a bound on the code: no pair costs over three bytes (a plain pair with an
 * operation of its own); the worst reachable, equal and plain pairs
 * alternating, costs 2.5 */
#define STREAM_MAX_CODE (3 * STREAM_PAIRS)

/* keys Doom codes at 0x80 and above, sent as these */
#define STREAM_KEY_UP     1
#define STREAM_KEY_DOWN   2
#define STREAM_KEY_LEFT   3
#define STREAM_KEY_RIGHT  4
#define STREAM_KEY_FIRE   5
#define STREAM_KEY_USE    6
#define STREAM_KEY_RUN    7     /* shift */
#define STREAM_KEY_STRAFE 8     /* alt */
#define STREAM_KEY_STRAFE_L 10
#define STREAM_KEY_STRAFE_R 11
#define STREAM_KEY_F1     14    /* F1-F12 are 14-25 */

/* Code cur into out, at most STREAM_MAX_CODE bytes, and return the length:
 * against ref, the last frame sent ('F'), or with whole set, on its own
 * ('K'). Leaves ref equal to cur, writing only the pairs that changed (no
 * frame-sized copy: newlib-nano's memcpy goes a byte at a time). Both
 * frames 4-byte aligned, and apart from out. */
size_t stream_encode(const uint8_t *cur, uint8_t *ref, int whole, uint8_t *out);

/* Send one packet through put (a byte at a time): header, payload, sum. */
void stream_packet(uint8_t type, const uint8_t *payload, size_t len, void (*put)(uint8_t));

/* Doom's key code for a key byte's bits 6:0; 0 for none. */
unsigned char stream_doom_key(unsigned code);

#endif
