// memctrl_scoreboard.sv
// Two layer scoreboard.
//
// 1. Data layer (AXI to AXI)
//    A byte level reference memory is updated when a write burst's last W beat is accepted.
//    Expected read data is captured when the read address is accepted. The controller serves
//    requests in acceptance order, so this snapshot is exactly what the read must return.
//
// 2. Command layer (AXI to DRAM bus)
//    Every accepted AXI beat becomes one expected column command, in order. Each RD / WR on
//    the DRAM bus must match the next expected beat (direction, bank, column) and the bank must
//    be open on the expected row in the bank and row reference model built from ACT / PRE.
//    This catches wrong row accesses even when the data check would miss them.
//
// It also classifies each column access as page hit, page miss or page conflict and sends
// the result to the coverage collector.

`uvm_analysis_imp_decl(_axi)
`uvm_analysis_imp_decl(_dram)
`uvm_analysis_imp_decl(_lp)

typedef enum {ACC_HIT, ACC_MISS, ACC_CONFLICT} acc_kind_e;

class mem_access_item extends uvm_object;
  `uvm_object_utils(mem_access_item)
  bit              is_wr;
  bit [BA_W-1:0]   ba;
  acc_kind_e       kind;
  longint unsigned cycle;
  function new(string name = "mem_access_item");
    super.new(name);
  endfunction
endclass

class memctrl_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(memctrl_scoreboard)

  uvm_analysis_imp_axi  #(axi_seq_item,  memctrl_scoreboard) axi_export;
  uvm_analysis_imp_dram #(dram_cmd_item, memctrl_scoreboard) dram_export;
  uvm_analysis_imp_lp   #(lp_item,       memctrl_scoreboard) lp_export;
  uvm_analysis_port     #(mem_access_item)                   access_ap;

  typedef struct {
    bit               is_wr;
    bit [BA_W-1:0]    ba;
    bit [ROW_W-1:0]   row;
    bit [COL_W-1:0]   col;
    bit [AXI_ADDR_W-1:0] addr;
  } beat_t;

  // Data layer
  bit [7:0]    ref_mem [bit [AXI_ADDR_W-1:0]];
  axi_seq_item exp_reads[$];

  // Command layer
  beat_t       exp_beats[$];
  bit          bank_open  [NUM_BANKS];
  bit [ROW_W-1:0] bank_row [NUM_BANKS];
  bit          bank_fresh [NUM_BANKS];  // no column access since the last ACT
  acc_kind_e   bank_reason[NUM_BANKS];  // why the bank was closed before that ACT

  // MRW cross check (lp request vs DRAM command)
  bit [15:0]   mrw_req_q[$];
  bit [15:0]   mrw_cmd_q[$];

  // Statistics
  int n_wr_bursts, n_rd_bursts, n_rd_beats_checked, n_bresp;
  int n_hit, n_miss, n_conflict;
  int n_act, n_pre, n_prea, n_ref, n_ref_urgent, n_sre, n_pde, n_mrw;
  int n_errors;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    axi_export  = new("axi_export",  this);
    dram_export = new("dram_export", this);
    lp_export   = new("lp_export",   this);
    access_ap   = new("access_ap",   this);
    foreach (bank_reason[i]) bank_reason[i] = ACC_MISS;
  endfunction

  function void err(string id, string msg);
    n_errors++;
    `uvm_error(id, msg)
  endfunction

  function bit [7:0] ref_byte(bit [AXI_ADDR_W-1:0] a);
    return ref_mem.exists(a) ? ref_mem[a] : 8'h00;
  endfunction

  function void push_beats(axi_seq_item t);
    for (int i = 0; i <= int'(t.len); i++) begin
      beat_t b;
      b.addr  = t.addr + AXI_ADDR_W'(i * AXI_STRB_W);
      b.is_wr = t.is_write;
      b.ba    = addr_bank(b.addr);
      b.row   = addr_row(b.addr);
      b.col   = addr_col(b.addr);
      exp_beats.push_back(b);
    end
  endfunction

  // ------------------------------------------------------------------
  // AXI events
  // ------------------------------------------------------------------
  function void write_axi(axi_seq_item t);
    case (t.ev)
      AXI_EV_WRITE_ADDR: push_beats(t);

      AXI_EV_WRITE_DATA: begin
        n_wr_bursts++;
        for (int i = 0; i <= int'(t.len); i++) begin
          bit [AXI_ADDR_W-1:0] a = t.addr + AXI_ADDR_W'(i * AXI_STRB_W);
          for (int j = 0; j < AXI_STRB_W; j++)
            if (t.strb[i][j]) ref_mem[a + AXI_ADDR_W'(j)] = t.data[i][j*8 +: 8];
        end
      end

      AXI_EV_WRITE_RESP: begin
        n_bresp++;
        if (t.resp != 2'b00) err("SB_BRESP", $sformatf("BRESP=%0d for id %0h", t.resp, t.id));
      end

      AXI_EV_READ_ADDR: begin
        axi_seq_item e;
        push_beats(t);
        $cast(e, t.clone());
        e.data = new[int'(t.len) + 1];
        for (int i = 0; i <= int'(t.len); i++) begin
          bit [AXI_ADDR_W-1:0] a = t.addr + AXI_ADDR_W'(i * AXI_STRB_W);
          for (int j = 0; j < AXI_STRB_W; j++)
            e.data[i][j*8 +: 8] = ref_byte(a + AXI_ADDR_W'(j));
        end
        exp_reads.push_back(e);
      end

      AXI_EV_READ_DATA: begin
        axi_seq_item e;
        n_rd_bursts++;
        if (exp_reads.size() == 0) begin
          err("SB_RD", $sformatf("unexpected read data %s", t.convert2string()));
          return;
        end
        e = exp_reads.pop_front();
        if (e.id != t.id || e.addr != t.addr || e.len != t.len)
          err("SB_RD_ORDER", $sformatf("read returned out of order: got %s expected %s",
                                       t.convert2string(), e.convert2string()));
        for (int i = 0; i <= int'(t.len); i++) begin
          n_rd_beats_checked++;
          if (t.data[i] !== e.data[i])
            err("SB_RD_DATA", $sformatf("%s beat %0d: got %016h expected %016h",
                                         t.convert2string(), i, t.data[i], e.data[i]));
          if (t.rresp[i] != 2'b00)
            err("SB_RRESP", $sformatf("%s beat %0d: RRESP=%0d", t.convert2string(), i, t.rresp[i]));
        end
      end
    endcase
  endfunction

  // ------------------------------------------------------------------
  // DRAM commands
  // ------------------------------------------------------------------
  function void write_dram(dram_cmd_item c);
    case (c.cmd)
      CMD_ACT: begin
        n_act++;
        if (bank_open[c.ba]) err("SB_ACT", $sformatf("ACT to open bank: %s", c.convert2string()));
        bank_open[c.ba]  = 1'b1;
        bank_row[c.ba]   = c.row;
        bank_fresh[c.ba] = 1'b1;
      end

      CMD_PRE: begin
        n_pre++;
        if (bank_open[c.ba]) begin
          bank_open[c.ba]   = 1'b0;
          bank_reason[c.ba] = ACC_CONFLICT;  // single bank PRE is only used to change rows
        end
      end

      CMD_PREA: begin
        n_prea++;
        foreach (bank_open[i]) begin
          if (bank_open[i]) bank_reason[i] = ACC_MISS;  // closed for REF / power down / SR / MRW
          bank_open[i] = 1'b0;
        end
      end

      CMD_RD, CMD_WR: begin
        beat_t          b;
        mem_access_item a;
        bit             is_wr = (c.cmd == CMD_WR);
        if (exp_beats.size() == 0) begin
          err("SB_CMD", $sformatf("column command with no pending AXI beat: %s", c.convert2string()));
          return;
        end
        b = exp_beats.pop_front();
        if (b.is_wr != is_wr || b.ba != c.ba || b.col != c.col)
          err("SB_CMD", $sformatf("%s does not match expected %s ba=%0d col=%0h (addr %08h)",
                                  c.convert2string(), b.is_wr ? "WR" : "RD", b.ba, b.col, b.addr));
        if (!bank_open[c.ba])
          err("SB_ROW", $sformatf("%s to a closed bank", c.convert2string()));
        else if (bank_row[c.ba] != b.row)
          err("SB_ROW", $sformatf("%s hits open row %0h but address %08h needs row %0h",
                                  c.convert2string(), bank_row[c.ba], b.addr, b.row));

        a = mem_access_item::type_id::create("acc");
        a.is_wr = is_wr;
        a.ba    = c.ba;
        a.cycle = c.cycle;
        if (bank_fresh[c.ba]) begin
          a.kind = bank_reason[c.ba];
          bank_fresh[c.ba] = 1'b0;
        end else begin
          a.kind = ACC_HIT;
        end
        case (a.kind)
          ACC_HIT:      n_hit++;
          ACC_MISS:     n_miss++;
          ACC_CONFLICT: n_conflict++;
        endcase
        access_ap.write(a);
      end

      CMD_REF: begin
        n_ref++;
        if (c.ref_pend >= 4'(REF_URGENT)) n_ref_urgent++;
      end
      CMD_SRE: n_sre++;
      CMD_PDE: n_pde++;
      CMD_MRW: begin
        n_mrw++;
        mrw_cmd_q.push_back({c.mr_addr, c.mr_data});
        match_mrw();
      end
      default: ;
    endcase
  endfunction

  // ------------------------------------------------------------------
  // Low power requests
  // ------------------------------------------------------------------
  function void write_lp(lp_item t);
    if (t.op == LP_MRW) begin
      mrw_req_q.push_back({t.mr_addr, t.mr_data});
      match_mrw();
    end
  endfunction

  function void match_mrw();
    while (mrw_req_q.size() != 0 && mrw_cmd_q.size() != 0) begin
      bit [15:0] r = mrw_req_q.pop_front();
      bit [15:0] c = mrw_cmd_q.pop_front();
      if (r != c) err("SB_MRW", $sformatf("MRW on bus MR%0d=%02h, requested MR%0d=%02h",
                                          c[15:8], c[7:0], r[15:8], r[7:0]));
    end
  endfunction

  // ------------------------------------------------------------------
  // End of test
  // ------------------------------------------------------------------
  function void check_phase(uvm_phase phase);
    if (exp_beats.size() != 0) err("SB_END", $sformatf("%0d AXI beats never reached the DRAM bus", exp_beats.size()));
    if (exp_reads.size() != 0) err("SB_END", $sformatf("%0d reads never returned data", exp_reads.size()));
    if (mrw_req_q.size() != 0 || mrw_cmd_q.size() != 0) err("SB_END", "unmatched MRW request or command");
  endfunction

  function void report_phase(uvm_phase phase);
    `uvm_info("SB", $sformatf({"\n  write bursts %0d, read bursts %0d, read beats checked %0d, B responses %0d",
                               "\n  page hit %0d, page miss %0d, page conflict %0d",
                               "\n  ACT %0d, PRE %0d, PREA %0d, REF %0d (urgent %0d), PDE %0d, SRE %0d, MRW %0d",
                               "\n  scoreboard errors %0d"},
                              n_wr_bursts, n_rd_bursts, n_rd_beats_checked, n_bresp,
                              n_hit, n_miss, n_conflict,
                              n_act, n_pre, n_prea, n_ref, n_ref_urgent, n_pde, n_sre, n_mrw,
                              n_errors), UVM_LOW)
  endfunction

endclass
