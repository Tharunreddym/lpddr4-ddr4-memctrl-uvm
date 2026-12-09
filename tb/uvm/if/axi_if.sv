`include "memctrl_report.svh"

// axi_if.sv
// AXI4 interface with driver and monitor clocking blocks.

interface axi_if (input logic clk, input logic rst_n);
  import memctrl_pkg::*;

  logic                  awvalid;
  logic                  awready;
  logic [AXI_ID_W-1:0]   awid;
  logic [AXI_ADDR_W-1:0] awaddr;
  logic [7:0]            awlen;
  logic [2:0]            awsize;
  logic [1:0]            awburst;

  logic                  wvalid;
  logic                  wready;
  logic [AXI_DATA_W-1:0] wdata;
  logic [AXI_STRB_W-1:0] wstrb;
  logic                  wlast;

  logic                  bvalid;
  logic                  bready;
  logic [AXI_ID_W-1:0]   bid;
  logic [1:0]            bresp;

  logic                  arvalid;
  logic                  arready;
  logic [AXI_ID_W-1:0]   arid;
  logic [AXI_ADDR_W-1:0] araddr;
  logic [7:0]            arlen;
  logic [2:0]            arsize;
  logic [1:0]            arburst;

  logic                  rvalid;
  logic                  rready;
  logic [AXI_ID_W-1:0]   rid;
  logic [AXI_DATA_W-1:0] rdata;
  logic [1:0]            rresp;
  logic                  rlast;

  clocking drv_cb @(posedge clk);
    default input #1step output #100ps;
    output awvalid, awid, awaddr, awlen, awsize, awburst;
    output wvalid, wdata, wstrb, wlast;
    output bready;
    output arvalid, arid, araddr, arlen, arsize, arburst;
    output rready;
    input  awready, wready, bvalid, bid, bresp, arready, rvalid, rid, rdata, rresp, rlast;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1step;
    input awvalid, awready, awid, awaddr, awlen, awsize, awburst;
    input wvalid, wready, wdata, wstrb, wlast;
    input bvalid, bready, bid, bresp;
    input arvalid, arready, arid, araddr, arlen, arsize, arburst;
    input rvalid, rready, rid, rdata, rresp, rlast;
  endclocking

  // Master side protocol rules (the DUT side is covered by its own assertions)
  property p_stable(valid, ready, sig);
    @(posedge clk) disable iff (!rst_n) (valid && !ready) |=> $stable(sig);
  endproperty
  a_aw_hold: assert property (p_stable(awvalid, awready, {awvalid, awid, awaddr, awlen})) else `MC_ERROR("AXI_IF", "a_aw_hold failed")
  a_w_hold: assert property (p_stable(wvalid,  wready,  {wvalid, wdata, wstrb, wlast})) else `MC_ERROR("AXI_IF", "a_w_hold failed")
  a_ar_hold: assert property (p_stable(arvalid, arready, {arvalid, arid, araddr, arlen})) else `MC_ERROR("AXI_IF", "a_ar_hold failed")
  // Slave side: once valid, response stays until accepted
  a_b_hold: assert property (p_stable(bvalid, bready, {bvalid, bid, bresp})) else `MC_ERROR("AXI_IF", "a_b_hold failed")
  a_r_hold: assert property (p_stable(rvalid, rready, {rvalid, rid, rdata, rlast})) else `MC_ERROR("AXI_IF", "a_r_hold failed")

endinterface
