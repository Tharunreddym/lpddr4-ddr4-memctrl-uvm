// dram_model.sv
// Behavioral DRAM model for the controller's DFI style bus.
//  * Stores data per {row, bank, column}. Unwritten locations read as zero.
//  * Applies the write data mask (mask bit = 1 means byte not written).
//  * Returns read data exactly RL cycles after RD.
//  * Expects write data exactly WL cycles after WR.
//  * Tracks open banks, power state (active, power down, self refresh) and mode registers.
//  * Flags functional protocol errors. Timing is checked separately by dram_protocol_checker.
//
// This is not a vendor model. You can swap in the Micron DDR4 model behind a small DFI to
// DDR4 pin adapter if you want vendor level checks.

`include "memctrl_report.svh"

module dram_model
  import memctrl_pkg::*;
(
  input  logic                  clk,
  input  logic                  rst_n,
  input  logic                  cke,
  input  dram_cmd_e             cmd,
  input  logic [BA_W-1:0]       ba,
  input  logic [ROW_W-1:0]      row,
  input  logic [COL_W-1:0]      col,
  input  logic [7:0]            mr_addr,
  input  logic [7:0]            mr_data,
  input  logic                  wrdata_en,
  input  logic [AXI_DATA_W-1:0] wrdata,
  input  logic [AXI_STRB_W-1:0] wrdata_mask,
  output logic                  rddata_valid,
  output logic [AXI_DATA_W-1:0] rddata
);

  typedef enum {PS_ACTIVE, PS_PD, PS_SR} pstate_e;
  pstate_e pstate;

  typedef logic [ROW_W+BA_W+COL_W-1:0] maddr_t;

  logic [AXI_DATA_W-1:0] mem [maddr_t];
  logic [7:0]            mr  [256];

  logic                  bank_open [NUM_BANKS];
  logic [ROW_W-1:0]      bank_row  [NUM_BANKS];

  typedef struct { longint due; logic [AXI_DATA_W-1:0] data; } rd_t;
  typedef struct { longint due; maddr_t addr; }                 wr_t;
  rd_t rd_q[$];
  wr_t wr_q[$];

  longint cyc;
  int     errors;
  int     n_act, n_rd, n_wr, n_pre, n_ref, n_sre, n_pde, n_mrw;

  function automatic maddr_t mk(input logic [BA_W-1:0] b, input logic [COL_W-1:0] c);
    return {bank_row[b], b, c};
  endfunction

  function automatic logic any_open();
    for (int i = 0; i < NUM_BANKS; i++) if (bank_open[i]) return 1'b1;
    return 1'b0;
  endfunction

  task automatic err(input string s);
    errors++;
    `MC_ERROR("DRAM_MODEL", $sformatf("cycle %0d: %s", cyc, s))
  endtask

  // Frequency set point (LPDDR4 MR13 OP[7])
  function automatic int fsp_op();
    return int'(mr[MR13][MR13_FSP_OP_BIT]);
  endfunction

  initial begin
    for (int i = 0; i < 256; i++) mr[i] = '0;
  end

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pstate       <= PS_ACTIVE;
      cyc          <= 0;
      errors        = 0;
      rddata_valid <= 1'b0;
      rddata       <= '0;
      for (int i = 0; i < NUM_BANKS; i++) begin
        bank_open[i] <= 1'b0;
        bank_row[i]  <= '0;
      end
      rd_q.delete();
      wr_q.delete();
    end else begin
      // ----------------------------------------------------------------
      // Commands observed in cycle 'cyc'
      // ----------------------------------------------------------------
      if (pstate == PS_PD) begin
        if (cmd == CMD_PDX) begin
          if (!cke) err("PDX without CKE high");
          pstate <= PS_ACTIVE;
        end else if (cmd != CMD_NOP) err($sformatf("%s while in power down", cmd.name()));
      end else if (pstate == PS_SR) begin
        if (cmd == CMD_SRX) begin
          if (!cke) err("SRX without CKE high");
          pstate <= PS_ACTIVE;
        end else if (cmd != CMD_NOP) err($sformatf("%s while in self refresh", cmd.name()));
      end else begin
        if (!cke && cmd != CMD_PDE && cmd != CMD_SRE) err("CKE low while active");
        unique case (cmd)
          CMD_NOP: ;
          CMD_ACT: begin
            n_act++;
            if (bank_open[ba]) err($sformatf("ACT to open bank %0d", ba));
            bank_open[ba] <= 1'b1;
            bank_row[ba]  <= row;
          end
          CMD_RD: begin
            n_rd++;
            if (!bank_open[ba]) err($sformatf("RD to closed bank %0d", ba));
            begin
              rd_t r;
              maddr_t a;
              a = mk(ba, col);
              r.due  = cyc + RL;
              r.data = mem.exists(a) ? mem[a] : '0;
              rd_q.push_back(r);
            end
          end
          CMD_WR: begin
            n_wr++;
            if (!bank_open[ba]) err($sformatf("WR to closed bank %0d", ba));
            begin
              wr_t w;
              w.due  = cyc + WL;
              w.addr = mk(ba, col);
              wr_q.push_back(w);
            end
          end
          CMD_PRE: begin
            n_pre++;
            bank_open[ba] <= 1'b0;
          end
          CMD_PREA: begin
            n_pre++;
            for (int i = 0; i < NUM_BANKS; i++) bank_open[i] <= 1'b0;
          end
          CMD_REF: begin
            n_ref++;
            if (any_open()) err("REF with an open bank");
          end
          CMD_SRE: begin
            n_sre++;
            if (any_open()) err("SRE with an open bank");
            if (cke) err("SRE without CKE low");
            if (rd_q.size() != 0 || wr_q.size() != 0) err("SRE with data in flight");
            pstate <= PS_SR;
          end
          CMD_PDE: begin
            n_pde++;
            if (any_open()) err("PDE with an open bank (controller uses precharge power down only)");
            if (cke) err("PDE without CKE low");
            if (rd_q.size() != 0 || wr_q.size() != 0) err("PDE with data in flight");
            pstate <= PS_PD;
          end
          CMD_MRW: begin
            n_mrw++;
            if (any_open()) err("MRW with an open bank");
            mr[mr_addr] = mr_data;
          end
          CMD_PDX: err("PDX while not in power down");
          CMD_SRX: err("SRX while not in self refresh");
          default: err("unknown command");
        endcase
      end

      // ----------------------------------------------------------------
      // Write data, expected exactly WL cycles after WR
      // ----------------------------------------------------------------
      if (wrdata_en) begin
        if (wr_q.size() == 0) begin
          err("write data without a WR command");
        end else begin
          wr_t w;
          w = wr_q.pop_front();
          if (w.due != cyc) err($sformatf("write data at cycle %0d, expected %0d", cyc, w.due));
          begin
            logic [AXI_DATA_W-1:0] cur;
            cur = mem.exists(w.addr) ? mem[w.addr] : '0;
            for (int i = 0; i < AXI_STRB_W; i++)
              if (!wrdata_mask[i]) cur[i*8 +: 8] = wrdata[i*8 +: 8];
            mem[w.addr] = cur;
          end
        end
      end
      if (wr_q.size() != 0 && wr_q[0].due < cyc) begin
        err("write data missing at WL");
        void'(wr_q.pop_front());
      end

      // ----------------------------------------------------------------
      // Read data, driven so that it is valid during cycle due
      // ----------------------------------------------------------------
      if (rd_q.size() != 0 && rd_q[0].due == cyc + 1) begin
        rd_t r;
        r = rd_q.pop_front();
        rddata_valid <= 1'b1;
        rddata       <= r.data;
      end else begin
        rddata_valid <= 1'b0;
      end

      cyc <= cyc + 1;
    end
  end

  final begin
    $display("[DRAM_MODEL] ACT=%0d RD=%0d WR=%0d PRE=%0d REF=%0d SRE=%0d PDE=%0d MRW=%0d errors=%0d",
             n_act, n_rd, n_wr, n_pre, n_ref, n_sre, n_pde, n_mrw, errors);
  end

endmodule
