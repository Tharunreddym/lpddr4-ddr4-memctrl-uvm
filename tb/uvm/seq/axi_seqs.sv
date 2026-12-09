// axi_seqs.sv
// AXI traffic sequences. Each one targets a specific scheduler behavior.

function automatic bit [AXI_ADDR_W-1:0] mk_addr(int row, int bank, int col);
  bit [AXI_ADDR_W-1:0] a = '0;
  a[ROW_LSB +: ROW_W] = ROW_W'(row);
  a[BA_LSB  +: BA_W]  = BA_W'(bank);
  a[COL_LSB +: COL_W] = COL_W'(col);
  return a;
endfunction

class axi_base_seq extends uvm_sequence #(axi_seq_item);
  `uvm_object_utils(axi_base_seq)

  // Addresses written so far, so read sequences can target real data
  static bit [AXI_ADDR_W-1:0] written[$];

  function new(string name = "axi_base_seq");
    super.new(name);
  endfunction

  task do_burst(bit is_wr, bit [AXI_ADDR_W-1:0] a, int unsigned n_len,
                bit partial = 0, int unsigned gap = 0);
    axi_seq_item t = axi_seq_item::type_id::create("t");
    start_item(t);
    if (!t.randomize() with {
          is_write == is_wr;
          addr     == a;
          len      == n_len;
          delay    == gap;
          if (partial) { foreach (strb[i]) strb[i] inside {[8'h01 : 8'hFE]}; }
        })
      `uvm_fatal("RAND", "axi_seq_item randomize failed")
    finish_item(t);
    if (is_wr) written.push_back(a);
  endtask

  task wr(bit [AXI_ADDR_W-1:0] a, int unsigned n_len, bit partial = 0, int unsigned gap = 0);
    do_burst(1'b1, a, n_len, partial, gap);
  endtask

  task rd(bit [AXI_ADDR_W-1:0] a, int unsigned n_len, int unsigned gap = 0);
    do_burst(1'b0, a, n_len, 1'b0, gap);
  endtask
endclass

// Random reads and writes in a small window of rows so reads usually hit written data
class axi_rand_seq extends axi_base_seq;
  `uvm_object_utils(axi_rand_seq)
  int unsigned n_items  = 200;
  int unsigned max_row  = 7;
  int unsigned wr_pct   = 50;
  int unsigned max_gap  = 2;

  function new(string name = "axi_rand_seq");
    super.new(name);
  endfunction

  task body();
    repeat (n_items) begin
      int unsigned len = $urandom_range(0, 15);
      bit [AXI_ADDR_W-1:0] a;
      if ($urandom_range(0, 99) < wr_pct || written.size() == 0) begin
        a = mk_addr($urandom_range(0, max_row), $urandom_range(0, NUM_BANKS-1),
                    $urandom_range(0, (1 << COL_W) - 16));
        a[11:0] = (a[11:0] > 12'(4096 - (len + 1) * 8)) ? 12'(4096 - (len + 1) * 8) : a[11:0];
        a[2:0]  = '0;
        wr(a, len, $urandom_range(0, 3) == 0, $urandom_range(0, max_gap));
      end else begin
        a = written[$urandom_range(0, written.size() - 1)];
        rd(a, len_fit(a, len), $urandom_range(0, max_gap));
      end
    end
  endtask

  // Shrink a read so it does not cross a 4 KB boundary
  function int unsigned len_fit(bit [AXI_ADDR_W-1:0] a, int unsigned len);
    int unsigned room = (4096 - int'(a[11:0])) / 8;
    return (len + 1 > room) ? room - 1 : len;
  endfunction
endclass

// Sequential bursts inside one row: page hits back to back
class axi_page_hit_seq extends axi_base_seq;
  `uvm_object_utils(axi_page_hit_seq)
  int unsigned row = 40, bank = 2, n_bursts = 32;
  function new(string name = "axi_page_hit_seq");
    super.new(name);
  endfunction
  task body();
    for (int i = 0; i < n_bursts; i++) wr(mk_addr(row, bank, i * 16), 15);
    for (int i = 0; i < n_bursts; i++) rd(mk_addr(row, bank, i * 16), 15);
  endtask
endclass

// Two rows in the same bank, alternating: every access is a page conflict
class axi_bank_conflict_seq extends axi_base_seq;
  `uvm_object_utils(axi_bank_conflict_seq)
  int unsigned bank = 5, n_bursts = 40;
  function new(string name = "axi_bank_conflict_seq");
    super.new(name);
  endfunction
  task body();
    for (int i = 0; i < n_bursts; i++) wr(mk_addr(50 + (i % 2), bank, (i / 2) * 8), $urandom_range(0, 7));
    for (int i = 0; i < n_bursts; i++) rd(mk_addr(50 + (i % 2), bank, (i / 2) * 8), 0);
  endtask
endclass

// Single beat writes to all 8 banks, new row each round: stresses tRRD and tFAW
class axi_bank_parallel_seq extends axi_base_seq;
  `uvm_object_utils(axi_bank_parallel_seq)
  int unsigned round = 0;
  function new(string name = "axi_bank_parallel_seq");
    super.new(name);
  endfunction
  task body();
    for (int b = 0; b < NUM_BANKS; b++) wr(mk_addr(60 + round, b, 8 * round), 0);
    for (int b = 0; b < NUM_BANKS; b++) rd(mk_addr(60 + round, b, 8 * round), 0);
  endtask
endclass

// Alternating single beat WR and RD in one open row: read to write and write to read turnaround
class axi_turnaround_seq extends axi_base_seq;
  `uvm_object_utils(axi_turnaround_seq)
  int unsigned n_pairs = 64;
  function new(string name = "axi_turnaround_seq");
    super.new(name);
  endfunction
  task body();
    wr(mk_addr(70, 3, 0), 15);
    for (int i = 0; i < n_pairs; i++) begin
      wr(mk_addr(70, 3, (i % 16)), 0);
      rd(mk_addr(70, 3, ((i + 5) % 16)), 0);
    end
  endtask
endclass

// Long back to back write bursts across random banks and a few rows.
// Keeps the queue full for many tREFI periods so refresh has to become urgent.
class axi_stream_seq extends axi_base_seq;
  `uvm_object_utils(axi_stream_seq)
  int unsigned n_bursts = 1500;
  function new(string name = "axi_stream_seq");
    super.new(name);
  endfunction
  task body();
    for (int i = 0; i < n_bursts; i++)
      wr(mk_addr(80 + $urandom_range(0, 3), $urandom_range(0, NUM_BANKS-1), $urandom_range(0, 63) * 16), 15);
    for (int i = 0; i < 32; i++)
      rd(mk_addr(80 + (i % 4), i % NUM_BANKS, 0), 15);
  endtask
endclass

// Bursts separated by long idle gaps, for idle power down entry and exit
class axi_sparse_seq extends axi_base_seq;
  `uvm_object_utils(axi_sparse_seq)
  int unsigned n_bursts = 12;
  int unsigned gap      = 200;
  function new(string name = "axi_sparse_seq");
    super.new(name);
  endfunction
  task body();
    for (int i = 0; i < n_bursts; i++) begin
      bit [AXI_ADDR_W-1:0] a = mk_addr(90 + (i % 3), i % NUM_BANKS, 32 * i);
      wr(a, 7, 0, gap);
      rd(a, 7, gap);
    end
  endtask
endclass

// Read back every address written so far (end of test data sweep)
class axi_readback_seq extends axi_base_seq;
  `uvm_object_utils(axi_readback_seq)
  int unsigned max_reads = 300;
  function new(string name = "axi_readback_seq");
    super.new(name);
  endfunction
  task body();
    int n = (written.size() < max_reads) ? written.size() : max_reads;
    for (int i = 0; i < n; i++) begin
      bit [AXI_ADDR_W-1:0] a = written[written.size() - 1 - i];
      rd(a, 0);
    end
  endtask
endclass
