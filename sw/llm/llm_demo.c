/* The tiny LLM as an interactive demo on the board (Phase H): stories260K
 * (sw/llm/llm.h) tells a story from "Once upon a time", streamed token by
 * token as the core computes it.
 *
 *   g      greedy story (the measured one, llm_app.c's tokens)
 *   s      new random story: llm_sample at temperature T, seeded from the
 *          cycle counter; the seed is printed, so any story can be replayed
 *          with the golden model (generate_sampled in sw/model/llm_model.py)
 *   r      race: one random story on the core, then the same one on the array
 *   a      the matrix products on the array or on the core; switches between
 *          two tokens, mid-story included. The text is coloured by which one
 *          computed it (green array, yellow core): the tokens are the same
 *          either way, only the time changes
 *   + -    temperature, 0.1 to 2.0
 *
 * After each story: positions and tokens/s per engine, from the CYCLE
 * register around llm_forward (UART printing excluded), at CLK_HZ.
 *
 * Needs the LLM build: 384 KiB of RAM (make impl M=1 LLM=1). LLM_DEMO_POS
 * positions per story (all LLM_SEQ - 1 by default; the simulation image
 * runs fewer).
 */
#include "gemm.h"
#include "io.h"
#include "llm.h"

#ifndef LLM_DEMO_POS
#define LLM_DEMO_POS (LLM_SEQ - 1)
#endif
#ifndef CLK_HZ
#define CLK_HZ 100000000u
#endif
#define WRAP     64u                 /* a line breaks at the first space past this */
#define RING_SIZE 8

#define GREEN  "\x1b[32m"
#define YELLOW "\x1b[33m"
#define BOLD   "\x1b[1m"
#define PLAIN  "\x1b[0m"

static volatile struct dma_desc ring[RING_SIZE] __attribute__((aligned(DMAENG_RING_ALIGN)));
static struct dma dma;
static int32_t logits[LLM_VOCAB];
static int on_array = 1, failed;
static uint32_t t10 = LLM_DEMO_T10;

static void matmul_array(const int8_t *qa, const int8_t *w, int32_t *acc,
                         uint32_t k, uint32_t n)
{
    int rc = gemm_run(&dma, qa, w, acc, 1, k, n);
    if (rc != 0 && !failed) {
        printf_(PLAIN "\r\nllm: FAIL gemm_run %d (k %u, n %u)\r\n", rc, k, n);
        failed = 1;
    }
}

/* n * 100 * CLK_HZ / cycles, printed with two decimals */
static void print_rate(uint32_t n, uint32_t cycles)
{
    uint32_t r = (uint32_t)((uint64_t)n * 100u * CLK_HZ / cycles);
    printf_("%u.%02u", r / 100, r % 100);
}

/* Positions and cycles per engine, [0] core, [1] array. */
struct tally { uint32_t pos[2], cycles[2]; };

/* One story. seed 0: greedy. Returns the total cycles. */
static uint32_t story(uint32_t seed, struct tally *t)
{
    uint32_t tok = llm_prompt(0), prev, len, col = 0, state = seed;
    uint32_t inv_t = llm_temp_inv(t10);
    int full = 1;

    t->pos[0] = t->pos[1] = t->cycles[0] = t->cycles[1] = 0;
    if (seed)
        printf_(PLAIN "[T %u.%u, seed %08x]\r\n", t10 / 10, t10 % 10, seed);
    else
        printf_(PLAIN "[greedy]\r\n");
    llm_reset();
    for (uint32_t pos = 0; pos < LLM_DEMO_POS; pos++) {
        int c = try_getc();
        if (c == 'a')
            on_array = !on_array;
        llm_matmul = on_array ? matmul_array : llm_matmul_sw;
        uint32_t t0 = CYCLE;
        llm_forward(tok, pos, logits);
        uint32_t dt = CYCLE - t0;
        t->pos[on_array]++;
        t->cycles[on_array] += dt;
        prev = tok;
        if (pos + 1 < LLM_PROMPT_LEN)
            tok = llm_prompt(pos + 1);
        else
            tok = seed ? llm_sample(logits, inv_t, &state) : llm_argmax(logits);
        if (tok == 1) {              /* BOS: the story is over */
            full = 0;
            break;
        }
        const char *p = llm_piece(prev, tok, &len);
        if (col >= WRAP && p[0] == ' ') {       /* pieces split words: wrap at spaces */
            printf_("\r\n");
            col = 0;
            p++;
            len--;
        }
        printf_(on_array ? GREEN : YELLOW);
        for (uint32_t i = 0; i < len; i++) {
            if (p[i] == '\n') {
                printf_("\r\n");
                col = 0;
            } else {
                putc_(p[i]);
                col++;
            }
        }
    }
    printf_(full ? PLAIN " [context full: %u tokens]\r\n" : PLAIN "\r\n", LLM_DEMO_POS + 1);
    for (int e = 1; e >= 0; e--) {
        if (!t->pos[e])
            continue;
        printf_("  %s%s" PLAIN " %u positions, ", e ? GREEN : YELLOW,
                e ? "array" : "core ", t->pos[e]);
        print_rate(t->pos[e], t->cycles[e]);
        printf_(" tokens/s\r\n");
    }
    return t->cycles[0] + t->cycles[1];
}

static uint32_t new_seed(void)
{
    uint32_t s = CYCLE * 2654435761u;
    return s ? s : 1;
}

static void menu(void)
{
    printf_(PLAIN "\r\n" BOLD "Tiny LLM on a RISC-V SoC" PLAIN
            ": stories260K, %u layers, dim %u, INT8, integer only\r\n"
            "  g greedy story   s new random story   r race core vs array\r\n"
            "  a matmuls on: %s" PLAIN " (any time, even mid-story)   + - temperature %u.%u\r\n",
            LLM_N_LAYERS, LLM_DIM, on_array ? GREEN "array" : YELLOW "core", t10 / 10, t10 % 10);
}

int main(void)
{
    struct tally t, u;

    BUSERR = 0;
    if (dma_init(&dma, ring, RING_SIZE) != 0) {
        printf_("llm: FAIL no DMA engine\r\n");
        return 1;
    }
    menu();
    for (;;) {
        int c = getc_();
        if (c == 'g') {
            story(0, &t);
        } else if (c == 's') {
            story(new_seed(), &t);
        } else if (c == 'r') {
            uint32_t s = new_seed(), keep = on_array;
            on_array = 0;
            uint32_t core = story(s, &t);
            on_array = 1;
            uint32_t arr = story(s, &u);
            on_array = keep;
            if (t.pos[1] == 0 && u.pos[0] == 0) {     /* nobody pressed a */
                uint32_t x = (uint32_t)((uint64_t)core * 100u / arr);
                printf_(BOLD "  the array: %u.%02ux faster" PLAIN "\r\n", x / 100, x % 100);
            }
        } else if (c == 'a') {
            on_array = !on_array;
        } else if (c == '+' && t10 < 20) {
            t10++;
        } else if (c == '-' && t10 > 1) {
            t10--;
        } else {
            menu();
            continue;
        }
        if (BUSERR & 1u) {
            printf_("llm: FAIL bus error\r\n");
            failed = 1;
        }
        if (c == 'a' || c == '+' || c == '-')
            menu();
    }
}
