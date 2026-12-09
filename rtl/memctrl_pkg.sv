// memctrl_pkg.sv
// Shared types and timing parameters for the DDR4 / LPDDR4 style memory controller.
//
// Timing values are in controller clock cycles (controller runs at the DRAM clock, 1:1).
// Defaults are rounded from a DDR4-1600 class speed bin (tCK = 1.25 ns, x8, 8Gb).
// Check them against the datasheet of the part you target before you quote them.

package memctrl_pkg;

  // ------------------------------------------------------------------
  // Geometry and address map (row | bank | column | byte)
  // ------------------------------------------------------------------
  localparam int AXI_ADDR_W = 32;
  localparam int AXI_DATA_W = 64;
  localparam int AXI_STRB_W = AXI_DATA_W / 8;
  localparam int AXI_ID_W   = 4;

  localparam int BYTE_OFF_W = 3;   // 8 bytes per controller word
  localparam int COL_W      = 10;  // 1024 words per row (8 KB page)
`ifdef MEMCTRL_FORMAL
  localparam int BA_W       = 2;   // 4 banks keep the formal state space small
`else
  localparam int BA_W       = 3;   // 8 banks (LPDDR4 style, no bank groups)
`endif
  localparam int ROW_W      = 16;
  localparam int NUM_BANKS  = 1 << BA_W;

  localparam int COL_LSB = BYTE_OFF_W;
  localparam int BA_LSB  = COL_LSB + COL_W;
  localparam int ROW_LSB = BA_LSB + BA_W;

  // ------------------------------------------------------------------
  // DRAM command encoding seen on the controller to PHY command bus
  // ------------------------------------------------------------------
  typedef enum logic [3:0] {
    CMD_NOP  = 4'd0,
    CMD_ACT  = 4'd1,
    CMD_RD   = 4'd2,
    CMD_WR   = 4'd3,
    CMD_PRE  = 4'd4,
    CMD_PREA = 4'd5,
    CMD_REF  = 4'd6,
    CMD_SRE  = 4'd7,
    CMD_SRX  = 4'd8,
    CMD_PDE  = 4'd9,
    CMD_PDX  = 4'd10,
    CMD_MRW  = 4'd11
  } dram_cmd_e;

  // ------------------------------------------------------------------
  // Latency and timing (cycles)
  // ------------------------------------------------------------------
`ifdef MEMCTRL_FORMAL
  // Scaled timing for formal. Same rules and the same ordering relations as the real
  // values (tRC > tRAS, tFAW > 3 x tRRD, tXS > tRFC, ...), small enough that refresh,
  // power down and self refresh all fit inside a bounded proof.
  localparam int RL     = 4;
  localparam int WL     = 3;
  localparam int BURST  = 2;

  localparam int T_RCD  = 3;
  localparam int T_RP   = 3;
  localparam int T_RAS  = 5;
  localparam int T_RC   = 8;
  localparam int T_RRD  = 2;
  localparam int T_FAW  = 10;
  localparam int T_CCD  = 2;
  localparam int T_WTR  = 2;
  localparam int T_WR   = 3;
  localparam int T_RTP  = 2;
  localparam int T_RFC  = 6;
  localparam int T_REFI = 12;
  localparam int T_XS   = 8;
  localparam int T_XP   = 2;
  localparam int T_CKE  = 2;
  localparam int T_CKESR = 3;
  localparam int T_MOD  = 4;
  localparam int T_MRD  = 2;
`else
  localparam int RL     = 11;   // CL
  localparam int WL     = 9;    // CWL
  localparam int BURST  = 4;    // BL8 on a DDR bus = 4 clocks of data bus time

  localparam int T_RCD  = 11;   // ACT to RD/WR, same bank
  localparam int T_RP   = 11;   // PRE to ACT, same bank
  localparam int T_RAS  = 28;   // ACT to PRE, same bank
  localparam int T_RC   = 39;   // ACT to ACT, same bank
  localparam int T_RRD  = 4;    // ACT to ACT, different bank
  localparam int T_FAW  = 20;   // window for four ACTs
  localparam int T_CCD  = 4;    // column to column
  localparam int T_WTR  = 6;    // end of write data to RD
  localparam int T_WR   = 12;   // write recovery
  localparam int T_RTP  = 6;    // RD to PRE
  localparam int T_RFC  = 280;  // REF to next valid command
  localparam int T_REFI = 6240; // average refresh interval
  localparam int T_XS   = 288;  // self refresh exit to next valid command
  localparam int T_XP   = 5;    // power down exit to next valid command
  localparam int T_CKE  = 4;    // minimum CKE low pulse (power down)
  localparam int T_CKESR = 5;   // minimum time in self refresh
  localparam int T_MOD  = 24;   // MRW to next non MRW command
  localparam int T_MRD  = 8;    // MRW to MRW

`endif

  // Derived turnaround values
  localparam int T_RTW      = RL + BURST + 2 - WL;      // RD to WR
  localparam int T_WR2RD    = WL + BURST + T_WTR;       // WR to RD
  localparam int T_WR2PRE   = WL + BURST + T_WR;        // WR to PRE, same bank
  localparam int T_RD_QUIET = RL + BURST + 1;           // RD to PDE / SRE
  localparam int T_WR_QUIET = WL + BURST + T_WR;        // WR to PDE / SRE

  // Refresh postponing (JEDEC allows up to 8 postponed REF commands)
  localparam int REF_MAX_POSTPONE = 8;
  localparam int REF_URGENT       = 4;

  // Low power policy knobs
`ifdef MEMCTRL_FORMAL
  localparam int PD_IDLE_CYC = 4;
  localparam int PG_SETTLE   = 2;
`else
  localparam int PD_IDLE_CYC = 32;  // idle cycles before closing pages and entering power down
  localparam int PG_SETTLE   = 8;   // cycles the front end domain needs after power on
`endif

  // Mode register used for LPDDR4 frequency set point switching
  localparam logic [7:0] MR13 = 8'd13;
  localparam int MR13_FSP_OP_BIT = 7;
  localparam int MR13_FSP_WR_BIT = 6;

  // ------------------------------------------------------------------
  // Request queue entry (one entry per AXI beat)
  // ------------------------------------------------------------------
  typedef struct packed {
    logic                  is_wr;
    logic [ROW_W-1:0]      row;
    logic [BA_W-1:0]       bank;
    logic [COL_W-1:0]      col;
    logic [AXI_DATA_W-1:0] wdata;
    logic [AXI_STRB_W-1:0] wstrb;
    logic [AXI_ID_W-1:0]   id;
    logic                  last;
  } req_t;

  function automatic logic [ROW_W-1:0] addr_row(input logic [AXI_ADDR_W-1:0] a);
    return a[ROW_LSB +: ROW_W];
  endfunction
  function automatic logic [BA_W-1:0] addr_bank(input logic [AXI_ADDR_W-1:0] a);
    return a[BA_LSB +: BA_W];
  endfunction
  function automatic logic [COL_W-1:0] addr_col(input logic [AXI_ADDR_W-1:0] a);
    return a[COL_LSB +: COL_W];
  endfunction

endpackage
