# LPDDR4 / DDR4 Memory Controller with UVM Verification

An AXI4 to DRAM memory controller in SystemVerilog, verified with a UVM environment, a JEDEC style SVA timing checker, a behavioral DRAM model, and an LPDDR4 low power extension with UPF power intent.

```
                 PD_FE (switchable)                       PD_TOP (always on)
            +---------------------------+     +-----------------------------------------+
 AXI4  ---> | AXI4 slave front end      | --> | scheduler   bank FSM x8   timing engine | --> DRAM command bus (DFI style)
 master <-- | request queue (8 beats)   | <-- | refresh engine   low power FSM          | <-- read data
            +---------------------------+     | power gating sequencer (iso, pwr, rst)  |
                         ^                    +-----------------------------------------+
                         |                                ^
                fe_iso_en / fe_pwr_en / fe_rst_n          | pd_en, sr_req/ack, mrw_req/ack (PMU)
```

## Design

| Block | What it does |
|---|---|
| AXI4 front end | INCR bursts, 64 bit data, one burst at a time, read/write round robin, B and R FIFOs with credits |
| Request queue | 8 entries, in order. Scheduler looks at the first 4 for bank preparation |
| Scheduler | Open page policy. Column commands leave in order. Lookahead ACT and PRE for younger requests to other banks |
| Timing engine | Per bank countdown timers for tRCD, tRAS, tRC, tRP, tRTP, tWR. Global tRRD, tFAW (4 ACT window), tCCD, tWTR, tRTW |
| Refresh | tREFI counter. Postpones refresh under traffic, goes urgent at 4 pending, never above 8 |
| Power down | Precharge power down after 32 idle cycles, with tCKE and tXP |
| Self refresh | Drains queue and all AXI responses, closes banks, SRE, tCKESR, SRX, tXS |
| Mode register write | LPDDR4 MR13 frequency set point (FSP) switch, tMRD and tMOD |
| Power gating | In self refresh: isolate, power off, hold reset. On exit: power on, settle, release reset, remove isolation, SRX |

Timing values come from a DDR4-1600 class speed bin (tCK 1.25 ns). They live in `rtl/memctrl_pkg.sv`.

## Verification

| Layer | Content |
|---|---|
| SVA checker | `tb/sva/dram_protocol_checker.sv`. 40 assertions rebuilt from the command bus only: every timing rule above, bank state, power state, write data at WL, refresh postpone limit, power gating order. 19 cover properties |
| DRAM model | `tb/model/dram_model.sv`. Stores data, applies masks, returns data at RL, checks write data at WL, tracks power state and mode registers |
| UVM agents | AXI4 master (pipelined driver, backpressure on B and R), low power agent (PMU role), passive DRAM bus monitor |
| Scoreboard | Data layer: byte reference memory, expected read data captured at AR acceptance. Command layer: every AXI beat must become the next RD/WR on the bus, to the right bank, column, and open row |
| Coverage | Command transitions, page hit/miss/conflict by bank and direction, column turnaround gaps (tCCD, tRTW, WR to RD), refresh level, burst shapes, low power operations |
| Virtual sequences | Page hit, bank conflict, 8 bank parallel (tRRD/tFAW), turnaround, refresh stress, power down, self refresh under traffic, FSP frequency change, full random |
| UPF | `upf/memctrl.upf`. Two domains, power switch, clamp 0 and clamp 1 isolation, PST |

## Status

### UVM on Questa 2025.2 (UVM 1.2)

42 of 42 runs pass (10 tests on seeds 1 to 4, plus `all_features_test` on seeds 1 and 2) with zero UVM errors, zero scoreboard errors, zero SVA failures, and zero DRAM model errors. Together they checked 65218 read beats end to end. Merged functional coverage from `all_features_test` is 100% on every covergroup, after a reviewed hole analysis of the command transition cross (11 unreachable bins excluded with reasons, 2 real holes closed by a directed corner test). Code coverage on the DUT: 98.4% statement, 96.8% branch, 90.0% FSM. All 5 injected bugs are caught in UVM. Full tables are in [results/questa_uvm_results.md](results/questa_uvm_results.md).

| Test | Result | Highlights |
|---|---|---|
| smoke_test | PASS | 98 write bursts, 903 read beats checked |
| page_hit_test | PASS | 8182 page hits, 10 ACTs |
| bank_conflict_test | PASS | 631 page conflicts |
| bank_parallel_test | PASS | 128 ACTs across 8 banks, 16 power down entries |
| turnaround_test | PASS | 64 RD/WR pairs in one open row |
| refresh_stress_test | PASS | 1500 bursts, 17 REF, 15 urgent |
| power_down_test | PASS | 27 power down entries |
| self_refresh_test | PASS | 6 self refresh cycles under traffic |
| freq_change_test | PASS | 6 MRW (MR13 FSP switch), 2 self refresh |
| full_random_test | PASS | 600 random bursts with random SR, PD and MRW |
| corner_test | PASS inside all_features_test (commit ac9fff9), not yet run alone | PRE then REF hit 6 times, REF then SRE hit 5 times |
| all_features_test | PASS | every scenario in one sim, merged coverage |

The Questa run found two testbench bugs, both fixed: an over constrained `lp_item` that made MRW randomization fail, and SVA messages that printed post edge values.

### Formal (SymbiYosys)

The scheduler is checked with a free request queue view, so every rule has to hold for any request stream. 35 assertions pass bounded model checking to depth 24 at scaled timing. Negative controls: BUG_ID 1, 2 and 5 each produce a counterexample on the expected assertion (`a_trcd` at step 1, `a_tfaw` at step 11, `a_txp` at step 10). Unbounded proof with PDR did not converge in 5 minutes. Details in [formal/README.md](formal/README.md).

### Free tools (also run in CI)

1. RTL lint clean with `verilator -Wall`.
2. Verilator 5.020 smoke regression with the same SVA checker and DRAM model passes on 10 seeds. Seed 1 moves 42165 write beats, issues 34 REF (29 urgent), and holds 24 ACTs exactly at the tFAW limit.
3. The full UVM bench elaborates with zero errors in slang.

### Bug injection

| BUG_ID | Injected bug | Questa UVM | Verilator smoke | Formal |
|---|---|---|---|---|
| 1 | tRCD one cycle short | `a_tRCD` | `a_tRCD` | `a_trcd`, step 1 |
| 2 | tFAW ignored | `a_tFAW` | `a_tFAW` | `a_tfaw`, step 11 |
| 3 | refresh never goes urgent | `a_ref_postpone_max` | `a_ref_postpone_max` | beyond depth 24 |
| 4 | row compare ignored | scoreboard `SB_ROW` | read data check | not a timing bug |
| 5 | tXP ignored after power down exit | `a_tXP` | `a_tXP` | `a_txp`, step 10 |

### Not done yet

1. Review expression, condition and toggle coverage holes.
2. Power aware simulation of `upf/memctrl.upf`.
3. VCS and Xcelium runs.
4. Unbounded formal proof (PDR or k-induction with helper invariants).

## Run

Smoke regression (free):

```
cd sim/smoke
make                 # one run, seed 1
make SEED=7
make BUG=2           # expect a tFAW assertion failure
SEEDS=10 ./regress.sh
```

UVM (commercial simulator):

```
cd sim/uvm
make questa TEST=refresh_stress_test SEED=3
make vcs    TEST=self_refresh_test
make regress SIM=questa SEEDS=5
```

Tests: `smoke_test page_hit_test bank_conflict_test bank_parallel_test turnaround_test refresh_stress_test power_down_test self_refresh_test freq_change_test full_random_test all_features_test`

UVM elaboration check (free):

```
pip install pyslang
git clone --depth 1 https://github.com/accellera-official/uvm-core.git
python scripts/elab_uvm.py uvm-core/src
```

## Simplifications

1. One column command moves one 64 bit AXI beat. Bus occupancy still uses BL8 timing (4 clocks) for every turnaround rule.
2. 8 banks, no bank groups, so tCCD_L/tCCD_S and tRRD_L/tRRD_S collapse to one value each.
3. Requests are served in order. Lookahead only opens or closes banks early.
4. Precharge power down only. Active power down is legal in JEDEC but not used here.
5. The DRAM model is behavioral, not a vendor model. A DFI to DDR4 pin adapter would let you plug in the Micron model.
6. Frequency change is modeled as the MR13 FSP sequence plus self refresh. No PLL or PHY retraining.

## Layout

```
rtl/        controller RTL and file list
tb/model/   DRAM model
tb/sva/     protocol checker and bind
tb/smoke/   Verilator smoke testbench
tb/uvm/     interfaces, agents, env, sequences, tests, top
upf/        power intent
sim/        Makefiles for Verilator and commercial simulators
scripts/    slang elaboration check
formal/     SymbiYosys harness for the scheduler
docs/       verification plan and design notes
```
