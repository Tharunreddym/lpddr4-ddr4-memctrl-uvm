// dram_if.sv
// Passive view of the DRAM command bus plus controller status, for the DRAM monitor.

interface dram_if (input logic clk, input logic rst_n);
  import memctrl_pkg::*;

  logic                  cke;
  dram_cmd_e             cmd;
  logic [BA_W-1:0]       ba;
  logic [ROW_W-1:0]      row;
  logic [COL_W-1:0]      col;
  logic [7:0]            mr_addr;
  logic [7:0]            mr_data;
  logic                  wrdata_en;
  logic [AXI_DATA_W-1:0] wrdata;
  logic [AXI_STRB_W-1:0] wrdata_mask;
  logic                  rddata_valid;
  logic [AXI_DATA_W-1:0] rddata;

  logic                  fe_pwr_en;
  logic                  fe_iso_en;
  logic [3:0]            ref_pend;
  logic [2:0]            ctrl_state;

  clocking mon_cb @(posedge clk);
    default input #1step;
    input cke, cmd, ba, row, col, mr_addr, mr_data;
    input wrdata_en, wrdata, wrdata_mask, rddata_valid, rddata;
    input fe_pwr_en, fe_iso_en, ref_pend, ctrl_state;
  endclocking
endinterface
