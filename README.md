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

42 of 42 runs pass (10 tests on seeds 1 to 4, plus `all_features_test` on seeds 1 and 2) with zero UVM errors, zero scoreboard errors, zero SVA failures, and zero DRAM model errors. Together they checked 65218 read beats end to end. Merged functional coverage from `all_features_test` is 100% on access, turnaround, refresh, AXI and low power groups, and 90.8% to 91.5% on command transitions. All 5 injected bugs are caught in UVM. Full tables are in [results/questa_uvm_results.md](results/questa_uvm_results.md).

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
| all_features_test | PASS | all ten scenarios in one sim, merged coverage |

The Questa run found two testbench bugs, both fixed: an over constrained `lp_item` that made MRW randomization fail, and SVA messages that printed post edge values.

### Free tools (also run in CI)

1. RTL lint clean with `verilator -Wall`.
2. Verilator 5.020 smoke regression with the same SVA checker and DRAM model passes on 10 seeds. Seed 1 moves 42165 write beats, issues 34 REF (29 urgent), and holds 24 ACTs exactly at the tFAW limit.
3. The full UVM bench elaborates with zero errors in slang.

### Bug injection

| BUG_ID | Injected bug | Caught by (Questa UVM) | Caught by (Verilator smoke) |
|---|---|---|---|
| 1 | tRCD one cycle short | `a_tRCD` | `a_tRCD` |
| 2 | tFAW ignored | `a_tFAW` | `a_tFAW` |
| 3 | refresh never goes urgent | `a_ref_postpone_max` | `a_ref_postpone_max` |
| 4 | row compare ignored | scoreboard `SB_ROW` | read data check |
| 5 | tXP ignored after power down exit | `a_tXP` | `a_tXP` |

### Not done yet

1. Close the remaining command transition bins (about 9%) and collect code coverage.
2. Power aware simulation of `upf/memctrl.upf`.
3. VCS and Xcelium runs.
4. Formal proofs.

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
docs/       verification plan and design notes
```
