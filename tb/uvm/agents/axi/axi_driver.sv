// axi_driver.sv
// AXI4 master driver.
//  * Request side is pipelined: the driver sends AW+W or AR for each item and moves on
//    without waiting for the response, so the DUT queue can stay full.
//  * Writes and reads use separate lanes, so AW and AR can be valid in the same cycle and
//    the DUT's read/write arbitration is exercised. Within a lane, order is kept.
//  * Two background threads accept B and R with optional random backpressure and keep
//    cfg.outstanding up to date.

class axi_driver extends uvm_driver #(axi_seq_item);
  `uvm_component_utils(axi_driver)

  axi_agent_cfg  cfg;
  virtual axi_if vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(axi_agent_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("NOCFG", "axi_agent_cfg not found")
    vif = cfg.vif;
  endfunction

  task run_phase(uvm_phase phase);
    reset_signals();
    wait (vif.rst_n === 1'b1);
    @(vif.drv_cb);
    fork
      b_responder();
      r_responder();
      request_loop();
    join
  endtask

  task reset_signals();
    vif.awvalid <= 1'b0;
    vif.awid    <= '0;
    vif.awaddr  <= '0;
    vif.awlen   <= '0;
    vif.awsize  <= 3'd3;
    vif.awburst <= 2'b01;
    vif.wvalid  <= 1'b0;
    vif.wdata   <= '0;
    vif.wstrb   <= '0;
    vif.wlast   <= 1'b0;
    vif.bready  <= 1'b1;
    vif.arvalid <= 1'b0;
    vif.arid    <= '0;
    vif.araddr  <= '0;
    vif.arlen   <= '0;
    vif.arsize  <= 3'd3;
    vif.arburst <= 2'b01;
    vif.rready  <= 1'b1;
  endtask

  mailbox #(axi_seq_item) wr_lane = new();
  mailbox #(axi_seq_item) rd_lane = new();

  // Items are handed to a lane and completed at once, so the sequence can keep both lanes busy.
  // cfg.outstanding counts from hand-off until the response, so wait_idle() also covers
  // items still waiting in a lane.
  task request_loop();
    axi_seq_item tr;
    fork
      forever begin
        axi_seq_item w;
        wr_lane.get(w);
        repeat (w.delay) @(vif.drv_cb);
        drive_write(w);
      end
      forever begin
        axi_seq_item r;
        rd_lane.get(r);
        repeat (r.delay) @(vif.drv_cb);
        drive_read(r);
      end
    join_none
    forever begin
      seq_item_port.get_next_item(tr);
      cfg.outstanding++;
      if (tr.is_write) wr_lane.put(tr);
      else             rd_lane.put(tr);
      // keep each lane at most a couple of items deep so sequence timing still means something
      while (wr_lane.num() + rd_lane.num() > 2) @(vif.drv_cb);
      seq_item_port.item_done();
    end
  endtask

  task drive_write(axi_seq_item tr);
    vif.drv_cb.awvalid <= 1'b1;
    vif.drv_cb.awid    <= tr.id;
    vif.drv_cb.awaddr  <= tr.addr;
    vif.drv_cb.awlen   <= tr.len;
    vif.drv_cb.awsize  <= 3'd3;
    vif.drv_cb.awburst <= 2'b01;
    do @(vif.drv_cb); while (vif.drv_cb.awready !== 1'b1);
    vif.drv_cb.awvalid <= 1'b0;

    for (int i = 0; i <= tr.len; i++) begin
      vif.drv_cb.wvalid <= 1'b1;
      vif.drv_cb.wdata  <= tr.data[i];
      vif.drv_cb.wstrb  <= tr.strb[i];
      vif.drv_cb.wlast  <= (i == tr.len);
      do @(vif.drv_cb); while (vif.drv_cb.wready !== 1'b1);
    end
    vif.drv_cb.wvalid <= 1'b0;
    vif.drv_cb.wlast  <= 1'b0;
  endtask

  task drive_read(axi_seq_item tr);
    vif.drv_cb.arvalid <= 1'b1;
    vif.drv_cb.arid    <= tr.id;
    vif.drv_cb.araddr  <= tr.addr;
    vif.drv_cb.arlen   <= tr.len;
    vif.drv_cb.arsize  <= 3'd3;
    vif.drv_cb.arburst <= 2'b01;
    do @(vif.drv_cb); while (vif.drv_cb.arready !== 1'b1);
    vif.drv_cb.arvalid <= 1'b0;
  endtask

  // The ready value driven in one iteration is what the DUT sees at the next edge
  task b_responder();
    bit rdy = 1'b1;
    forever begin
      @(vif.drv_cb);
      if (vif.drv_cb.bvalid === 1'b1 && rdy) cfg.outstanding--;
      rdy = ($urandom_range(0, 99) >= cfg.bready_low_pct);
      vif.drv_cb.bready <= rdy;
    end
  endtask

  task r_responder();
    bit rdy = 1'b1;
    forever begin
      @(vif.drv_cb);
      if (vif.drv_cb.rvalid === 1'b1 && rdy && vif.drv_cb.rlast === 1'b1) cfg.outstanding--;
      rdy = ($urandom_range(0, 99) >= cfg.rready_low_pct);
      vif.drv_cb.rready <= rdy;
    end
  endtask

endclass
