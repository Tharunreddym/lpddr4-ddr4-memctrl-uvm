// memctrl_coverage.sv
// Functional coverage.
//   cg_cmd        DRAM command and command to command transitions
//   cg_access     page hit / miss / conflict, crossed with direction and bank
//   cg_turn       column to column gaps (tCCD, tRTW, tWR2RD exactly, and slower)
//   cg_refresh    refresh issued at each pending level (normal vs urgent)
//   cg_axi        burst length, direction, partial strobes
//   cg_lp         low power operations and their latency

`uvm_analysis_imp_decl(_cov_axi)
`uvm_analysis_imp_decl(_cov_dram)
`uvm_analysis_imp_decl(_cov_acc)
`uvm_analysis_imp_decl(_cov_lp)

class memctrl_coverage extends uvm_component;
  `uvm_component_utils(memctrl_coverage)

  uvm_analysis_imp_cov_axi  #(axi_seq_item,    memctrl_coverage) axi_export;
  uvm_analysis_imp_cov_dram #(dram_cmd_item,   memctrl_coverage) dram_export;
  uvm_analysis_imp_cov_acc  #(mem_access_item, memctrl_coverage) acc_export;
  uvm_analysis_imp_cov_lp   #(lp_item,         memctrl_coverage) lp_export;

  // Sampled values
  dram_cmd_e       cur_cmd, prev_cmd;
  mem_access_item  acc;
  bit              col_prev_wr, col_cur_wr;
  longint unsigned col_gap;
  longint unsigned last_col_cycle;
  bit              have_col;
  bit [3:0]        ref_level;
  axi_seq_item     axi_t;
  bit              partial_strb;
  lp_item          lp_t;

  // Observed command to command transitions, printed at the end for hole analysis
  int unsigned     trans_hits[string];

  covergroup cg_cmd;
    option.per_instance = 1;
    cp_cmd: coverpoint cur_cmd {
      bins act  = {CMD_ACT};  bins rd   = {CMD_RD};   bins wr  = {CMD_WR};
      bins pre  = {CMD_PRE};  bins prea = {CMD_PREA}; bins ref_ = {CMD_REF};
      bins sre  = {CMD_SRE};  bins srx  = {CMD_SRX};  bins pde = {CMD_PDE};
      bins pdx  = {CMD_PDX};  bins mrw  = {CMD_MRW};
      illegal_bins nop = {CMD_NOP};
    }
    cp_prev: coverpoint prev_cmd {
      bins act  = {CMD_ACT};  bins rd   = {CMD_RD};   bins wr  = {CMD_WR};
      bins pre  = {CMD_PRE};  bins prea = {CMD_PREA}; bins ref_ = {CMD_REF};
      bins srx  = {CMD_SRX};  bins pdx  = {CMD_PDX};  bins mrw = {CMD_MRW};
      bins sre  = {CMD_SRE};  bins pde  = {CMD_PDE};
      ignore_bins nop = {CMD_NOP};
    }
    // Transitions the design should produce. Impossible pairs (e.g. SRE followed by ACT) are ignored.
    x_trans: cross cp_prev, cp_cmd {
      ignore_bins after_sre = binsof(cp_prev.sre) && !binsof(cp_cmd.srx);
      ignore_bins after_pde = binsof(cp_prev.pde) && !binsof(cp_cmd.pdx);
      ignore_bins to_srx    = !binsof(cp_prev.sre) && binsof(cp_cmd.srx);
      ignore_bins to_pdx    = !binsof(cp_prev.pde) && binsof(cp_cmd.pdx);
      ignore_bins ref_after = binsof(cp_prev.ref_) && (binsof(cp_cmd.rd) || binsof(cp_cmd.wr) ||
                                                        binsof(cp_cmd.pre) || binsof(cp_cmd.prea));
      ignore_bins ref_open  = binsof(cp_cmd.ref_) && (binsof(cp_prev.rd) || binsof(cp_prev.wr) ||
                                                       binsof(cp_prev.act));
      ignore_bins lp_open   = (binsof(cp_cmd.sre) || binsof(cp_cmd.pde) || binsof(cp_cmd.mrw)) &&
                              (binsof(cp_prev.rd) || binsof(cp_prev.wr) || binsof(cp_prev.act));
      ignore_bins closed    = (binsof(cp_prev.prea) || binsof(cp_prev.srx) || binsof(cp_prev.pdx) ||
                               binsof(cp_prev.ref_) || binsof(cp_prev.mrw)) &&
                              (binsof(cp_cmd.pre) || binsof(cp_cmd.prea));
      ignore_bins rare      = (binsof(cp_prev.srx) || binsof(cp_prev.pdx) || binsof(cp_prev.mrw)) &&
                              (binsof(cp_cmd.ref_) || binsof(cp_cmd.sre) || binsof(cp_cmd.pde) ||
                               binsof(cp_cmd.mrw));
      // Reviewed after the first merged run on Questa (see results/questa_uvm_results.md).
      // All banks are closed after PREA, SRX, PDX and MRW, so a column command needs an ACT first.
      ignore_bins col_after_close = (binsof(cp_prev.prea) || binsof(cp_prev.srx) ||
                                     binsof(cp_prev.pdx)  || binsof(cp_prev.mrw)) &&
                                    (binsof(cp_cmd.rd) || binsof(cp_cmd.wr));
      // A single bank PRE is only issued while a queued request needs that bank, but SRE, PDE
      // and MRW require an empty queue, so the request's ACT always comes between them.
      ignore_bins pre_then_lp     = binsof(cp_prev.pre) &&
                                    (binsof(cp_cmd.sre) || binsof(cp_cmd.pde) || binsof(cp_cmd.mrw));
    }
  endgroup

  covergroup cg_access;
    option.per_instance = 1;
    cp_kind: coverpoint acc.kind;
    cp_dir:  coverpoint acc.is_wr { bins rd = {0}; bins wr = {1}; }
    cp_bank: coverpoint acc.ba;
    x_kind_dir:  cross cp_kind, cp_dir;
    x_kind_bank: cross cp_kind, cp_bank;
  endgroup

  covergroup cg_turn;
    option.per_instance = 1;
    cp_pair: coverpoint {col_prev_wr, col_cur_wr} {
      bins rd_rd = {2'b00}; bins rd_wr = {2'b01}; bins wr_rd = {2'b10}; bins wr_wr = {2'b11};
    }
    cp_gap: coverpoint col_gap {
      bins at_tccd   = {T_CCD};
      bins at_trtw   = {T_RTW};
      bins at_twr2rd = {T_WR2RD};
      bins short_    = {[T_CCD+1 : T_WR2RD-1]};
      bins long_     = {[T_WR2RD+1 : $]};
    }
    x_pair_gap: cross cp_pair, cp_gap {
      // Each pair has a single legal minimum
      ignore_bins rr = binsof(cp_pair.rd_rd) && (binsof(cp_gap.at_trtw) || binsof(cp_gap.at_twr2rd));
      ignore_bins ww = binsof(cp_pair.wr_wr) && (binsof(cp_gap.at_trtw) || binsof(cp_gap.at_twr2rd));
      ignore_bins rw = binsof(cp_pair.rd_wr) && (binsof(cp_gap.at_tccd) || binsof(cp_gap.at_twr2rd));
      ignore_bins wr = binsof(cp_pair.wr_rd) && (binsof(cp_gap.at_tccd) || binsof(cp_gap.at_trtw) ||
                                                 binsof(cp_gap.short_));
    }
  endgroup

  covergroup cg_refresh;
    option.per_instance = 1;
    cp_level: coverpoint ref_level {
      bins idle_ref   = {[1 : REF_URGENT-1]};
      bins urgent_ref = {[REF_URGENT : REF_MAX_POSTPONE]};
    }
  endgroup

  covergroup cg_axi;
    option.per_instance = 1;
    cp_dir: coverpoint axi_t.is_write { bins rd = {0}; bins wr = {1}; }
    cp_len: coverpoint axi_t.len {
      bins single = {0};
      bins short_ = {[1:3]};
      bins mid    = {[4:7]};
      bins long_  = {[8:15]};
    }
    cp_strb: coverpoint partial_strb { bins full = {0}; bins partial = {1}; }
    x_dir_len:  cross cp_dir, cp_len;
    x_strb_len: cross cp_strb, cp_len { ignore_bins rd = binsof(cp_strb.partial) && binsof(cp_len.single); }
  endgroup

  covergroup cg_lp;
    option.per_instance = 1;
    cp_op: coverpoint lp_t.op;
    cp_mr13_fsp: coverpoint {lp_t.op == LP_MRW && lp_t.mr_addr == MR13, lp_t.mr_data[MR13_FSP_OP_BIT]} {
      bins fsp0 = {2'b10};
      bins fsp1 = {2'b11};
    }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg_cmd     = new();
    cg_access  = new();
    cg_turn    = new();
    cg_refresh = new();
    cg_axi     = new();
    cg_lp      = new();
    prev_cmd   = CMD_NOP;
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    axi_export  = new("axi_export",  this);
    dram_export = new("dram_export", this);
    acc_export  = new("acc_export",  this);
    lp_export   = new("lp_export",   this);
  endfunction

  function void write_cov_dram(dram_cmd_item c);
    cur_cmd = c.cmd;
    if (prev_cmd != CMD_NOP) begin              // first command has no predecessor
      string k = {prev_cmd.name(), "->", cur_cmd.name()};
      cg_cmd.sample();
      trans_hits[k] = trans_hits.exists(k) ? trans_hits[k] + 1 : 1;
    end
    prev_cmd = c.cmd;

    if (c.cmd == CMD_RD || c.cmd == CMD_WR) begin
      col_cur_wr = (c.cmd == CMD_WR);
      if (have_col) begin
        col_gap = c.cycle - last_col_cycle;
        cg_turn.sample();
      end
      have_col       = 1'b1;
      last_col_cycle = c.cycle;
      col_prev_wr    = col_cur_wr;
    end
    // A power state change breaks the column stream
    if (c.cmd == CMD_SRE || c.cmd == CMD_PDE || c.cmd == CMD_REF) have_col = 1'b0;

    if (c.cmd == CMD_REF) begin
      ref_level = c.ref_pend;
      cg_refresh.sample();
    end
  endfunction

  function void write_cov_acc(mem_access_item a);
    acc = a;
    cg_access.sample();
  endfunction

  function void write_cov_axi(axi_seq_item t);
    if (t.ev == AXI_EV_WRITE_DATA || t.ev == AXI_EV_READ_ADDR) begin
      axi_t = t;
      partial_strb = 1'b0;
      if (t.is_write) foreach (t.strb[i]) if (t.strb[i] != '1) partial_strb = 1'b1;
      cg_axi.sample();
    end
  endfunction

  function void write_cov_lp(lp_item t);
    lp_t = t;
    cg_lp.sample();
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("COV", $sformatf({"\n  cmd %0.1f%%  access %0.1f%%  turnaround %0.1f%%",
                                "  refresh %0.1f%%  axi %0.1f%%  low power %0.1f%%"},
                               cg_cmd.get_inst_coverage(), cg_access.get_inst_coverage(),
                               cg_turn.get_inst_coverage(), cg_refresh.get_inst_coverage(),
                               cg_axi.get_inst_coverage(), cg_lp.get_inst_coverage()), UVM_LOW)
    begin
      string m = "";
      foreach (trans_hits[k]) m = {m, $sformatf(" %s=%0d", k, trans_hits[k])};
      `uvm_info("COV_TRANS", m, UVM_LOW)
    end
  endfunction

endclass
