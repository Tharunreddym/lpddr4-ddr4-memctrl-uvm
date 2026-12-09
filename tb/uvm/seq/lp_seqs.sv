// lp_seqs.sv
// Low power sequences and the virtual sequences that combine traffic with power events.

class lp_op_seq extends uvm_sequence #(lp_item);
  `uvm_object_utils(lp_op_seq)
  lp_op_e      op        = LP_PD_ENABLE;
  int unsigned sr_cycles = 200;
  bit [7:0]    mr_addr   = '0;
  bit [7:0]    mr_data   = '0;

  function new(string name = "lp_op_seq");
    super.new(name);
  endfunction

  task body();
    lp_item t = lp_item::type_id::create("t");
    start_item(t);
    if (!t.randomize() with {
          op        == local::op;
          sr_cycles == local::sr_cycles;
          mr_addr   == local::mr_addr;
          mr_data   == local::mr_data;
        })
      `uvm_fatal("RAND", "lp_item randomize failed")
    finish_item(t);
  endtask
endclass

// ----------------------------------------------------------------------
// Virtual sequences
// ----------------------------------------------------------------------
class memctrl_base_vseq extends uvm_sequence;
  `uvm_object_utils(memctrl_base_vseq)
  `uvm_declare_p_sequencer(memctrl_vsequencer)

  function new(string name = "memctrl_base_vseq");
    super.new(name);
  endfunction

  task lp(lp_op_e op, int unsigned sr_cycles = 200, bit [7:0] mr_addr = 0, bit [7:0] mr_data = 0);
    lp_op_seq s = lp_op_seq::type_id::create("lp");
    s.op        = op;
    s.sr_cycles = sr_cycles;
    s.mr_addr   = mr_addr;
    s.mr_data   = mr_data;
    s.start(p_sequencer.lp_sqr);
  endtask

  task run_axi(axi_base_seq s);
    s.start(p_sequencer.axi_sqr);
  endtask

  // Wait until every AXI burst has its response
  task axi_drain();
    p_sequencer.cfg.axi_cfg.wait_idle();
  endtask
endclass

class smoke_vseq extends memctrl_base_vseq;
  `uvm_object_utils(smoke_vseq)
  function new(string name = "smoke_vseq");
    super.new(name);
  endfunction
  task body();
    axi_rand_seq s = axi_rand_seq::type_id::create("rand");
    s.n_items = 200;
    run_axi(s);
    axi_drain();
  endtask
endclass

class page_hit_vseq extends memctrl_base_vseq;
  `uvm_object_utils(page_hit_vseq)
  function new(string name = "page_hit_vseq");
    super.new(name);
  endfunction
  task body();
    for (int b = 0; b < NUM_BANKS; b++) begin
      axi_page_hit_seq s = axi_page_hit_seq::type_id::create("hit");
      s.bank = b;
      s.row  = 40 + b;
      run_axi(s);
    end
    axi_drain();
  endtask
endclass

class bank_conflict_vseq extends memctrl_base_vseq;
  `uvm_object_utils(bank_conflict_vseq)
  function new(string name = "bank_conflict_vseq");
    super.new(name);
  endfunction
  task body();
    for (int b = 0; b < NUM_BANKS; b++) begin
      axi_bank_conflict_seq s = axi_bank_conflict_seq::type_id::create("conf");
      s.bank = b;
      run_axi(s);
    end
    axi_drain();
  endtask
endclass

// Close all banks through idle power down between rounds, so every round opens
// 8 banks from scratch and the lookahead window runs into tRRD and tFAW.
class bank_parallel_vseq extends memctrl_base_vseq;
  `uvm_object_utils(bank_parallel_vseq)
  function new(string name = "bank_parallel_vseq");
    super.new(name);
  endfunction
  task body();
    for (int r = 0; r < 16; r++) begin
      axi_bank_parallel_seq s = axi_bank_parallel_seq::type_id::create("par");
      s.round = r;
      lp(LP_PD_ENABLE);
      #(200ns);
      run_axi(s);
      axi_drain();
      lp(LP_PD_DISABLE);
    end
  endtask
endclass

class turnaround_vseq extends memctrl_base_vseq;
  `uvm_object_utils(turnaround_vseq)
  function new(string name = "turnaround_vseq");
    super.new(name);
  endfunction
  task body();
    axi_turnaround_seq s = axi_turnaround_seq::type_id::create("turn");
    run_axi(s);
    axi_drain();
  endtask
endclass

class refresh_stress_vseq extends memctrl_base_vseq;
  `uvm_object_utils(refresh_stress_vseq)
  function new(string name = "refresh_stress_vseq");
    super.new(name);
  endfunction
  task body();
    axi_stream_seq s = axi_stream_seq::type_id::create("stream");
    s.n_bursts = 1500;
    run_axi(s);
    axi_drain();
  endtask
endclass

class power_down_vseq extends memctrl_base_vseq;
  `uvm_object_utils(power_down_vseq)
  function new(string name = "power_down_vseq");
    super.new(name);
  endfunction
  task body();
    axi_sparse_seq s = axi_sparse_seq::type_id::create("sparse");
    lp(LP_PD_ENABLE);
    run_axi(s);
    axi_drain();
    // Stay idle across a refresh interval: refresh must wake the device from power down
    #(T_REFI * 1.25ns * 2);
    lp(LP_PD_DISABLE);
  endtask
endclass

// Self refresh requested while traffic is still running, several times, with readback.
class self_refresh_vseq extends memctrl_base_vseq;
  `uvm_object_utils(self_refresh_vseq)
  function new(string name = "self_refresh_vseq");
    super.new(name);
  endfunction
  task body();
    for (int i = 0; i < 6; i++) begin
      axi_rand_seq s = axi_rand_seq::type_id::create("rand");
      s.n_items = 40;
      fork
        run_axi(s);
        begin
          #($urandom_range(50, 400) * 1.25ns);
          lp(LP_SELF_REFRESH, $urandom_range(10, 1500));
        end
      join
      axi_drain();
    end
    begin
      axi_readback_seq rb = axi_readback_seq::type_id::create("rb");
      run_axi(rb);
      axi_drain();
    end
  endtask
endclass

// LPDDR4 frequency change: program the inactive set point, switch FSP-OP, and let the
// clock change happen inside self refresh. Data written before must survive.
class freq_change_vseq extends memctrl_base_vseq;
  `uvm_object_utils(freq_change_vseq)
  function new(string name = "freq_change_vseq");
    super.new(name);
  endfunction
  task body();
    axi_rand_seq pre = axi_rand_seq::type_id::create("pre");
    pre.n_items = 60;
    run_axi(pre);

    for (int fsp = 1; fsp >= 0; fsp--) begin
      axi_rand_seq post = axi_rand_seq::type_id::create("post");
      // Point FSP-WR at the target set point and program its MR2 (latency) value
      lp(LP_MRW, 0, MR13, 8'(fsp << MR13_FSP_WR_BIT) | 8'((1 - fsp) << MR13_FSP_OP_BIT));
      lp(LP_MRW, 0, 8'd2, fsp ? 8'h2D : 8'h09);
      // Switch FSP-OP, then enter self refresh while the clock is changed
      lp(LP_MRW, 0, MR13, 8'(fsp << MR13_FSP_WR_BIT) | 8'(fsp << MR13_FSP_OP_BIT));
      lp(LP_SELF_REFRESH, 300);
      post.n_items = 60;
      run_axi(post);
      axi_drain();
    end
    begin
      axi_readback_seq rb = axi_readback_seq::type_id::create("rb");
      run_axi(rb);
      axi_drain();
    end
  endtask
endclass

// Everything at once: random traffic with random power events in parallel
class full_random_vseq extends memctrl_base_vseq;
  `uvm_object_utils(full_random_vseq)
  function new(string name = "full_random_vseq");
    super.new(name);
  endfunction
  task body();
    axi_rand_seq s = axi_rand_seq::type_id::create("rand");
    s.n_items = 600;
    s.max_gap = 40;
    fork
      run_axi(s);
      begin
        repeat (12) begin
          #($urandom_range(200, 2000) * 1.25ns);
          randcase
            3: lp(LP_SELF_REFRESH, $urandom_range(5, 800));
            2: lp(LP_PD_ENABLE);
            2: lp(LP_PD_DISABLE);
            1: lp(LP_MRW, 0, MR13, $urandom_range(0, 1) ? 8'hC0 : 8'h00);
          endcase
        end
      end
    join
    axi_drain();
    lp(LP_PD_DISABLE);
  endtask
endclass

// Directed corners found by coverage hole analysis.
//  PRE -> REF : refresh goes urgent right after a conflict PRE closed the only open bank.
//               A long single bank conflict stream gives many chances.
//  REF -> SRE : self refresh is requested while an idle refresh is still in tRFC, so SRE
//               follows REF with no column traffic between them.
class corner_vseq extends memctrl_base_vseq;
  `uvm_object_utils(corner_vseq)
  virtual dram_if dvif;
  function new(string name = "corner_vseq");
    super.new(name);
  endfunction
  task body();
    if (!uvm_config_db#(virtual dram_if)::get(null, "uvm_test_top.env.dram_mon", "vif", dvif))
      `uvm_fatal("NOVIF", "dram_if not found")
    begin
      axi_bank_conflict_seq s = axi_bank_conflict_seq::type_id::create("conf");
      s.bank     = 6;
      s.n_bursts = 1200;
      run_axi(s);
      axi_drain();
    end
    repeat (3) begin
      @(posedge dvif.clk iff dvif.cmd == CMD_REF);
      lp(LP_SELF_REFRESH, 100);
    end
  endtask
endclass

// Heavy response backpressure: BREADY and RREADY low most of the time while reads and
// writes run in parallel. Fills the B and R FIFOs, hits the read credit limit (16 beats),
// and makes AW and AR compete in the same cycle.
class backpressure_vseq extends memctrl_base_vseq;
  `uvm_object_utils(backpressure_vseq)
  function new(string name = "backpressure_vseq");
    super.new(name);
  endfunction
  task body();
    int unsigned b_save = p_sequencer.cfg.axi_cfg.bready_low_pct;
    int unsigned r_save = p_sequencer.cfg.axi_cfg.rready_low_pct;
    axi_rand_seq s = axi_rand_seq::type_id::create("bp");
    p_sequencer.cfg.axi_cfg.bready_low_pct = 90;
    p_sequencer.cfg.axi_cfg.rready_low_pct = 90;
    s.n_items = 300;
    s.wr_pct  = 50;
    s.max_gap = 0;
    run_axi(s);
    axi_drain();
    // Phase 2: stop accepting B entirely so 8 write bursts pile up. The front end must stop
    // taking AW at its limit (8) with the B FIFO full, then recover when BREADY returns.
    p_sequencer.cfg.axi_cfg.bready_low_pct = 100;
    begin
      axi_page_hit_seq h = axi_page_hit_seq::type_id::create("wpile");
      h.row = 33; h.bank = 7; h.n_bursts = 12;
      fork
        run_axi(h);
        begin
          #(2us);
          p_sequencer.cfg.axi_cfg.bready_low_pct = 0;
        end
      join
    end
    axi_drain();
    p_sequencer.cfg.axi_cfg.bready_low_pct = b_save;
    p_sequencer.cfg.axi_cfg.rready_low_pct = r_save;
  endtask
endclass

// Every scenario back to back in one simulation, so coverage is merged in a single run
class all_features_vseq extends memctrl_base_vseq;
  `uvm_object_utils(all_features_vseq)
  function new(string name = "all_features_vseq");
    super.new(name);
  endfunction
  task body();
    memctrl_base_vseq seqs[$];
    seqs.push_back(smoke_vseq::type_id::create("smoke"));
    seqs.push_back(page_hit_vseq::type_id::create("page_hit"));
    seqs.push_back(bank_conflict_vseq::type_id::create("conflict"));
    seqs.push_back(bank_parallel_vseq::type_id::create("parallel"));
    seqs.push_back(turnaround_vseq::type_id::create("turn"));
    seqs.push_back(refresh_stress_vseq::type_id::create("refresh"));
    seqs.push_back(power_down_vseq::type_id::create("pd"));
    seqs.push_back(self_refresh_vseq::type_id::create("sr"));
    seqs.push_back(freq_change_vseq::type_id::create("fsp"));
    seqs.push_back(full_random_vseq::type_id::create("random"));
    seqs.push_back(corner_vseq::type_id::create("corner"));
    seqs.push_back(backpressure_vseq::type_id::create("backpressure"));
    foreach (seqs[i]) begin
      `uvm_info("ALL", $sformatf("starting %s", seqs[i].get_name()), UVM_LOW)
      seqs[i].start(p_sequencer);
    end
  endtask
endclass
