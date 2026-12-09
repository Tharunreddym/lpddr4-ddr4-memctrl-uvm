// axi_monitor.sv
// Watches all five AXI channels and publishes events in the order they happen:
//   WRITE_ADDR  at AW handshake (address and length, no data yet)
//   WRITE_DATA  at the WLAST handshake (full burst data and strobes)
//   WRITE_RESP  at the B handshake
//   READ_ADDR   at AR handshake
//   READ_DATA   at the RLAST handshake (full burst data)
// The scoreboard relies on this ordering to know which writes a read must observe.

class axi_monitor extends uvm_monitor;
  `uvm_component_utils(axi_monitor)

  axi_agent_cfg  cfg;
  virtual axi_if vif;

  uvm_analysis_port #(axi_seq_item) ap;

  // Write bursts whose address was seen but whose data is still arriving (AXI keeps W in AW order)
  axi_seq_item wr_q[$];
  // Read bursts waiting for data, one queue per ID
  axi_seq_item rd_q[int][$];

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    ap = new("ap", this);
    if (!uvm_config_db#(axi_agent_cfg)::get(this, "", "cfg", cfg))
      `uvm_fatal("NOCFG", "axi_agent_cfg not found")
    vif = cfg.vif;
  endfunction

  task run_phase(uvm_phase phase);
    axi_seq_item w_cur;
    int          w_beat;
    w_cur  = null;
    w_beat = 0;
    forever begin
      @(vif.mon_cb);
      if (vif.rst_n !== 1'b1) begin
        wr_q.delete();
        rd_q.delete();
        w_cur = null;
        continue;
      end

      // AW
      if (vif.mon_cb.awvalid && vif.mon_cb.awready) begin
        axi_seq_item t = axi_seq_item::type_id::create("aw");
        t.is_write = 1'b1;
        t.id       = vif.mon_cb.awid;
        t.addr     = vif.mon_cb.awaddr;
        t.len      = vif.mon_cb.awlen;
        t.data     = new[int'(t.len) + 1];
        t.strb     = new[int'(t.len) + 1];
        t.ev       = AXI_EV_WRITE_ADDR;
        wr_q.push_back(t);
        publish(t);
      end

      // W
      if (vif.mon_cb.wvalid && vif.mon_cb.wready) begin
        if (w_cur == null) begin
          if (wr_q.size() == 0) `uvm_error("AXI_MON", "W beat with no write address")
          else begin
            w_cur  = wr_q.pop_front();
            w_beat = 0;
          end
        end
        if (w_cur != null) begin
          w_cur.data[w_beat] = vif.mon_cb.wdata;
          w_cur.strb[w_beat] = vif.mon_cb.wstrb;
          if (vif.mon_cb.wlast != (w_beat == int'(w_cur.len)))
            `uvm_error("AXI_MON", $sformatf("WLAST mismatch on beat %0d of %s", w_beat, w_cur.convert2string()))
          w_beat++;
          if (vif.mon_cb.wlast) begin
            w_cur.ev = AXI_EV_WRITE_DATA;
            publish(w_cur);
            w_cur = null;
          end
        end
      end

      // B
      if (vif.mon_cb.bvalid && vif.mon_cb.bready) begin
        axi_seq_item t = axi_seq_item::type_id::create("b");
        t.is_write = 1'b1;
        t.id       = vif.mon_cb.bid;
        t.resp     = vif.mon_cb.bresp;
        t.ev       = AXI_EV_WRITE_RESP;
        publish(t);
      end

      // AR
      if (vif.mon_cb.arvalid && vif.mon_cb.arready) begin
        axi_seq_item t = axi_seq_item::type_id::create("ar");
        t.is_write = 1'b0;
        t.id       = vif.mon_cb.arid;
        t.addr     = vif.mon_cb.araddr;
        t.len      = vif.mon_cb.arlen;
        t.data     = new[int'(t.len) + 1];
        t.rresp    = new[int'(t.len) + 1];
        t.ev       = AXI_EV_READ_ADDR;
        rd_q[int'(t.id)].push_back(t);
        publish(t);
      end

      // R
      if (vif.mon_cb.rvalid && vif.mon_cb.rready) begin
        int id = int'(vif.mon_cb.rid);
        if (!rd_q.exists(id) || rd_q[id].size() == 0) begin
          `uvm_error("AXI_MON", $sformatf("R beat for id %0h with no read address", id))
        end else begin
          axi_seq_item t = rd_q[id][0];
          int b = t.beats_seen;
          t.data[b]  = vif.mon_cb.rdata;
          t.rresp[b] = vif.mon_cb.rresp;
          if (vif.mon_cb.rlast != (b == int'(t.len)))
            `uvm_error("AXI_MON", $sformatf("RLAST mismatch on beat %0d of %s", b, t.convert2string()))
          t.beats_seen++;
          if (vif.mon_cb.rlast) begin
            void'(rd_q[id].pop_front());
            t.ev = AXI_EV_READ_DATA;
            publish(t);
          end
        end
      end
    end
  endtask

  function void publish(axi_seq_item t);
    axi_seq_item c;
    $cast(c, t.clone());
    c.ev = t.ev;
    c.rresp = t.rresp;
    ap.write(c);
  endfunction

endclass
