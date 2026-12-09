// dram_protocol_checker.sv
// JEDEC style timing and low power checker for the controller's DRAM command bus.
// Independent of controller internals: it rebuilds bank state from the bus.
//
// Style: each rule computes a violation flag from the current command and the
// timestamps of earlier commands, and a concurrent assertion requires the flag to be low.
// Timestamps hold the cycle number of the last command of each kind.
//
// Bind it to memctrl_top with tb/sva/memctrl_bind.sv.

`include "memctrl_report.svh"

module dram_protocol_checker
  import memctrl_pkg::*;
(
  input  logic             clk,
  input  logic             rst_n,
  input  logic             cke,
  input  dram_cmd_e        cmd,
  input  logic [BA_W-1:0]  ba,
  input  logic             wrdata_en,
  input  logic [3:0]       ref_pend,
  input  logic             sr_req,
  input  logic             sr_ack,
  input  logic             mrw_req,
  input  logic             mrw_ack,
  input  logic             fe_pwr_en,
  input  logic             fe_iso_en,
  input  logic             awready,
  input  logic             arready,
  input  logic             wready,
  input  logic             bvalid,
  input  logic             rvalid
);

  localparam longint NEVER = -1_000_000;

  // Action blocks run after the clock edge, so messages print the sampled values
  function automatic string cmd_name(dram_cmd_e c);
    return c.name();
  endfunction

  longint cyc;
  longint last_act [NUM_BANKS];
  longint last_pre [NUM_BANKS];
  longint last_rd  [NUM_BANKS];
  longint last_wr  [NUM_BANKS];
  longint act_hist [4];
  longint last_act_any, last_rd_any, last_wr_any;
  longint last_ref, last_mrw, last_pdx, last_srx, last_pde, last_sre;
  longint ref_gap;
  logic   open [NUM_BANKS];
  logic   in_pd, in_sr;
  logic   wr_hist [WL+1];

  wire is_act  = (cmd == CMD_ACT);
  wire is_rd   = (cmd == CMD_RD);
  wire is_wr   = (cmd == CMD_WR);
  wire is_pre  = (cmd == CMD_PRE);
  wire is_prea = (cmd == CMD_PREA);
  wire is_ref  = (cmd == CMD_REF);
  wire is_mrw  = (cmd == CMD_MRW);
  wire is_sre  = (cmd == CMD_SRE);
  wire is_srx  = (cmd == CMD_SRX);
  wire is_pde  = (cmd == CMD_PDE);
  wire is_pdx  = (cmd == CMD_PDX);

  // Commands that need the device out of REF / MRW / PD exit / SR exit recovery
  wire is_valid_cmd = is_act || is_rd || is_wr || is_pre || is_prea || is_ref ||
                      is_mrw || is_sre || is_pde;

  // ------------------------------------------------------------------
  // Violation flags
  // ------------------------------------------------------------------
  logic v_act_open, v_trc, v_trp, v_trrd, v_tfaw;
  logic v_col_closed, v_trcd, v_tccd, v_twtr, v_trtw;
  logic v_tras, v_trtp, v_twr;
  logic v_ref_open, v_ref_trp, v_trfc, v_tmod, v_tmrd, v_txp, v_txs;
  logic v_lp_open, v_lp_trp, v_lp_rd_quiet, v_lp_wr_quiet;
  logic v_cmd_in_pd, v_cmd_in_sr, v_tcke, v_tckesr, v_pdx_state, v_srx_state;
  logic v_wrdata;

  function automatic logic pre_bank_bad(input int b);
    return open[b] && ((cyc - last_act[b] < T_RAS) ||
                       (cyc - last_rd[b]  < T_RTP) ||
                       (cyc - last_wr[b]  < T_WR2PRE));
  endfunction

  always_comb begin
    logic any_open, any_trp, bad_tras, bad_trtp, bad_twr;
    any_open = 1'b0;
    any_trp  = 1'b0;
    bad_tras = 1'b0;
    bad_trtp = 1'b0;
    bad_twr  = 1'b0;
    for (int b = 0; b < NUM_BANKS; b++) begin
      if (open[b]) any_open = 1'b1;
      if (cyc - last_pre[b] < T_RP) any_trp = 1'b1;
      if ((is_pre && b == int'(ba)) || is_prea) begin
        if (open[b] && cyc - last_act[b] < T_RAS)    bad_tras = 1'b1;
        if (open[b] && cyc - last_rd[b]  < T_RTP)    bad_trtp = 1'b1;
        if (open[b] && cyc - last_wr[b]  < T_WR2PRE) bad_twr  = 1'b1;
      end
    end

    // ACT
    v_act_open = is_act && open[ba];
    v_trc      = is_act && (cyc - last_act[ba] < T_RC);
    v_trp      = is_act && (cyc - last_pre[ba] < T_RP);
    v_trrd     = is_act && (cyc - last_act_any < T_RRD);
    v_tfaw     = is_act && (cyc - act_hist[0] < T_FAW);

    // RD / WR
    v_col_closed = (is_rd || is_wr) && !open[ba];
    v_trcd       = (is_rd || is_wr) && (cyc - last_act[ba] < T_RCD);
    v_tccd       = (is_rd && (cyc - last_rd_any < T_CCD)) || (is_wr && (cyc - last_wr_any < T_CCD));
    v_twtr       = is_rd && (cyc - last_wr_any < T_WR2RD);
    v_trtw       = is_wr && (cyc - last_rd_any < T_RTW);

    // PRE / PREA
    v_tras = bad_tras;
    v_trtp = bad_trtp;
    v_twr  = bad_twr;

    // REF
    v_ref_open = is_ref && any_open;
    v_ref_trp  = is_ref && any_trp;

    // Recovery windows that block every valid command
    v_trfc = is_valid_cmd && (cyc - last_ref < T_RFC);
    v_tmod = is_valid_cmd && !is_mrw && (cyc - last_mrw < T_MOD);
    v_tmrd = is_mrw && (cyc - last_mrw < T_MRD);
    v_txp  = is_valid_cmd && (cyc - last_pdx < T_XP);
    v_txs  = is_valid_cmd && (cyc - last_srx < T_XS);

    // Low power entry and MRW need all banks precharged and idle data bus
    v_lp_open     = (is_sre || is_pde || is_mrw) && any_open;
    v_lp_trp      = (is_sre || is_pde || is_mrw) && any_trp;
    v_lp_rd_quiet = (is_sre || is_pde) && (cyc - last_rd_any < T_RD_QUIET);
    v_lp_wr_quiet = (is_sre || is_pde) && (cyc - last_wr_any < T_WR_QUIET);

    // Power state rules
    v_cmd_in_pd = in_pd && !(cmd == CMD_NOP || is_pdx);
    v_cmd_in_sr = in_sr && !(cmd == CMD_NOP || is_srx);
    v_tcke      = is_pdx && (cyc - last_pde < T_CKE);
    v_tckesr    = is_srx && (cyc - last_sre < T_CKESR);
    v_pdx_state = is_pdx && !in_pd;
    v_srx_state = is_srx && !in_sr;

    // Write data exactly WL cycles after WR
    v_wrdata = (wrdata_en != wr_hist[WL-1]);  // wr_hist[k] holds the WR flag from k+1 cycles ago
  end

  // ------------------------------------------------------------------
  // Shadow state
  // ------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cyc          <= 0;
      last_act_any <= NEVER;
      last_rd_any  <= NEVER;
      last_wr_any  <= NEVER;
      last_ref     <= NEVER;
      last_mrw     <= NEVER;
      last_pdx     <= NEVER;
      last_srx     <= NEVER;
      last_pde     <= NEVER;
      last_sre     <= NEVER;
      ref_gap      <= 0;
      in_pd        <= 1'b0;
      in_sr        <= 1'b0;
      for (int b = 0; b < NUM_BANKS; b++) begin
        last_act[b] <= NEVER;
        last_pre[b] <= NEVER;
        last_rd[b]  <= NEVER;
        last_wr[b]  <= NEVER;
        open[b]     <= 1'b0;
      end
      for (int i = 0; i < 4; i++)  act_hist[i] <= NEVER;
      for (int i = 0; i <= WL; i++) wr_hist[i] <= 1'b0;
    end else begin
      cyc <= cyc + 1;

      if (is_act) begin
        last_act[ba] <= cyc;
        last_act_any <= cyc;
        open[ba]     <= 1'b1;
        act_hist[0]  <= act_hist[1];
        act_hist[1]  <= act_hist[2];
        act_hist[2]  <= act_hist[3];
        act_hist[3]  <= cyc;
      end
      if (is_rd) begin last_rd[ba] <= cyc; last_rd_any <= cyc; end
      if (is_wr) begin last_wr[ba] <= cyc; last_wr_any <= cyc; end
      if (is_pre && open[ba]) begin last_pre[ba] <= cyc; open[ba] <= 1'b0; end
      if (is_prea) begin
        for (int b = 0; b < NUM_BANKS; b++)
          if (open[b]) begin last_pre[b] <= cyc; open[b] <= 1'b0; end
      end
      if (is_ref) last_ref <= cyc;
      if (is_mrw) last_mrw <= cyc;
      if (is_pde) begin last_pde <= cyc; in_pd <= 1'b1; end
      if (is_pdx) begin last_pdx <= cyc; in_pd <= 1'b0; end
      if (is_sre) begin last_sre <= cyc; in_sr <= 1'b1; end
      if (is_srx) begin last_srx <= cyc; in_sr <= 1'b0; end

      // Refresh gap counter, paused in self refresh
      if (is_ref || in_sr || is_sre) ref_gap <= 0;
      else                            ref_gap <= ref_gap + 1;

      wr_hist[0] <= is_wr;
      for (int i = 1; i <= WL; i++) wr_hist[i] <= wr_hist[i-1];
    end
  end

  // ------------------------------------------------------------------
  // Assertions
  // ------------------------------------------------------------------
  `define CHK(LBL, FLAG) \
    LBL: assert property (@(posedge clk) disable iff (!rst_n) !(FLAG)) \
      else `MC_ERROR("DRAM_CHK", $sformatf("cycle %0d: %s violated (cmd=%s bank=%0d)", $sampled(cyc), `"LBL`", cmd_name($sampled(cmd)), $sampled(ba)))

  `CHK(a_act_to_open_bank, v_act_open)
  `CHK(a_tRC,              v_trc)
  `CHK(a_tRP,              v_trp)
  `CHK(a_tRRD,             v_trrd)
  `CHK(a_tFAW,             v_tfaw)
  `CHK(a_col_to_closed,    v_col_closed)
  `CHK(a_tRCD,             v_trcd)
  `CHK(a_tCCD,             v_tccd)
  `CHK(a_tWTR,             v_twtr)
  `CHK(a_tRTW,             v_trtw)
  `CHK(a_tRAS,             v_tras)
  `CHK(a_tRTP,             v_trtp)
  `CHK(a_tWR,              v_twr)
  `CHK(a_ref_open_bank,    v_ref_open)
  `CHK(a_ref_tRP,          v_ref_trp)
  `CHK(a_tRFC,             v_trfc)
  `CHK(a_tMOD,             v_tmod)
  `CHK(a_tMRD,             v_tmrd)
  `CHK(a_tXP,              v_txp)
  `CHK(a_tXS,              v_txs)
  `CHK(a_lp_open_bank,     v_lp_open)
  `CHK(a_lp_tRP,           v_lp_trp)
  `CHK(a_lp_rd_quiet,      v_lp_rd_quiet)
  `CHK(a_lp_wr_quiet,      v_lp_wr_quiet)
  `CHK(a_cmd_in_pd,        v_cmd_in_pd)
  `CHK(a_cmd_in_sr,        v_cmd_in_sr)
  `CHK(a_tCKE,             v_tcke)
  `CHK(a_tCKESR,           v_tckesr)
  `CHK(a_pdx_state,        v_pdx_state)
  `CHK(a_srx_state,        v_srx_state)
  `CHK(a_wrdata_at_WL,     v_wrdata)

  // Refresh: never more than 8 postponed, never a gap above 9 x tREFI outside self refresh
  `CHK(a_ref_postpone_max, ref_pend > 4'(REF_MAX_POSTPONE))
  `CHK(a_ref_gap_max,      ref_gap > longint'((REF_MAX_POSTPONE + 1) * T_REFI))

  // CKE matches the power state
  `CHK(a_cke_low_in_lp,    (in_pd || in_sr) && cke && !(is_pdx || is_srx))

  // Self refresh handshake: ack high exactly while the device is in self refresh
  `CHK(a_sr_ack_state,     sr_ack != ((in_sr && !is_srx) || is_sre))

  // Front end power gating sequence
  `CHK(a_pwr_off_needs_iso, !fe_pwr_en && !fe_iso_en)
  `CHK(a_pwr_off_only_in_sr, !fe_pwr_en && !in_sr)
  `CHK(a_iso_quiet_axi,    fe_iso_en && (awready || arready || wready || bvalid || rvalid))

  `undef CHK

  // Power is removed only one cycle or more after isolation is on
  a_iso_before_pwr_off: assert property (@(posedge clk) disable iff (!rst_n)
                          $fell(fe_pwr_en) |-> $past(fe_iso_en))
                        else `MC_ERROR("DRAM_CHK", "power switched off without isolation first")
  // Isolation is removed only after power has been back on for at least one cycle
  a_pwr_before_iso_off: assert property (@(posedge clk) disable iff (!rst_n)
                          $fell(fe_iso_en) |-> $past(fe_pwr_en))
                        else `MC_ERROR("DRAM_CHK", "isolation released before power was restored")

  // ------------------------------------------------------------------
  // Cover points (corner cases the tests should hit)
  // ------------------------------------------------------------------
  c_act:            cover property (@(posedge clk) disable iff (!rst_n) is_act);
  c_rd_at_tRCD:     cover property (@(posedge clk) disable iff (!rst_n) is_rd && (cyc - last_act[ba] == T_RCD));
  c_wr_at_tRCD:     cover property (@(posedge clk) disable iff (!rst_n) is_wr && (cyc - last_act[ba] == T_RCD));
  c_rd_at_tCCD:     cover property (@(posedge clk) disable iff (!rst_n) is_rd && (cyc - last_rd_any == T_CCD));
  c_wr_at_tCCD:     cover property (@(posedge clk) disable iff (!rst_n) is_wr && (cyc - last_wr_any == T_CCD));
  c_rd_after_wr:    cover property (@(posedge clk) disable iff (!rst_n) is_rd && (cyc - last_wr_any == T_WR2RD));
  c_wr_after_rd:    cover property (@(posedge clk) disable iff (!rst_n) is_wr && (cyc - last_rd_any == T_RTW));
  c_act_at_tRRD:    cover property (@(posedge clk) disable iff (!rst_n) is_act && (cyc - last_act_any == T_RRD));
  c_act_at_tFAW:    cover property (@(posedge clk) disable iff (!rst_n) is_act && (cyc - act_hist[0] == T_FAW));
  c_pre_conflict:   cover property (@(posedge clk) disable iff (!rst_n) is_pre && open[ba]);
  c_prea:           cover property (@(posedge clk) disable iff (!rst_n) is_prea);
  c_ref:            cover property (@(posedge clk) disable iff (!rst_n) is_ref);
  c_ref_urgent:     cover property (@(posedge clk) disable iff (!rst_n) is_ref && $past(ref_pend) >= 4'(REF_URGENT));
  c_pde:            cover property (@(posedge clk) disable iff (!rst_n) is_pde);
  c_pdx:            cover property (@(posedge clk) disable iff (!rst_n) is_pdx);
  c_sre:            cover property (@(posedge clk) disable iff (!rst_n) is_sre);
  c_srx:            cover property (@(posedge clk) disable iff (!rst_n) is_srx);
  c_mrw:            cover property (@(posedge clk) disable iff (!rst_n) is_mrw);
  c_fe_power_off:   cover property (@(posedge clk) disable iff (!rst_n) !fe_pwr_en);

endmodule
