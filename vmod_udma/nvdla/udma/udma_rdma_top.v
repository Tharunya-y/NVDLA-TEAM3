////////////////////////////////////////////////////////////////////
//// File: udma_rdma_top.sv
//// Description:
////   Unified Read DMA wrapper for compatible NVDLA read clients.
////
////   Merges:
////     1. CDMA data read
////     2. CDMA weight read
////     3. PDP_RDMA read
////     4. CDP_RDMA read
////
////   onto one shared MCIF read request path.
////
////   All request payloads are assumed to be 47 bits:
////     rd_req_pd[46:0]
////
////   All response payloads are assumed to be 65 bits:
////     rd_rsp_pd[64:0]
////
////   Important:
////   - Request does NOT send a custom tag to MCIF.
////   - Instead, UDMA stores the selected source tag internally.
////   - When MCIF response returns, the stored tag routes it back.
////
////   Assumption:
////   - MCIF read responses return in order.
////   - rd_req_pd[14:0] is treated as response beat count minus 1.
////     If size = 0, one response beat is expected.
////////////////////////////////////////////////////////////////////

module unified_read_dma_top #(
  parameter int FIFO_DEPTH = 16
)(
  input  logic         clk,
  input  logic         rstn,

  // ============================================================
  // CDMA data read request
  // ============================================================
  input  logic         cdma_dat_req_vld,
  output logic         cdma_dat_req_rdy,
  input  logic [46:0]  cdma_dat_req_pd,

  // ============================================================
  // CDMA weight read request
  // ============================================================
  input  logic         cdma_wt_req_vld,
  output logic         cdma_wt_req_rdy,
  input  logic [46:0]  cdma_wt_req_pd,

  // ============================================================
  // PDP_RDMA read request
  // ============================================================
  input  logic         pdp_rdma_req_vld,
  output logic         pdp_rdma_req_rdy,
  input  logic [46:0]  pdp_rdma_req_pd,

  // ============================================================
  // CDP_RDMA read request
  // ============================================================
  input  logic         cdp_rdma_req_vld,
  output logic         cdp_rdma_req_rdy,
  input  logic [46:0]  cdp_rdma_req_pd,

  // ============================================================
  // Unified MCIF read request
  // Same 47-bit request width as original NVDLA read clients
  // ============================================================
  output logic         mcif_rd_req_vld,
  input  logic         mcif_rd_req_rdy,
  output logic [46:0]  mcif_rd_req_pd,

  // ============================================================
  // Unified MCIF read response
  // ============================================================
  input  logic         mcif_rd_rsp_vld,
  output logic         mcif_rd_rsp_rdy,
  input  logic [64:0]  mcif_rd_rsp_pd,
// ============================================================
  // Unified MCIF read credit pop
  //
  // This connects to NOCIF client0 rd_cdt_lat_fifo_pop after
  // CDMA/PDP/CDP read clients are merged through UDMA.
  // ============================================================
  output logic         mcif_rd_cdt_lat_fifo_pop,

  // ============================================================
  // Response back to CDMA data
  // ============================================================
  output logic         cdma_dat_rsp_vld,
  input  logic         cdma_dat_rsp_rdy,
  output logic [64:0]  cdma_dat_rsp_pd,

  // ============================================================
  // Response back to CDMA weight
  // ============================================================
  output logic         cdma_wt_rsp_vld,
  input  logic         cdma_wt_rsp_rdy,
  output logic [64:0]  cdma_wt_rsp_pd,

  // ============================================================
  // Response back to PDP_RDMA
  // ============================================================
  output logic         pdp_rdma_rsp_vld,
  input  logic         pdp_rdma_rsp_rdy,
  output logic [64:0]  pdp_rdma_rsp_pd,

  // ============================================================
  // Response back to CDP_RDMA
  // ============================================================
  output logic         cdp_rdma_rsp_vld,
  input  logic         cdp_rdma_rsp_rdy,
  output logic [64:0]  cdp_rdma_rsp_pd
);

  // ============================================================
  // Source tags
  // ============================================================
  localparam logic [1:0] TAG_CDMA_DAT = 2'b00;
  localparam logic [1:0] TAG_CDMA_WT  = 2'b01;
  localparam logic [1:0] TAG_PDP_RDMA = 2'b10;
  localparam logic [1:0] TAG_CDP_RDMA = 2'b11;

  localparam int REQ_W   = 47;
  localparam int RSP_W   = 65;
  localparam int SIZE_W  = 15;
  localparam int BEAT_W  = SIZE_W + 1;
  localparam int PTR_W   = (FIFO_DEPTH <= 1) ? 1 : $clog2(FIFO_DEPTH);
  localparam int COUNT_W = $clog2(FIFO_DEPTH + 1);

  // ============================================================
  // Arbitration signals
  // ============================================================
  logic [1:0]       arb_ptr;

  logic             sel_vld;
  logic [1:0]       sel_tag;
  logic [REQ_W-1:0] sel_pd;

  logic             grant_cdma_dat;
  logic             grant_cdma_wt;
  logic             grant_pdp_rdma;
  logic             grant_cdp_rdma;

  // ============================================================
  // Outstanding response tracking FIFO
  //
  // tag_fifo:
  //   remembers which client owns the response
  //
  // beat_fifo:
  //   remembers how many response beats are expected for that request
  // ============================================================
  logic [1:0]        tag_fifo  [FIFO_DEPTH];
  logic [BEAT_W-1:0] beat_fifo [FIFO_DEPTH];

  logic [PTR_W-1:0]   wr_ptr;
  logic [PTR_W-1:0]   rd_ptr;
  logic [COUNT_W-1:0] fifo_count;

  logic fifo_empty;
  logic fifo_full;

  logic req_fire;
  logic rsp_fire;
  logic rsp_pop_entry;

  logic [1:0] front_tag;

  assign fifo_empty = (fifo_count == '0);
    assign fifo_full  = (fifo_count == COUNT_W'(FIFO_DEPTH));

  assign front_tag  = tag_fifo[rd_ptr];

  // ============================================================
  // Pointer increment helper
  // ============================================================
  function automatic logic [PTR_W-1:0] ptr_inc(
    input logic [PTR_W-1:0] ptr
  );
    begin
      if (ptr == FIFO_DEPTH-1)
        ptr_inc = '0;
      else
        ptr_inc = ptr + 1'b1;
    end
  endfunction

  // ============================================================
  // Round-robin next pointer helper
  // ============================================================
  function automatic logic [1:0] next_tag(
    input logic [1:0] tag
  );
    begin
      case (tag)
        TAG_CDMA_DAT: next_tag = TAG_CDMA_WT;
        TAG_CDMA_WT : next_tag = TAG_PDP_RDMA;
        TAG_PDP_RDMA: next_tag = TAG_CDP_RDMA;
        TAG_CDP_RDMA: next_tag = TAG_CDMA_DAT;
        default     : next_tag = TAG_CDMA_DAT;
      endcase
    end
  endfunction

  // ============================================================
  // Convert request size field to expected response beat count
  //
  // Assumption:
  //   req_pd[14:0] = size
  //   number of response beats = size + 1
  //
  // Example:
  //   size = 0 --> 1 response beat
  //   size = 3 --> 4 response beats
  // ============================================================
  function automatic logic [BEAT_W-1:0] beats_from_req(
    input logic [REQ_W-1:0] req_pd
  );
    begin
      beats_from_req = {1'b0, req_pd[SIZE_W-1:0]} + {{(BEAT_W-1){1'b0}}, 1'b1};
    end
  endfunction

  // ============================================================
  // Round-robin request arbitration
  //
  // The arbiter starts checking from arb_ptr.
  // After a request is accepted, arb_ptr moves to the next client.
  // This avoids permanent starvation compared to fixed priority.
  // ============================================================
  always_comb begin
    sel_vld = 1'b0;
    sel_tag = TAG_CDMA_DAT;
    sel_pd  = '0;

    grant_cdma_dat  = 1'b0;
    grant_cdma_wt   = 1'b0;
    grant_pdp_rdma  = 1'b0;
    grant_cdp_rdma  = 1'b0;

    unique case (arb_ptr)

      TAG_CDMA_DAT: begin
        if (cdma_dat_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_CDMA_DAT;
          sel_pd  = cdma_dat_req_pd;
          grant_cdma_dat = 1'b1;
        end else if (cdma_wt_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_CDMA_WT;
          sel_pd  = cdma_wt_req_pd;
          grant_cdma_wt = 1'b1;
        end else if (pdp_rdma_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_PDP_RDMA;
          sel_pd  = pdp_rdma_req_pd;
          grant_pdp_rdma = 1'b1;
        end else if (cdp_rdma_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_CDP_RDMA;
          sel_pd  = cdp_rdma_req_pd;
          grant_cdp_rdma = 1'b1;
        end
      end

      TAG_CDMA_WT: begin
        if (cdma_wt_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_CDMA_WT;
          sel_pd  = cdma_wt_req_pd;
          grant_cdma_wt = 1'b1;
        end else if (pdp_rdma_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_PDP_RDMA;
          sel_pd  = pdp_rdma_req_pd;
          grant_pdp_rdma = 1'b1;
        end else if (cdp_rdma_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_CDP_RDMA;
          sel_pd  = cdp_rdma_req_pd;
          grant_cdp_rdma = 1'b1;
        end else if (cdma_dat_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_CDMA_DAT;
          sel_pd  = cdma_dat_req_pd;
          grant_cdma_dat = 1'b1;
        end
      end

      TAG_PDP_RDMA: begin
        if (pdp_rdma_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_PDP_RDMA;
          sel_pd  = pdp_rdma_req_pd;
          grant_pdp_rdma = 1'b1;
        end else if (cdp_rdma_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_CDP_RDMA;
          sel_pd  = cdp_rdma_req_pd;
          grant_cdp_rdma = 1'b1;
        end else if (cdma_dat_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_CDMA_DAT;
          sel_pd  = cdma_dat_req_pd;
          grant_cdma_dat = 1'b1;
        end else if (cdma_wt_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_CDMA_WT;
          sel_pd  = cdma_wt_req_pd;
          grant_cdma_wt = 1'b1;
        end
      end

      TAG_CDP_RDMA: begin
        if (cdp_rdma_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_CDP_RDMA;
          sel_pd  = cdp_rdma_req_pd;
          grant_cdp_rdma = 1'b1;
        end else if (cdma_dat_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_CDMA_DAT;
          sel_pd  = cdma_dat_req_pd;
          grant_cdma_dat = 1'b1;
        end else if (cdma_wt_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_CDMA_WT;
          sel_pd  = cdma_wt_req_pd;
          grant_cdma_wt = 1'b1;
        end else if (pdp_rdma_req_vld) begin
          sel_vld = 1'b1;
          sel_tag = TAG_PDP_RDMA;
          sel_pd  = pdp_rdma_req_pd;
          grant_pdp_rdma = 1'b1;
        end
      end

      default: begin
        sel_vld = 1'b0;
        sel_tag = TAG_CDMA_DAT;
        sel_pd  = '0;
      end

    endcase
  end

  // ============================================================
  // Unified MCIF request output
  //
  // We only send a request if:
  //   1. some client has valid request
  //   2. outstanding FIFO is not full
  // ============================================================
  assign mcif_rd_req_vld = sel_vld & ~fifo_full;
  assign mcif_rd_req_pd  = sel_pd;

  // Request handshake
  assign req_fire = mcif_rd_req_vld & mcif_rd_req_rdy;
  

  // Ready back to original clients
  assign cdma_dat_req_rdy = grant_cdma_dat & ~fifo_full & mcif_rd_req_rdy;
  assign cdma_wt_req_rdy  = grant_cdma_wt  & ~fifo_full & mcif_rd_req_rdy;
  assign pdp_rdma_req_rdy = grant_pdp_rdma & ~fifo_full & mcif_rd_req_rdy;
  assign cdp_rdma_req_rdy = grant_cdp_rdma & ~fifo_full & mcif_rd_req_rdy;

  // ============================================================
  // Response demux
  //
  // The response itself does not carry a source tag.
  // We look at the oldest outstanding request tag from tag_fifo.
  // ============================================================
  always_comb begin
    mcif_rd_rsp_rdy = 1'b0;

    if (!fifo_empty) begin
      unique case (front_tag)
        TAG_CDMA_DAT: mcif_rd_rsp_rdy = cdma_dat_rsp_rdy;
        TAG_CDMA_WT : mcif_rd_rsp_rdy = cdma_wt_rsp_rdy;
        TAG_PDP_RDMA: mcif_rd_rsp_rdy = pdp_rdma_rsp_rdy;
        TAG_CDP_RDMA: mcif_rd_rsp_rdy = cdp_rdma_rsp_rdy;
        default     : mcif_rd_rsp_rdy = 1'b0;
      endcase
    end
  end

  assign rsp_fire = mcif_rd_rsp_vld & mcif_rd_rsp_rdy;
assign mcif_rd_cdt_lat_fifo_pop = rsp_fire;

  // Response valid only goes to the selected destination
  assign cdma_dat_rsp_vld = mcif_rd_rsp_vld & ~fifo_empty & (front_tag == TAG_CDMA_DAT);
  assign cdma_wt_rsp_vld  = mcif_rd_rsp_vld & ~fifo_empty & (front_tag == TAG_CDMA_WT);
  assign pdp_rdma_rsp_vld = mcif_rd_rsp_vld & ~fifo_empty & (front_tag == TAG_PDP_RDMA);
  assign cdp_rdma_rsp_vld = mcif_rd_rsp_vld & ~fifo_empty & (front_tag == TAG_CDP_RDMA);

  // Same response payload is visible to all, but only one valid is asserted
  assign cdma_dat_rsp_pd = mcif_rd_rsp_pd;
  assign cdma_wt_rsp_pd  = mcif_rd_rsp_pd;
  assign pdp_rdma_rsp_pd = mcif_rd_rsp_pd;
  assign cdp_rdma_rsp_pd = mcif_rd_rsp_pd;

  // Pop the FIFO entry only when the last response beat for that request returns
  assign rsp_pop_entry =
      rsp_fire &&
      (beat_fifo[rd_ptr] == {{(BEAT_W-1){1'b0}}, 1'b1});

  // ============================================================
  // Sequential logic
  //
  // Stores outstanding request source tags and expected response beats.
  // ============================================================
  always_ff @(posedge clk or negedge rstn) begin
    if (!rstn) begin
      wr_ptr     <= '0;
      rd_ptr     <= '0;
      fifo_count <= '0;
      arb_ptr    <= TAG_CDMA_DAT;
    end

    else begin
      // --------------------------------------------------------
      // Push new outstanding request entry
      // --------------------------------------------------------
      if (req_fire) begin
        tag_fifo[wr_ptr]  <= sel_tag;
        beat_fifo[wr_ptr] <= beats_from_req(sel_pd);
        wr_ptr            <= ptr_inc(wr_ptr);

        // Round-robin pointer moves after accepted request
        arb_ptr <= next_tag(sel_tag);
      end

      // --------------------------------------------------------
      // Consume response beat
      // --------------------------------------------------------
      if (rsp_fire) begin
        if (beat_fifo[rd_ptr] == {{(BEAT_W-1){1'b0}}, 1'b1}) begin
          // Last response beat for this request
          rd_ptr <= ptr_inc(rd_ptr);
        end else begin
          // More response beats still belong to same request source
          beat_fifo[rd_ptr] <= beat_fifo[rd_ptr] - 1'b1;
        end
      end

      // --------------------------------------------------------
      // Update FIFO count
      //
      // req_fire       = new request accepted
      // rsp_pop_entry  = full request response completed
      // --------------------------------------------------------
      unique case ({req_fire, rsp_pop_entry})
        2'b10: fifo_count <= fifo_count + 1'b1;
        2'b01: fifo_count <= fifo_count - 1'b1;
        2'b11: fifo_count <= fifo_count;
        default: fifo_count <= fifo_count;
      endcase
    end
  end

endmodule