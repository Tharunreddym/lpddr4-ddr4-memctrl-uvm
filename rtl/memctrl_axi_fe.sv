// memctrl_axi_fe.sv
// AXI4 slave front end.
//  * Accepts one burst at a time (AW+W or AR), round robin between reads and writes.
//  * Splits each burst into one request per beat and pushes it into the request queue.
//  * Supports INCR bursts with AxSIZE = 3 (8 bytes). Other burst types are flagged by assertions.
//  * Holds the write response FIFO, the read info FIFO and the read data FIFO.
//  * Requests are served in order by the scheduler, so AXI ordering rules hold for any ID.

module memctrl_axi_fe
  import memctrl_pkg::*;
#(
  parameter int MAX_WR_BURSTS = 8,
  parameter int RD_CREDITS    = 16
) (
  input  logic                  clk,
  input  logic                  rst_n,

  // AXI4 write address
  input  logic                  awvalid,
  output logic                  awready,
  input  logic [AXI_ID_W-1:0]   awid,
  input  logic [AXI_ADDR_W-1:0] awaddr,
  input  logic [7:0]            awlen,
  input  logic [2:0]            awsize,
  input  logic [1:0]            awburst,
  // AXI4 write data
  input  logic                  wvalid,
  output logic                  wready,
  input  logic [AXI_DATA_W-1:0] wdata,
  input  logic [AXI_STRB_W-1:0] wstrb,
  input  logic                  wlast,
  // AXI4 write response
  output logic                  bvalid,
  input  logic                  bready,
  output logic [AXI_ID_W-1:0]   bid,
  output logic [1:0]            bresp,
  // AXI4 read address
  input  logic                  arvalid,
  output logic                  arready,
  input  logic [AXI_ID_W-1:0]   arid,
  input  logic [AXI_ADDR_W-1:0] araddr,
  input  logic [7:0]            arlen,
  input  logic [2:0]            arsize,
  input  logic [1:0]            arburst,
  // AXI4 read data
  output logic                  rvalid,
  input  logic                  rready,
  output logic [AXI_ID_W-1:0]   rid,
  output logic [AXI_DATA_W-1:0] rdata,
  output logic [1:0]            rresp,
  output logic                  rlast,

  // Request queue
  output logic                  q_push,
  output req_t                  q_req,
  input  logic                  q_full,

  // Control from scheduler
  input  logic                  fe_block,      // stop accepting new bursts (drain for SR / MRW)
  output logic                  fe_idle,       // no burst in progress
  output logic                  fe_quiet,      // idle and every response handed back

  // Scheduler events
  input  logic                  b_push,        // last WR beat of a burst issued
  input  logic [AXI_ID_W-1:0]   b_push_id,
  input  logic                  rinfo_push,    // RD command issued
  input  logic [AXI_ID_W-1:0]   rinfo_id,
  input  logic                  rinfo_last,

  // Read data from the PHY side
  input  logic                  rdata_push,
  input  logic [AXI_DATA_W-1:0] rdata_in,

  // Read credit for the scheduler
  output logic                  rd_credit_ok
);

  typedef enum logic [1:0] {FE_IDLE, FE_WR, FE_RD} fe_state_e;
  fe_state_e state;

  logic [AXI_ADDR_W-1:0] cur_addr;
  logic [AXI_ID_W-1:0]   cur_id;
  logic [7:0]            cur_len;
  logic [7:0]            beat;
  logic                  rr_prefer_rd;

  localparam int WBW = $clog2(MAX_WR_BURSTS + 1);
  localparam int RCW = $clog2(RD_CREDITS + 1);

  logic [WBW-1:0] wr_bursts_pending;
  logic [RCW-1:0] rd_outstanding;

  // ------------------------------------------------------------------
  // Arbitration and burst capture
  // ------------------------------------------------------------------
  wire can_take_aw = (state == FE_IDLE) && !fe_block && (wr_bursts_pending < WBW'(MAX_WR_BURSTS));
  wire can_take_ar = (state == FE_IDLE) && !fe_block;

  wire pick_aw = can_take_aw && awvalid && (!arvalid || !rr_prefer_rd);
  wire pick_ar = can_take_ar && arvalid && (!awvalid || rr_prefer_rd || !can_take_aw);

  assign awready = pick_aw;
  assign arready = pick_ar;

  wire aw_hs = awvalid && awready;
  wire ar_hs = arvalid && arready;

  assign wready = (state == FE_WR) && !q_full;
  wire w_hs = wvalid && wready;

  wire rd_beat_push = (state == FE_RD) && !q_full;
  wire last_beat    = (beat == cur_len);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state        <= FE_IDLE;
      cur_addr     <= '0;
      cur_id       <= '0;
      cur_len      <= '0;
      beat         <= '0;
      rr_prefer_rd <= 1'b0;
    end else begin
      unique case (state)
        FE_IDLE: begin
          if (aw_hs) begin
            state        <= FE_WR;
            cur_addr     <= awaddr;
            cur_id       <= awid;
            cur_len      <= awlen;
            beat         <= '0;
            rr_prefer_rd <= 1'b1;
          end else if (ar_hs) begin
            state        <= FE_RD;
            cur_addr     <= araddr;
            cur_id       <= arid;
            cur_len      <= arlen;
            beat         <= '0;
            rr_prefer_rd <= 1'b0;
          end
        end
        FE_WR: begin
          if (w_hs) begin
            cur_addr <= cur_addr + AXI_ADDR_W'(AXI_STRB_W);
            beat     <= beat + 1'b1;
            if (last_beat) state <= FE_IDLE;
          end
        end
        FE_RD: begin
          if (rd_beat_push) begin
            cur_addr <= cur_addr + AXI_ADDR_W'(AXI_STRB_W);
            beat     <= beat + 1'b1;
            if (last_beat) state <= FE_IDLE;
          end
        end
        default: state <= FE_IDLE;
      endcase
    end
  end

  // ------------------------------------------------------------------
  // Request queue push
  // ------------------------------------------------------------------
  assign q_push = w_hs || rd_beat_push;

  always_comb begin
    q_req       = '0;
    q_req.is_wr = (state == FE_WR);
    q_req.row   = addr_row(cur_addr);
    q_req.bank  = addr_bank(cur_addr);
    q_req.col   = addr_col(cur_addr);
    q_req.wdata = wdata;
    q_req.wstrb = (state == FE_WR) ? wstrb : '0;
    q_req.id    = cur_id;
    q_req.last  = last_beat;
  end

  // ------------------------------------------------------------------
  // Write response FIFO
  // ------------------------------------------------------------------
  logic b_empty, b_full;
  logic [$clog2(MAX_WR_BURSTS+1)-1:0] b_count;
  wire  b_hs = bvalid && bready;

  memctrl_fifo #(.W(AXI_ID_W), .DEPTH(MAX_WR_BURSTS)) u_bfifo (
    .clk, .rst_n,
    .push (b_push), .din (b_push_id),
    .pop  (b_hs),   .dout(bid),
    .empty(b_empty), .full(b_full), .count(b_count)
  );
  assign bvalid = !b_empty;
  assign bresp  = 2'b00;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) wr_bursts_pending <= '0;
    else case ({aw_hs, b_hs})
      2'b10:   wr_bursts_pending <= wr_bursts_pending + 1'b1;
      2'b01:   wr_bursts_pending <= wr_bursts_pending - 1'b1;
      default: ;
    endcase
  end

  // ------------------------------------------------------------------
  // Read info and read data FIFOs
  // ------------------------------------------------------------------
  logic ri_empty, ri_full, rd_empty, rd_full;
  logic [$clog2(RD_CREDITS+1)-1:0] ri_count, rd_count;
  logic [AXI_ID_W:0] ri_dout;
  wire  r_hs = rvalid && rready;

  memctrl_fifo #(.W(AXI_ID_W+1), .DEPTH(RD_CREDITS)) u_rinfo (
    .clk, .rst_n,
    .push (rinfo_push), .din ({rinfo_last, rinfo_id}),
    .pop  (r_hs),       .dout(ri_dout),
    .empty(ri_empty), .full(ri_full), .count(ri_count)
  );

  memctrl_fifo #(.W(AXI_DATA_W), .DEPTH(RD_CREDITS)) u_rdata (
    .clk, .rst_n,
    .push (rdata_push), .din (rdata_in),
    .pop  (r_hs),       .dout(rdata),
    .empty(rd_empty), .full(rd_full), .count(rd_count)
  );

  assign rvalid = !rd_empty;
  assign rid    = ri_dout[AXI_ID_W-1:0];
  assign rlast  = ri_dout[AXI_ID_W];
  assign rresp  = 2'b00;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) rd_outstanding <= '0;
    else case ({rinfo_push, r_hs})
      2'b10:   rd_outstanding <= rd_outstanding + 1'b1;
      2'b01:   rd_outstanding <= rd_outstanding - 1'b1;
      default: ;
    endcase
  end

  assign rd_credit_ok = (rd_outstanding < RCW'(RD_CREDITS));
  assign fe_idle      = (state == FE_IDLE);
  assign fe_quiet     = fe_idle && (wr_bursts_pending == '0) && (rd_outstanding == '0);

`ifndef SYNTHESIS
  // Only INCR bursts of 8 byte beats are supported
  a_aw_incr: assert property (@(posedge clk) disable iff (!rst_n) aw_hs |-> (awburst == 2'b01 && awsize == 3'd3));
  a_ar_incr: assert property (@(posedge clk) disable iff (!rst_n) ar_hs |-> (arburst == 2'b01 && arsize == 3'd3));
  // WLAST must match the beat count from AWLEN
  a_wlast:   assert property (@(posedge clk) disable iff (!rst_n) w_hs |-> (wlast == last_beat));
  // Read data never arrives without a matching info entry
  a_rinfo:   assert property (@(posedge clk) disable iff (!rst_n) rvalid |-> !ri_empty);
`endif

endmodule
