// dram_monitor.sv
// Passive monitor for the DRAM command bus. Publishes every non NOP command with the
// cycle number and the controller status sampled in the same cycle.

class dram_cmd_item extends uvm_sequence_item;
  dram_cmd_e        cmd;
  bit [BA_W-1:0]    ba;
  bit [ROW_W-1:0]   row;
  bit [COL_W-1:0]   col;
  bit [7:0]         mr_addr;
  bit [7:0]         mr_data;
  bit               cke;
  bit [3:0]         ref_pend;
  longint unsigned  cycle;

  `uvm_object_utils_begin(dram_cmd_item)
    `uvm_field_enum(dram_cmd_e, cmd, UVM_ALL_ON)
    `uvm_field_int(ba,       UVM_ALL_ON)
    `uvm_field_int(row,      UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(col,      UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(mr_addr,  UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(mr_data,  UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(cycle,    UVM_ALL_ON | UVM_DEC)
  `uvm_object_utils_end

  function new(string name = "dram_cmd_item");
    super.new(name);
  endfunction

  function string convert2string();
    return $sformatf("@%0d %s ba=%0d row=%0h col=%0h", cycle, cmd.name(), ba, row, col);
  endfunction
endclass

class dram_monitor extends uvm_monitor;
  `uvm_component_utils(dram_monitor)
  virtual dram_if vif;
  uvm_analysis_port #(dram_cmd_item) ap;

  // ref_pend drops on the edge that puts REF on the bus, so keep last cycle's value
  bit [3:0] ref_pend_q;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    ap = new("ap", this);
    if (!uvm_config_db#(virtual dram_if)::get(this, "", "vif", vif))
      `uvm_fatal("NOVIF", "dram_if not found")
  endfunction

  task run_phase(uvm_phase phase);
    longint unsigned cyc = 0;
    forever begin
      @(vif.mon_cb);
      if (vif.rst_n !== 1'b1) begin
        cyc = 0;
        ref_pend_q = 0;
        continue;
      end
      if (vif.mon_cb.cmd != CMD_NOP) begin
        dram_cmd_item t = dram_cmd_item::type_id::create("cmd");
        t.cmd      = vif.mon_cb.cmd;
        t.ba       = vif.mon_cb.ba;
        t.row      = vif.mon_cb.row;
        t.col      = vif.mon_cb.col;
        t.mr_addr  = vif.mon_cb.mr_addr;
        t.mr_data  = vif.mon_cb.mr_data;
        t.cke      = vif.mon_cb.cke;
        t.ref_pend = ref_pend_q;
        t.cycle    = cyc;
        ap.write(t);
      end
      ref_pend_q = vif.mon_cb.ref_pend;
      cyc++;
    end
  endtask
endclass
