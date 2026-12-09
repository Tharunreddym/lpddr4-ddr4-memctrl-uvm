// memctrl_reqq.sv
// In order request queue. The scheduler can look at the first LOOKAHEAD entries
// to open or close banks early, but column commands always leave from the head.

module memctrl_reqq
  import memctrl_pkg::*;
#(
  parameter int DEPTH     = 8,
  parameter int LOOKAHEAD = 4
) (
  input  logic  clk,
  input  logic  rst_n,
  input  logic  push,
  input  req_t  push_req,
  input  logic  pop,
  output logic  full,
  output logic  empty,
  output logic [$clog2(DEPTH+1)-1:0] count,
  output req_t  entry [LOOKAHEAD],
  output logic  entry_vld [LOOKAHEAD]
);
  localparam int CW = $clog2(DEPTH+1);
  localparam int AW = $clog2(DEPTH);

  req_t q [DEPTH];

  assign full  = (count == CW'(DEPTH));
  assign empty = (count == '0);

  wire do_push = push && !full;
  wire do_pop  = pop && !empty;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      count <= '0;
      for (int i = 0; i < DEPTH; i++) q[i] <= '0;
    end else begin
      if (do_pop) begin
        for (int i = 0; i < DEPTH-1; i++) q[i] <= q[i+1];
        q[DEPTH-1] <= '0;
        if (do_push) q[AW'(count - 1'b1)] <= push_req;
      end else if (do_push) begin
        q[AW'(count)] <= push_req;
      end
      case ({do_push, do_pop})
        2'b10:   count <= count + 1'b1;
        2'b01:   count <= count - 1'b1;
        default: ;
      endcase
    end
  end

  always_comb begin
    for (int k = 0; k < LOOKAHEAD; k++) begin
      entry[k]     = q[k];
      entry_vld[k] = (CW'(k) < count);
    end
  end

`ifndef SYNTHESIS
  a_no_push_full: assert property (@(posedge clk) disable iff (!rst_n) push |-> !full);
  a_no_pop_empty: assert property (@(posedge clk) disable iff (!rst_n) pop  |-> !empty);
`endif

endmodule
