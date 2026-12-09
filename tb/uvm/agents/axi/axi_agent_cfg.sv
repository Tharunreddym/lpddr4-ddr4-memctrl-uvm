// axi_agent_cfg.sv

class axi_agent_cfg extends uvm_object;
  `uvm_object_utils(axi_agent_cfg)

  virtual axi_if         vif;
  uvm_active_passive_enum is_active = UVM_ACTIVE;

  // Percent of cycles with BREADY / RREADY low (response backpressure)
  int unsigned bready_low_pct = 0;
  int unsigned rready_low_pct = 10;

  // Bursts sent but not yet answered (B for writes, RLAST for reads). Updated by the driver.
  int unsigned outstanding = 0;

  function new(string name = "axi_agent_cfg");
    super.new(name);
  endfunction

  // Wait until every burst the driver sent has its response
  task wait_idle();
    wait (outstanding == 0);
  endtask
endclass
