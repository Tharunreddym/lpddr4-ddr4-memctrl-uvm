// lp_agent.sv
// Low power agent: plays the role of a PMU.
//   LP_PD_ENABLE / LP_PD_DISABLE  set or clear the idle power down enable
//   LP_SELF_REFRESH               request SR, stay sr_cycles after ack, then exit
//   LP_MRW                        mode register write through the 4 phase handshake
// The monitor reports each completed operation with its latency.

typedef enum {LP_PD_ENABLE, LP_PD_DISABLE, LP_SELF_REFRESH, LP_MRW} lp_op_e;

class lp_item extends uvm_sequence_item;
  rand lp_op_e      op;
  rand int unsigned sr_cycles;
  rand bit [7:0]    mr_addr;
  rand bit [7:0]    mr_data;
  int unsigned      latency;      // filled by the monitor: req to ack cycles

  constraint c_sr { (op == LP_SELF_REFRESH) -> sr_cycles inside {[1:2000]}; }

  `uvm_object_utils_begin(lp_item)
    `uvm_field_enum(lp_op_e, op, UVM_ALL_ON)
    `uvm_field_int(sr_cycles,    UVM_ALL_ON)
    `uvm_field_int(mr_addr,      UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(mr_data,      UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(latency,      UVM_ALL_ON)
  `uvm_object_utils_end

  function new(string name = "lp_item");
    super.new(name);
  endfunction
endclass

typedef uvm_sequencer #(lp_item) lp_sequencer;

class lp_driver extends uvm_driver #(lp_item);
  `uvm_component_utils(lp_driver)
  virtual lp_if vif;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual lp_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "lp_if not found")
  endfunction

  task run_phase(uvm_phase phase);
    lp_item t;
    vif.pd_en    <= 1'b0;
    vif.sr_req   <= 1'b0;
    vif.mrw_req  <= 1'b0;
    vif.mrw_addr <= '0;
    vif.mrw_data <= '0;
    wait (vif.rst_n === 1'b1);
    @(vif.drv_cb);
    forever begin
      seq_item_port.get_next_item(t);
      case (t.op)
        LP_PD_ENABLE:  vif.drv_cb.pd_en <= 1'b1;
        LP_PD_DISABLE: vif.drv_cb.pd_en <= 1'b0;
        LP_SELF_REFRESH: begin
          vif.drv_cb.sr_req <= 1'b1;
          do @(vif.drv_cb); while (vif.drv_cb.sr_ack !== 1'b1);
          repeat (t.sr_cycles) @(vif.drv_cb);
          vif.drv_cb.sr_req <= 1'b0;
          do @(vif.drv_cb); while (vif.drv_cb.sr_ack !== 1'b0);
        end
        LP_MRW: begin
          vif.drv_cb.mrw_addr <= t.mr_addr;
          vif.drv_cb.mrw_data <= t.mr_data;
          vif.drv_cb.mrw_req  <= 1'b1;
          do @(vif.drv_cb); while (vif.drv_cb.mrw_ack !== 1'b1);
          vif.drv_cb.mrw_req  <= 1'b0;
          do @(vif.drv_cb); while (vif.drv_cb.mrw_ack !== 1'b0);
        end
      endcase
      @(vif.drv_cb);
      seq_item_port.item_done();
    end
  endtask
endclass

class lp_monitor extends uvm_monitor;
  `uvm_component_utils(lp_monitor)
  virtual lp_if vif;
  uvm_analysis_port #(lp_item) ap;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    ap = new("ap", this);
    if (!uvm_config_db#(virtual lp_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "lp_if not found")
  endfunction

  task run_phase(uvm_phase phase);
    bit          pd_q, sr_req_q, mrw_req_q;
    int unsigned sr_t0, mrw_t0, cyc;
    pd_q = 0; sr_req_q = 0; mrw_req_q = 0; cyc = 0; sr_t0 = 0; mrw_t0 = 0;
    forever begin
      @(vif.mon_cb);
      cyc++;
      if (vif.rst_n !== 1'b1) continue;
      if (vif.mon_cb.pd_en !== pd_q) begin
        lp_item t = lp_item::type_id::create("pd");
        t.op = vif.mon_cb.pd_en ? LP_PD_ENABLE : LP_PD_DISABLE;
        ap.write(t);
        pd_q = vif.mon_cb.pd_en;
      end
      if (vif.mon_cb.sr_req && !sr_req_q) sr_t0 = cyc;
      if (vif.mon_cb.sr_req && vif.mon_cb.sr_ack && sr_t0 != 0) begin
        lp_item t = lp_item::type_id::create("sr");
        t.op      = LP_SELF_REFRESH;
        t.latency = cyc - sr_t0;
        ap.write(t);
        sr_t0 = 0;
      end
      if (vif.mon_cb.mrw_req && !mrw_req_q) mrw_t0 = cyc;
      if (vif.mon_cb.mrw_req && vif.mon_cb.mrw_ack && mrw_t0 != 0) begin
        lp_item t = lp_item::type_id::create("mrw");
        t.op      = LP_MRW;
        t.mr_addr = vif.mon_cb.mrw_addr;
        t.mr_data = vif.mon_cb.mrw_data;
        t.latency = cyc - mrw_t0;
        ap.write(t);
        mrw_t0 = 0;
      end
      sr_req_q  = vif.mon_cb.sr_req;
      mrw_req_q = vif.mon_cb.mrw_req;
    end
  endtask
endclass

class lp_agent extends uvm_agent;
  `uvm_component_utils(lp_agent)
  lp_sequencer sqr;
  lp_driver    drv;
  lp_monitor   mon;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    sqr = lp_sequencer::type_id::create("sqr", this);
    drv = lp_driver::type_id::create("drv", this);
    mon = lp_monitor::type_id::create("mon", this);
  endfunction

  function void connect_phase(uvm_phase phase);
    drv.seq_item_port.connect(sqr.seq_item_export);
  endfunction
endclass
