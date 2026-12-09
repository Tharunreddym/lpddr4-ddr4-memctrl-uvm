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

What runs today with free tools (and in CI):

1. RTL lint clean with `verilator -Wall`.
2. Smoke regression on Verilator 5.020 with the SVA checker and DRAM model. 10 seeds pass. One run (seed 1) moves 42165 write beats and 1249 read beats, with 2345 ACT, 34 REF (29 urgent), 9 power down entries, 1 self refresh with power gating, 1 MRW, and 24 ACTs held exactly at the tFAW limit.
3. Bug injection. Each of 5 injected design bugs is caught:

| BUG_ID | Injected bug | Caught by |
|---|---|---|
| 1 | tRCD one cycle short | `a_tRCD` |
| 2 | tFAW ignored | `a_tFAW` |
| 3 | refresh never goes urgent | `a_ref_postpone_max` |
| 4 | row compare ignored (RD/WR to wrong row) | read data check (UVM scoreboard also flags `SB_ROW`) |
| 5 | tXP ignored after power down exit | `a_tXP` |

4. The full UVM testbench (all classes, interfaces, RTL, SVA) parses and elaborates with zero errors in slang against Accellera UVM.

Not yet done:

1. UVM tests have not been simulated. They need Questa, VCS, or Xcelium (EDA Playground works).
2. UPF has not been run through a power aware simulator.
3. No formal proofs yet.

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

Tests: `smoke_test page_hit_test bank_conflict_test bank_parallel_test turnaround_test refresh_stress_test power_down_test self_refresh_test freq_change_test full_random_test`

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
