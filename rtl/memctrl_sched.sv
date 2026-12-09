// memctrl_sched.sv
// Command scheduler, bank state machine, timing engine, refresh engine and
// low power controller (power down, self refresh, mode register write, front end power gating).
//
// Policy
//  * Open page. Column commands leave in order from the queue head.
//  * The first LOOKAHEAD queue entries may ACT an idle bank or PRE a conflicting bank early,
//    when no older entry in the window targets the same bank. This creates bank parallelism
//    so tRRD and tFAW actually matter.
//  * Refresh is postponed while traffic is present, up to REF_URGENT pending refreshes.
//    At REF_URGENT the scheduler stops new work, closes all banks and refreshes.
//  * Power down (precharge power down only) after PD_IDLE_CYC idle cycles when pd_en is set.
//  * Self refresh and MRW use a 4 phase req/ack handshake. The scheduler blocks the front end,
//    drains the queue, waits for every AXI response, closes banks, then issues SRE or MRW.
//  * In self refresh the AXI front end power domain is isolated, then switched off and held
//    in reset. On exit: power on, settle, release reset, remove isolation, then SRX.
//
// Timers are countdown counters. A command that needs N cycles after event E loads N-1 when E
// is issued, and the command is legal again when the counter reads zero.
//
// BUG_ID injects a known defect for negative testing of the checkers (0 = clean design).
//   1: tRCD one cycle short      2: tFAW ignored          3: refresh never urgent
//   4: row compare ignored       5: tXP ignored after PDX

module memctrl_sched
  import memctrl_pkg::*;
#(
  parameter int LOOKAHEAD = 4,
  parameter int PG_EN     = 1,
  parameter int BUG_ID    = 0
) (
  input  logic                  clk,
  input  logic                  rst_n,

  // Request queue view
  input  req_t                  entry     [LOOKAHEAD],
  input  logic                  entry_vld [LOOKAHEAD],
  input  logic                  q_empty,
  output logic                  q_pop,

  // Front end status and control
  input  logic                  fe_idle,
  input  logic                  fe_quiet,
  input  logic                  rd_credit_ok,
  output logic                  fe_block,
  output logic                  b_push,
  output logic [AXI_ID_W-1:0]   b_push_id,
  output logic                  rinfo_push,
  output logic [AXI_ID_W-1:0]   rinfo_id,
  output logic                  rinfo_last,

  // Low power control (from a PMU or the testbench)
  input  logic                  pd_en,
  input  logic                  sr_req,
  output logic                  sr_ack,
  input  logic                  mrw_req,
  input  logic [7:0]            mrw_addr,
  input  logic [7:0]            mrw_data,
  output logic                  mrw_ack,

  // Front end power domain control (see upf/memctrl.upf)
  output logic                  fe_pwr_en,
  output logic                  fe_iso_en,
  output logic                  fe_rst_n,

  // DRAM command and write data bus (DFI style, 1:1 clock)
  output logic                  dram_cke,
  output dram_cmd_e             dram_cmd,
  output logic [BA_W-1:0]       dram_ba,
  output logic [ROW_W-1:0]      dram_row,
  output logic [COL_W-1:0]      dram_col,
  output logic [7:0]            dram_mr_addr,
  output logic [7:0]            dram_mr_data,
  output logic                  dram_wrdata_en,
  output logic [AXI_DATA_W-1:0] dram_wrdata,
  output logic [AXI_STRB_W-1:0] dram_wrdata_mask,

  // Status for coverage and debug
  output logic [3:0]            ref_pend,
  output logic [2:0]            ctrl_state
);

  localparam int TW = 10;

  typedef enum logic [2:0] {ST_NORMAL = 3'd0, ST_PD = 3'd1, ST_SR = 3'd2} st_e;
  st_e state;
  assign ctrl_state = state;

  typedef enum logic [1:0] {PG_ON, PG_ISO, PG_OFF, PG_WAKE} pg_e;
  pg_e pg_state;
  logic [3:0] pg_cnt;

  // ------------------------------------------------------------------
  // Bank and timing state
  // ------------------------------------------------------------------
  logic [NUM_BANKS-1:0] open;
  logic [ROW_W-1:0]     open_row [NUM_BANKS];

  logic [TW-1:0] t_act  [NUM_BANKS];  // tRC, tRP  -> next ACT
  logic [TW-1:0] t_col  [NUM_BANKS];  // tRCD      -> next RD/WR
  logic [TW-1:0] t_pre  [NUM_BANKS];  // tRAS, tRTP, tWR -> next PRE
  logic [TW-1:0] t_idle [NUM_BANKS];  // tRP       -> REF / SRE / PDE / MRW
  logic [TW-1:0] t_rrd, t_rd, t_wr, t_gap, t_cke, t_quiet;
  logic [TW-1:0] faw_t [4];
  logic [1:0]    faw_ptr;

  logic [12:0]   refi_cnt;
  logic [7:0]    idle_cnt;

  // ------------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------------
  function automatic logic [TW-1:0] dec(input logic [TW-1:0] t);
    return (t == '0) ? '0 : t - 1'b1;
  endfunction

  function automatic logic [TW-1:0] load(input logic [TW-1:0] cur, input int n);
    logic [TW-1:0] d;
    logic [TW-1:0] v;
    d = dec(cur);
    v = (n > 0) ? TW'(n - 1) : '0;
    return (v > d) ? v : d;
  endfunction

  logic any_open, all_open_pre_ok, all_idle_ok;
  always_comb begin
    any_open        = |open;
    all_open_pre_ok = 1'b1;
    all_idle_ok     = 1'b1;
    for (int b = 0; b < NUM_BANKS; b++) begin
      if (open[b] && t_pre[b] != '0) all_open_pre_ok = 1'b0;
      if (t_idle[b] != '0)           all_idle_ok     = 1'b0;
    end
  end

  wire faw_ok = (BUG_ID == 2) ? 1'b1 : (faw_t[faw_ptr] == '0);

  function automatic logic act_ok(input logic [BA_W-1:0] b);
    return (t_act[b] == '0) && (t_rrd == '0) && faw_ok;
  endfunction

  wire sr_pend  = sr_req  && !sr_ack;
  wire mrw_pend = mrw_req && !mrw_ack;
  wire drain_req = sr_pend || mrw_pend;

  wire ref_go = (ref_pend != '0) &&
                (q_empty || ((BUG_ID != 3) && (ref_pend >= 4'(REF_URGENT))));

  wire pd_wake = !q_empty || !fe_idle || (ref_pend != '0) || sr_req || mrw_req || !pd_en;

  // ------------------------------------------------------------------
  // Command selection (one command per cycle)
  // ------------------------------------------------------------------
  dram_cmd_e        sel_cmd;
  logic [BA_W-1:0]  sel_ba;
  logic [ROW_W-1:0] sel_row;
  logic [COL_W-1:0] sel_col;
  logic             sel_col_pop;

  always_comb begin
    req_t             h;
    logic [BA_W-1:0]  b;
    logic             hit;
    logic             found;
    logic             used;
    logic [BA_W-1:0]  bk;

    sel_cmd     = CMD_NOP;
    sel_ba      = '0;
    sel_row     = '0;
    sel_col     = '0;
    sel_col_pop = 1'b0;
    found       = 1'b0;
    h           = entry[0];
    b           = h.bank;
    hit         = open[b] && ((BUG_ID == 4) || (open_row[b] == h.row));
    used        = 1'b0;
    bk          = '0;

    unique case (state)
      ST_NORMAL: begin
        if (t_gap == '0) begin
          if (ref_go) begin
            // Refresh: close everything, then REF
            if (any_open) begin
              if (all_open_pre_ok) sel_cmd = CMD_PREA;
            end else if (all_idle_ok) begin
              sel_cmd = CMD_REF;
            end
          end else if (drain_req && q_empty && fe_quiet) begin
            // Self refresh entry or MRW after a full drain
            if (any_open) begin
              if (all_open_pre_ok) sel_cmd = CMD_PREA;
            end else if (all_idle_ok && t_quiet == '0) begin
              sel_cmd = mrw_pend ? CMD_MRW : CMD_SRE;
            end
          end else if (!q_empty) begin
            // Head of queue
            if (hit) begin
              if (t_col[b] == '0 &&
                  (h.is_wr ? (t_wr == '0) : (t_rd == '0 && rd_credit_ok))) begin
                sel_cmd     = h.is_wr ? CMD_WR : CMD_RD;
                sel_ba      = b;
                sel_col     = h.col;
                sel_row     = h.row;
                sel_col_pop = 1'b1;
              end
            end else if (open[b]) begin
              if (t_pre[b] == '0) begin
                sel_cmd = CMD_PRE;
                sel_ba  = b;
              end
            end else if (act_ok(b)) begin
              sel_cmd = CMD_ACT;
              sel_ba  = b;
              sel_row = h.row;
            end

            // Lookahead bank preparation
            if (sel_cmd == CMD_NOP) begin
              for (int k = 1; k < LOOKAHEAD; k++) begin
                if (!found && entry_vld[k]) begin
                  bk   = entry[k].bank;
                  used = 1'b0;
                  for (int j = 0; j < k; j++)
                    if (entry_vld[j] && entry[j].bank == bk) used = 1'b1;
                  if (!used) begin
                    if (open[bk] && open_row[bk] != entry[k].row) begin
                      if (t_pre[bk] == '0) begin
                        sel_cmd = CMD_PRE;
                        sel_ba  = bk;
                        found   = 1'b1;
                      end
                    end else if (!open[bk]) begin
                      if (act_ok(bk)) begin
                        sel_cmd = CMD_ACT;
                        sel_ba  = bk;
                        sel_row = entry[k].row;
                        found   = 1'b1;
                      end
                    end
                  end
                end
              end
            end
          end else if (pd_en && fe_idle && !drain_req && idle_cnt >= 8'(PD_IDLE_CYC)) begin
            // Idle: close pages, then precharge power down
            if (any_open) begin
              if (all_open_pre_ok) sel_cmd = CMD_PREA;
            end else if (all_idle_ok && t_quiet == '0 && ref_pend == '0) begin
              sel_cmd = CMD_PDE;
            end
          end
        end
      end

      ST_PD: begin
        if (t_cke == '0 && pd_wake) sel_cmd = CMD_PDX;
      end

      ST_SR: begin
        if (t_cke == '0 && !sr_req && pg_state == PG_ON) sel_cmd = CMD_SRX;
      end

      default: ;
    endcase
  end

  // ------------------------------------------------------------------
  // Handshakes to the front end
  // ------------------------------------------------------------------
  assign q_pop      = sel_col_pop;
  assign rinfo_push = (sel_cmd == CMD_RD);
  assign rinfo_id   = entry[0].id;
  assign rinfo_last = entry[0].last;
  assign b_push     = (sel_cmd == CMD_WR) && entry[0].last;
  assign b_push_id  = entry[0].id;
  assign fe_block   = drain_req || (state == ST_SR) || (pg_state != PG_ON);

  // ------------------------------------------------------------------
  // Sequential state: timers, banks, refresh, low power
  // ------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state    <= ST_NORMAL;
      open     <= '0;
      t_rrd    <= '0;
      t_rd     <= '0;
      t_wr     <= '0;
      t_gap    <= '0;
      t_cke    <= '0;
      t_quiet  <= '0;
      faw_ptr  <= '0;
      refi_cnt <= '0;
      ref_pend <= '0;
      idle_cnt <= '0;
      sr_ack   <= 1'b0;
      mrw_ack  <= 1'b0;
      for (int i = 0; i < NUM_BANKS; i++) begin
        open_row[i] <= '0;
        t_act[i]    <= '0;
        t_col[i]    <= '0;
        t_pre[i]    <= '0;
        t_idle[i]   <= '0;
      end
      for (int i = 0; i < 4; i++) faw_t[i] <= '0;
    end else begin
      // Default countdown
      t_rrd   <= dec(t_rrd);
      t_rd    <= dec(t_rd);
      t_wr    <= dec(t_wr);
      t_gap   <= dec(t_gap);
      t_cke   <= dec(t_cke);
      t_quiet <= dec(t_quiet);
      for (int i = 0; i < NUM_BANKS; i++) begin
        t_act[i]  <= dec(t_act[i]);
        t_col[i]  <= dec(t_col[i]);
        t_pre[i]  <= dec(t_pre[i]);
        t_idle[i] <= dec(t_idle[i]);
      end
      for (int i = 0; i < 4; i++) faw_t[i] <= dec(faw_t[i]);

      unique case (sel_cmd)
        CMD_ACT: begin
          open[sel_ba]     <= 1'b1;
          open_row[sel_ba] <= sel_row;
          t_col[sel_ba]    <= load(t_col[sel_ba], (BUG_ID == 1) ? T_RCD - 1 : T_RCD);
          t_pre[sel_ba]    <= load(t_pre[sel_ba], T_RAS);
          t_act[sel_ba]    <= load(t_act[sel_ba], T_RC);
          t_rrd            <= load(t_rrd, T_RRD);
          faw_t[faw_ptr]   <= load(faw_t[faw_ptr], T_FAW);
          faw_ptr          <= faw_ptr + 1'b1;
        end
        CMD_RD: begin
          t_rd          <= load(t_rd, T_CCD);
          t_wr          <= load(t_wr, T_RTW);
          t_pre[sel_ba] <= load(t_pre[sel_ba], T_RTP);
          t_quiet       <= load(t_quiet, T_RD_QUIET);
        end
        CMD_WR: begin
          t_wr          <= load(t_wr, T_CCD);
          t_rd          <= load(t_rd, T_WR2RD);
          t_pre[sel_ba] <= load(t_pre[sel_ba], T_WR2PRE);
          t_quiet       <= load(t_quiet, T_WR_QUIET);
        end
        CMD_PRE: begin
          open[sel_ba]   <= 1'b0;
          t_act[sel_ba]  <= load(t_act[sel_ba], T_RP);
          t_idle[sel_ba] <= load(t_idle[sel_ba], T_RP);
        end
        CMD_PREA: begin
          open <= '0;
          for (int i = 0; i < NUM_BANKS; i++) begin
            if (open[i]) begin
              t_act[i]  <= load(t_act[i], T_RP);
              t_idle[i] <= load(t_idle[i], T_RP);
            end
          end
        end
        CMD_REF: t_gap <= load(t_gap, T_RFC);
        CMD_MRW: t_gap <= load(t_gap, T_MOD);
        CMD_PDE: t_cke <= load(t_cke, T_CKE);
        CMD_PDX: t_gap <= load(t_gap, (BUG_ID == 5) ? 0 : T_XP);
        CMD_SRE: t_cke <= load(t_cke, T_CKESR);
        CMD_SRX: t_gap <= load(t_gap, T_XS);
        default: ;
      endcase

      // Controller state
      unique case (sel_cmd)
        CMD_PDE: state <= ST_PD;
        CMD_PDX: state <= ST_NORMAL;
        CMD_SRE: begin state <= ST_SR;     sr_ack <= 1'b1; end
        CMD_SRX: begin state <= ST_NORMAL; sr_ack <= 1'b0; end
        default: ;
      endcase

      // MRW handshake
      if (sel_cmd == CMD_MRW)    mrw_ack <= 1'b1;
      else if (!mrw_req)         mrw_ack <= 1'b0;

      // Refresh interval counter and pending count.
      // Self refresh covers refresh internally, so the counter is held in SR.
      if (state == ST_SR || sel_cmd == CMD_SRE) begin
        refi_cnt <= '0;
        ref_pend <= '0;
      end else begin
        logic tick;
        tick = (refi_cnt == 13'(T_REFI - 1));
        refi_cnt <= tick ? '0 : refi_cnt + 1'b1;
        case ({tick, sel_cmd == CMD_REF})
          2'b10:   if (ref_pend != 4'hF) ref_pend <= ref_pend + 1'b1;
          2'b01:   ref_pend <= ref_pend - 1'b1;
          default: ;
        endcase
      end

      // Idle counter for power down
      if (state == ST_NORMAL && q_empty && fe_idle && !drain_req) begin
        if (idle_cnt != 8'hFF) idle_cnt <= idle_cnt + 1'b1;
      end else begin
        idle_cnt <= '0;
      end
    end
  end

  // ------------------------------------------------------------------
  // Front end power gating sequence (only while in self refresh)
  // ------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pg_state <= PG_ON;
      pg_cnt   <= '0;
    end else if (PG_EN != 0) begin
      unique case (pg_state)
        PG_ON:   if (state == ST_SR && sr_req) pg_state <= PG_ISO;
        PG_ISO:  pg_state <= PG_OFF;
        PG_OFF:  if (!sr_req && t_cke == '0) begin
                   pg_state <= PG_WAKE;
                   pg_cnt   <= 4'(PG_SETTLE);
                 end
        PG_WAKE: begin
                   if (pg_cnt == '0) pg_state <= PG_ON;
                   else              pg_cnt   <= pg_cnt - 1'b1;
                 end
        default: pg_state <= PG_ON;
      endcase
    end
  end

  assign fe_iso_en = (pg_state != PG_ON);
  assign fe_pwr_en = (pg_state != PG_OFF);
  assign fe_rst_n  = rst_n && (pg_state == PG_ON || pg_state == PG_ISO);

  // ------------------------------------------------------------------
  // Registered command and write data outputs
  // ------------------------------------------------------------------
  logic                  wp_vld  [WL+1];
  logic [AXI_DATA_W-1:0] wp_data [WL+1];
  logic [AXI_STRB_W-1:0] wp_mask [WL+1];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      dram_cke     <= 1'b1;
      dram_cmd     <= CMD_NOP;
      dram_ba      <= '0;
      dram_row     <= '0;
      dram_col     <= '0;
      dram_mr_addr <= '0;
      dram_mr_data <= '0;
      for (int i = 0; i <= WL; i++) begin
        wp_vld[i]  <= 1'b0;
        wp_data[i] <= '0;
        wp_mask[i] <= '0;
      end
    end else begin
      dram_cmd     <= sel_cmd;
      dram_ba      <= sel_ba;
      dram_row     <= sel_row;
      dram_col     <= sel_col;
      dram_mr_addr <= (sel_cmd == CMD_MRW) ? mrw_addr : '0;
      dram_mr_data <= (sel_cmd == CMD_MRW) ? mrw_data : '0;
      if (sel_cmd == CMD_PDE || sel_cmd == CMD_SRE) dram_cke <= 1'b0;
      if (sel_cmd == CMD_PDX || sel_cmd == CMD_SRX) dram_cke <= 1'b1;

      wp_vld[0]  <= (sel_cmd == CMD_WR);
      wp_data[0] <= (sel_cmd == CMD_WR) ? entry[0].wdata  : '0;
      wp_mask[0] <= (sel_cmd == CMD_WR) ? ~entry[0].wstrb : '0;
      for (int i = 1; i <= WL; i++) begin
        wp_vld[i]  <= wp_vld[i-1];
        wp_data[i] <= wp_data[i-1];
        wp_mask[i] <= wp_mask[i-1];
      end
    end
  end

  assign dram_wrdata_en   = wp_vld[WL];
  assign dram_wrdata      = wp_data[WL];
  assign dram_wrdata_mask = wp_mask[WL];

endmodule
