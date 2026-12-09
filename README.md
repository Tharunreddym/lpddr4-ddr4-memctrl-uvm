# LPDDR4 / DDR4 Memory Controller: RTL, UVM, SVA and Formal Verification

[![ci](https://github.com/Tharunreddym/lpddr4-ddr4-memctrl-uvm/actions/workflows/ci.yml/badge.svg)](https://github.com/Tharunreddym/lpddr4-ddr4-memctrl-uvm/actions/workflows/ci.yml)
![SystemVerilog](https://img.shields.io/badge/SystemVerilog-IEEE%201800-blue)
![UVM](https://img.shields.io/badge/UVM-1.2-blue)
![Simulators](https://img.shields.io/badge/verified%20on-Questa%20%7C%20VCS%20%7C%20Xcelium-green)
![Formal](https://img.shields.io/badge/formal-SymbiYosys-purple)

An AXI4 to DRAM memory controller written in SystemVerilog, with an LPDDR4 style low power subsystem, verified at three levels: a UVM environment with a two layer scoreboard, an independent JEDEC timing checker in SVA, and bounded formal proofs of the command scheduler.

---

## Key Results

| Area | Result |
|---|---|
| UVM regression (Questa 2025.2) | **26 / 26 pass**, 13 tests x 2 seeds, 53,505 read beats checked end to end |
| Cross simulator | `all_features_test` passes on **Questa 2025.2, VCS X-2025.06, Xcelium 25.03** |
| Functional coverage (merged) | **100%** on all 6 covergroups after a reviewed hole analysis |
| Code coverage, scheduler | 99.5% statement, 97.0% branch, 96.7% expression |
| Code coverage, AXI front end | 99.2% statement, 98.7% branch, 100% condition, 100% FSM |
| Formal (SymbiYosys) | 35 assertions hold to BMC depth 24 for any request stream |
| Bug injection | **5 / 5** injected design bugs caught in UVM |

Detailed tables: [results/verification_results.md](results/verification_results.md)

---

## Architecture

```mermaid
flowchart TB
    M[AXI4 master] <--> FE

    subgraph PD_FE [PD_FE: switchable domain]
        FE[AXI4 slave front end<br/>B / R FIFOs, read credits] --> Q[Request queue<br/>8 entries, in order]
    end

    subgraph PD_TOP [PD_TOP: always on]
        S[Scheduler<br/>open page, 4 entry lookahead]
        T[Timing engine<br/>per bank and global timers]
        R[Refresh engine<br/>postpone up to 8]
        L[Low power FSM<br/>PD, SR, MRW]
        G[Power gating sequencer<br/>iso, pwr, rst]
    end

    Q --> S
    S --- T
    S --- R
    S --- L
    L --> G
    G -. isolation, power, reset .-> PD_FE
    S --> D[DRAM command bus<br/>DFI style]
    D --> DR[(DRAM)]
    DR -->|read data at RL| FE
    P[PMU] -->|pd_en, sr_req, mrw_req| L
```

### Design Features

| Block | Function |
|---|---|
| AXI4 front end | INCR bursts, 64 bit data, read/write round robin arbitration, B and R FIFOs, read credit flow control, 8 outstanding write burst limit |
| Request queue | 8 entry in order queue. The scheduler sees the first 4 entries for bank preparation |
| Scheduler | Open page policy. Column commands issue in order. Lookahead ACT and PRE for younger requests to other banks, which creates bank level parallelism |
| Timing engine | Per bank countdown timers for tRCD, tRAS, tRC, tRP, tRTP and write recovery. Global tRRD, tFAW (four ACT window), tCCD, tWTR and read to write turnaround |
| Refresh | tREFI interval counter. Postpones refresh under traffic, forces it at 4 pending, never exceeds the JEDEC limit of 8 |
| Power down | Precharge power down after an idle timeout, with tCKE and tXP |
| Self refresh | Drains the queue and all AXI responses, closes all banks, then SRE. Exit honors tCKESR and tXS |
| Mode register write | LPDDR4 MR13 frequency set point (FSP) switch sequence, with tMRD and tMOD |
| Power gating | During self refresh the front end domain is isolated, powered off and held in reset. Power intent in [upf/memctrl.upf](upf/memctrl.upf) |

Timing parameters follow a DDR4-1600 class speed bin (tCK = 1.25 ns) and are defined in [rtl/memctrl_pkg.sv](rtl/memctrl_pkg.sv).

---

## Verification Environment

```mermaid
flowchart TB
    subgraph ENV [UVM environment]
        VS[Virtual sequencer] --> AX[AXI4 agent<br/>parallel read/write lanes]
        VS --> LP[Low power agent<br/>PMU role]
        DM[DRAM bus monitor<br/>passive]
        SB[Scoreboard<br/>data layer + command layer]
        CV[Coverage collector]
    end

    AX <--> DUT[memctrl_top]
    LP <--> DUT
    DUT <--> MDL[(DRAM model)]
    CHK[SVA protocol checker<br/>bound to DUT] -.-> DUT
    AX --> SB
    DM --> SB
    LP --> SB
    AX --> CV
    DM --> CV
    SB --> CV
    DUT --> DM
```

| Component | Description |
|---|---|
| Scoreboard, data layer | Byte level reference memory. Expected read data is captured when the read address is accepted, so the check stays correct under any response backpressure |
| Scoreboard, command layer | Every accepted AXI beat must appear as the next RD or WR on the DRAM bus, to the correct bank and column, with the bank open on the correct row |
| SVA protocol checker | 40 assertions and 19 cover properties. Rebuilds bank and power state from the command bus alone, independent of controller internals |
| DRAM model | Behavioral model. Stores data, applies write masks, returns read data at RL, checks write data at WL, tracks power state and mode registers |
| Functional coverage | Command transitions, page hit/miss/conflict per bank and direction, column turnaround gaps, refresh level, AXI burst shapes, low power operations |
| Formal harness | Proves the scheduler against a free request queue, so properties hold for every possible request stream. See [formal/README.md](formal/README.md) |

### Test Suite

| Test | Target |
|---|---|
| `smoke_test` | Random reads and writes with partial strobes |
| `page_hit_test` | Back to back accesses inside one open row |
| `bank_conflict_test` | Alternating rows in one bank (PRE, ACT on every access) |
| `bank_parallel_test` | All 8 banks opened from idle, so tRRD and tFAW become the binding limits |
| `turnaround_test` | Read to write and write to read turnaround in one row |
| `refresh_stress_test` | Saturated write traffic that forces urgent refresh |
| `power_down_test` | Idle power down entry, wake on traffic and on refresh |
| `self_refresh_test` | Self refresh requested while traffic is in flight |
| `freq_change_test` | LPDDR4 MR13 FSP switch through self refresh, data retained |
| `full_random_test` | Random traffic with random power events |
| `corner_test` | Directed corners found by coverage analysis |
| `backpressure_test` | Heavy BREADY / RREADY backpressure, credit and FIFO limits |
| `all_features_test` | Every scenario in one simulation, used for merged coverage |

### Bug Injection

The scheduler has a `BUG_ID` parameter that injects known defects. Each one must be caught:

| BUG_ID | Injected defect | UVM (Questa) | Formal |
|---|---|---|---|
| 1 | tRCD one cycle short | SVA `a_tRCD` | `a_trcd`, step 5 |
| 2 | tFAW not enforced | SVA `a_tFAW` | `a_tfaw`, step 11 |
| 3 | Refresh never forced | SVA `a_ref_postpone_max` | beyond bound |
| 4 | Row compare ignored (wrong row access) | Scoreboard `SB_ROW` | data path, not in timing harness |
| 5 | tXP not enforced after power down exit | SVA `a_tXP` | `a_txp`, step 10 |

---

## Getting Started

### Free tools

```bash
# Verilator smoke regression with bug injection (Verilator 5.x)
cd sim/smoke
make                      # one run, seed 1
SEEDS=10 ./regress.sh     # clean seeds plus every injected bug

# Compile check of the full UVM bench (slang)
pip install pyslang
git clone --depth 1 https://github.com/accellera-official/uvm-core.git
python scripts/elab_uvm.py uvm-core/src

# Formal (sv2v, yosys, SymbiYosys, z3)
cd formal
./run_formal.sh bmc
BUG=2 ./run_formal.sh cex   # negative control, must fail on a_tfaw
```

### Commercial simulators

```bash
cd sim/uvm
make questa  TEST=refresh_stress_test SEED=3
make vcs     TEST=self_refresh_test
make xrun    TEST=all_features_test
make regress SIM=questa SEEDS=2
make questa  TEST=bank_parallel_test BUG=2   # negative run
```

### Continuous integration

Every push runs RTL lint, the Verilator smoke regression with bug injection, UVM elaboration with slang, a formal negative control, and a depth 24 bounded model check.

---

## Repository Structure

```
rtl/              controller RTL and file list
tb/model/         behavioral DRAM model
tb/sva/           JEDEC protocol checker and bind file
tb/uvm/           interfaces, agents, environment, sequences, tests, top
tb/smoke/         Verilator smoke testbench
formal/           SymbiYosys harness for the scheduler
upf/              power intent (IEEE 1801)
sim/              Makefiles for Verilator and commercial simulators
scripts/          slang elaboration check
results/          regression, coverage and bug injection results
docs/             verification plan and design notes
```

---

## Design Assumptions

1. Each column command transfers one 64 bit AXI beat. Bus occupancy uses BL8 timing (4 clocks) for every turnaround rule.
2. 8 banks without bank groups, so tCCD_L/S and tRRD_L/S each collapse to one value.
3. Requests complete in order. Lookahead only opens or closes banks early.
4. Precharge power down only. Active power down is legal in JEDEC but not used.
5. The DRAM model is behavioral. A DFI to DDR4 pin adapter would allow a vendor model.
6. Frequency change is modeled as the MR13 FSP sequence inside self refresh. No PLL or PHY retraining.

## Limitations and Future Work

1. **Power aware simulation.** The UPF file has not been run through a power aware simulator.
2. **Unbounded formal proof.** Formal results are bounded to depth 24 with scaled timing and 4 banks. PDR did not converge within 5 minutes.
3. **Reset during self refresh.** Not exercised. The two uncovered FSM transitions are reset arcs.

## Documentation

| Document | Content |
|---|---|
| [docs/verification_plan.md](docs/verification_plan.md) | Feature to check to coverage to test mapping |
| [docs/design_notes.md](docs/design_notes.md) | Timing derivations, refresh policy, scoreboard ordering, power gating sequence |
| [results/verification_results.md](results/verification_results.md) | Regression tables, coverage closure, code coverage review, bug injection |
| [formal/README.md](formal/README.md) | Formal harness, assumptions, scaled configuration, results |

## Author

**Tharun Reddy Mopuru** · [GitHub](https://github.com/Tharunreddym)
