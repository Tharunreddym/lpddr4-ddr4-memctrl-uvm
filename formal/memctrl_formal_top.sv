// memctrl_formal_top.sv
// Formal harness for memctrl_sched (SymbiYosys).
//
// The scheduler is proven on its own. Its view of the request queue is free:
// any requests, in any order, to any bank and row (rows limited to 0..1), any
// mix of reads and writes, any read credit. pd_en, self refresh and MRW requests
// are free as well. So the properties hold for every request stream, not just
// the ones the AXI front end can produce. The AXI datapath is left out because
// its 64 bit FIFOs add state without adding command timing behavior.
//
// Assumptions only constrain what a legal environment must do:
//   * reset is low in the first cycle, then high
//   * the queue view is consistent: entry k valid implies entry k-1 valid,
//     q_empty matches entry 0, fe_quiet implies fe_idle
//   * sr_req and mrw_req follow the 4 phase handshake
//
// The checker rebuilds bank and power state from the command bus with small
// saturating counters ("cycles since event") and asserts every JEDEC rule the
// simulation checker covers. Timing values are the scaled MEMCTRL_FORMAL set.

module memctrl_formal_top
  import memctrl_pkg::*;
(
  input logic                  clk,
  input logic                  vld_in  [LA],
  input logic                  wr_in   [LA],
  input logic [BA_W-1:0]       bank_in [LA],
  input logic                  row_in  [LA],
  input logic                  last_in [LA],
  input logic                  fe_idle,
  input logic                  fe_quiet,
  input logic                  rd_credit_ok,
  input logic                  pd_en,
  input logic                  sr_req,
  input logic                  mrw_req,
  input logic [7:0]            mrw_addr,
  input logic [7:0]            mrw_data
);
  localparam int LA = 4;

  // ------------------------------------------------------------------
  // Reset
  // ------------------------------------------------------------------
  logic init = 1'b1;
  logic rst_n;
  always_ff @(posedge clk) init <= 1'b0;
  assign rst_n = !init;

  // ------------------------------------------------------------------
  // DUT: scheduler with a free queue view
  // ------------------------------------------------------------------
  req_t  entry     [LA];
  logic  entry_vld [LA];
  always_comb begin
    for (int k = 0; k < LA; k++) begin
      entry[k]       = '0;
      entry[k].is_wr = wr_in[k];
      entry[k].bank  = bank_in[k];
      entry[k].row   = ROW_W'(row_in[k]);
      entry[k].col   = '0;
      entry[k].last  = last_in[k];
      entry_vld[k]   = vld_in[k];
    end
  end
  wire q_empty = !vld_in[0];

  logic                  q_pop, fe_block, b_push, rinfo_push, rinfo_last;
  logic [AXI_ID_W-1:0]   b_push_id, rinfo_id;
  logic                  sr_ack, mrw_ack, fe_pwr_en, fe_iso_en, fe_rst_n;
  logic                  cke, wrdata_en;
  dram_cmd_e             cmd;
  logic [BA_W-1:0]       ba;
  logic [ROW_W-1:0]      row;
  logic [COL_W-1:0]      col;
  logic [7:0]            mr_addr_o, mr_data_o;
  logic [AXI_DATA_W-1:0] wrdata;
  logic [AXI_STRB_W-1:0] wrdata_mask;
  logic [3:0]            ref_pend;
  logic [2:0]            ctrl_state;

`ifndef BUG_ID
  `define BUG_ID 0
`endif

  memctrl_sched #(.LOOKAHEAD(LA), .BUG_ID(`BUG_ID)) dut (
    .clk, .rst_n,
    .entry, .entry_vld, .q_empty, .q_pop,
    .fe_idle, .fe_quiet, .rd_credit_ok, .fe_block,
    .b_push, .b_push_id, .rinfo_push, .rinfo_id, .rinfo_last,
    .pd_en, .sr_req, .sr_ack, .mrw_req, .mrw_addr, .mrw_data, .mrw_ack,
    .fe_pwr_en, .fe_iso_en, .fe_rst_n,
    .dram_cke(cke), .dram_cmd(cmd), .dram_ba(ba), .dram_row(row), .dram_col(col),
    .dram_mr_addr(mr_addr_o), .dram_mr_data(mr_data_o),
    .dram_wrdata_en(wrdata_en), .dram_wrdata(wrdata), .dram_wrdata_mask(wrdata_mask),
    .ref_pend, .ctrl_state
  );

  // ------------------------------------------------------------------
  // Environment assumptions
  // ------------------------------------------------------------------
  logic sr_req_q, sr_ack_q, mrw_req_q, mrw_ack_q;
  logic [7:0] mrw_addr_q, mrw_data_q;
  always_ff @(posedge clk) begin
    sr_req_q   <= sr_req;
    sr_ack_q   <= sr_ack;
    mrw_req_q  <= mrw_req;
    mrw_ack_q  <= mrw_ack;
    mrw_addr_q <= mrw_addr;
    mrw_data_q <= mrw_data;
  end

  always_comb begin
    // Consistent queue view
    for (int k = 1; k < LA; k++) if (vld_in[k]) assume (vld_in[k-1]);
    if (fe_quiet) assume (fe_idle);
    if (init) begin
      assume (!sr_req);
      assume (!mrw_req);
    end
  end

  always_ff @(posedge clk) begin
    if (rst_n && !init) begin
      // 4 phase handshakes: hold the request until ack, do not re-raise until ack drops
      if (sr_req_q && !sr_ack_q)   assume (sr_req);
      if (!sr_req_q && sr_ack_q)   assume (!sr_req);
      if (mrw_req_q && !mrw_ack_q) assume (mrw_req && mrw_addr == mrw_addr_q && mrw_data == mrw_data_q);
      if (!mrw_req_q && mrw_ack_q) assume (!mrw_req);
    end
  end

  // ------------------------------------------------------------------
  // Checker state rebuilt from the command bus
  // ------------------------------------------------------------------
  localparam int CW  = 5;
  localparam logic [CW-1:0] SAT = '1;

  function automatic logic [CW-1:0] inc(input logic [CW-1:0] c);
    return (c == SAT) ? SAT : c + 1'b1;
  endfunction

  logic [NUM_BANKS-1:0] open;
  logic [CW-1:0] c_act [NUM_BANKS];
  logic [CW-1:0] c_pre [NUM_BANKS];
  logic [CW-1:0] c_rd  [NUM_BANKS];
  logic [CW-1:0] c_wr  [NUM_BANKS];
  logic [CW-1:0] c_act_any, c_rd_any, c_wr_any, c_ref, c_mrw, c_pdx, c_srx, c_pde, c_sre;
  logic [CW-1:0] faw_age [4];
  logic          in_pd, in_sr;
  logic [WL-1:0] wr_hist;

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
  wire is_valid_cmd = is_act || is_rd || is_wr || is_pre || is_prea || is_ref || is_mrw || is_sre || is_pde;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      open      <= '0;
      c_act_any <= SAT; c_rd_any <= SAT; c_wr_any <= SAT;
      c_ref     <= SAT; c_mrw    <= SAT; c_pdx    <= SAT; c_srx <= SAT;
      c_pde     <= SAT; c_sre    <= SAT;
      in_pd     <= 1'b0;
      in_sr     <= 1'b0;
      wr_hist   <= '0;
      for (int b = 0; b < NUM_BANKS; b++) begin
        c_act[b] <= SAT; c_pre[b] <= SAT; c_rd[b] <= SAT; c_wr[b] <= SAT;
      end
      for (int i = 0; i < 4; i++) faw_age[i] <= SAT;
    end else begin
      c_act_any <= is_act ? '0 : inc(c_act_any);
      c_rd_any  <= is_rd  ? '0 : inc(c_rd_any);
      c_wr_any  <= is_wr  ? '0 : inc(c_wr_any);
      c_ref     <= is_ref ? '0 : inc(c_ref);
      c_mrw     <= is_mrw ? '0 : inc(c_mrw);
      c_pdx     <= is_pdx ? '0 : inc(c_pdx);
      c_srx     <= is_srx ? '0 : inc(c_srx);
      c_pde     <= is_pde ? '0 : inc(c_pde);
      c_sre     <= is_sre ? '0 : inc(c_sre);
      for (int b = 0; b < NUM_BANKS; b++) begin
        c_act[b] <= (is_act && ba == BA_W'(b)) ? '0 : inc(c_act[b]);
        c_rd[b]  <= (is_rd  && ba == BA_W'(b)) ? '0 : inc(c_rd[b]);
        c_wr[b]  <= (is_wr  && ba == BA_W'(b)) ? '0 : inc(c_wr[b]);
        if (((is_pre && ba == BA_W'(b)) || is_prea) && open[b]) begin
          c_pre[b] <= '0;
          open[b]  <= 1'b0;
        end else begin
          c_pre[b] <= inc(c_pre[b]);
        end
      end
      if (is_act) open[ba] <= 1'b1;
      if (is_act) begin
        faw_age[0] <= inc(faw_age[1]);
        faw_age[1] <= inc(faw_age[2]);
        faw_age[2] <= inc(faw_age[3]);
        faw_age[3] <= '0;
      end else begin
        for (int i = 0; i < 4; i++) faw_age[i] <= inc(faw_age[i]);
      end
      if (is_pde) in_pd <= 1'b1;
      if (is_pdx) in_pd <= 1'b0;
      if (is_sre) in_sr <= 1'b1;
      if (is_srx) in_sr <= 1'b0;
      wr_hist <= {wr_hist[WL-2:0], is_wr};
    end
  end

  // Distance in cycles to the last event is counter + 1, so "at least T cycles" is counter >= T-1
  function automatic logic ok(input logic [CW-1:0] c, input int t);
    return int'(c) >= t - 1;
  endfunction

  logic any_open, any_trp, bad_pre;
  always_comb begin
    any_open = |open;
    any_trp  = 1'b0;
    bad_pre  = 1'b0;
    for (int b = 0; b < NUM_BANKS; b++) begin
      if (!ok(c_pre[b], T_RP)) any_trp = 1'b1;
      if (((is_pre && ba == BA_W'(b)) || is_prea) && open[b] &&
          (!ok(c_act[b], T_RAS) || !ok(c_rd[b], T_RTP) || !ok(c_wr[b], T_WR2PRE)))
        bad_pre = 1'b1;
    end
  end

  // ------------------------------------------------------------------
  // Properties
  // ------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst_n) begin
      // ACT
      if (is_act) begin
        a_act_open:  assert (!open[ba]);
        a_trc:       assert (ok(c_act[ba], T_RC));
        a_trp:       assert (ok(c_pre[ba], T_RP));
        a_trrd:      assert (ok(c_act_any, T_RRD));
        a_tfaw:      assert (ok(faw_age[0], T_FAW));
      end
      // RD / WR
      if (is_rd || is_wr) begin
        a_col_open:  assert (open[ba]);
        a_trcd:      assert (ok(c_act[ba], T_RCD));
      end
      if (is_rd) begin
        a_tccd_rd:   assert (ok(c_rd_any, T_CCD));
        a_twtr:      assert (ok(c_wr_any, T_WR2RD));
      end
      if (is_wr) begin
        a_tccd_wr:   assert (ok(c_wr_any, T_CCD));
        a_trtw:      assert (ok(c_rd_any, T_RTW));
      end
      // PRE / PREA: tRAS, tRTP, tWR
      a_pre:         assert (!bad_pre);
      // REF
      if (is_ref) begin
        a_ref_open:  assert (!any_open);
        a_ref_trp:   assert (!any_trp);
      end
      // Recovery windows
      if (is_valid_cmd) begin
        a_trfc:      assert (ok(c_ref, T_RFC));
        a_txp:       assert (ok(c_pdx, T_XP));
        a_txs:       assert (ok(c_srx, T_XS));
        if (!is_mrw) a_tmod: assert (ok(c_mrw, T_MOD));
      end
      if (is_mrw)    a_tmrd: assert (ok(c_mrw, T_MRD));
      // Low power entry and MRW
      if (is_sre || is_pde || is_mrw) begin
        a_lp_open:   assert (!any_open);
        a_lp_trp:    assert (!any_trp);
      end
      if (is_sre || is_pde) begin
        a_lp_rd:     assert (ok(c_rd_any, T_RD_QUIET));
        a_lp_wr:     assert (ok(c_wr_any, T_WR_QUIET));
        a_lp_nest:   assert (!in_pd && !in_sr);
      end
      // Power states
      if (in_pd)     a_cmd_in_pd: assert (cmd == CMD_NOP || is_pdx);
      if (in_sr)     a_cmd_in_sr: assert (cmd == CMD_NOP || is_srx);
      if (is_pdx)    a_pdx: assert (in_pd && ok(c_pde, T_CKE));
      if (is_srx)    a_srx: assert (in_sr && ok(c_sre, T_CKESR));
      if (in_pd || in_sr) a_cke_low: assert (!cke || is_pdx || is_srx);
      // Write data exactly WL cycles after WR
      a_wrdata:      assert (wrdata_en == wr_hist[WL-1]);
      // Refresh never postponed more than 8 times
      a_ref_pend:    assert (ref_pend <= 4'(REF_MAX_POSTPONE));
      // Power gating order
      a_pg_iso:      assert (fe_pwr_en || fe_iso_en);
      a_pg_sr:       assert (fe_pwr_en || in_sr);
      // Front end is held in reset whenever its power is off
      if (!fe_pwr_en) a_pg_rst: assert (!fe_rst_n);
      // Front end is blocked whenever it is isolated
      if (fe_iso_en)  a_iso_block: assert (fe_block);
      // Self refresh handshake matches the device state
      a_sr_ack:      assert (sr_ack == ((in_sr && !is_srx) || is_sre));
    end
  end

  // ------------------------------------------------------------------
  // Cover points: show the interesting states are reachable
  // ------------------------------------------------------------------
  always_ff @(posedge clk) begin
    if (rst_n) begin
      cv_act_c:       cover (is_act);
      cv_page_hit:    cover (is_rd && c_act[ba] > CW'(T_RCD));
      cv_pop_last_wr: cover (b_push);
      cv_conflict:    cover (is_pre && open[ba]);
      cv_faw_limit:   cover (is_act && int'(faw_age[0]) == T_FAW - 1);
      cv_trrd_limit:  cover (is_act && int'(c_act_any) == T_RRD - 1);
      cv_wr2rd:       cover (is_rd && int'(c_wr_any) == T_WR2RD - 1);
      cv_rd2wr:       cover (is_wr && int'(c_rd_any) == T_RTW - 1);
      cv_ref:         cover (is_ref);
      cv_ref_urgent:  cover (is_ref && ref_pend >= 4'(REF_URGENT - 1));
      cv_pde:         cover (is_pde);
      cv_pdx:         cover (is_pdx);
      cv_sre:         cover (is_sre);
      cv_pg_off:      cover (!fe_pwr_en);
      cv_srx:         cover (is_srx);
      cv_mrw:         cover (is_mrw);
    end
  end

endmodule
