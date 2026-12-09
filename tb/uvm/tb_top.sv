// tb_top.sv
// UVM testbench top: clock, reset, interfaces, DUT, DRAM model. The SVA checker is
// attached through tb/sva/memctrl_bind.sv.
//
// Run with +UVM_TESTNAME=<test>. Compile with +define+BUG_ID=<n> for negative tests.

`timescale 1ns/1ps
`include "uvm_macros.svh"

module tb_top;
  import uvm_pkg::*;
  import memctrl_pkg::*;
  import memctrl_uvm_pkg::*;

`ifndef BUG_ID
  `define BUG_ID 0
`endif

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #0.625 clk = ~clk;   // 800 MHz, tCK = 1.25 ns

  initial begin
    repeat (10) @(posedge clk);
    rst_n <= 1'b1;
  end

  axi_if  axi (.clk, .rst_n);
  lp_if   lp  (.clk, .rst_n);
  dram_if dfi (.clk, .rst_n);

  memctrl_top #(.BUG_ID(`BUG_ID)) dut (
    .clk, .rst_n,
    .awvalid(axi.awvalid), .awready(axi.awready), .awid(axi.awid), .awaddr(axi.awaddr),
    .awlen(axi.awlen), .awsize(axi.awsize), .awburst(axi.awburst),
    .wvalid(axi.wvalid), .wready(axi.wready), .wdata(axi.wdata), .wstrb(axi.wstrb), .wlast(axi.wlast),
    .bvalid(axi.bvalid), .bready(axi.bready), .bid(axi.bid), .bresp(axi.bresp),
    .arvalid(axi.arvalid), .arready(axi.arready), .arid(axi.arid), .araddr(axi.araddr),
    .arlen(axi.arlen), .arsize(axi.arsize), .arburst(axi.arburst),
    .rvalid(axi.rvalid), .rready(axi.rready), .rid(axi.rid), .rdata(axi.rdata),
    .rresp(axi.rresp), .rlast(axi.rlast),
    .pd_en(lp.pd_en), .sr_req(lp.sr_req), .sr_ack(lp.sr_ack),
    .mrw_req(lp.mrw_req), .mrw_addr(lp.mrw_addr), .mrw_data(lp.mrw_data), .mrw_ack(lp.mrw_ack),
    .dram_cke(dfi.cke), .dram_cmd(dfi.cmd), .dram_ba(dfi.ba), .dram_row(dfi.row), .dram_col(dfi.col),
    .dram_mr_addr(dfi.mr_addr), .dram_mr_data(dfi.mr_data),
    .dram_wrdata_en(dfi.wrdata_en), .dram_wrdata(dfi.wrdata), .dram_wrdata_mask(dfi.wrdata_mask),
    .dram_rddata_valid(dfi.rddata_valid), .dram_rddata(dfi.rddata),
    .fe_pwr_en(dfi.fe_pwr_en), .fe_iso_en(dfi.fe_iso_en),
    .ref_pend(dfi.ref_pend), .ctrl_state(dfi.ctrl_state)
  );

  dram_model u_mem (
    .clk, .rst_n,
    .cke(dfi.cke), .cmd(dfi.cmd), .ba(dfi.ba), .row(dfi.row), .col(dfi.col),
    .mr_addr(dfi.mr_addr), .mr_data(dfi.mr_data),
    .wrdata_en(dfi.wrdata_en), .wrdata(dfi.wrdata), .wrdata_mask(dfi.wrdata_mask),
    .rddata_valid(dfi.rddata_valid), .rddata(dfi.rddata)
  );

  initial begin
    uvm_config_db#(virtual axi_if )::set(null, "uvm_test_top",      "axi_vif", axi);
    uvm_config_db#(virtual lp_if  )::set(null, "uvm_test_top.env*", "vif",     lp);
    uvm_config_db#(virtual dram_if)::set(null, "uvm_test_top.env*", "vif",     dfi);
    run_test("smoke_test");
  end

  // Watchdog
  initial begin
    #(20ms);
    `uvm_fatal("TIMEOUT", "simulation watchdog expired")
  end

`ifdef DUMP
  initial begin
    $dumpfile("tb_top.vcd");
    $dumpvars(0, tb_top);
  end
`endif

endmodule
