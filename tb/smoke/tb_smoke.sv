// tb_smoke.sv
// Directed and random smoke test that runs on free tools (Verilator 5 with --timing).
// It exercises the same DUT, DRAM model and SVA checker as the UVM environment,
// so the design can be regressed in CI without a commercial simulator.
//
// Phases
//   1. random reads and writes with byte strobes, end to end data check
//   2. page hit stream, bank conflict ping pong, 8 bank round robin (tRRD / tFAW)
//   3. pipelined write stream long enough to force urgent refresh
//   4. idle power down and wake up
//   5. MRW to MR13 (FSP switch), self refresh with front end power gating, traffic after exit

`timescale 1ns/1ps

module tb_smoke;
  import memctrl_pkg::*;

  logic clk = 0;
  logic rst_n = 0;
  always #0.625 clk = ~clk;  // 800 MHz

  // AXI
  logic                  awvalid = 0, awready;
  logic [AXI_ID_W-1:0]   awid = 0;
  logic [AXI_ADDR_W-1:0] awaddr = 0;
  logic [7:0]            awlen = 0;
  logic                  wvalid = 0, wready, wlast = 0;
  logic [AXI_DATA_W-1:0] wdata = 0;
  logic [AXI_STRB_W-1:0] wstrb = 0;
  logic                  bvalid, bready = 1;
  logic [AXI_ID_W-1:0]   bid;
  logic [1:0]            bresp;
  logic                  arvalid = 0, arready;
  logic [AXI_ID_W-1:0]   arid = 0;
  logic [AXI_ADDR_W-1:0] araddr = 0;
  logic [7:0]            arlen = 0;
  logic                  rvalid, rready = 1, rlast;
  logic [AXI_ID_W-1:0]   rid;
  logic [AXI_DATA_W-1:0] rdata;
  logic [1:0]            rresp;

  // Low power
  logic       pd_en = 0, sr_req = 0, mrw_req = 0;
  logic       sr_ack, mrw_ack;
  logic [7:0] mrw_addr = 0, mrw_data = 0;

  // DRAM bus
  logic                  dram_cke, dram_wrdata_en, dram_rddata_valid;
  dram_cmd_e             dram_cmd;
  logic [BA_W-1:0]       dram_ba;
  logic [ROW_W-1:0]      dram_row;
  logic [COL_W-1:0]      dram_col;
  logic [7:0]            dram_mr_addr, dram_mr_data;
  logic [AXI_DATA_W-1:0] dram_wrdata, dram_rddata;
  logic [AXI_STRB_W-1:0] dram_wrdata_mask;
  logic                  fe_pwr_en, fe_iso_en;
  logic [3:0]            ref_pend;
  logic [2:0]            ctrl_state;

`ifndef BUG_ID
  `define BUG_ID 0
`endif

  memctrl_top #(.BUG_ID(`BUG_ID)) dut (
    .clk, .rst_n,
    .awvalid, .awready, .awid, .awaddr, .awlen, .awsize(3'd3), .awburst(2'b01),
    .wvalid, .wready, .wdata, .wstrb, .wlast,
    .bvalid, .bready, .bid, .bresp,
    .arvalid, .arready, .arid, .araddr, .arlen, .arsize(3'd3), .arburst(2'b01),
    .rvalid, .rready, .rid, .rdata, .rresp, .rlast,
    .pd_en, .sr_req, .sr_ack, .mrw_req, .mrw_addr, .mrw_data, .mrw_ack,
    .dram_cke, .dram_cmd, .dram_ba, .dram_row, .dram_col,
    .dram_mr_addr, .dram_mr_data,
    .dram_wrdata_en, .dram_wrdata, .dram_wrdata_mask,
    .dram_rddata_valid, .dram_rddata,
    .fe_pwr_en, .fe_iso_en, .ref_pend, .ctrl_state
  );

  dram_model u_mem (
    .clk, .rst_n,
    .cke(dram_cke), .cmd(dram_cmd), .ba(dram_ba), .row(dram_row), .col(dram_col),
    .mr_addr(dram_mr_addr), .mr_data(dram_mr_data),
    .wrdata_en(dram_wrdata_en), .wrdata(dram_wrdata), .wrdata_mask(dram_wrdata_mask),
    .rddata_valid(dram_rddata_valid), .rddata(dram_rddata)
  );

  // ------------------------------------------------------------------
  // Reference memory and statistics
  // ------------------------------------------------------------------
  logic [7:0] ref_mem [logic [AXI_ADDR_W-1:0]];
  int errors = 0;
  int n_wr_beats = 0, n_rd_beats = 0;
  int n_ref = 0, n_ref_urgent = 0, n_pde = 0, n_sre = 0, n_mrw = 0, n_pre = 0, n_act = 0;
  int max_ref_pend = 0;

  // Count ACTs that land exactly at the tFAW limit (proof that tFAW was the binding rule)
  longint cyc_cnt = 0;
  longint act_t [4] = '{-1000, -1000, -1000, -1000};
  int n_act_at_tfaw = 0, n_act_at_trrd = 0;
  always @(posedge clk) if (rst_n) begin
    cyc_cnt <= cyc_cnt + 1;
    if (dram_cmd == CMD_ACT) begin
      if (cyc_cnt - act_t[0] == T_FAW) n_act_at_tfaw++;
      if (cyc_cnt - act_t[3] == T_RRD) n_act_at_trrd++;
      act_t[0] <= act_t[1]; act_t[1] <= act_t[2]; act_t[2] <= act_t[3]; act_t[3] <= cyc_cnt;
    end
  end

  // ref_pend drops on the same edge that puts REF on the bus, so look at last cycle's value
  logic [3:0] prev_pend = 0;
  always @(posedge clk) if (rst_n) begin
    prev_pend <= ref_pend;
    if (dram_cmd == CMD_REF) begin n_ref++; if (prev_pend >= REF_URGENT) n_ref_urgent++; end
    if (dram_cmd == CMD_PDE) n_pde++;
    if (dram_cmd == CMD_SRE) n_sre++;
    if (dram_cmd == CMD_MRW) n_mrw++;
    if (dram_cmd == CMD_PRE) n_pre++;
    if (dram_cmd == CMD_ACT) n_act++;
    if (int'(ref_pend) > max_ref_pend) max_ref_pend = int'(ref_pend);
  end

  function automatic logic [AXI_ADDR_W-1:0] mkaddr(int row, int bank, int col);
    logic [AXI_ADDR_W-1:0] a;
    a = '0;
    a[ROW_LSB +: ROW_W] = ROW_W'(row);
    a[BA_LSB  +: BA_W]  = BA_W'(bank);
    a[COL_LSB +: COL_W] = COL_W'(col);
    return a;
  endfunction

  // ------------------------------------------------------------------
  // AXI master tasks
  // ------------------------------------------------------------------
  // Inputs change at the falling edge. Handshakes are sampled shortly before the
  // rising edge, so the testbench never races the design.
  task automatic hs_wait(ref logic ready);
    forever begin
      #0.3;
      if (ready) begin @(posedge clk); return; end
      @(negedge clk);
    end
  endtask

  task automatic send_aw(input logic [AXI_ADDR_W-1:0] a, input int len, input int id);
    @(negedge clk);
    awaddr  = a;
    awlen   = 8'(len);
    awid    = AXI_ID_W'(id);
    awvalid = 1'b1;
    hs_wait(awready);
    @(negedge clk);
    awvalid = 1'b0;
  endtask

  task automatic send_w(input logic [AXI_ADDR_W-1:0] a, input int len, input bit full_strb);
    for (int i = 0; i <= len; i++) begin
      logic [AXI_DATA_W-1:0] d;
      logic [AXI_STRB_W-1:0] s;
      logic [AXI_ADDR_W-1:0] ba;
      d  = {$urandom, $urandom};
      s  = full_strb ? '1 : AXI_STRB_W'($urandom);
      ba = a + AXI_ADDR_W'(i * AXI_STRB_W);
      for (int j = 0; j < AXI_STRB_W; j++)
        if (s[j]) ref_mem[ba + AXI_ADDR_W'(j)] = d[j*8 +: 8];
      if (i != 0) @(negedge clk);
      wdata  = d;
      wstrb  = s;
      wlast  = (i == len);
      wvalid = 1'b1;
      hs_wait(wready);
      n_wr_beats++;
    end
    @(negedge clk);
    wvalid = 1'b0;
    wlast  = 1'b0;
  endtask

  int b_expected = 0, b_seen = 0;
  always @(posedge clk) if (rst_n && bvalid && bready) b_seen++;

  task automatic axi_write(input logic [AXI_ADDR_W-1:0] a, input int len, input bit full_strb = 1);
    send_aw(a, len, $urandom_range(0, 15));
    send_w(a, len, full_strb);
    b_expected++;
  endtask

  // Single beat write with AW and W presented together: one burst every two cycles.
  // Used to fill the queue with many banks quickly so tRRD and tFAW become the limit.
  task automatic axi_write_fast(input logic [AXI_ADDR_W-1:0] a);
    logic [AXI_DATA_W-1:0] d;
    d = {$urandom, $urandom};
    for (int j = 0; j < AXI_STRB_W; j++) ref_mem[a + AXI_ADDR_W'(j)] = d[j*8 +: 8];
    @(negedge clk);
    awaddr = a; awlen = 0; awid = AXI_ID_W'($urandom_range(0, 15)); awvalid = 1'b1;
    wdata = d; wstrb = '1; wlast = 1'b1; wvalid = 1'b1;
    hs_wait(awready);
    #0.1 awvalid = 1'b0;   // step off the clock edge before changing inputs
    hs_wait(wready);
    #0.1 wvalid = 1'b0;
    wlast  = 1'b0;
    n_wr_beats++;
    b_expected++;
  endtask

  task automatic wait_b();
    while (b_seen != b_expected) @(posedge clk);
  endtask

  task automatic axi_read_check(input logic [AXI_ADDR_W-1:0] a, input int len);
    int id;
    int beat;
    id = $urandom_range(0, 15);
    @(negedge clk);
    araddr  = a;
    arlen   = 8'(len);
    arid    = AXI_ID_W'(id);
    arvalid = 1'b1;
    hs_wait(arready);
    @(negedge clk);
    arvalid = 1'b0;
    beat = 0;
    while (beat <= len) begin
      rready = ($urandom_range(0, 7) != 0);  // light backpressure
      #0.3;
      if (rvalid && rready) begin
        logic [AXI_DATA_W-1:0] exp_d;
        logic [AXI_ADDR_W-1:0] ba;
        ba = a + AXI_ADDR_W'(beat * AXI_STRB_W);
        for (int j = 0; j < AXI_STRB_W; j++)
          exp_d[j*8 +: 8] = ref_mem.exists(ba + AXI_ADDR_W'(j)) ? ref_mem[ba + AXI_ADDR_W'(j)] : 8'h00;
        if (rdata !== exp_d) begin
          errors++;
          $error("[SMOKE] read mismatch addr=%h beat=%0d got=%h exp=%h", ba, beat, rdata, exp_d);
        end
        if (rid !== AXI_ID_W'(id)) begin errors++; $error("[SMOKE] RID mismatch"); end
        if (rlast !== (beat == len)) begin errors++; $error("[SMOKE] RLAST mismatch"); end
        n_rd_beats++;
        beat++;
      end
      @(negedge clk);
    end
    rready = 1'b1;
  endtask

  task automatic idle(input int n);
    repeat (n) @(posedge clk);
  endtask

  // ------------------------------------------------------------------
  // Test sequence
  // ------------------------------------------------------------------
  logic [AXI_ADDR_W-1:0] addrs [$];

  initial begin
    int seed;
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    void'($urandom(seed));
    $display("[SMOKE] seed=%0d BUG_ID=%0d", seed, `BUG_ID);

    idle(5);
    rst_n = 1;
    idle(5);

    // Phase 1: random traffic
    $display("[SMOKE] phase 1: random traffic");
    for (int i = 0; i < 60; i++) begin
      logic [AXI_ADDR_W-1:0] a;
      int len;
      len = $urandom_range(0, 7);
      a   = mkaddr($urandom_range(0, 7), $urandom_range(0, 7), $urandom_range(0, 1000) & ~7);
      axi_write(a, len, $urandom_range(0, 1));
      addrs.push_back(a);
      wait_b();
      if ($urandom_range(0, 1)) axi_read_check(addrs[$urandom_range(0, addrs.size()-1)], $urandom_range(0, 7));
    end
    foreach (addrs[i]) axi_read_check(addrs[i], 7);

    // Phase 2a: page hit stream (same row, sequential columns)
    $display("[SMOKE] phase 2: page hits, bank conflicts, bank parallel");
    for (int i = 0; i < 8; i++) axi_write(mkaddr(20, 2, i * 16), 15);
    wait_b();
    for (int i = 0; i < 8; i++) axi_read_check(mkaddr(20, 2, i * 16), 15);

    // Phase 2b: bank conflict ping pong (same bank, two rows)
    for (int i = 0; i < 12; i++) begin
      axi_write(mkaddr(30 + (i % 2), 5, i * 8), 3);
      wait_b();
    end
    for (int i = 0; i < 12; i++) axi_read_check(mkaddr(30 + (i % 2), 5, i * 8), 3);

    // Phase 2c: round robin over all 8 banks with single beat bursts, pipelined
    for (int r = 0; r < 4; r++)
      for (int b = 0; b < NUM_BANKS; b++)
        axi_write(mkaddr(100 + r, b, 0), 0);
    wait_b();
    for (int r = 0; r < 4; r++)
      for (int b = 0; b < NUM_BANKS; b++)
        axi_read_check(mkaddr(100 + r, b, 0), 0);

    // Phase 2d: close every bank (idle power down), then hit all 8 banks back to back.
    // The lookahead window opens banks at tRRD spacing and the fifth ACT waits for tFAW.
    for (int r = 0; r < 6; r++) begin
      pd_en = 1;
      idle(150);
      for (int b = 0; b < NUM_BANKS; b++) axi_write_fast(mkaddr(120 + r, b, 8 * r));
      wait_b();
      pd_en = 0;
      for (int b = 0; b < NUM_BANKS; b++) axi_read_check(mkaddr(120 + r, b, 8 * r), 0);
    end

    // Phase 3: pipelined write stream to force urgent refresh
    $display("[SMOKE] phase 3: refresh stress");
    begin
      int t0;
      t0 = $time;
      for (int i = 0; i < 2600; i++)
        axi_write(mkaddr(200 + ($urandom_range(0, 3)), $urandom_range(0, 7), ($urandom_range(0, 63)) * 16), 15);
      wait_b();
    end
    for (int i = 0; i < 20; i++) axi_read_check(mkaddr(200 + (i % 4), i % 8, 0), 15);

    // Phase 4: idle power down
    $display("[SMOKE] phase 4: power down");
    pd_en = 1;
    idle(400);
    axi_write(mkaddr(300, 1, 64), 7);
    wait_b();
    idle(300);
    axi_read_check(mkaddr(300, 1, 64), 7);
    idle(200);
    pd_en = 0;
    idle(20);

    // Phase 5: frequency set point switch and self refresh
    $display("[SMOKE] phase 5: MRW FSP switch + self refresh + power gating");
    axi_write(mkaddr(400, 3, 0), 15);   // traffic in flight when the request arrives
    mrw_addr = MR13;
    mrw_data = 8'h80;                   // FSP-OP = 1
    mrw_req  = 1;
    wait (mrw_ack);
    @(posedge clk);
    mrw_req  = 0;
    wait (!mrw_ack);
    wait_b();

    axi_write(mkaddr(401, 4, 0), 15);
    sr_req = 1;
    wait (sr_ack);
    idle(500);                          // front end domain is powered off here
    sr_req = 0;
    wait (!sr_ack);
    idle(T_XS + 20);
    wait_b();
    axi_read_check(mkaddr(400, 3, 0), 15);
    axi_read_check(mkaddr(401, 4, 0), 15);
    if (u_mem.fsp_op() != 1) begin errors++; $error("[SMOKE] MR13 FSP-OP not updated"); end

    idle(100);
    errors += u_mem.errors;
    $display("[SMOKE] ACT at tRRD=%0d ACT at tFAW=%0d", n_act_at_trrd, n_act_at_tfaw);
    if (n_act_at_tfaw == 0) begin errors++; $error("[SMOKE] tFAW never the binding constraint"); end
    $display("[SMOKE] wr_beats=%0d rd_beats=%0d ACT=%0d PRE=%0d REF=%0d (urgent %0d) max_ref_pend=%0d PDE=%0d SRE=%0d MRW=%0d",
             n_wr_beats, n_rd_beats, n_act, n_pre, n_ref, n_ref_urgent, max_ref_pend, n_pde, n_sre, n_mrw);
    if (n_ref_urgent == 0) begin errors++; $error("[SMOKE] urgent refresh never exercised"); end
    if (n_pde == 0)        begin errors++; $error("[SMOKE] power down never entered"); end
    if (n_sre == 0)        begin errors++; $error("[SMOKE] self refresh never entered"); end
    if (errors == 0) $display("[SMOKE] TEST PASSED");
    else             $display("[SMOKE] TEST FAILED errors=%0d", errors);
    $finish;
  end

  initial begin
    #5ms;
    $display("[SMOKE] timeout state=%0d q_empty=%0b fe_idle=%0b fe_quiet=%0b b_exp=%0d b_seen=%0d awvalid=%0b wvalid=%0b ref_pend=%0d pd_en=%0b cke=%0b",
             ctrl_state, dut.q_empty, dut.fe_idle, dut.fe_quiet, b_expected, b_seen, awvalid, wvalid, ref_pend, pd_en, dram_cke);
    $error("[SMOKE] timeout");
    $finish;
  end

endmodule
