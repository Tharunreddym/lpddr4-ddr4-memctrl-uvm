// memctrl_env.sv
// Environment: AXI agent, low power agent, DRAM bus monitor, scoreboard, coverage,
// and a virtual sequencer that owns both active sequencers.

class memctrl_env_cfg extends uvm_object;
  `uvm_object_utils(memctrl_env_cfg)
  axi_agent_cfg axi_cfg;
  bit           has_coverage = 1;
  function new(string name = "memctrl_env_cfg");
    super.new(name);
    axi_cfg = axi_agent_cfg::type_id::create("axi_cfg");
  endfunction
endclass

class memctrl_vsequencer extends uvm_sequencer;
  `uvm_component_utils(memctrl_vsequencer)
  axi_sequencer   axi_sqr;
  lp_sequencer    lp_sqr;
  memctrl_env_cfg cfg;
  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction
endclass

class memctrl_env extends uvm_env;
  `uvm_component_utils(memctrl_env)

  memctrl_env_cfg    cfg;
  axi_agent          axi_agt;
  lp_agent           lp_agt;
  dram_monitor       dram_mon;
  memctrl_scoreboard sb;
  memctrl_coverage   cov;
  memctrl_vsequencer vsqr;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(memctrl_env_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("NOCFG", "memctrl_env_cfg not found")
    uvm_config_db#(axi_agent_cfg)::set(this, "axi_agt", "cfg", cfg.axi_cfg);

    axi_agt  = axi_agent::type_id::create("axi_agt", this);
    lp_agt   = lp_agent::type_id::create("lp_agt", this);
    dram_mon = dram_monitor::type_id::create("dram_mon", this);
    sb       = memctrl_scoreboard::type_id::create("sb", this);
    vsqr     = memctrl_vsequencer::type_id::create("vsqr", this);
    if (cfg.has_coverage) cov = memctrl_coverage::type_id::create("cov", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    axi_agt.mon.ap.connect(sb.axi_export);
    dram_mon.ap.connect(sb.dram_export);
    lp_agt.mon.ap.connect(sb.lp_export);
    if (cfg.has_coverage) begin
      axi_agt.mon.ap.connect(cov.axi_export);
      dram_mon.ap.connect(cov.dram_export);
      lp_agt.mon.ap.connect(cov.lp_export);
      sb.access_ap.connect(cov.acc_export);
    end
    vsqr.axi_sqr = axi_agt.sqr;
    vsqr.lp_sqr  = lp_agt.sqr;
    vsqr.cfg     = cfg;
  endfunction
endclass
