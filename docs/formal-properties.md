# Formal properties

Every property proven in this repo: what it claims, how it is proven, how
deep, and how it is known not to pass vacuously (CLAUDE.md §5.5, §8 Phase B).
Updated in the same commit as the property. Numbers come from the SymbiYosys
logs in `tb/formal/build/<job>_<task>/logfile.txt`, produced by `make formal`.

Tools: OSS CAD Suite **2026-10-07** — Yosys 0.69+208, SymbiYosys 0.69, Yices
2.7.0 — the same bundle locally and in CI.

## How to read this

- **prove** is k-induction, two checks that must both pass. The **base case**
  is a bounded model check: from the initial state, no assertion fails in the
  first *k* cycles. The **inductive step** starts from *any* state, reachable
  or not, and shows *k* passing cycles imply a passing next one. Together
  they cover every reachable state, forever — a proof, not a long clean run.
  An induction failure on a true property means the step started from an
  unreachable state; the fix is a stronger invariant, never a deeper *k*
  alone.
- **cover** asks the solver for a trace reaching each `cover()`. Every
  scenario that could break a property is a cover; an unreached one fails the
  run, so a property cannot pass because its condition never arises.
- **Shown to fail**: a fault planted in the RTL, and the property catching it.
  A property that has never failed has not been shown to check anything.

## Properties

| # | Property | Module | Job | Method, depth | Result | Covers reached |
|---|---|---|---|---|---|---|
| 1 | x0 invariance: a read of x0 returns 0, on both ports, every cycle | `riscv_regfile` | `tb/formal/regfile_x0.sby` | k-induction, k = 4 | **proven** | 4 / 4 |
| 2 | riscv-formal ISA compliance, all 37 checkable RV32I instructions (`insn_*`) | `riscv_core` | `tb/formal/rvfi/checks.cfg` | BMC, check cycle 15 | **pass, 37/37** | 4 / 4 each |
| 3 | riscv-formal `reg`: every register read returns the last value written | `riscv_core` | same | BMC, cycles 15–25 | **pass** | — (shown to fail) |
| 4 | riscv-formal `pc_fwd` / `pc_bwd`: consecutive retirements chain their pcs | `riscv_core` | same | BMC, cycles 10–25 | **pass** | — (both shown to fail) |
| 5 | riscv-formal `unique`: no `rvfi_order` index used twice | `riscv_core` | same | BMC, cycles 1–25 | **pass** | — (shown to fail) |
| 6 | riscv-formal `causal` / `causal_mem`: no instruction reads a register or memory byte its producer has not yet written | `riscv_core` | same | BMC, cycles 10–25 | **pass** | — (shown to fail) |
| 6a | riscv-formal `liveness`: after a non-halting retirement at cycle 10, the next instruction retires by cycle 30 | `riscv_core` | same | BMC, trigger 10, check 30 | **pass** | — (shown to fail) |
| 6b | riscv-formal `hang`: some instruction retires within 10 cycles of reset | `riscv_core` | same | BMC, depth 10 | **pass** | — (shown to fail) |
| 6c | riscv-formal `ill`: the all-zero word traps, writing no register and no memory | `riscv_core` | same | BMC, check cycle 15 | **pass** | 1 / 1 |
| 7 | S1–S4 stall correctness (§5.5): stall and redirect never coincide; a stall holds pc and IF/ID, bubbles ID/EX, and lasts exactly one cycle | `riscv_core` | `tb/formal/core.sby` | k-induction, holds from k = 2, run at 10 | **proven** | 4 / 4 |
| 8 | F1/F2 forwarding correctness (§5.5): EX's operands equal the architectural register values; L1: no instruction in EX ever needs an in-flight load result | `riscv_core` | same | k-induction, holds from k = 2, run at 10; needs invariant R1 | **proven** | 6 / 6 |
| 9 | X1 reset commits nothing (§5.5 "no X into committed state", the reset case): no register write and no store while `rst_i` is high | `riscv_core` | same | k-induction (with the above) | **proven** | 2 / 2 |
| 10 | B1/B2 branch flush correctness (§5.5): a bubble in any stage can do nothing; valid instructions retire in control-flow order, each at its predecessor's `pc_wdata` | `riscv_core` | same | k-induction, holds from k = 7, run at 10; no helper invariant | **proven** | 4 / 4 |
| 11 | SH1 no structural hazard on the register file ports (§5.5): a read of the register WB is writing returns WB's data, on each port | `riscv_core` | `tb/formal/core.sby` | k-induction; alone holds at k = 1 (combinational), run at 10 with the rest | **proven** | 2 / 2 |
| 12 | XP/XT no X into committed state, general case (§5.5): nothing left over from power-up is ever X in a register write, store, retirement or halt after reset | `riscv_core`, X-encoded by Yosys `xprop` | `tb/formal/xprop.sby` | XP: k-induction, holds from k = 7, run at 10, needs invariant XR. XT: BMC, depth 10 | **XP proven; XT pass (bounded)** | 5 / 5 |
| 13 | TMR voter (§5.7): any two agreeing inputs produce that output (V1); mismatch is exactly "not all equal" (V2); with two agreeing, the disagree flags name exactly the odd one out (V3); every output bit comes from some input (V4) | `tmr_voter` (W = 32) | `tb/formal/tmr_voter.sby` | combinational, so k = 1 is complete: every input combination | **proven** | 5 / 5 (all agree; each of A, B, C outvoted; all differ). Planted bugs caught: a missing majority term (V1), mismatch comparing two inputs (V2), swapped flags (V3) |
| 14 | M-extension unit (Phase H): the DONE result equals the ISA's for all 8 ops (spec in plain `*` `/` `%` with the manual's x / 0 and INT_MIN / −1 table, independent of the datapath); latency exactly 3 cycles in EX for MUL\*, XLEN + 2 for DIV\*; result held unchanged until `ack_i`, idle after it, never leaves idle without `valid_i`. Every input free every cycle (reset only forced in the first): the unit needs no input assumptions | `riscv_muldiv` (**XLEN = 8**: a 32-bit multiplier against `*` is beyond SAT; same parameterized RTL, 32-bit checked in simulation) | `tb/formal/muldiv.sby` (bitwuzla; `MULDIV_ARITH` keeps the arithmetic out of the core's proofs) | k-induction, depth 3, closes at k = 1 with datapath invariants (operand halves, partial products, restoring-division `rem + Q·D = A >> cnt`, `rem < D`); ~1 min | **proven** | 12 / 12 (each op done, x / 0 with a < 0, INT_MIN / −1, held result, back-to-back start). 8 planted bugs all rejected: 4 FAIL in the base case, 4 UNKNOWN (induction does not close; `sby` exits 4) |
| 15 | M extension in the core (Phase H): M1 a waiting M instruction never meets a load-use stall, redirect or freeze; M2 each `mstall` cycle holds pc, IF/ID and ID/EX and bubbles EX/MEM; M3 only an M instruction stalls; M4 a result ready during a hold is still there after it (the unit is acked only as the instruction leaves EX); I1 an invalid IF/ID word is the NOP; B3 the whole pipeline is one pc chain; F1/F2 against the operands captured on the first EX cycle; every earlier core property with M in. riscv-formal on the M core: the 8 M instructions under `RISCV_FORMAL_ALTOPS` (stand-in values, real latency and stall) plus every RV32I check | `riscv_core` M_EXT = 1, the unit replaced by `tb/formal/muldiv_stub.sv` (real handshake, free result, done 3-5 cycles into EX; M2 extends it to any stall length); riscv-formal with the real unit | `tb/formal/core.sby` (`prove_m`, `cover_m`, `prove_m_wait`, `cover_m_wait`; bitwuzla), `tb/formal/rvfi/checks_m.cfg` | k-induction depth 10 (`prove_m`), 20 with MEM_WAIT (`prove_m_wait`); riscv-formal BMC: insn DIV/REM 45, MUL 20, causal 45, liveness 50, hang 45, **reg 25** (sees MUL retire, not DIV: at 45 one solver call ran 8 h on boolector, 30 min on bitwuzla, unanswered) | **proven**; riscv-formal **54 / 54 pass** | `cover_m`, `cover_m_wait` all reached; riscv-formal 54 / 54 covers. 5 planted integration bugs (IF/ID not held, EX/MEM write not bubbled, ack on a held cycle, bubble keeps muldiv, decoder ignores funct7) all caught by `test_core_m` and by formal; the held-cycle ack only after M4 was added (with the stub's free result it was a longer stall, not a failure) |
| 16 | No X into committed state with M (Phase H, §5.5): property 12's XP and XT with the core built with M_EXT and the real unit (its datapath registers unreset by design); cover: an M instruction retires with all of it defined | `riscv_core` M_EXT = 1, X-encoded by Yosys `xprop` | `tb/formal/xprop.sby` (`prove_m`, `bmc_m`, `cover_m`; bitwuzla) | XP: k-induction at 10 (~4 min alone, ~6 in `make formal FORMAL_JOBS=4`), needs invariants XR, XM and XO (below). XT: BMC depth 10 from reset (~4 min) | **XP proven (2026-11-11); XT pass (bounded)** | cover_m all reached |

### 1. x0 invariance (register file)

Harness `tb/formal/regfile_x0_formal.sv` wraps the register file with every
input free and asserts on the read ports. The array has no reset, so its
initial contents — x0's storage included — are free as well.

Covers: a nonzero write to x0 in the same cycle as a read of x0 (the bypass
path), on each port, reached at step 0; a read of x0 after an earlier nonzero
write to it (the storage path), on each port, reached at step 1.

Shown to fail (2026-10-08):

| Planted fault | Result |
|---|---|
| rs1 port loses its x0 test | base case fails: the free initial array puts a nonzero value in x0's storage — the reset-less case a simulator's zeroed state never shows |
| bypass ahead of the x0 test, x0 writes ungated | base case fails on rs2: a same-cycle write leaks |
| x0 writes ungated, read test kept | **passes, correctly**: the read mux zeroes x0 first, so a dirty x0 is invisible at the ports. The write gate is defence in depth, not observable here |
| harness cover that cannot happen | cover task fails: the vacuity guard works |

### 2–6c. riscv-formal (core, through RVFI)

`tb/formal/rvfi/wrapper.sv` drives the core for riscv-formal's checkers with
**both memories free**: a new arbitrary instruction word and load value every
cycle. There is no program and no memory model — every instruction sequence
is explored, and the checks relate what RVFI reports to the ISA spec.
`RISCV_FORMAL_ALIGNED_MEM`: lane-style memory fields, misaligned accesses
trap. Run by `scripts/riscv-formal.sh` from `make formal`; riscv-formal is a
submodule at `c992aa6` (2026-07-16).

What each kind of check can and cannot see — learned the hard way, by
mutation:

- **`insn_*`** checks that the retiring instruction's results follow the spec
  *from the operand values RVFI reports*. A pipeline that forwards the wrong
  value reports that wrong value faithfully, and the arithmetic on it is still
  right — so wrong forwarding priority and a missing load-use stall both
  **pass every `insn` check**.
- **`reg`** is what catches them: the value reported read from a register
  must equal the value last reported written to it. It failed on the
  older-write-wins forwarding bug, a missing load-use stall, and a stall
  bubble that kept `rd_we` — none of which any `insn` check saw.
- The depths follow VexRiscv's 5-stage configuration in riscv-formal. The
  first retirement is possible at cycle 5, so a check at 15 has ~10 cycles of
  arbitrary history in flight — every forwarding and stall combination.

**Reachability:** the same configuration is generated again with `mode
cover`, so every `cover()` in riscv-formal's checkers must be reached. Each
`insn` check carries four, the last being "this instruction retires at the
check cycle, untrapped"; all 37 reach 4/4, and `ill`'s one cover (the
all-zero word retiring at the check cycle) is reached. `reg`, `pc_*`,
`unique`, `causal`, `liveness` and `hang` contain no covers, so their
evidence is the planted faults below — plus a guard found by planting a core
that never retires: every check that *assumes* a retirement at its check
cycle then reports "Assumptions are unsatisfiable" (sby status ERROR, which
`scripts/riscv-formal.sh` counts as a failure), so none of them can pass on
a scenario that cannot occur.

Shown to fail (2026-10-08), each against all 42 checks:

| Planted fault | Failing checks |
|---|---|
| older write wins forwarding (rs1) | `reg` |
| no load-use stall | `reg` |
| stall bubble keeps `rd_we` | `reg` |
| writes to x0 forwarded | all 37 `insn`, `reg` |
| misaligned taken target does not trap | all 8 branch/jump `insn` |
| `rvfi_pc_wdata` always pc + 4 | 8 branch/jump `insn`, `pc_fwd` |
| redirect does not flush IF/ID | `pc_fwd`, `reg` |
| `rvfi_order` never advances | `unique` |
| `rvfi_order` counts bubbles (gaps) | **none** — riscv-formal's RVFI spec forbids gaps but no check enforces it; the cocotb RVFI monitor does (`order == i`) |
| adjacent retirements swap `rvfi_order` labels (1, 0, 3, 2, …) | `causal`, `causal_mem`, `pc_bwd`, `pc_fwd`, `reg`, `liveness` (2026-10-17) |
| a load-use stall never releases (deadlock) | `liveness` alone (2026-10-17) — every `insn`, `reg` and `pc_*` check passes on a deadlocked core |
| stalled from reset, nothing ever retires | `hang` fails; every other check is ERROR (unsatisfiable assumptions), every `insn` cover fails (2026-10-17) |
| illegal words inert but not trapping (the pre-2026-10-17 decoder) | `ill` alone (2026-10-17) |

`pc_bwd`, `causal` and `causal_mem` only see something when a *younger* `rvfi_order`
retires *before* an older one. On a single-issue in-order core that cannot
happen while `rvfi_order` counts retirements, so the only faults they can
catch here are ones that break that numbering — which is what the swap
fault plants.

**`liveness` and `hang` need no fairness assumption here.** riscv-formal
defines `RISCV_FORMAL_FAIRNESS` for them, for cores whose memory can stall
indefinitely; this core's memory ports have no ready or wait signal, so the
wrapper has nothing to constrain. Halting is excluded by the checks
themselves (they assume the triggering retirement does not halt).

**`ill` needed an RTL change (2026-10-17).** The core used to decode every
non-RV32I word inert; it now traps (and so halts) on any word outside the 40
RV32I encodings, as the spec requires — see `riscv_decoder`.

**Not enabled, deliberately:** the `bus_*` checks (need `RISCV_FORMAL_BUS`
signals, and this core's memory interface is the RVFI-visible port itself),
`fault` (needs a `rvfi_mem_fault` port; this core's memory cannot fault),
`causal_io` (needs an I/O address map, `RISCV_FORMAL_IOADDR`; the core
has none — I/O is the SoC's address decode), `cover` (riscv-formal's generic cover check; the per-check cover
pass already covers reachability).

Runtime: ~1 min for both passes on 16 cores; `reg` dominates.

### 7. Stall correctness (core, internal)

The first properties written **inside the RTL**: the `ifdef FORMAL` block at
the end of `rtl/core/riscv_core.sv`, beside the logic they describe. The
harness `tb/formal/core_formal.sv` supplies only the environment: free
instruction and load data, and one assumption — the first cycle is a reset.
The same block is compiled into every cocotb test with Verilator `--assert`,
so every simulated cycle checks it too.

| | Property |
|---|---|
| S1 | `!(stall && redirect)` — the Phase A "cannot coincide" claim |
| S2 | after a stall: `pc`, `if_id_pc_o`, `if_id_instr_o` unchanged |
| S3 | after a stall: ID/EX's six control bits all clear (a bubble) |
| S4 | after a stall: no stall (it lasts exactly one cycle) |

Covers, all after reset: a stall (step 3), a stall coinciding with a
misaligned-load trap (step 3), the cycle after a stall (step 4), and the
instruction that waited out a stall redirecting (step 5).

Shown to fail (2026-10-08):

| Planted fault | Result |
|---|---|
| stall no longer bubbles ID/EX | S3 fails, base case, step 4; in simulation, the same assertion stops the first load-use test at 40 ns |
| IF/ID not held on a stall | S2 fails (pc and instruction), step 4 |
| pc not held on a stall | S2 fails (pc), step 4 |

Two things learned writing these, both recorded so they are not relearned:

- **A cover is only evidence if the state it reaches is.** Unguarded, three
  of the four covers were "reached at step 0" — the arbitrary pre-reset state,
  where the solver simply chose ID/EX contents no reset produces. Covers now
  carry the assertions' guard (`f_past_valid`) and exclude reset cycles; the
  real steps are 3–5. And one cover was simply wrong: the waiting instruction
  reaches EX two cycles after the stall, not one — the unreached cover is
  what said so.
- **Induction needed no helper invariant.** A planned one (no ID/EX is both a
  load and a branch/jump) proved redundant: the proof holds from k = 2 with or
  without it, because ID/EX is rewritten every cycle and two steps of history
  exclude any state the decoder cannot produce. k = 1 fails with or without
  it — the `f_past_*` flops can start disagreeing with what they record. It
  was removed.

### 8. Forwarding correctness (core, internal)

For the instruction in EX, the architectural value of register *r* is its
value once every older instruction has committed. The older instructions in
flight are in EX/MEM and MEM/WB, so:

```
arch(r) = 0                      if r is x0
        = EX/MEM's result        if EX/MEM writes r   (youngest older writer)
        = MEM/WB's write-back    else if MEM/WB writes r
        = r's committed value    otherwise
```

F1/F2 assert `ex_rs1`/`ex_rs2` — the forwarding muxes' outputs — equal
`arch`, for every real instruction (RVFI's `id_ex_valid` skips bubbles),
outside reset. L1 asserts a load in EX/MEM never writes a register the
instruction in EX names: the stall's whole job, stated end to end.

Two techniques make it provable:

- **One arbitrary register.** `f_reg` is `anyconst` — chosen by the solver,
  fixed for the trace — with a shadow `f_shadow` of its committed value
  (updated from WB's writes). A proof for an arbitrary register is a proof
  for all 32, at a fraction of the cost. In simulation there is no solver,
  so Verilator builds track x1, the register the random programs and
  riscv-tests write most.
- **R1, a strengthening invariant:** once known, the shadow equals what the
  register file stores. Without it induction fails — a start state could have
  them disagree, and since a register can go unwritten for any number of
  cycles, no window length rules that out. The core's property block cannot
  reach the array by hierarchy, so `riscv_regfile` has a formal-only
  observation port (`f_raddr_i`/`f_rdata_o`, `ifdef FORMAL`).

Covers, all after reset: EX reads `f_reg` (≠ x0) forwarded from EX/MEM (step
4), from MEM/WB (step 5), and from the register file with the shadow known
(step 6), on each operand.

Shown to fail (2026-10-08):

| Planted fault | Result |
|---|---|
| older write wins (forwarding priority) | F1, step 5; in simulation, `test_younger_write_wins` stops at 50 ns on the same line |
| no load-use stall | L1, step 4 |
| writes to x0 forwarded | F2, step 4 |
| rs2's mux driven by rs1's select | F2, step 4 |
| **R1 removed** | **induction fails** — R1 is necessary, unlike the helper tried for S1 |

One property bug on the way: F1/F2 first applied during reset too. At a
mid-run reset the instruction in EX never commits, and X1 (below) had just
blocked MEM/WB's write, so "the value once older instructions commit" was
undefined there. The base case found it at depth 7; the guard is `!rst_i`.

### 9. Reset commits nothing (core, internal)

X1 asserts that while `rst_i` is high there is no register write and no
store. Unlike every other property here it is **not** gated on
`f_past_valid`: the state it guards against is exactly the arbitrary
power-up state before the first clock edge. Covers: a mid-run reset arriving
with a store, and with a register write, in flight — so the gating matters
after power-up too.

Shown to fail: removing the store's reset gate fails X1 at step 0.

### 10. Branch flush correctness (core, internal)

"No wrong-path instruction ever reaches WB" is stated as two halves, and
neither is enough alone:

| | Property |
|---|---|
| B1 | a stage whose RVFI valid bit is clear can do nothing. In ID/EX: no write to a register other than x0, no load or store, no branch, jump or halt. In EX/MEM: no register write, no load or store, no halt. In MEM/WB: no register write, no halt |
| B2 | every retirement outside reset has `pc == f_next_pc`: the reset vector after a reset, otherwise the previous retirement's `pc_wdata` |

**Why two.** The valid bits are a hand-kept copy of the flush logic, not
the flush itself. A design that let a wrong-path instruction through while
its valid bit was cleared would pass B2, since the instruction never shows
as a retirement, and it would still write a register. B1 ties the copy to the
design: whatever the valid bits drop, the design dropped. B1 alone says
bubbles are inert, not that wrong-path instructions are bubbles. B2 says
that, because a wrong-path instruction retiring valid carries the wrong pc.
The third leg is riscv-formal's `insn` checks, which prove each `pc_wdata`
is the spec's next pc. Together they say the stream that commits is the
program's control flow and nothing else.

B1 says "a register other than x0" because the flush puts a NOP into IF/ID,
and a NOP is `addi x0, x0, 0`, which decodes `rd_we = 1`. So a flushed
bubble legitimately carries `rd_we` with `rd = x0`.

B2 is riscv-formal's `pc_fwd` stated as an inductive property. `pc_fwd` is
a bounded check, clean for 25 cycles from reset. B2 holds forever.

**Induction depth.** k = 1–6 fail and k = 7 holds. The k = 6
counterexample is an unreachable start state: the pc register is two above
IF/ID's pc (both misaligned), which no reset, `+4` or masked target
produces. Two load-use stalls stretch it to six cycles before the bad pc
reaches WB. A finite k is enough because every such inconsistency drains.
IF/ID reloads from the pc on every non-stall cycle, a stall lasts one cycle
(S4), and past ID nothing holds. A helper invariant was tried, `pc ==
if_id_pc + 4` while IF/ID is valid and the core is not halted. It held, but
it lowered k only to 6, because the rest of the depth is the same drain
through ID/EX, EX/MEM and MEM/WB. It was removed, as S1's helper was. The
resume note had predicted invariants linking every stage's pc; none turned
out to be needed.

Covers, all after reset: a retirement directly after a taken transfer
(step 8), and a redirect squashing an instruction in ID that would have
acted: a register write, a store, a jump (step 3 each).

Shown to fail (2026-10-10):

| Planted fault | Result |
|---|---|
| redirect no longer flushes IF/ID's word; the valid bit still clears | B1 (ID/EX), step 5: the unflushed word issues as a bubble that can branch |
| redirect forgotten in IF/ID entirely, word **and** valid bit | **B2**, step 7: the wrong-path word retires as valid, at the wrong pc. B1 cannot see this one, because the copy is wrong in the same way as the design |
| redirect no longer bubbles ID/EX's control bits | B1 (ID/EX), step 4: a bubble with a register write |

### 11. No structural hazard on the register file ports (core, internal)

Most of this property holds by construction, so there is nothing to assert
for it. The register file has one write port, and WB is its only writer. It
has two read ports, and only ID's decoder drives them. No two stages ever
compete for a port, and two writes in one cycle cannot be expressed. An
assertion of either would pass without checking anything.

The one real hazard is the classic five-stage one: WB writes a register in
the same cycle that ID reads it. The register file's write-first bypass
resolves it, and SH1 asserts that it does. When WB writes rd ≠ x0, a read
of rd on either port returns WB's data. The read ports are combinational
from their inputs, so SH1 is not gated on `f_past_valid`. It holds in every
state, including the arbitrary first one. On its own it proves at k = 1.

F1/F2 already imply SH1, because a stale ID read reaches EX as a wrong
operand. SH1 checks it where it happens, one cycle earlier, and pins it on
the register file instead of the forwarding network.

Covers, after reset, on each port: a valid instruction in ID reads `f_reg`
in the cycle WB writes it, with WB's data different from the stored value,
so the bypass decides the read (step 5 each).

Shown to fail (2026-10-16):

| Planted fault | Result |
|---|---|
| write-first bypass removed from both read ports | SH1, step 5, on each port |
| same, with SH1 disabled | F2, step 6: the stale read reaches EX one cycle later |

### 12. No X into committed state, the general case (core, X-encoded)

X1 proves nothing commits while reset is held. This proves nothing left
over from power-up commits after reset.

**How X is modelled.** `xprop.sby` runs Yosys's `xprop` pass over the
flattened core. It gives every signal a second bit meaning "this bit is X"
and splits every port into a value half (`_d`) and an X-mask half (`_x`).
A flop with no reset powers up X. The harness `tb/formal/xprop_formal.sv`
drives the clock, reset and both memories' read data fully defined, since
the program is the environment's business, and asserts on the commit ports'
X masks. The encoding is pessimistic: a mux with an X select is X even when
both inputs agree. That can only add failures, never hide one.

**Two X sources, two claims.** Every pipeline flop that can reach a commit
is reset, so X from one is a design bug. The register file is deliberately
not reset (RV32I leaves x1–x31 undefined), so X from it is software reading
a register it never wrote, and a branch, address or result built on that
read is X too.

| | Property |
|---|---|
| XP | with the register file powering up arbitrary but defined, nothing committed is ever X after reset: register writes (enable, address, data), stores (enable, strobes, address, written lanes), retirements (valid, pc, instruction) and the halt. That is, every flop that can reach committed state is reset. **k-induction.** |
| XT | with the register file X as well, the same holds from reset until the first instruction that reads a register not written since that reset. Register-file X reaches committed state only through an instruction that read it. The next reset re-arms the check. **BMC, depth 10.** |

XR, the strengthening invariant, says no register holds X under XP, or no
register written since reset holds X under XT. Induction needs it for the
same reason as R1.

**Why XT is bounded.** XT's induction fails, and no depth fixes it by itself.
The counterexample starts with X in IF/ID's instruction word and in ID/EX's
control bits, which no reset produces, since instructions come from defined
memory. Ruling such states out needs invariants on every pipeline stage's X
masks, but in reachable states a stage *can* hold X control legitimately:
an instruction that read an undefined register and has not yet retired. The
harness sees ports only. XP carries the inductive claim about the design,
and XT is the bounded check that register-file X stays on the path
software chose.

"Read" is decided from the opcode, not RVFI's rs fields, which are raw
instruction bits (LUI's would name a register). Missing a real read shows as
a false failure, not a false pass.

**Induction depth (XP).** k = 1–6 fail and k = 7 holds. The k = 6
counterexample was not analysed.

**Pitfall in the flow: the optimiser can hide X.** Yosys's `opt` treats a
flop with no init value as don't-care and may fold it to a constant. The
first version ran `opt -fast` before `xprop`. A planted fault, `halted_q`
unreset, then passed in one second: the optimiser had chosen init 1, so the
core was permanently halted and nothing ever committed. The flow now runs no
`opt` before `xprop` and turns every free-init flop into `$anyinit` right
after it. The same fault then fails at step 4.

**An approach that did not scale.** The first version compared two copies of
the core started from independent arbitrary states (a miter). Yices,
Bitwuzla, Boolector and ABC PDR all stalled at step 8 or 9, where the first
instructions after reset retire: an SMT solver has to prove the two
datapaths equal with no structural sharing. Making both register files
start equal did not help. The single-copy X encoding runs BMC to depth 10 in
about 3 minutes and proves XP in about 90 seconds.

Covers (XT's harness), all reached: X at power-up, an unreset view of the
halt (step 0); X in the pipeline while nothing committed is X, an ID/EX
operand read from an unwritten register (step 3); a store (step 4); the check
stopping on a read of an undefined register (step 5); a register-register
instruction writing a result from two defined nonzero sources (step 6).

Shown to fail (2026-10-16), each in both tasks:

| Planted fault | Result |
|---|---|
| `ex_mem_rd_we_o` loses its reset | XP and XT, step 2: an X register-write enable |
| `halted_q` loses its reset | XP and XT, step 4: an X register-write enable, through the freeze and the bubble logic |
| `halted_q` unreset, before the flow fix above | **passes**, because the optimiser fixed the flop's init (the `ex_mem_rd_we_o` fault was caught even then) |
| `id_ex_mem_write` (the store enable, since stores issue from EX) loses its reset (2026-10-17) | XP and XT, step 1: an X store enable |

**Stores issue from EX since 2026-10-17** (data memory moved there for
100 MHz). XT's harness decides when a store may legitimately carry X from
the instruction in ID/EX, counting as defined the destinations of both
older in-flight instructions (retiring, and in MEM) and stopping if the one
in MEM itself read an undefined register. With the old MEM-stage version
of that check, XT failed at step 3 on a correct core: a false failure, as
the harness promises, never a false pass. BMC to depth 10 now takes about 5
minutes.

### 16. No X into committed state with M (core with M_EXT, X-encoded)

Property 12 with the M unit in the core. Its datapath registers (operands,
partial products, remainder, quotient, counter) have no reset by design, so
XT runs from reset (`bmc_m`) and XP (`prove_m`) needs more than XR: a divide
stalls IF, ID and EX for XLEN + 2 = 34 cycles, longer than the window, so
the window alone cannot rule out a start where something a stall freezes is
already X and commits after the stall. Proven 2026-11-11 by k-induction at
k = 10 with two more invariants, both asserted only while the core is not
halted (`halt_next_o[0]`, the next value of the sticky halted flop):

| | Invariant |
|---|---|
| XM | nothing an M instruction will read is X (`f_mlive_o`): the M flag in EX; the unit's state and, while busy, its op; MUL's operand halves in MUL; the divisor and counter in DIV; for a divide op the remainder, quotient and signs in any busy state; for a multiply op the partial products from DIV on; and, while an M instruction is in EX, everything its stall freezes (pc, IF/ID, every ID/EX field but the operands, RVFI's valid bits) |
| XO | an M instruction in EX carries no load, store, branch, jump or halt flag (`f_mok_o`, a value, not an X mask) |

Each is a formal-only output of the core (`riscv_muldiv`'s `f_live_o` feeds
XM), compiled only under `FORMAL`: an XOR reduction of the fields, each ANDed
with "this state reads it", which after `xprop` is X exactly when a live bit
is. Five induction counterexamples, each an unreachable start, shaped it:

1. a divide in DIV with its remainder X, stalling past the window (the
   unit's live registers);
2. IF/ID holding a store with X immediate bits behind a long divide (the
   frozen stages);
3. a halted core with an M instruction in EX, X wandering with no commit to
   stop it (the halt gate);
4. the unit in DIV with a multiply op, reaching DONE with products never
   written (the live set keyed on the op, not the state); then `halt_o` set
   while the flop that actually freezes the pipeline was not (the gate moved
   to `halt_next_o[0]`);
5. an M instruction in EX flagged as a load or branch, so X in its operands
   (legitimate while the unit works: the forwarding paths have moved on)
   reached the trap and redirect logic (XO).

The base case passed from reset every time: no design bug, only missing
invariants.

Shown to fail (2026-11-11), `prove_m`, each in the base case:

| Planted fault | Result |
|---|---|
| DIV's capture leaves `rem_q` unwritten (power-up X) | step 4, XM |
| the unit's `state_q` loses its reset | step 1, XM |
| `id_ex_muldiv` loses its reset (and its bubble clear) | step 1, XM |
| MUL's `p_hh_q` write never enabled (`if (cnt_q == 0)`) | step 5, XM |
| `p_hh_q` never assigned at all | **passes**: no flop is left, only an undriven wire, which Yosys models as a free value, not X. `make lint` (Verilator `-Wall`, UNDRIVEN) is what catches that class |
| 17 | CDC primitives (Phase H, array clock domain). **FIFO**: F1 full never optimistic, F2 empty never optimistic, F3 gray = bin2gray(binary), pointer windows (every synchronized copy lags the live pointer, by at most DEPTH); end to end from the harness's own counts, F4 pointers count exactly and F5 the k-th pop returns the k-th accepted write (tracked write the solver's choice: no loss, duplication or reordering). **Pulse**: P1 delivered = accepted or one behind (never lost, duplicated or stretched), P2 !busy only once delivered, P3 one toggle in flight around the loop. **Reset sync**: R1 asserts on the step arst does, R2 releases only on a clock edge, R3 only after STAGES edges | `cdc_async_fifo` (WIDTH 4; DEPTH 4/SYNC 2 and DEPTH 2/SYNC 3), `cdc_pulse` (SYNC 2, 3), `cdc_reset_sync` (STAGES 2, 3) | `tb/formal/cdc_async_fifo.sby`, `cdc_pulse.sby`, `cdc_reset_sync.sby`; `multiclock on`, both clocks free (any ratio and phase, edges together or apart); synchronizers replaced by `tb/formal/cdc_sync_meta.sv`: each changed bit may arrive old until a capture has seen it new (metastability, and skew up to one source period); reset held until each side has had SYNC_STAGES + 1 edges in it | **PDR (abc pdr): unbounded**, no k; FIFO ~1 min, the rest seconds | **proven** | FIFO 4 / 4 (full, tracked entry out, filled then drained, second-lap wrap), pulse 3 rounds + pulse while busy, reset release and assert between edges; the stand-in's stale-bit capture reached. Planted bugs, judged with the RTL's own invariants removed: binary pointers across (F2), write while full (caught), wrong gray code (caught), empty from the wrong pointer (caught), full with slack (caught); pulse accepted while busy (P1, P2), level instead of pulse (P1); release unsynchronised (R2, R3), one stage (R3). A one-flop synchronizer is caught by simulation (latency), not here: the stand-in replaces it |
| 18 | Data cache (Doom step 3): **D1** a completed load of the tracked word returns the last value stored to it (tracked word the solver's choice, so every word); **A1-A3** the AXI master: AR, AW, W held and stable until READY; bursts of a line, INCR, 32-bit, line-aligned, full strobes, WLAST on the last beat; one read and one write at a time, R always taken. Environment: any access every cycle; a slave that takes AR / AW / W whenever it likes (W before AW too), answers with any gaps and any RRESP / BRESP, and commits a write only at its B (a read overtaking a write-back returns the old data). RAMs as flops with a free word on a port A / B same-word collision, so the bypass, not the block RAM, must carry a store hit's word to the next access. Data compared on bit 0 of each byte (data independence: control reads no data bit, every bit of a byte takes the same path) | `dcache` (8 B lines, 64 B cached region; 2 ways x 2 sets, and direct-mapped 2 sets) | `tb/formal/dcache.sby` (`prove`, `prove_dm`, `pdr_dm`, `cover`) | 2-way and direct-mapped: k-induction at 4 with the harness's invariants (the access mirrored, the slave's progress against the state, tags and port A words, A's value in a way, a refill, a write-back, DDR), 3 s and 2 s; direct-mapped also **PDR, unbounded**, 33 s. PDR alone did not close the 2-way shape in 1 h | **proven** | 4 / 4 (load through the bypass, load of A after its line's write-back, refill waiting for its own line's B, last W before its AW), 42 s. Planted bugs, each failing the final proof in every shape it exists in, and each with a concrete trace from reset (the first seven by PDR, direct-mapped, before the invariants were written; the last by BMC): no bypass, refill not waiting for its line's B, store bytes not merged into the refill, store hit not marking dirty, store miss left clean, AWVALID dropped (the bug below), wrong refill beat kept; 2-way only: a hit taking the other way's word (BMC, step 9). **2026-12-02, the hit registered** (a lookup cycle, then the outcome from flops: board timing): invariants added for the registered outcome (hit, way, word, victim tag and dirty bit equal what the unchanged tags and dirty bits say); `prove` 34 s, `prove_dm` 25 s, `pdr_dm` 160 s, `cover` 4 / 4 in 544 s. Five new planted bugs, each a concrete BMC trace from reset (steps 10-18; at depth 4 each was only an induction failure, not a catch): word registered without the bypass, the victim's tag from way 0, ready from the unregistered hit (the load property itself), a dirty victim never written back, a store hit writing the live way |
| 19 | DDR clock crossing (Doom step 3), per AXI channel (AR, AW, W out; R, B back): the output keeps AXI's handshake rule (VALID and payload held until READY); **C1** no phantom beat (VALID out only with a beat in flight); **C2** never more in flight than the FIFO holds (a READY that lies breaks it); **C3** a tracked beat (the solver's choice, so every beat) leaves with the payload it entered with: no loss, duplication, reordering or field mix-up. Inputs: the AXI rule assumed on each channel's source, READYs free | `axi_cdc` (2-bit addresses, data full width, W and R FIFOs of 2) | `tb/formal/axi_cdc.sby` (`prove_ar` … `prove_b`, `cover`); `multiclock on`, both clocks free, synchronizers `cdc_sync_meta.sv`; one task per channel, the FIFOs' own assertions removed (proven in `cdc_async_fifo.sby`) | **PDR (abc pdr): unbounded**; B 1.5 min, AW 6, AR 7.5, W 17.5, R 25 (in parallel). One task over all five channels did not close in 12 min | **proven** | 15 / 15 (a tracked beat through each channel; a stale capture on each of the 10 pointer synchronizers), 7 s. Planted bugs: R fields unpacked out of order (C3), AW len and size packed out of order (C3), WREADY ignoring full (C2), BREADY ignoring full (C2); simulation (`dcache_cdc`) catches the first two only: in the system W and B never fill |

## Bugs formal found that simulation missed

### 1. Yosys drops a `~` on a size cast: jump targets unmasked (2026-10-08)

**Found by:** riscv-formal, first run — 8 of 37 `insn` checks failed: every
branch, JAL and JALR.

**Counterexample:** `jalr x1, 1(x0)` must jump to `(0 + 1) & ~1 = 0`. The core
reported `pc_wdata = 1`, and the next instruction retired at pc 1.

**Cause:** the redirect target was `target_sum & ~XLEN'(2'b11)`. Yosys 0.69
binds that `~` to the cast's *width* (`XLEN`) rather than to the cast, so the
mask came out as `0x3`, not `0xFFFFFFFC` — confirmed on a 4-line module with
`sat -show`. `~(XLEN'(2'b11))` evaluates correctly, as does every spelling in
Verilator and Vivado.

**Why simulation missed it:** simulation runs on Verilator and synthesis on
Vivado, and both read the RTL as intended. Only Yosys mis-built it — and
Yosys is the front end of riscv-formal **and of the LibreLane ASIC flow**
(§6.4). Without this check, ASIC run #1 would have produced a core whose
jumps land on unaligned pcs.

**Fix:** `{target_sum[XLEN-1:2], 2'b00}` — no cast, no precedence question.
The RTL had exactly one size cast.

### 2. Reset could store power-up garbage into data memory (2026-10-08)

**Found by:** a forwarding cover reached implausibly early — "a register
read with the shadow known" at step 3, before any instruction could have
committed. The trace showed why, and X1 was written to pin it.

**Counterexample:** step 0, `rst_i` high, the pipeline registers holding
power-up values: MEM/WB asserted a register write, and EX/MEM can likewise
assert a store. Reset clears both registers only *at the end* of the reset
cycle, and neither write port was gated by reset, so the register file
and — the serious half — **data memory** took a write of garbage during
reset. RV32I leaves x1–x31 undefined at reset; memory it does not: it holds
the program's data.

**Why simulation missed it:** Verilator initialises all state to zero, so
MEM/WB and EX/MEM power up holding no write. On the FPGA it cannot happen
either — Xilinx flops power up to their INIT value, 0. On an ASIC flops power
up random: the LibreLane chip (§6.4) could have corrupted memory on every
reset.

**Fix:** `dmem_we_o`/`dmem_wstrb_o` and `wb_rd_we_o` are ANDed with
`!rst_i`. X1 now proves it.

### 3. Crossbar: a write's early W beats routed to the previous write's slave (2026-11-05)

**Found by:** the crossbar's proof (`tb/formal/axi_xbar.sby`), X1, handshake
stability on every output: a W VALID reached a slave and was withdrawn.

**Cause:** W was routed from the AW handshake until that write's B. A master
may start its next write's W beats before the next AW; until B closed the
route they went to the slave still finishing the last write, which could
have taken them as part of it and mixed two writes.

**Why simulation missed it:** the cocotb masters always sent AW before W, so
no W beat ever arrived before its AW.

**Fix:** W is routed from AW until WLAST, never after
(`rtl/bus/axi_xbar.sv`, `t_wvalid`); the cocotb masters now start writes
early.

### 4. Data cache: a write-back's AW dropped when the slave takes W first (2026-12-01)

**Found by:** the data cache's proof (row 18), on its first unbounded run:
A1, "AW held until AWREADY", failed.

**Counterexample:** a dirty line is evicted. The slave holds AWREADY low
and takes both W beats; on the last one the cache moves on to the refill
(`S_AR`) and AWVALID falls, AW never taken. The write-back has no address:
a slave waiting for it never answers B, and the line's data is lost.

**Cause:** AWVALID was decoded from the write-back states
(`S_WB_RD`, `S_WB_W`), which end when the last W beat is taken. AXI lets a
slave take every W beat before the AW. axi_to_axil had the same shape of bug
(fpga-coord 0014).

**Why simulation missed it:** the cocotb slave (`axi_mem.py`) stalls AWREADY
at random per cycle; holding it low through a whole line of W beats (16 at
the SoC's shape) almost never happens.

**Fix:** AWVALID is a flag set when the write-back starts and cleared when
AW is taken, whatever the state; the address comes from a register
(`b_line_q`, loaded at the same time). `test_dcache.test_aw_after_w`, with
the slave option `aw_last` (AWREADY low until the burst's last W is in),
fails on the old RTL and passes on the fix.
