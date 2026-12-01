#!/usr/bin/env python3
"""Check a board transcript of the interactive tiny-LLM demo
(sw/llm/llm_demo.c) against the golden model (sw/model/llm_model.py).

Every story's header names how it was told ("[greedy]" or "[T 0.5, seed
1a2b3c4d]"), so each one is replayed with the model (generate /
generate_sampled) and its text compared, whitespace collapsed (the demo
wraps lines at spaces and prints the model's newlines as line breaks).
Also: each engine's position count adds up to the story's length (the
prompt's positions included), and a race's two stories are identical.
Prints one line per story; exits 1 on any mismatch.

  scripts/llm_demo_check.py <transcript> [weights dir, default sw/build/llm]
"""
from pathlib import Path
import re
import sys

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "sw" / "model"))
import llm_model as lm  # noqa: E402

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
STORY = re.compile(r"\[(greedy|T (\d+)\.(\d), seed ([0-9a-f]{8}))\]\r?\n(.*?)\r?\n"
                   r"((?:  (?:array|core) +\d+ positions, [\d.]+ tokens/s\r?\n)+)", re.S)


def main() -> int:
    text = ANSI.sub("", Path(sys.argv[1]).read_text(errors="replace"))
    w = lm.load(sys.argv[2] if len(sys.argv) > 2 else REPO / "sw" / "build" / "llm")
    model = lm.IntModel(w)
    bad, n, prev = 0, 0, None
    for m in STORY.finditer(text):
        n += 1
        head, story, tally = m.group(1), m.group(5), m.group(6)
        if head == "greedy":
            toks, _ = lm.generate(model, w, lm.MAX_SEQ)
        else:
            t10 = int(m.group(2)) * 10 + int(m.group(3))
            toks, _ = lm.generate_sampled(model, w, lm.MAX_SEQ, t10, int(m.group(4), 16))
        ended = toks[-1] == 1
        if ended:
            toks = toks[:-1]
        want = b"".join(lm.decode(w, a, b) for a, b in zip(toks, toks[1:])).decode()
        got = re.sub(r" \[context full: \d+ tokens\]$", "", story)
        full = got != story
        pos = sum(int(p) for p in re.findall(r"(\d+) positions", tally))
        ok = " ".join(got.split()) == " ".join(want.split())
        ok &= full == (not ended) and pos == len(toks) - 1 + ended
        print(f"{'ok  ' if ok else 'FAIL'} [{head}] {pos} positions, "
              f"{'context full' if full else 'ended'}: "
              + ", ".join(t.strip() for t in tally.strip().splitlines()))
        if not ok:
            print(f"     board: {' '.join(got.split())!r}\n     model: {' '.join(want.split())!r}")
            bad += 1
        if head == prev and head != "greedy" and got != last:
            print(f"FAIL race: the two [{head}] stories differ")
            bad += 1
        prev, last = head, got
    races = len(re.findall(r"the array: [\d.]+x faster", text))
    print(f"{n} stories, {races} race(s), {'all equal to the model' if not bad else f'{bad} FAILED'}")
    return 1 if bad or not n else 0


if __name__ == "__main__":
    sys.exit(main())
