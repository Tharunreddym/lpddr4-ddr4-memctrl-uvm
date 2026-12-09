// memctrl_tests.sv
// One test per feature. Each test only picks its virtual sequence and knobs.

class memctrl_base_test extends uvm_test;
  `uvm_component_utils(memctrl_base_test)

  memctrl_env     env;
  memctrl_env_cfg cfg;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    cfg = memctrl_env_cfg::type_id::create("cfg");
    if (!uvm_config_db#(virtual axi_if)::get(this, "", "axi_vif", cfg.axi_cfg.vif))
      `uvm_fatal("NOVIF", "axi_vif not found")
    configure(cfg);
    uvm_config_db#(memctrl_env_cfg)::set(this, "env", "cfg", cfg);
    env = memctrl_env::type_id::create("env", this);
  endfunction

  // Tests override this to change knobs
  virtual function void configure(memctrl_env_cfg c);
  endfunction

  // Tests override this to pick the stimulus
  virtual function memctrl_base_vseq make_vseq();
    return smoke_vseq::type_id::create("vseq");
  endfunction

  task run_phase(uvm_phase phase);
    memctrl_base_vseq vseq = make_vseq();
    phase.raise_objection(this);
    vseq.start(env.vsqr);
    #(500ns);
    phase.drop_objection(this);
  endtask

  function void report_phase(uvm_phase phase);
    uvm_report_server rs = uvm_report_server::get_server();
    int n_err = rs.get_severity_count(UVM_ERROR) + rs.get_severity_count(UVM_FATAL);
    if (n_err == 0) `uvm_info("RESULT", "*** TEST PASSED ***", UVM_NONE)
    else            `uvm_info("RESULT", $sformatf("*** TEST FAILED (%0d errors) ***", n_err), UVM_NONE)
  endfunction
endclass

`define MEMCTRL_TEST(TNAME, VSEQ, KNOBS) \
class TNAME extends memctrl_base_test; \
  `uvm_component_utils(TNAME) \
  function new(string name, uvm_component parent); super.new(name, parent); endfunction \
  virtual function void configure(memctrl_env_cfg c); KNOBS endfunction \
  virtual function memctrl_base_vseq make_vseq(); return VSEQ::type_id::create("vseq"); endfunction \
endclass

`MEMCTRL_TEST(smoke_test,          smoke_vseq,          )
`MEMCTRL_TEST(page_hit_test,       page_hit_vseq,       )
`MEMCTRL_TEST(bank_conflict_test,  bank_conflict_vseq,  )
`MEMCTRL_TEST(bank_parallel_test,  bank_parallel_vseq,  c.axi_cfg.rready_low_pct = 0;)
`MEMCTRL_TEST(turnaround_test,     turnaround_vseq,     c.axi_cfg.rready_low_pct = 0;)
`MEMCTRL_TEST(refresh_stress_test, refresh_stress_vseq, c.axi_cfg.bready_low_pct = 0;)
`MEMCTRL_TEST(power_down_test,     power_down_vseq,     )
`MEMCTRL_TEST(self_refresh_test,   self_refresh_vseq,   c.axi_cfg.bready_low_pct = 20;)
`MEMCTRL_TEST(freq_change_test,    freq_change_vseq,    )
`MEMCTRL_TEST(full_random_test,    full_random_vseq,    c.axi_cfg.bready_low_pct = 10; c.axi_cfg.rready_low_pct = 20;)
`MEMCTRL_TEST(corner_test,         corner_vseq,         )
`MEMCTRL_TEST(backpressure_test,   backpressure_vseq,   )
`MEMCTRL_TEST(all_features_test,   all_features_vseq,   c.axi_cfg.bready_low_pct = 10; c.axi_cfg.rready_low_pct = 10;)

`undef MEMCTRL_TEST
