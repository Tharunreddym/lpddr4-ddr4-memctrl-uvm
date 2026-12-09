# UVM Results on Questa 2025.2

| Item | Value |
|---|---|
| Simulator | Siemens Questa 2025.2 (EDA Playground, `qrun`) |
| UVM | 1.2 |
| Source | commit `be30380` (seed 1), commit `e1bc1fd` (seeds 2 to 4 and `all_features_test`) |
| Date | 2026-12-09 |
| Seeds | 1 to 4 for every test, 1 and 2 for `all_features_test` |
| Options | `qrun -uvmhome uvm-1.2 -timescale 1ns/1ps -sv -mfcu design.sv testbench.sv -voptargs="+acc=npr" +UVM_TESTNAME=<test>` |

The repo was flattened into `design.sv` (RTL, model, SVA, interfaces) and `testbench.sv` (UVM package and top) because EDA Playground caps each file at 100,000 characters. Full line comments were stripped. No code changed.

## Clean runs: 10 of 10 pass

Every test ended with `UVM_ERROR : 0`, `UVM_FATAL : 0`, zero scoreboard errors, zero DRAM model errors, and zero SVA failures.

| Test | Sim time (us) | Write bursts | Read beats checked | Page hit / miss / conflict | ACT | REF (urgent) | PDE | SRE | MRW |
|---|---|---|---|---|---|---|---|---|---|
| smoke_test | 11.7 | 98 | 903 | 1587 / 8 / 141 | 149 | 1 (0) | 0 | 0 | 0 |
| page_hit_test | 42.5 | 256 | 4096 | 8182 / 10 / 0 | 10 | 4 (2) | 0 | 0 | 0 |
| bank_conflict_test | 41.0 | 320 | 320 | 1130 / 10 / 631 | 641 | 4 (2) | 0 | 0 | 0 |
| bank_parallel_test | 6.0 | 128 | 128 | 128 / 128 / 0 | 128 | 0 (0) | 16 | 0 | 0 |
| turnaround_test | 2.8 | 65 | 64 | 143 / 1 / 0 | 1 | 0 (0) | 0 | 0 | 0 |
| refresh_stress_test | 146.1 | 1500 | 512 | 23332 / 125 / 1055 | 1182 | 17 (15) | 0 | 0 | 0 |
| power_down_test | 22.3 | 12 | 96 | 168 / 24 / 0 | 24 | 2 (0) | 27 | 0 | 0 |
| self_refresh_test | 21.1 | 112 | 1239 | 1793 / 51 / 250 | 301 | 0 (0) | 0 | 6 | 0 |
| freq_change_test | 13.3 | 90 | 892 | 1365 / 24 / 181 | 205 | 0 (0) | 0 | 2 | 6 |
| full_random_test | 41.6 | 303 | 2568 | 4571 / 64 / 447 | 511 | 2 (0) | 0 | 6 | 1 |

Totals: 2884 write bursts, 10818 read beats checked end to end.

## Multi seed regression: 42 of 42 pass

| Test | Seed 1 | Seed 2 | Seed 3 | Seed 4 |
|---|---|---|---|---|
| smoke_test | PASS | PASS | PASS | PASS |
| page_hit_test | PASS | PASS | PASS | PASS |
| bank_conflict_test | PASS | PASS | PASS | PASS |
| bank_parallel_test | PASS | PASS | PASS | PASS |
| turnaround_test | PASS | PASS | PASS | PASS |
| refresh_stress_test | PASS | PASS | PASS | PASS |
| power_down_test | PASS | PASS | PASS | PASS |
| self_refresh_test | PASS | PASS | PASS | PASS |
| freq_change_test | PASS | PASS | PASS | PASS |
| full_random_test | PASS | PASS | PASS | PASS |
| all_features_test | PASS | PASS | | |

Every run: `UVM_ERROR : 0`, `UVM_FATAL : 0`, zero scoreboard errors, zero DRAM model errors.
Across all 42 runs: 17317 write bursts and 65218 read beats checked end to end.

Note: `page_hit_test`, `bank_parallel_test`, `turnaround_test` and `power_down_test` use fixed addresses, so their traffic is the same on every seed. The random tests (`smoke_test`, `self_refresh_test`, `freq_change_test`, `full_random_test`, `all_features_test`) change traffic per seed.

## Merged functional coverage (all_features_test)

`all_features_test` runs every scenario back to back in one simulation, so its covergroups hold merged coverage.

| Run | cmd | access | turnaround | refresh | axi | low power |
|---|---|---|---|---|---|---|
| seed 1, commit `e1bc1fd` | 90.8% | 100.0% | 100.0% | 100.0% | 100.0% | 100.0% |
| seed 2, commit `e1bc1fd` | 91.5% | 100.0% | 100.0% | 100.0% | 100.0% | 100.0% |
| seed 1, commit `ac9fff9` (after closure) | 100.0% | 100.0% | 100.0% | 100.0% | 100.0% | 100.0% |

### Closing the command transition cross

The first merged run left 13 of 47 transition bins empty. The coverage component now logs every observed pair, and the holes were reviewed one by one:

| Missing transition | Verdict | Action |
|---|---|---|
| PREA, SRX, PDX or MRW followed by RD or WR (8 bins) | Unreachable. All banks are closed after these commands, so a column command needs an ACT first | `ignore_bins col_after_close`, reason in the source |
| PRE followed by SRE, PDE or MRW (3 bins) | Unreachable. A single bank PRE is only issued while a queued request needs that bank, and SRE, PDE and MRW need an empty queue | `ignore_bins pre_then_lp`, reason in the source |
| PRE followed by REF | Reachable, not hit | `corner_vseq`: long single bank conflict stream, so refresh goes urgent right after a conflict PRE. Hit 6 times |
| REF followed by SRE | Reachable, not hit | `corner_vseq`: request self refresh while an idle REF is still in tRFC. Hit 5 times |

## Code coverage (Questa, all_features_test, seed 1, commit `ac9fff9`)

Instance `/tb_top/dut`, recursive, `+cover=bcefst`.

| Type | Coverage |
|---|---|
| Statement | 98.43% |
| Branch | 96.81% |
| FSM | 90.00% |
| Toggle | 84.35% |
| Condition | 83.33% |
| Expression | 53.97% |

Statement and branch coverage are close to complete. Expression coverage is low because the scheduler's selection logic has wide boolean expressions where many input combinations cannot occur together (for example a page hit and a page conflict on the same bank). These have not been reviewed bin by bin yet.

## Functional coverage per test, seed 1

| Test | cmd | access | turnaround | refresh | axi | low power |
|---|---|---|---|---|---|---|
| smoke_test | 46.1% | 96.7% | 100.0% | 50.0% | 100.0% | 0.0% |
| page_hit_test | 38.8% | 80.0% | 75.2% | 100.0% | 42.9% | 0.0% |
| bank_conflict_test | 46.3% | 96.7% | 78.2% | 100.0% | 63.6% | 0.0% |
| bank_parallel_test | 43.5% | 73.3% | 63.8% | 0.0% | 42.9% | 25.0% |
| turnaround_test | 18.0% | 47.5% | 63.8% | 0.0% | 53.2% | 0.0% |
| refresh_stress_test | 49.8% | 96.7% | 69.8% | 100.0% | 42.9% | 0.0% |
| power_down_test | 49.5% | 80.0% | 29.4% | 50.0% | 42.9% | 25.0% |
| self_refresh_test | 57.3% | 100.0% | 100.0% | 0.0% | 100.0% | 12.5% |
| freq_change_test | 63.4% | 100.0% | 100.0% | 0.0% | 100.0% | 75.0% |
| full_random_test | 72.3% | 100.0% | 100.0% | 50.0% | 100.0% | 75.0% |

These are single test numbers. See the merged section above for combined coverage.

## Bug injection on Questa: 5 of 5 detected

Compiled with `` `define BUG_ID n `` (testbench from commit `27bc17a`, before the two fixes below; neither fix touches detection).

| BUG_ID | Bug | Test | First failing check |
|---|---|---|---|
| 1 | tRCD one cycle short | bank_parallel_test | SVA `a_tRCD` |
| 2 | tFAW ignored | bank_parallel_test | SVA `a_tFAW` |
| 3 | refresh never urgent | refresh_stress_test | SVA `a_ref_postpone_max` at cycle 56161, then `a_ref_gap_max` |
| 4 | row compare ignored | bank_conflict_test | Scoreboard `SB_ROW`: WR to bank 0 hit open row 32, address needed row 33 |
| 5 | tXP ignored after PDX | power_down_test | SVA `a_tXP` |

## Bugs found in the testbench by this run

1. `freq_change_test` and `full_random_test` hit `UVM_FATAL [RAND] lp_item randomize failed`. The `sr_cycles` range constraint applied to every low power item, but MRW items pass `sr_cycles = 0`. Fixed in `cc821fa` by applying the range only to self refresh items.
2. Questa printed `cmd=CMD_NOP` in SVA failure messages because action blocks run after the clock edge. Fixed in `be30380` by printing `$sampled()` values.

## Not done yet

1. Review expression, condition and toggle coverage holes.
2. Power aware simulation with `upf/memctrl.upf` (needs a power aware simulator license).
3. VCS and Xcelium runs.
