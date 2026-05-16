// =============================================================================
// File: unified_dma_top.v
// =============================================================================
`timescale 1ns / 1ps

module unified_dma_top (
    input  wire         clk,
    input  wire         rstn,

    // ------------------------------
    // CDMA‐DATA read request → MCIF
    // ------------------------------
    input  wire         cdma_dat_rd_req_valid,    // from CDMA datapath
    output reg          cdma_dat_rd_req_ready,    // back to CDMA datapath
    input  wire [66:0]  cdma_dat_rd_req_pd,       // ← 64 bits now

    // ------------------------------
    // CDMA‐WEIGHT read request → MCIF
    // ------------------------------
    input  wire         cdma_wt_rd_req_valid,     // from CDMA weight path
    output reg          cdma_wt_rd_req_ready,     // back to CDMA weight path
    input  wire [66:0]  cdma_wt_rd_req_pd,        // ← 64 bits now

    // ---------------------------------
    // CSB → “unified DMA” (any engine)
    // ---------------------------------
    input  wire         csb2dma_req_pvld,         // CSB: request valid
    output wire         csb2dma_req_prdy,         // unified‐DMA: ready to accept
    input  wire [66:0]  csb2dma_req_pd,           // CSB request payload
    output wire         dma2csb_resp_valid,       // unified‐DMA: response valid
    output wire [66:0]  dma2csb_resp_pd,          // unified‐DMA: response payload

    // ------------------------------
    // interrupt lines → global
    // ------------------------------
    output wire [31:0]  dma_dat_done_intr_pd,     // “dat done” interrupt payload
    output wire [31:0]  dma_wt_done_intr_pd,      // “wt done” interrupt payload

    // ---------------------------------------------
    // MCIF → unified-DMA: CDMA‐DAT read‐response path
    // ---------------------------------------------
    input  wire         mcif2dma_dat_rd_rsp_valid,  // MCIF: data ready
    output reg          mcif2dma_dat_rd_rsp_ready,  // unified: ready to accept
    input  wire [63:0]  mcif2dma_dat_rd_rsp_pd,     // ← 64 bits now

    // ---------------------------------------------
    // MCIF → unified-DMA: CDMA‐WT read‐response path
    // ---------------------------------------------
    input  wire         mcif2dma_wt_rd_rsp_valid,   // MCIF: wt data ready
    output reg          mcif2dma_wt_rd_rsp_ready,   // unified: ready to accept
    input  wire [63:0]  mcif2dma_wt_rd_rsp_pd,      // ← 64 bits now

    // ------------------------------------------------
    // BDMA → unified-DMA: BDMA → MCIF read request path
    // ------------------------------------------------
    input  wire         bdma2mcif_rd_req_valid,
    output reg          bdma2mcif_rd_req_ready,
    input  wire [63:0]  bdma2mcif_rd_req_pd,        // ← 64 bits now

    // -------------------------------------------------
    // BDMA → unified-DMA: BDMA → MCIF write request path
    // -------------------------------------------------
    input  wire         bdma2mcif_wr_req_valid,
    output wire         bdma2mcif_wr_req_ready,    // indicate ready to accept write
    input  wire [63:0]  bdma2mcif_wr_req_pd,       // ← 64 bits now

    // -------------------------------------------------
    // MCIF → unified-DMA: “BDMA read response” path
    // -------------------------------------------------
    input  wire         mcif2bdma_rd_rsp_valid,
    output reg          mcif2bdma_rd_rsp_ready,
    input  wire [63:0]  mcif2bdma_rd_rsp_pd,        // ← 64 bits now

    // --------------------------------
    // BDMA → global interrupt (done)
    // --------------------------------
    output wire [31:0]  bdma2glb_done_intr_pd,

    // ---------------------------------------
    // CSB → BDMA (shared CSB bus to BDMA)
    // ---------------------------------------
    input  wire         csb2bdma_req_pvld,
    output wire         csb2bdma_req_prdy,
    input  wire [63:0]  csb2bdma_req_pd,
    output wire         bdma2csb_resp_valid,
    output wire [63:0]  bdma2csb_resp_pd,

    // ----------------------------------------------------
    // PDP_RDMA → unified-DMA: PDP_RDMA → MCIF read request
    // ----------------------------------------------------
    input  wire         pdp_rdma2mcif_rd_req_valid,
    output reg          pdp_rdma2mcif_rd_req_ready,
    input  wire [63:0]  pdp_rdma2mcif_rd_req_pd,    // ← 64 bits now

    // ----------------------------------------------------
    // MCIF → unified-DMA: PDP_RDMA read → response path
    // ----------------------------------------------------
    input  wire         mcif2pdp_rdma_rd_rsp_valid,
    output reg          mcif2pdp_rdma_rd_rsp_ready,
    input  wire [63:0]  mcif2pdp_rdma_rd_rsp_pd,    // ← 64 bits now

    // -----------------------------------
    // PDP_RDMA → global interrupt (done)
    // -----------------------------------
    output wire [31:0]  pdp_rdma2glb_done_intr_pd,

    // ------------------------------------
    // CSB → PDP_RDMA (shared CSB bus)
    // ------------------------------------
    input  wire         csb2pdp_rdma_req_pvld,
    output wire         csb2pdp_rdma_req_prdy,
    input  wire [63:0]  csb2pdp_rdma_req_pd,
    output wire         pdp_rdma2csb_resp_valid,
    output wire [63:0]  pdp_rdma2csb_resp_pd,

    // ------------------------------------------------
    // “Unified” → MCIF single read‐request output
    // ------------------------------------------------
    output reg          unified_mcif_rd_req_valid,
    input  wire         unified_mcif_rd_req_ready,
    output reg  [63:0]  unified_mcif_rd_req_pd       // ← 64 bits now
);

// ============================================================================
// 1) State definitions for the read‐request / read‐response FSM
// ============================================================================
localparam RD_IDLE     = 1'b0;
localparam RD_WAIT_RSP = 1'b1;

reg rd_state;
reg [1:0] rd_sel;  // 2’b00=CDMA_DAT, 2’b01=CDMA_WT, 2’b10=BDMA_RD, 2’b11=PDP_RDMA_RD

// ============================================================================
// Interrupt registers (capture lower 32 bits of response payload on handshake)
// ============================================================================
reg [31:0] intr_dat_dat;   // CDMA‐DAT done
reg [31:0] intr_dat_wt;    // CDMA‐WT done
reg [31:0] intr_dat_bdma;  // BDMA read‐done
reg [31:0] intr_dat_pdp;   // PDP_RDMA read‐done

assign dma_dat_done_intr_pd      = intr_dat_dat;
assign dma_wt_done_intr_pd       = intr_dat_wt;
assign bdma2glb_done_intr_pd     = intr_dat_bdma;
assign pdp_rdma2glb_done_intr_pd = intr_dat_pdp;

// ============================================================================
// 2) CSB Handshake (for CDMA itself)
//    Zero‐latency “echo” RPC: prdy = pvld, resp = same payload.
// ============================================================================
assign csb2dma_req_prdy   = 1'b1;
assign dma2csb_resp_valid = csb2dma_req_pvld;
assign dma2csb_resp_pd    = csb2dma_req_pd;

// ============================================================================
// 3) BDMA CSB Handshake (for BDMA engine’s registers/configurations)
//    Same “echo” behavior.
// ============================================================================
assign csb2bdma_req_prdy   = 1'b1;
assign bdma2csb_resp_valid = csb2bdma_req_pvld;
assign bdma2csb_resp_pd    = csb2bdma_req_pd;

// ============================================================================
// 4) PDP_RDMA CSB Handshake (for PDP_RDMA engine’s registers/configurations)
//    Same “echo” behavior.
// ============================================================================
assign csb2pdp_rdma_req_prdy    = 1'b1;
assign pdp_rdma2csb_resp_valid  = csb2pdp_rdma_req_pvld;
assign pdp_rdma2csb_resp_pd     = csb2pdp_rdma_req_pd;

// ============================================================================
// 5) BDMA Write‐Request Handshake
//    Always ready to accept (prdy = 1). If MCIF write bandwidth limit is needed,
//    replace this with a proper flow‐control FSM.
// ============================================================================
assign bdma2mcif_wr_req_ready = 1'b1;

// ============================================================================
// 6) Read‐Request / Read‐Response FSM
//    - RD_IDLE: pick highest‐priority valid request and issue to MCIF.
//      Priority: CDMA_DAT > CDMA_WT > BDMA_RD > PDP_RDMA_RD.
//    - On handshake (unified_mcif_rd_req_valid & ready), record rd_sel, go to RD_WAIT_RSP.
//    - RD_WAIT_RSP: wait for the matching MCIF read‐response. On handshake, latch lower‐32
//      bits into the appropriate interrupt register, then return to RD_IDLE.
// ============================================================================
always @(*) begin
    // Default: deassert all
    unified_mcif_rd_req_valid     = 1'b0;
    unified_mcif_rd_req_pd        = {64{1'b0}};
    cdma_dat_rd_req_ready         = 1'b0;
    cdma_wt_rd_req_ready          = 1'b0;
    bdma2mcif_rd_req_ready        = 1'b0;
    pdp_rdma2mcif_rd_req_ready    = 1'b0;

    mcif2dma_dat_rd_rsp_ready     = 1'b0;
    mcif2dma_wt_rd_rsp_ready      = 1'b0;
    mcif2bdma_rd_rsp_ready        = 1'b0;
    mcif2pdp_rdma_rd_rsp_ready    = 1'b0;

    case (rd_state)
        // ----------------------------------------------------------
        // RD_IDLE: look for valid read request, issue to MCIF
        // ----------------------------------------------------------
        RD_IDLE: begin
            if (cdma_dat_rd_req_valid && unified_mcif_rd_req_ready) begin
                unified_mcif_rd_req_valid = 1'b1;
                unified_mcif_rd_req_pd    = cdma_dat_rd_req_pd;
                cdma_dat_rd_req_ready     = 1'b1;
            end else if (cdma_wt_rd_req_valid && unified_mcif_rd_req_ready) begin
                unified_mcif_rd_req_valid = 1'b1;
                unified_mcif_rd_req_pd    = cdma_wt_rd_req_pd;
                cdma_wt_rd_req_ready      = 1'b1;
            end else if (bdma2mcif_rd_req_valid && unified_mcif_rd_req_ready) begin
                unified_mcif_rd_req_valid = 1'b1;
                unified_mcif_rd_req_pd    = bdma2mcif_rd_req_pd;
                bdma2mcif_rd_req_ready    = 1'b1;
            end else if (pdp_rdma2mcif_rd_req_valid && unified_mcif_rd_req_ready) begin
                unified_mcif_rd_req_valid = 1'b1;
                unified_mcif_rd_req_pd    = pdp_rdma2mcif_rd_req_pd;
                pdp_rdma2mcif_rd_req_ready = 1'b1;
            end
        end

        // ----------------------------------------------------------
        // RD_WAIT_RSP: only assert “ready” on the matching channel
        // ----------------------------------------------------------
        RD_WAIT_RSP: begin
            if (rd_sel == 2'b00) begin
                if (mcif2dma_dat_rd_rsp_valid) begin
                    mcif2dma_dat_rd_rsp_ready = 1'b1;
                end
            end else if (rd_sel == 2'b01) begin
                if (mcif2dma_wt_rd_rsp_valid) begin
                    mcif2dma_wt_rd_rsp_ready = 1'b1;
                end
            end else if (rd_sel == 2'b10) begin
                if (mcif2bdma_rd_rsp_valid) begin
                    mcif2bdma_rd_rsp_ready = 1'b1;
                end
            end else begin  // rd_sel == 2’b11
                if (mcif2pdp_rdma_rd_rsp_valid) begin
                    mcif2pdp_rdma_rd_rsp_ready = 1'b1;
                end
            end
        end

        default: begin
            // Safe defaults (should not actually be used)
            unified_mcif_rd_req_valid     = 1'b0;
            unified_mcif_rd_req_pd        = {64{1'b0}};
            cdma_dat_rd_req_ready         = 1'b0;
            cdma_wt_rd_req_ready          = 1'b0;
            bdma2mcif_rd_req_ready        = 1'b0;
            pdp_rdma2mcif_rd_req_ready    = 1'b0;
            mcif2dma_dat_rd_rsp_ready     = 1'b0;
            mcif2dma_wt_rd_rsp_ready      = 1'b0;
            mcif2bdma_rd_rsp_ready        = 1'b0;
            mcif2pdp_rdma_rd_rsp_ready    = 1'b0;
        end
    endcase
end

// Sequential block: update state, capture rd_sel, and latch interrupts
always @(posedge clk or negedge rstn) begin
    if (!rstn) begin
        rd_state      <= RD_IDLE;
        rd_sel        <= 2'b00;
        intr_dat_dat  <= 32'd0;
        intr_dat_wt   <= 32'd0;
        intr_dat_bdma <= 32'd0;
        intr_dat_pdp  <= 32'd0;
    end else begin
        case (rd_state)
            RD_IDLE: begin
                if (cdma_dat_rd_req_valid && unified_mcif_rd_req_ready) begin
                    rd_state <= RD_WAIT_RSP;
                    rd_sel   <= 2'b00;
                end else if (cdma_wt_rd_req_valid && unified_mcif_rd_req_ready) begin
                    rd_state <= RD_WAIT_RSP;
                    rd_sel   <= 2'b01;
                end else if (bdma2mcif_rd_req_valid && unified_mcif_rd_req_ready) begin
                    rd_state <= RD_WAIT_RSP;
                    rd_sel   <= 2'b10;
                end else if (pdp_rdma2mcif_rd_req_valid && unified_mcif_rd_req_ready) begin
                    rd_state <= RD_WAIT_RSP;
                    rd_sel   <= 2'b11;
                end else begin
                    rd_state <= RD_IDLE;
                end
            end

            RD_WAIT_RSP: begin
                // On the matching response handshake, latch the low 32 bits and return to IDLE
                if (rd_sel == 2'b00 && mcif2dma_dat_rd_rsp_valid && mcif2dma_dat_rd_rsp_ready) begin
                    intr_dat_dat <= mcif2dma_dat_rd_rsp_pd[31:0];
                    rd_state     <= RD_IDLE;
                end else if (rd_sel == 2'b01 && mcif2dma_wt_rd_rsp_valid && mcif2dma_wt_rd_rsp_ready) begin
                    intr_dat_wt  <= mcif2dma_wt_rd_rsp_pd[31:0];
                    rd_state     <= RD_IDLE;
                end else if (rd_sel == 2'b10 && mcif2bdma_rd_rsp_valid && mcif2bdma_rd_rsp_ready) begin
                    intr_dat_bdma <= mcif2bdma_rd_rsp_pd[31:0];
                    rd_state      <= RD_IDLE;
                end else if (rd_sel == 2'b11 && mcif2pdp_rdma_rd_rsp_valid && mcif2pdp_rdma_rd_rsp_ready) begin
                    intr_dat_pdp <= mcif2pdp_rdma_rd_rsp_pd[31:0];
                    rd_state     <= RD_IDLE;
                end else begin
                    rd_state <= RD_WAIT_RSP;
                end
            end

            default: rd_state <= RD_IDLE;
        endcase
    end
end

endmodule
