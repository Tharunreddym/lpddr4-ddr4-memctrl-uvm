// memctrl_bind.sv
// Attach the DRAM protocol checker to every memctrl_top instance.
bind memctrl_top dram_protocol_checker u_dram_chk (
  .clk       (clk),
  .rst_n     (rst_n),
  .cke       (dram_cke),
  .cmd       (dram_cmd),
  .ba        (dram_ba),
  .wrdata_en (dram_wrdata_en),
  .ref_pend  (ref_pend),
  .sr_req    (sr_req),
  .sr_ack    (sr_ack),
  .mrw_req   (mrw_req),
  .mrw_ack   (mrw_ack),
  .fe_pwr_en (fe_pwr_en),
  .fe_iso_en (fe_iso_en),
  .awready   (awready),
  .arready   (arready),
  .wready    (wready),
  .bvalid    (bvalid),
  .rvalid    (rvalid)
);
