// axi_seq_item.sv
// One AXI4 burst. The monitor also uses this class to report events to the scoreboard.

typedef enum {AXI_EV_WRITE_ADDR, AXI_EV_WRITE_DATA, AXI_EV_WRITE_RESP,
              AXI_EV_READ_ADDR,  AXI_EV_READ_DATA} axi_event_e;

class axi_seq_item extends uvm_sequence_item;

  rand bit                  is_write;
  rand bit [AXI_ID_W-1:0]   id;
  rand bit [AXI_ADDR_W-1:0] addr;
  rand bit [7:0]            len;
  rand bit [AXI_DATA_W-1:0] data[];
  rand bit [AXI_STRB_W-1:0] strb[];
  rand int unsigned         delay;      // idle cycles before the address phase

  // Filled by the monitor
  axi_event_e               ev;
  bit [1:0]                 resp;
  bit [1:0]                 rresp[];
  int                       beats_seen;  // monitor bookkeeping for read bursts

  constraint c_len    { len inside {[0:15]}; }
  constraint c_align  { addr[2:0] == 3'b000; }
  constraint c_4k     { (32'(addr[11:0]) + (32'(len) + 1) * 8) <= 4096; }
  constraint c_sizes  { data.size() == 32'(len) + 1; strb.size() == 32'(len) + 1; }
  constraint c_strb   { foreach (strb[i]) soft strb[i] == '1; }
  constraint c_delay  { soft delay inside {[0:2]}; }

  `uvm_object_utils_begin(axi_seq_item)
    `uvm_field_int(is_write, UVM_ALL_ON)
    `uvm_field_int(id,       UVM_ALL_ON)
    `uvm_field_int(addr,     UVM_ALL_ON | UVM_HEX)
    `uvm_field_int(len,      UVM_ALL_ON)
    `uvm_field_array_int(data, UVM_ALL_ON | UVM_HEX)
    `uvm_field_array_int(strb, UVM_ALL_ON | UVM_HEX)
  `uvm_object_utils_end

  function new(string name = "axi_seq_item");
    super.new(name);
  endfunction

  function string convert2string();
    return $sformatf("%s id=%0h addr=%08h len=%0d", is_write ? "WR" : "RD", id, addr, len);
  endfunction

endclass
