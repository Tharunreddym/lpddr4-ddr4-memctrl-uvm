`include "memctrl_report.svh"

// lp_if.sv
// Low power control interface (what a PMU would drive).

interface lp_if (input logic clk, input logic rst_n);
  logic       pd_en;
  logic       sr_req;
  logic       sr_ack;
  logic       mrw_req;
  logic [7:0] mrw_addr;
  logic [7:0] mrw_data;
  logic       mrw_ack;

  clocking drv_cb @(posedge clk);
    default input #1step output #100ps;
    output pd_en, sr_req, mrw_req, mrw_addr, mrw_data;
    input  sr_ack, mrw_ack;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1step;
    input pd_en, sr_req, sr_ack, mrw_req, mrw_addr, mrw_data, mrw_ack;
  endclocking

  // 4 phase handshake rules for the requester
  a_sr_req_hold: assert property (@(posedge clk) disable iff (!rst_n)
                    (sr_req && !sr_ack) |=> sr_req) else `MC_ERROR("LP_IF", "a_sr_req_hold failed")
  a_mrw_req_hold: assert property (@(posedge clk) disable iff (!rst_n)
                    (mrw_req && !mrw_ack) |=> (mrw_req && $stable(mrw_addr) && $stable(mrw_data))) else `MC_ERROR("LP_IF", "a_mrw_req_hold failed")
  // Controller side: ack only follows a request
  a_sr_ack_rise: assert property (@(posedge clk) disable iff (!rst_n) $rose(sr_ack)  |-> $past(sr_req)) else `MC_ERROR("LP_IF", "a_sr_ack_rise failed")
  a_mrw_ack_rise: assert property (@(posedge clk) disable iff (!rst_n) $rose(mrw_ack) |-> $past(mrw_req)) else `MC_ERROR("LP_IF", "a_mrw_ack_rise failed")

endinterface
