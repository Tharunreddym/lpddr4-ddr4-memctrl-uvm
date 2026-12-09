# Verification Results

All runs on EDA Playground with UVM 1.2. Final results are for commit `379e89d`.

## 1. Final regression on Questa 2025.2: 26 of 26 pass

13 tests, seeds 1 and 2. Every run ended with `UVM_ERROR : 0`, `UVM_FATAL : 0`, zero scoreboard errors, zero DRAM model errors, and zero SVA failures (SVA failures go through the UVM report server, so they would count as UVM errors).

| Test | Seed 1 | Seed 2 | Write bursts (s1) | Read beats checked (s1) | Highlights (s1) |
|---|---|---|---|---|---|
| smoke_test | PASS | PASS | 98 | 903 | 142 page conflicts |
| page_hit_test | PASS | PASS | 256 | 4096 | 8182 page hits, 10 ACT |
| bank_conflict_test | PASS | PASS | 320 | 320 | 603 page conflicts |
| bank_parallel_test | PASS | PASS | 128 | 128 | 128 ACT over 8 banks, 16 power downs |
| turnaround_test | PASS | PASS | 65 | 64 | RD/WR pairs in one open row |
| refresh_stress_test | PASS | PASS | 1500 | 512 | 17 REF, 15 urgent |
| power_down_test | PASS | PASS | 12 | 96 | 15 power downs |
| self_refresh_test | PASS | PASS | 112 | 1239 | 6 self refresh entries under traffic |
| freq_change_test | PASS | PASS | 90 | 892 | 6 MRW (MR13 FSP), 2 self refresh |
| full_random_test | PASS | PASS | 303 | 2568 | random traffic with random SR / PD / MRW |
| corner_test | PASS | PASS | 1200 | 1200 | 22 REF (16 urgent), 3 SRE right after REF |
| backpressure_test | PASS | PASS | 161 | 1512 | BREADY/RREADY low 90%, 8 bursts held in the B FIFO |
| all_features_test | PASS | PASS | 4274 | 13409 | every scenario in one run |

Totals over the 26 runs: 17056 write bursts and 53505 read beats checked end to end.

Earlier regressions (42 runs on seeds 1 to 4 at commits `be30380` and `e1bc1fd`) also passed. They ran before the AXI driver got parallel read and write lanes, so the table above supersedes them.

## 2. Cross simulator: all_features_test, seed 1

| Simulator | Result | Read beats checked | Functional coverage |
|---|---|---|---|
| Siemens Questa 2025.2 | PASS | 13409 | 100% in all 6 covergroups |
| Synopsys VCS X-2025.06-SP1 | PASS | 13826 | 100% in 5 groups, 99.1% on command transitions |
| Cadence Xcelium 25.03 | PASS | 13542 | 100% in all 6 covergroups (needs `-coverage U`) |

Each simulator has its own random number generator, so the traffic differs. VCS seed 1 missed one command transition bin that Questa and Xcelium hit.

## 3. Functional coverage (merged, all_features_test)

All 6 covergroups reach 100% on Questa and Xcelium: command transitions, page hit/miss/conflict by bank and direction, column turnaround gaps, refresh level, AXI burst shapes, and low power operations.

### How the command transition cross was closed

The first merged run left 13 of 47 bins empty. The coverage component logs every observed pair, and each hole was reviewed:

| Missing transition | Verdict | Action |
|---|---|---|
| PREA, SRX, PDX or MRW followed by RD or WR (8 bins) | Unreachable. All banks are closed after these commands, so a column command needs an ACT first | `ignore_bins col_after_close`, reason in the source |
| PRE followed by SRE, PDE or MRW (3 bins) | Unreachable. A single bank PRE is only issued while a queued request needs that bank, and SRE, PDE and MRW need an empty queue | `ignore_bins pre_then_lp`, reason in the source |
| PRE followed by REF | Reachable | `corner_vseq` long single bank conflict stream. Hit 6 times |
| REF followed by SRE | Reachable | `corner_vseq` requests self refresh during an idle REF's tRFC. Hit 5 times |

## 4. Code coverage (Questa, all_features_test, seed 1)

`+cover=bcefst`, design instances only. The bound SVA checker sits inside `/tb_top/dut`, so it is reported separately: its violation expressions are never true in a passing run, which is expected.

| Block | Statement | Branch | Condition | Expression | FSM | Toggle |
|---|---|---|---|---|---|---|
| Scheduler `u_sched` | 99.50% | 96.99% | 92.10% | 96.66% | 83.33% | 79.43% |
| Front end `u_fe` (AXI, queue, FIFOs) | 99.21% | 98.71% | 100.00% | 98.27% | 100.00% | 90.25% |
| (Checker `u_dram_chk`, not design) | 95.79% | 92.50% | 53.33% | 22.72% | | 81.29% |

### Holes found and closed

| Hole | Cause | Fix |
|---|---|---|
| AW and AR never valid in the same cycle | The AXI driver sent one burst at a time | Driver now has separate read and write lanes (`cfd2ca4`) |
| Read credit limit (16 beats) never reached | RREADY backpressure too light | `backpressure_test` holds RREADY low 90% |
| B FIFO never full, 8 write burst limit never applied | BREADY backpressure too light | `backpressure_test` holds BREADY low for 2 us while 12 bursts are sent (`379e89d`) |

### Remaining misses, all reviewed

| Block | Item | Verdict |
|---|---|---|
| Scheduler | `load()` guard `n > 0` false | Only on the BUG_ID 5 path |
| Scheduler | lookahead `entry_vld[j]` false for an older entry | An older queue entry is always valid when a younger one is |
| Scheduler | `ref_pend != 15` false | Saturation guard. The design keeps ref_pend at 8 or less (asserted) |
| Scheduler | `fe_block` with power gating not ON outside self refresh | Power gating only leaves ON inside self refresh |
| Scheduler FSM | PG_ISO to PG_ON and PG_OFF to PG_ON | Asynchronous reset arcs. Reset during self refresh is not in the test plan |
| Front end | AR chosen because AW is at its burst limit while round robin favors AW | Reachable but rare. Not hit yet |
| FIFOs | push while full | Prevented by credits and asserted |
| Toggle | upper row and address bits | Tests use low rows and columns |

## 5. Bug injection: 5 of 5 detected in UVM

| BUG_ID | Bug | Test | First failing check |
|---|---|---|---|
| 1 | tRCD one cycle short | bank_parallel_test | SVA `a_tRCD` |
| 2 | tFAW ignored | bank_parallel_test | SVA `a_tFAW` |
| 3 | refresh never urgent | refresh_stress_test | SVA `a_ref_postpone_max` at cycle 56161, then `a_ref_gap_max` |
| 4 | row compare ignored | bank_conflict_test | Scoreboard `SB_ROW`: WR to bank 0 hit open row 32, address needed row 33 |
| 5 | tXP ignored after PDX | power_down_test | SVA `a_tXP` |

These ran on commit `27bc17a`. Later changes did not touch the design logic or the checks that caught them.

## 6. Testbench bugs found by these runs

1. `lp_item` constrained `sr_cycles` for every operation, so MRW randomization failed (`cc821fa`).
2. SVA messages printed post edge values under Questa (`be30380`).
3. The AXI driver could not overlap reads and writes (`cfd2ca4`).
4. Backpressure was too light to reach the credit and FIFO limits (`379e89d`).

## 7. Not done

1. Power aware simulation of `upf/memctrl.upf`. No power aware license on EDA Playground.
2. Unbounded formal proof (see `formal/README.md`).
3. Reset in the middle of self refresh.
