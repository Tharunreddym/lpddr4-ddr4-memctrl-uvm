// memctrl_top.sv
// DDR4 / LPDDR4 style memory controller top.
//
//   AXI4 slave --> [PD_FE: AXI front end + request queue] --> [PD_TOP: scheduler] --> DRAM command bus
//
// PD_TOP is always on. PD_FE is switched off during self refresh (see upf/memctrl.upf).

module memctrl_top
  import memctrl_pkg::*;
#(
  parameter int QDEPTH    = 8,
  parameter int LOOKAHEAD = 4,
  parameter int PG_EN     = 1,
  parameter int BUG_ID    = 0
) (
  input  logic                  clk,
  input  logic                  rst_n,

  // AXI4 slave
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

  // Low power control
  input  logic                  pd_en,
  input  logic                  sr_req,
  output logic                  sr_ack,
  input  logic                  mrw_req,
  input  logic [7:0]            mrw_addr,
  input  logic [7:0]            mrw_data,
  output logic                  mrw_ack,

  // DRAM side (DFI style)
  output logic                  dram_cke,
  output dram_cmd_e             dram_cmd,
  output logic [BA_W-1:0]       dram_ba,
  output logic [ROW_W-1:0]      dram_row,
  output logic [COL_W-1:0]      dram_col,
  output logic [7:0]            dram_mr_addr,
  output logic [7:0]            dram_mr_data,
  output logic                  dram_wrdata_en,
  output logic [AXI_DATA_W-1:0] dram_wrdata,
  output logic [AXI_STRB_W-1:0] dram_wrdata_mask,
  input  logic                  dram_rddata_valid,
  input  logic [AXI_DATA_W-1:0] dram_rddata,

  // Power domain control and status
  output logic                  fe_pwr_en,
  output logic                  fe_iso_en,
  output logic [3:0]            ref_pend,
  output logic [2:0]            ctrl_state
);

  req_t entry     [LOOKAHEAD];
  logic entry_vld [LOOKAHEAD];
  logic q_empty, q_pop, fe_block, fe_idle, fe_quiet, rd_credit_ok;
  logic b_push, rinfo_push, rinfo_last;
  logic [AXI_ID_W-1:0] b_push_id, rinfo_id;
  logic fe_rst_n;

  memctrl_fe_domain #(.QDEPTH(QDEPTH), .LOOKAHEAD(LOOKAHEAD)) u_fe (
    .clk, .fe_rst_n,
    .awvalid, .awready, .awid, .awaddr, .awlen, .awsize, .awburst,
    .wvalid, .wready, .wdata, .wstrb, .wlast,
    .bvalid, .bready, .bid, .bresp,
    .arvalid, .arready, .arid, .araddr, .arlen, .arsize, .arburst,
    .rvalid, .rready, .rid, .rdata, .rresp, .rlast,
    .entry, .entry_vld, .q_empty, .q_pop,
    .fe_block, .fe_idle, .fe_quiet, .rd_credit_ok,
    .b_push, .b_push_id,
    .rinfo_push, .rinfo_id, .rinfo_last,
    .rdata_push(dram_rddata_valid), .rdata_in(dram_rddata)
  );

  memctrl_sched #(.LOOKAHEAD(LOOKAHEAD), .PG_EN(PG_EN), .BUG_ID(BUG_ID)) u_sched (
    .clk, .rst_n,
    .entry, .entry_vld, .q_empty, .q_pop,
    .fe_idle, .fe_quiet, .rd_credit_ok, .fe_block,
    .b_push, .b_push_id, .rinfo_push, .rinfo_id, .rinfo_last,
    .pd_en, .sr_req, .sr_ack, .mrw_req, .mrw_addr, .mrw_data, .mrw_ack,
    .fe_pwr_en, .fe_iso_en, .fe_rst_n,
    .dram_cke, .dram_cmd, .dram_ba, .dram_row, .dram_col,
    .dram_mr_addr, .dram_mr_data,
    .dram_wrdata_en, .dram_wrdata, .dram_wrdata_mask,
    .ref_pend, .ctrl_state
  );

endmodule
