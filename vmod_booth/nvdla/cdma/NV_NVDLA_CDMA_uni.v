// ================================================================
// NVDLA Open Source Project
//
// Copyright (c) 2016 - 2025 NVIDIA Corporation. Licensed under the
// NVDLA Open Hardware License; Check "LICENSE" which comes with
// this distribution for more information.
// ================================================================
// File Name: NV_NVDLA_CDMA_uni.v
// ================================================================

module NV_NVDLA_CDMA_uni (
    input          nvdla_core_clk,
    input          nvdla_core_rstn,
    input  [31:0]  pwrbus_ram_pd,
    input          dla_clk_ovr_on_sync,
    input          tmc2slcg_disable_clock_gating,

    // CSB Interface
    input          csb2cdma_req_pvld,
    output         csb2cdma_req_prdy,
    input  [62:0]  csb2cdma_req_pd,
    output         cdma2csb_resp_valid,
    output [33:0]  cdma2csb_resp_pd,

    // Unified DMA read request to MCIF
    output         uni2mcif_rd_req_valid,
    input          uni2mcif_rd_req_ready,
    output [51:0]  uni2mcif_rd_req_pd,   // {addr[31:0], size[13:0], which_dma[1:0], precision[1:0]}

    // Unified DMA read response from MCIF
    input          mcif2uni_rd_rsp_valid,
    output         mcif2uni_rd_rsp_ready,
    input  [69:0]  mcif2uni_rd_rsp_pd,   // {data[63:0], mask[7:0], precision[1:0], which_dma[1:0]}

    // Unified write port into CBUF (weights & activations)
    output         uni2buf_wr_en,
    output [65:0]  uni2buf_wr_data,      // {which_dma[1:0], precision[1:0], mask[7:0], data[63:0]}

    // Unified write port into CVT (direct-conv only)
    output         uni2cvt_dat_wr_en,
    output [65:0]  uni2cvt_dat_wr_data,  // {which_dma[1:0], precision[1:0], mask[7:0], data[63:0]}

    // Credit handshake for activation (img)
    output         cdma2sc_dat_updt,
    output [14:0]  cdma2sc_dat_entries,
    output [13:0]  cdma2sc_dat_slices,
    input          sc2cdma_dat_updt,
    input  [14:0]  sc2cdma_dat_entries,
    input  [13:0]  sc2cdma_dat_slices,

    // Credit handshake for weight (wt)
    output         cdma2sc_wt_updt,
    output [14:0]  cdma2sc_wt_entries,
    output [13:0]  cdma2sc_wt_kernels,
    output [11:0]  cdma2sc_wmb_entries,
    input          sc2cdma_wt_updt,
    input  [14:0]  sc2cdma_wt_entries,
    input  [13:0]  sc2cdma_wt_kernels,
    input  [ 8:0]  sc2cdma_wt_wmb_entries,
    input          sc2cdma_wt_pending_req,
    output         cdma2sc_wt_pending_ack,

    // Credit handshake for direct-conv (dc)
    output         cdma2sc_dc_updt,
    output [14:0]  cdma2sc_dc_entries,
    output [13:0]  cdma2sc_dc_slices,
    input          sc2cdma_dc_updt,
    input  [14:0]  sc2cdma_dc_entries,
    input  [13:0]  sc2cdma_dc_slices,
    input          sc2cdma_dc_pending_req,
    output         cdma2sc_dc_pending_ack,

    // Accumulator credits
    input          accu2sc_credit_vld,
    input  [ 2:0]  accu2sc_credit_size,

    // Interrupts
    output [1:0]   cdma_dat2glb_done_intr_pd,
    output [1:0]   cdma_wt2glb_done_intr_pd,

    // Configuration / performance counters
    // (Passed through each submodule individually; not used here)

    // Open Register Interface (not used inside unified arbiter)
    // ...
    // (Placeholders for any global IO that each submodule may need)
    // ...
    // End of IO
);

////////////////////////////////////////////////////////////////////////
// Local parameters for source IDs
////////////////////////////////////////////////////////////////////////
localparam [1:0] SRC_WT  = 2'b00;
localparam [1:0] SRC_IMG = 2'b01;
localparam [1:0] SRC_DC  = 2'b10;
localparam [1:0] SRC_NONE= 2'b11;

////////////////////////////////////////////////////////////////////////
// Internal signals: Pending request storage for WT, IMG, DC
////////////////////////////////////////////////////////////////////////
reg        wt_req_stored;
reg [47:0] wt_req_pd_stored;

reg        img_req_stored;
reg [47:0] img_req_pd_stored;

reg        dc_req_stored;
reg [47:0] dc_req_pd_stored;

////////////////////////////////////////////////////////////////////////
// Internal signals: Round-robin arbitration state
////////////////////////////////////////////////////////////////////////
reg [1:0] last_issued;

////////////////////////////////////////////////////////////////////////
// Internal signals: Handshakes between arbiter and submodules
////////////////////////////////////////////////////////////////////////
// Weight read-request handshake
wire        wt_req_from_wt_vld;
wire [47:0] wt_req_from_wt_pd;
wire        wt_req_from_uni_rdy;

// Img read-request handshake
wire        img_req_from_img_vld;
wire [47:0] img_req_from_img_pd;
wire        img_req_from_uni_rdy;

// DC read-request handshake
wire        dc_req_from_dc_vld;
wire [47:0] dc_req_from_dc_pd;
wire        dc_req_from_uni_rdy;

// Weight read-response handshake
wire        wt_rsp_from_uni_vld;
wire [69:0] wt_rsp_from_uni_pd;
wire        wt_rsp_from_wt_rdy;

// Img read-response handshake
wire        img_rsp_from_uni_vld;
wire [69:0] img_rsp_from_uni_pd;
wire        img_rsp_from_img_rdy;

// DC read-response handshake
wire        dc_rsp_from_uni_vld;
wire [69:0] dc_rsp_from_uni_pd;
wire        dc_rsp_from_dc_rdy;

////////////////////////////////////////////////////////////////////////
// Internal signals: Unified write buses from submodules
////////////////////////////////////////////////////////////////////////
wire        uni_from_wt_wr_en;
wire [65:0] uni_from_wt_wr_data;

wire        uni_from_img_wr_en;
wire [65:0] uni_from_img_wr_data;

wire        uni_from_dc_wr_en;
wire [65:0] uni_from_dc_wr_data;

////////////////////////////////////////////////////////////////////////
// --------------------------------------------------------------------------------
// (1) Pending Request Storage Logic: Capture CSB commands into WT/IMG/DC latches
// --------------------------------------------------------------------------------
wire        is_csb_wt_cmd  = csb2cdma_req_pd[62:60] == 3'b010;
wire        is_csb_img_cmd = csb2cdma_req_pd[62:60] == 3'b011;
wire        is_csb_dc_cmd  = csb2cdma_req_pd[62:60] == 3'b100;

always @(posedge nvdla_core_clk or negedge nvdla_core_rstn) begin
    if (!nvdla_core_rstn) begin
        wt_req_stored   <= 1'b0;
        img_req_stored  <= 1'b0;
        dc_req_stored   <= 1'b0;
        wt_req_pd_stored<= 48'b0;
        img_req_pd_stored<=48'b0;
        dc_req_pd_stored<= 48'b0;
    end else begin
        // If a weight read was issued, clear the pending latch
        if (wt_req_stored && uni2mcif_rd_req_valid && uni2mcif_rd_req_ready && last_issued == SRC_WT) begin
            wt_req_stored <= 1'b0;
        end
        // If an img read was issued, clear the pending latch
        if (img_req_stored && uni2mcif_rd_req_valid && uni2mcif_rd_req_ready && last_issued == SRC_IMG) begin
            img_req_stored <= 1'b0;
        end
        // If a dc read was issued, clear the pending latch
        if (dc_req_stored && uni2mcif_rd_req_valid && uni2mcif_rd_req_ready && last_issued == SRC_DC) begin
            dc_req_stored <= 1'b0;
        end

        // Capture new CSB request if it is valid and ready, and latch into the appropriate submodule
        if (csb2cdma_req_pvld && csb2cdma_req_prdy) begin
            if (is_csb_wt_cmd) begin
                wt_req_pd_stored  <= { csb2cdma_req_pd[31:0], csb2cdma_req_pd[45:32] }; // {addr>>6[31:0], size[13:0], precision[1:0], which_dma[1:0]=00}
                wt_req_stored     <= 1'b1;
            end
            else if (is_csb_img_cmd) begin
                img_req_pd_stored <= { csb2cdma_req_pd[31:0], csb2cdma_req_pd[45:32] }; // {addr>>6[31:0], size[13:0], precision[1:0], which_dma[1:0]=01}
                img_req_stored    <= 1'b1;
            end
            else if (is_csb_dc_cmd) begin
                dc_req_pd_stored  <= { csb2cdma_req_pd[31:0], csb2cdma_req_pd[45:32] }; // {addr>>6[31:0], size[13:0], precision[1:0], which_dma[1:0]=10}
                dc_req_stored     <= 1'b1;
            end
        end
    end
end

////////////////////////////////////////////////////////////////////////
// --------------------------------------------------------------------------------
// (2) CSB Ready Logic: Accept only if the corresponding submodule latch is free
// --------------------------------------------------------------------------------
assign csb2cdma_req_prdy =
    (is_csb_wt_cmd  && !wt_req_stored)  ||
    (is_csb_img_cmd && !img_req_stored) ||
    (is_csb_dc_cmd  && !dc_req_stored);

////////////////////////////////////////////////////////////////////////
// --------------------------------------------------------------------------------
// (3) Round-Robin Arbitration Logic: Decide which submodule to issue
// --------------------------------------------------------------------------------
wire issue_wt;
wire issue_img;
wire issue_dc;

assign issue_wt  = wt_req_stored &&
                   (
                     (last_issued == SRC_DC) ||
                     ((last_issued == SRC_WT) && !img_req_stored && !dc_req_stored) ||
                     (last_issued == SRC_NONE)
                   );

assign issue_img = img_req_stored &&
                   (
                     (last_issued == SRC_WT) ||
                     ((last_issued == SRC_IMG) && !dc_req_stored && !wt_req_stored) ||
                     (last_issued == SRC_NONE)
                   );

assign issue_dc  = dc_req_stored &&
                   (
                     (last_issued == SRC_IMG) ||
                     ((last_issued == SRC_DC) && !wt_req_stored && !img_req_stored) ||
                     (last_issued == SRC_NONE)
                   );

// Drive the unified read-request handshake to MCIF
assign uni2mcif_rd_req_valid =
    (issue_wt || issue_img || issue_dc) && uni2mcif_rd_req_ready;

assign uni2mcif_rd_req_pd =
    issue_wt  ? wt_req_pd_stored  :
    issue_img ? img_req_pd_stored :
                dc_req_pd_stored;

// Update last_issued pointer when a request actually goes out
always @(posedge nvdla_core_clk or negedge nvdla_core_rstn) begin
    if (!nvdla_core_rstn) begin
        last_issued <= SRC_NONE;
    end else if (uni2mcif_rd_req_valid && uni2mcif_rd_req_ready) begin
        if      (issue_wt)  last_issued <= SRC_WT;
        else if (issue_img) last_issued <= SRC_IMG;
        else if (issue_dc)  last_issued <= SRC_DC;
    end
end

////////////////////////////////////////////////////////////////////////
// --------------------------------------------------------------------------------
// (4) Demultiplex MCIF read-responses back to WT/IMG/DC
// --------------------------------------------------------------------------------
wire [1:0] rsp_tag   = mcif2uni_rd_rsp_pd[1:0];
wire [1:0] rsp_prec  = mcif2uni_rd_rsp_pd[3:2];
wire [63:0] rsp_data = mcif2uni_rd_rsp_pd[67:4];
wire [7:0]  rsp_mask = mcif2uni_rd_rsp_pd[75:68];

// Tag == 2'b00: Weight response
assign wt_rsp_from_uni_vld  = mcif2uni_rd_rsp_valid && (rsp_tag == SRC_WT);
assign wt_rsp_from_uni_pd   = mcif2uni_rd_rsp_pd;
assign wt_rsp_from_wt_rdy   = 1'b1;  // Always ready for weight

// Tag == 2'b01: Img response
assign img_rsp_from_uni_vld = mcif2uni_rd_rsp_valid && (rsp_tag == SRC_IMG);
assign img_rsp_from_uni_pd  = mcif2uni_rd_rsp_pd;
assign img_rsp_from_img_rdy = 1'b1;  // Always ready for img

// Tag == 2'b10: DC response
assign dc_rsp_from_uni_vld  = mcif2uni_rd_rsp_valid && (rsp_tag == SRC_DC);
assign dc_rsp_from_uni_pd   = mcif2uni_rd_rsp_pd;
assign dc_rsp_from_dc_rdy   = 1'b1;  // Always ready for dc

// Always accept a response from MCIF
assign mcif2uni_rd_rsp_ready = 1'b1;

////////////////////////////////////////////////////////////////////////
// --------------------------------------------------------------------------------
// (5) Instantiate the three refactored submodules: WT, IMG, DC
// --------------------------------------------------------------------------------

// ------------------ Weight Submodule ------------------
NV_NVDLA_CDMA_wt_refactored u_wt (
    .nvdla_core_clk           (nvdla_core_clk),
    .nvdla_core_ng_clk        (nvdla_core_clk),
    .nvdla_core_rstn          (nvdla_core_rstn),

    // Read request handshake
    .wt_req_from_uni_rdy      (uni2mcif_rd_req_ready && (uni2mcif_rd_req_pd[1:0] == SRC_WT)),
    .wt_req_from_wt_vld       (wt_req_from_wt_vld),
    .wt_req_from_wt_pd        (wt_req_from_wt_pd),

    // Read response handshake
    .wt_rsp_from_uni_vld      (wt_rsp_from_uni_vld),
    .wt_rsp_from_uni_pd       (wt_rsp_from_uni_pd),
    .wt_rsp_from_wt_rdy       (wt_rsp_from_wt_rdy),

    // Write to CBUF
    .uni_from_wt_wr_en        (uni_from_wt_wr_en),
    .uni_from_wt_wr_data      (uni_from_wt_wr_data),

    // Credit handshake with CSC
    .cdma2sc_wt_updt          (cdma2sc_wt_updt),
    .cdma2sc_wt_entries       (cdma2sc_wt_entries),
    .cdma2sc_wt_kernels       (cdma2sc_wt_kernels),
    .cdma2sc_wt_pending_ack   (cdma2sc_wt_pending_ack),
    .cdma2sc_wmb_entries      (cdma2sc_wmb_entries),

    .sc2cdma_wt_updt          (sc2cdma_wt_updt),
    .sc2cdma_wt_entries       (sc2cdma_wt_entries),
    .sc2cdma_wt_kernels       (sc2cdma_wt_kernels),
    .sc2cdma_wt_wmb_entries   (sc2cdma_wt_wmb_entries),
    .sc2cdma_wt_pending_req   (sc2cdma_wt_pending_req),

    // Configuration / performance registers (passed through)
    .reg2dp_arb_weight        (reg2dp_arb_weight),
    .reg2dp_arb_wmb           (reg2dp_arb_wmb),
    .reg2dp_byte_per_kernel   (reg2dp_byte_per_kernel),
    .reg2dp_data_bank         (reg2dp_data_bank),
    .reg2dp_proc_precision    (reg2dp_proc_precision),
    .reg2dp_weight_reuse      (reg2dp_weight_reuse),
    .reg2dp_skip_weight_rls   (reg2dp_skip_weight_rls),
    .reg2dp_weight_format     (reg2dp_weight_format),
    .reg2dp_weight_kernel     (reg2dp_weight_kernel),
    .reg2dp_weight_ram_type   (reg2dp_weight_ram_type),
    .reg2dp_weight_bytes      (reg2dp_weight_bytes),
    .reg2dp_weight_addr_low   (reg2dp_weight_addr_low),
    .reg2dp_weight_addr_high  (reg2dp_weight_addr_high),
    .reg2dp_wgs_addr_low      (reg2dp_wgs_addr_low),
    .reg2dp_wgs_addr_high     (reg2dp_wgs_addr_high),
    .reg2dp_wmb_addr_low      (reg2dp_wmb_addr_low),
    .reg2dp_wmb_addr_high     (reg2dp_wmb_addr_high),
    .reg2dp_wmb_bytes         (reg2dp_wmb_bytes),
    .reg2dp_dma_en            (reg2dp_dma_en),
    .reg2dp_nan_to_zero       (reg2dp_nan_to_zero),
    .reg2dp_op_en             (reg2dp_op_en),

    .dp2reg_nan_weight_num    (dp2reg_nan_weight_num),
    .dp2reg_inf_weight_num    (dp2reg_inf_weight_num),
    .dp2reg_wt_flush_done     (dp2reg_wt_flush_done),
    .dp2reg_wt_rd_stall       (dp2reg_wt_rd_stall),
    .dp2reg_wt_rd_latency     (dp2reg_wt_rd_latency),

    .wt2status_state          (wt2status_state),
    .status2dma_fsm_switch    (status2dma_fsm_switch)
);

// ------------------ Activation (IMG) Submodule ------------------
NV_NVDLA_CDMA_img_refactored u_img (
    .nvdla_core_clk           (nvdla_core_clk),
    .nvdla_core_ng_clk        (nvdla_core_clk),
    .nvdla_core_rstn          (nvdla_core_rstn),

    // Read request handshake
    .img_req_from_uni_rdy     (uni2mcif_rd_req_ready && (uni2mcif_rd_req_pd[1:0] == SRC_IMG)),
    .img_req_from_img_vld     (img_req_from_img_vld),
    .img_req_from_img_pd      (img_req_from_img_pd),

    // Read response handshake
    .img_rsp_from_uni_vld     (img_rsp_from_uni_vld),
    .img_rsp_from_uni_pd      (img_rsp_from_uni_pd),
    .img_rsp_from_img_rdy     (img_rsp_from_img_rdy),

    // Write to CBUF
    .uni_from_img_wr_en       (uni_from_img_wr_en),
    .uni_from_img_wr_data     (uni_from_img_wr_data),

    // Credit handshake with CSC
    .cdma2sc_dat_updt         (cdma2sc_dat_updt),
    .cdma2sc_dat_entries      (cdma2sc_dat_entries),
    .cdma2sc_dat_slices       (cdma2sc_dat_slices),
    .cdma2sc_dat_pending_ack  (cdma2sc_dat_pending_ack),

    .sc2cdma_dat_updt         (sc2cdma_dat_updt),
    .sc2cdma_dat_entries      (sc2cdma_dat_entries),
    .sc2cdma_dat_slices       (sc2cdma_dat_slices),
    .sc2cdma_dat_pending_req  (sc2cdma_dat_pending_req),

    // Configuration / performance registers (passed through)
    .reg2dp_arb_weight        (reg2dp_arb_weight),
    .reg2dp_arb_wmb           (reg2dp_arb_wmb),
    .reg2dp_byte_per_kernel   (reg2dp_byte_per_kernel),
    .reg2dp_data_bank         (reg2dp_data_bank),
    .reg2dp_proc_precision    (reg2dp_proc_precision),
    .reg2dp_skip_weight_rls   (reg2dp_skip_weight_rls),
    .reg2dp_weight_format     (reg2dp_weight_format),
    .reg2dp_weight_kernel     (reg2dp_weight_kernel),
    .reg2dp_weight_ram_type   (reg2dp_weight_ram_type),
    .reg2dp_weight_bytes      (reg2dp_weight_bytes),
    .reg2dp_weight_addr_low   (reg2dp_weight_addr_low),
    .reg2dp_weight_addr_high  (reg2dp_weight_addr_high),
    .reg2dp_wgs_addr_low      (reg2dp_wgs_addr_low),
    .reg2dp_wgs_addr_high     (reg2dp_wgs_addr_high),
    .reg2dp_wmb_addr_low      (reg2dp_wmb_addr_low),
    .reg2dp_wmb_addr_high     (reg2dp_wmb_addr_high),
    .reg2dp_wmb_bytes         (reg2dp_wmb_bytes),
    .reg2dp_dma_en            (reg2dp_dma_en),
    .reg2dp_nan_to_zero       (reg2dp_nan_to_zero),
    .reg2dp_op_en             (reg2dp_op_en),

    .dp2reg_nan_dat_num       (dp2reg_nan_dat_num),
    .dp2reg_inf_dat_num       (dp2reg_inf_dat_num),
    .dp2reg_dat_flush_done    (dp2reg_dat_flush_done),
    .dp2reg_dat_rd_stall      (dp2reg_dat_rd_stall),
    .dp2reg_dat_rd_latency    (dp2reg_dat_rd_latency),

    .dat2status_state         (dat2status_state),
    .status2dma_fsm_switch    (status2dma_fsm_switch)
);

// ------------------ Direct-Conv (DC) Submodule ------------------
NV_NVDLA_CDMA_dc_refactored u_dc (
    .nvdla_core_clk           (nvdla_core_clk),
    .nvdla_core_ng_clk        (nvdla_core_clk),
    .nvdla_core_rstn          (nvdla_core_rstn),

    // Read request handshake
    .dc_req_from_uni_rdy      (uni2mcif_rd_req_ready && (uni2mcif_rd_req_pd[1:0] == SRC_DC)),
    .dc_req_from_dc_vld       (dc_req_from_dc_vld),
    .dc_req_from_dc_pd        (dc_req_from_dc_pd),

    // Read response handshake
    .dc_rsp_from_uni_vld      (dc_rsp_from_uni_vld),
    .dc_rsp_from_uni_pd       (dc_rsp_from_uni_pd),
    .dc_rsp_from_dc_rdy       (dc_rsp_from_dc_rdy),

    // Write to CVT
    .uni_from_dc_wr_en        (uni_from_dc_wr_en),
    .uni_from_dc_wr_data      (uni_from_dc_wr_data),

    // Credit handshake with CSC
    .cdma2sc_dc_updt          (cdma2sc_dc_updt),
    .cdma2sc_dc_entries       (cdma2sc_dc_entries),
    .cdma2sc_dc_slices        (cdma2sc_dc_slices),
    .cdma2sc_dc_pending_ack   (cdma2sc_dc_pending_ack),

    .sc2cdma_dc_updt          (sc2cdma_dc_updt),
    .sc2cdma_dc_entries       (sc2cdma_dc_entries),
    .sc2cdma_dc_slices        (sc2cdma_dc_slices),
    .sc2cdma_dc_pending_req   (sc2cdma_dc_pending_req),

    // Configuration / performance registers (passed through)
    .reg2dp_arb_weight        (reg2dp_arb_weight),
    .reg2dp_arb_wmb           (reg2dp_arb_wmb),
    .reg2dp_byte_per_kernel   (reg2dp_byte_per_kernel),
    .reg2dp_data_bank         (reg2dp_data_bank),
    .reg2dp_proc_precision    (reg2dp_proc_precision),
    .reg2dp_skip_weight_rls   (reg2dp_skip_weight_rls),
    .reg2dp_weight_format     (reg2dp_weight_format),
    .reg2dp_weight_kernel     (reg2dp_weight_kernel),
    .reg2dp_weight_ram_type   (reg2dp_weight_ram_type),
    .reg2dp_weight_bytes      (reg2dp_weight_bytes),
    .reg2dp_weight_addr_low   (reg2dp_weight_addr_low),
    .reg2dp_weight_addr_high  (reg2dp_weight_addr_high),
    .reg2dp_wgs_addr_low      (reg2dp_wgs_addr_low),
    .reg2dp_wgs_addr_high     (reg2dp_wgs_addr_high),
    .reg2dp_wmb_addr_low      (reg2dp_wmb_addr_low),
    .reg2dp_wmb_addr_high     (reg2dp_wmb_addr_high),
    .reg2dp_wmb_bytes         (reg2dp_wmb_bytes),
    .reg2dp_dma_en            (reg2dp_dma_en),
    .reg2dp_nan_to_zero       (reg2dp_nan_to_zero),
    .reg2dp_op_en             (reg2dp_op_en),

    .dp2reg_nan_dc_num        (dp2reg_nan_dc_num),
    .dp2reg_inf_dc_num        (dp2reg_inf_dc_num),
    .dp2reg_dc_flush_done     (dp2reg_dc_flush_done),
    .dp2reg_dc_rd_stall       (dp2reg_dc_rd_stall),
    .dp2reg_dc_rd_latency     (dp2reg_dc_rd_latency),

    .dc2status_state          (dc2status_state),
    .status2dma_fsm_switch    (status2dma_fsm_switch)
);

////////////////////////////////////////////////////////////////////////
// --------------------------------------------------------------------------------
// (6) Merge the unified write buses from WT + IMG into CBUF; DC into CVT
// --------------------------------------------------------------------------------
// CBUF write: weights (which_dma=00) and activations (which_dma=01)
assign uni2buf_wr_en   = uni_from_wt_wr_en  | uni_from_img_wr_en;
assign uni2buf_wr_data = uni_from_wt_wr_en  ? uni_from_wt_wr_data
                         : uni_from_img_wr_en ? uni_from_img_wr_data
                                              : 66'd0;

// CVT write: direct-conv (which_dma=10)
assign uni2cvt_dat_wr_en   = uni_from_dc_wr_en;
assign uni2cvt_dat_wr_data = uni_from_dc_wr_data;

////////////////////////////////////////////////////////////////////////
// Interrupt generation (tie-off or wire-through; depends on submodules)
////////////////////////////////////////////////////////////////////////
assign cdma_dat2glb_done_intr_pd = {1'b0, dp2reg_inf_dat_num != 32'd0};
assign cdma_wt2glb_done_intr_pd  = {1'b0, dp2reg_inf_weight_num != 32'd0};

////////////////////////////////////////////////////////////////////////
// Response to CSB (simple “NOP” implementation for this example)
// --------------------------------------------------------------------------------
// We assume submodules handle their own CSB responses. For unified arbiter,
// we'll simply tie off ready/valid for the global response channel.
reg csb_resp_valid_r;
reg [33:0] csb_resp_pd_r;

always @(posedge nvdla_core_clk or negedge nvdla_core_rstn) begin
    if (!nvdla_core_rstn) begin
        csb_resp_valid_r <= 1'b0;
        csb_resp_pd_r    <= 34'b0;
    end else begin
        csb_resp_valid_r <= 1'b0; // No global responses in this unified block
        csb_resp_pd_r    <= 34'b0;
    end
end

assign cdma2csb_resp_valid = csb_resp_valid_r;
assign cdma2csb_resp_pd    = csb_resp_pd_r;

endmodule
