# Design Notes

Short answers to the questions a reviewer will ask.

## Timing derivations

| Rule | Value (cycles) | Why |
|---|---|---|
| RD to WR (tRTW) | RL + BURST + 2 - WL = 8 | Read data must clear the bus, plus 2 cycles of turnaround, before write data starts WL later |
| WR to RD | WL + BURST + tWTR = 19 | tWTR counts from the end of write data, which ends WL + BURST after the WR |
| WR to PRE | WL + BURST + tWR = 25 | Write recovery counts from the end of write data |
| RD to PRE | tRTP = 6 | |
| RD to PDE / SRE | RL + BURST + 1 = 16 | Read data must be back before CKE drops |
| WR to PDE / SRE | WL + BURST + tWR = 25 | Write must be recovered before CKE drops |

## Why tFAW matters

tFAW limits current draw. With tRRD = 4 and tFAW = 20, four ACTs at tRRD spacing take 12 cycles, so the fifth ACT has to wait until cycle 20 instead of 16. The scheduler keeps a 4 slot ring of countdowns. A new ACT is legal only when the slot it will overwrite (the ACT from 4 activations ago) has expired.

The smoke test proves tFAW is reachable. It closes every bank through idle power down, then sends single beat writes to all 8 banks back to back. 24 ACTs in seed 1 land exactly on the tFAW limit. Without that phase, BUG_ID 2 (tFAW ignored) went undetected. That hole was found by the bug injection run.

## Refresh policy

JEDEC allows up to 8 postponed REF commands. The controller refreshes when the queue is empty, or when 4 are pending (urgent). Urgent refresh stops new commands, waits for tRAS / tWR / tRTP on every open bank, issues PREA, waits tRP, then REF, then tRFC. Self refresh clears the pending count because the device refreshes itself.

## Scoreboard ordering

The front end accepts one burst at a time and the scheduler serves beats in order. So the order in which AW/W and AR are accepted on AXI is the execution order. The scoreboard updates its reference memory at the last W beat and snapshots expected read data at AR acceptance. A read accepted before a later write returns old data, and the scoreboard expects old data. Updating on B instead would break as soon as BREADY is held low.

## Power gating

The front end domain holds only the request queue and AXI state. Self refresh entry waits for the queue and every B and R response to drain, so the domain is empty when it turns off. That is why no retention is needed. The scheduler drives the sequence:

1. SRE issued, controller in self refresh
2. `fe_iso_en` high (clamp outputs)
3. `fe_pwr_en` low, `fe_rst_n` low
4. On exit request: `fe_pwr_en` high, wait PG_SETTLE cycles in reset
5. `fe_rst_n` high, `fe_iso_en` low
6. SRX, then tXS before any command

`q_empty`, `fe_idle` and `fe_quiet` clamp to 1 so the scheduler sees an idle front end while isolated.

## Known limits

See the Simplifications section of the README.
