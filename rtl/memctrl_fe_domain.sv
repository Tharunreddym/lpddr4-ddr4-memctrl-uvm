// memctrl_fe_domain.sv
// Everything in the switchable front end power domain (PD_FE in upf/memctrl.upf):
// the AXI4 slave front end and the request queue.

module memctrl_fe_domain
  import memctrl_pkg::*;
#(
  parameter int QDEPTH    = 8,
  parameter int LOOKAHEAD = 4
) (
  input  logic                  clk,
  input  logic                  fe_rst_n,

  input  logic                  awvalid,
  output logic                  awready,
  input  logic [AXI_ID_W-1:0]   awid,
  input  logic [AXI_ADDR_W-1:0] awaddr,
  input  logic [7:0]            awlen,
  input  logic [2:0]            awsize,
  input  logic [1:0]            awburst,
  input  logic                  wvalid,
  output logic                  wready,
  input  logic [AXI_DATA_W-1:0] wdata,
  input  logic [AXI_STRB_W-1:0] wstrb,
  input  logic                  wlast,
  output logic                  bvalid,
  input  logic                  bready,
  output logic [AXI_ID_W-1:0]   bid,
  output logic [1:0]            bresp,
  input  logic                  arvalid,
  output logic                  arready,
  input  logic [AXI_ID_W-1:0]   arid,
  input  logic [AXI_ADDR_W-1:0] araddr,
  input  logic [7:0]            arlen,
  input  logic [2:0]            arsize,
  input  logic [1:0]            arburst,
  output logic                  rvalid,
  input  logic                  rready,
  output logic [AXI_ID_W-1:0]   rid,
  output logic [AXI_DATA_W-1:0] rdata,
  output logic [1:0]            rresp,
  output logic                  rlast,

  // To / from the always on scheduler
  output req_t                  entry     [LOOKAHEAD],
  output logic                  entry_vld [LOOKAHEAD],
  output logic                  q_empty,
  input  logic                  q_pop,
  input  logic                  fe_block,
  output logic                  fe_idle,
  output logic                  fe_quiet,
  output logic                  rd_credit_ok,
  input  logic                  b_push,
  input  logic [AXI_ID_W-1:0]   b_push_id,
  input  logic                  rinfo_push,
  input  logic [AXI_ID_W-1:0]   rinfo_id,
  input  logic                  rinfo_last,
  input  logic                  rdata_push,
  input  logic [AXI_DATA_W-1:0] rdata_in
);

  logic q_push, q_full;
  req_t q_req;
  logic [$clog2(QDEPTH+1)-1:0] q_count;

  memctrl_axi_fe u_axi_fe (
    .clk, .rst_n(fe_rst_n),
    .awvalid, .awready, .awid, .awaddr, .awlen, .awsize, .awburst,
    .wvalid, .wready, .wdata, .wstrb, .wlast,
    .bvalid, .bready, .bid, .bresp,
    .arvalid, .arready, .arid, .araddr, .arlen, .arsize, .arburst,
    .rvalid, .rready, .rid, .rdata, .rresp, .rlast,
    .q_push, .q_req, .q_full,
    .fe_block, .fe_idle, .fe_quiet,
    .b_push, .b_push_id,
    .rinfo_push, .rinfo_id, .rinfo_last,
    .rdata_push, .rdata_in,
    .rd_credit_ok
  );

  memctrl_reqq #(.DEPTH(QDEPTH), .LOOKAHEAD(LOOKAHEAD)) u_reqq (
    .clk, .rst_n(fe_rst_n),
    .push(q_push), .push_req(q_req),
    .pop(q_pop),
    .full(q_full), .empty(q_empty), .count(q_count),
    .entry, .entry_vld
  );

endmodule
