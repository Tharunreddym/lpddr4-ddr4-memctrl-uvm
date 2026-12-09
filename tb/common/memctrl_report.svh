// memctrl_report.svh
// Error reporting for modules and interfaces (model, checker, interface assertions).
// In the UVM build (+define+MEMCTRL_UVM) errors go through the UVM report server, so they
// count toward the test result. In the smoke build they use $error.
`ifndef MEMCTRL_REPORT_SVH
`define MEMCTRL_REPORT_SVH
`ifdef MEMCTRL_UVM
  `define MC_ERROR(ID, MSG) uvm_pkg::uvm_report_error(ID, MSG, uvm_pkg::UVM_NONE, `__FILE__, `__LINE__);
`else
  `define MC_ERROR(ID, MSG) $error("[%s] %s", ID, MSG);
`endif
`endif
