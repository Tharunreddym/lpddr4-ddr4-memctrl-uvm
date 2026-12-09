# Verification Plan

Each feature maps to the check that proves it and the stimulus that reaches it.

| # | Feature | Check | Coverage | Stimulus |
|---|---|---|---|---|
| 1 | AXI write and read data integrity, byte strobes | Scoreboard data layer (`SB_RD_DATA`) | `cg_axi` len x dir, partial strobes | `smoke_test`, `full_random_test` |
| 2 | In order completion, RID/BID/RLAST | Scoreboard `SB_RD_ORDER`, AXI monitor, DUT `a_wlast` | | all tests |
| 3 | Every beat reaches the DRAM bus once, in order, to the correct bank and column | Scoreboard command layer (`SB_CMD`) | | all tests |
| 4 | Column access only to the correct open row | Scoreboard `SB_ROW`, SVA `a_col_to_closed` | `cg_access` hit/miss/conflict | `page_hit_test`, `bank_conflict_test` |
| 5 | ACT rules: tRC, tRP, tRRD, tFAW, no ACT to open bank | SVA `a_tRC a_tRP a_tRRD a_tFAW a_act_to_open_bank` | `c_act_at_tRRD c_act_at_tFAW` | `bank_parallel_test` |
| 6 | Column rules: tRCD, tCCD, tWTR, tRTW | SVA `a_tRCD a_tCCD a_tWTR a_tRTW` | `cg_turn`, `c_rd_at_tRCD c_rd_after_wr c_wr_after_rd` | `turnaround_test` |
| 7 | Precharge rules: tRAS, tRTP, tWR | SVA `a_tRAS a_tRTP a_tWR` | `c_pre_conflict c_prea` | `bank_conflict_test` |
| 8 | Write data exactly WL after WR | SVA `a_wrdata_at_WL`, DRAM model | | all tests |
| 9 | Refresh: banks closed, tRP before REF, tRFC after, never more than 8 postponed, gap limit | SVA `a_ref_open_bank a_ref_tRP a_tRFC a_ref_postpone_max a_ref_gap_max` | `cg_refresh` idle vs urgent, `c_ref_urgent` | `refresh_stress_test` |
| 10 | Precharge power down: entry conditions, tCKE, tXP, no commands while down, wake on traffic and on refresh | SVA `a_lp_* a_tCKE a_tXP a_cmd_in_pd a_cke_low_in_lp` | `c_pde c_pdx`, `cg_cmd` transitions | `power_down_test` |
| 11 | Self refresh: drain, banks closed, data bus quiet, tCKESR, tXS, ack matches state | SVA `a_lp_* a_tCKESR a_tXS a_cmd_in_sr a_sr_ack_state`, `lp_if` handshake rules | `c_sre c_srx` | `self_refresh_test` |
| 12 | Front end power gating order | SVA `a_pwr_off_needs_iso a_iso_before_pwr_off a_pwr_before_iso_off a_pwr_off_only_in_sr a_iso_quiet_axi` | `c_fe_power_off` | `self_refresh_test`, `freq_change_test` |
| 13 | MRW: banks closed, tMRD, tMOD, value on bus equals request | SVA `a_tMRD a_tMOD`, scoreboard `SB_MRW` | `cg_lp` MR13 FSP0 / FSP1 | `freq_change_test` |
| 14 | Data survives refresh, power down, self refresh, FSP switch | Scoreboard read back | | `freq_change_test`, `self_refresh_test` |

## Negative testing

`BUG_ID` in `memctrl_sched` injects 5 known defects. Each must fail at least one check. See the README table.

## Closure criteria

1. All tests pass on 5 seeds or more with zero UVM errors and zero model errors.
2. All 19 SVA cover properties hit.
3. Functional coverage 100% after reviewed exclusions, or each hole explained.
4. Each injected bug detected.
