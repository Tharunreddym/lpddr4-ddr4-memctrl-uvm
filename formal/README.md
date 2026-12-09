# Formal Verification of the Scheduler

`memctrl_formal_top.sv` checks `memctrl_sched` with SymbiYosys.

## What is checked

The scheduler sees a free request queue: any mix of reads and writes, to any bank, to row 0 or 1, in any order, with any read credit. pd_en, self refresh requests and MRW requests are free as well. So every assertion has to hold for every request stream, including streams the AXI front end could never produce.

The harness rebuilds bank and power state from the command bus with saturating "cycles since event" counters. Its 35 assertions cover:

| Group | Assertions |
|---|---|
| ACT | no ACT to an open bank, tRC, tRP, tRRD, tFAW |
| RD / WR | bank open, tRCD, tCCD, WR to RD (tWTR), RD to WR |
| PRE / PREA | tRAS, tRTP, write recovery |
| REF | all banks closed, tRP before REF, tRFC after |
| Recovery | tXP, tXS, tMOD, tMRD |
| Low power | banks closed and data bus quiet before SRE / PDE / MRW, no nesting, only exit commands while down, tCKE, tCKESR, CKE level |
| Write data | write data enable exactly WL cycles after WR |
| Refresh | never more than 8 pending |
| Power gating | power off only when isolated, only in self refresh, front end held in reset while off, front end blocked while isolated |
| Handshake | sr_ack matches the self refresh state |

Assumptions: reset in cycle 0, a consistent queue view (entry k valid implies entry k-1 valid, quiet implies idle), and the 4 phase req/ack handshakes for self refresh and MRW.

## Scaled configuration

`MEMCTRL_FORMAL` swaps in small timing values and 4 banks (`rtl/memctrl_pkg.sv`). The values keep the same ordering relations as the real ones (tRC >= tRAS + tRP, tFAW > 3 x tRRD, tXS > tRFC, ...), so the same rules bind, just in fewer cycles. The scheduler logic is unchanged.

## Results (yosys 0.33, SymbiYosys yosys-0.33 tag, ABC, z3 4.15)

| Task | Result |
|---|---|
| `bmc` (ABC bmc3, depth 24) | PASS, all 35 assertions, 7 min 23 s |
| `cex` BUG_ID=1, tRCD one cycle short | FAIL at step 1 on `a_trcd` (expected) |
| `cex` BUG_ID=2, tFAW ignored | FAIL at step 11 on `a_tfaw` (expected) |
| `cex` BUG_ID=5, tXP ignored | FAIL at step 10 on `a_txp` (expected) |
| `prove` (ABC pdr) | did not converge within 5 minutes |

Depth 24 at the scaled timing covers two refresh intervals, power down entry and exit, self refresh entry, and MRW. It does not reach urgent refresh (48 cycles), so BUG_ID=3 is covered by simulation only. BUG_ID=4 (wrong row) is a data path bug with legal timing, so the timing harness does not see it; the UVM scoreboard does.

## Run

```
./run_formal.sh bmc            # all assertions, bounded
BUG=2 ./run_formal.sh cex      # negative control, must FAIL and names the assertion
./run_formal.sh cover          # reachability
```

Needs `sv2v`, `yosys` with `yosys-abc`, `sby` from the `yosys-0.33` tag (newer SymbiYosys does not work with yosys 0.33), and a recent `z3` (`pip install z3-solver`). Older z3 4.8 and boolector 1.5 crash in `yosys-smtbmc`.
