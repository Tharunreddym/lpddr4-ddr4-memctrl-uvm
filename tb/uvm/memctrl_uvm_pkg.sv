// memctrl_uvm_pkg.sv
// Everything class based for the UVM environment.

package memctrl_uvm_pkg;
  timeunit 1ns;
  timeprecision 1ps;

  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import memctrl_pkg::*;

  // Agents
  `include "agents/axi/axi_seq_item.sv"
  `include "agents/axi/axi_agent_cfg.sv"
  `include "agents/axi/axi_driver.sv"
  `include "agents/axi/axi_monitor.sv"
  `include "agents/axi/axi_agent.sv"
  `include "agents/lp/lp_agent.sv"
  `include "agents/dram/dram_monitor.sv"

  // Environment
  `include "env/memctrl_scoreboard.sv"
  `include "env/memctrl_coverage.sv"
  `include "env/memctrl_env.sv"

  // Sequences and tests
  `include "seq/axi_seqs.sv"
  `include "seq/lp_seqs.sv"
  `include "test/memctrl_tests.sv"
endpackage
