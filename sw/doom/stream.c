/* The frame code of sw/doom/stream.h; host and firmware alike (no I/O here,
 * so tb/stream/stream_check.c tests it natively against the viewer's decoder). */
#include "stream.h"

#include "doomkeys.h"

/* restrict: the code's byte stores do not touch the frames, so the
 * compiler keeps pairs in registers instead of reloading them after each. */
size_t stream_encode(const uint8_t *cur, uint8_t *ref, int whole, uint8_t *out)
{
    const uint16_t *restrict c = (const uint16_t *)(const void *)cur;
    uint16_t *restrict r = (uint16_t *)(void *)ref;
    uint8_t *restrict o = out;
    unsigned i = 0;
    while (i < STREAM_PAIRS) {
        unsigned v = c[i], k = 0;
        if (!whole && v == r[i]) {
            do
                k++;
            while (i + k < STREAM_PAIRS && k < 128 && c[i + k] == r[i + k]);
            *o++ = (uint8_t)(k - 1);
        } else if ((v & 0xFFu) == (v >> 8)) {
            uint8_t *h = o++;
            do {
                *o++ = (uint8_t)v;
                r[i + k] = (uint16_t)v;
                k++;
                if (i + k == STREAM_PAIRS || k == 64)
                    break;
                v = c[i + k];
            } while ((v & 0xFFu) == (v >> 8) && (whole || v != r[i + k]));
            *h = (uint8_t)(0x80u | (k - 1));
        } else {
            uint8_t *h = o++;
            do {
                *o++ = (uint8_t)v;                    /* left: the lower address */
                *o++ = (uint8_t)(v >> 8);
                r[i + k] = (uint16_t)v;
                k++;
                if (i + k == STREAM_PAIRS || k == 64)
                    break;
                v = c[i + k];
            } while ((v & 0xFFu) != (v >> 8) && (whole || v != r[i + k]));
            *h = (uint8_t)(0xC0u | (k - 1));
        }
        i += k;
    }
    return (size_t)(o - out);
}

void stream_packet(uint8_t type, const uint8_t *payload, size_t len, void (*put)(uint8_t))
{
    uint32_t sum = 0;
    put(0xFFu);
    put(type);
    put((uint8_t)len);
    put((uint8_t)(len >> 8));
    put((uint8_t)(len >> 16));
    for (size_t i = 0; i < len; i++) {
        put(payload[i]);
        sum += payload[i];
    }
    put((uint8_t)sum);
    put((uint8_t)(sum >> 8));
}

unsigned char stream_doom_key(unsigned code)
{
    static const unsigned char special[] = {
        [STREAM_KEY_UP] = KEY_UPARROW,     [STREAM_KEY_DOWN] = KEY_DOWNARROW,
        [STREAM_KEY_LEFT] = KEY_LEFTARROW, [STREAM_KEY_RIGHT] = KEY_RIGHTARROW,
        [STREAM_KEY_FIRE] = KEY_FIRE,      [STREAM_KEY_USE] = KEY_USE,
        [STREAM_KEY_RUN] = KEY_RSHIFT,     [STREAM_KEY_STRAFE] = KEY_LALT,
        [STREAM_KEY_STRAFE_L] = KEY_STRAFE_L, [STREAM_KEY_STRAFE_R] = KEY_STRAFE_R,
        [STREAM_KEY_F1] = KEY_F1,      [STREAM_KEY_F1 + 1] = KEY_F2,  [STREAM_KEY_F1 + 2] = KEY_F3,
        [STREAM_KEY_F1 + 3] = KEY_F4,  [STREAM_KEY_F1 + 4] = KEY_F5,  [STREAM_KEY_F1 + 5] = KEY_F6,
        [STREAM_KEY_F1 + 6] = KEY_F7,  [STREAM_KEY_F1 + 7] = KEY_F8,  [STREAM_KEY_F1 + 8] = KEY_F9,
        [STREAM_KEY_F1 + 9] = KEY_F10, [STREAM_KEY_F1 + 10] = KEY_F11, [STREAM_KEY_F1 + 11] = KEY_F12,
    };
    code &= 0x7Fu;
    if (code < sizeof special && special[code])
        return special[code];
    if (code == 9 || code == 13 || code == 27 || code >= 0x20)   /* tab, enter, escape, ASCII */
        return (unsigned char)code;
    return 0;
}
