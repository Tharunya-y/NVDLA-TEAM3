////////////////////////////////////////////////////////////////////
// File: unified_dma_top.v
// Description: Merge CDMA dat & wt channels onto one 65-bit MCIF bus
//              and demultiplex the  responses back to CDMA.
////////////////////////////////////////////////////////////////////

module unified_dma_top (
  input  wire         clk,
  input  wire         rstn,

  // CDMA data channel (47 bits = [46:0])
  input  wire         dat_req_vld,
  output wire         dat_req_rdy,
  input  wire [46:0]  dat_req_pd,

  // CDMA weight channel (47 bits = [46:0])
  input  wire         wt_req_vld,
  output wire         wt_req_rdy,
  input  wire [46:0]  wt_req_pd,

  // Unified MCIF request (65 bits = [64:0])
  output reg          uni_req_vld,
  input  wire         uni_req_rdy,
  output reg  [64:0]  uni_req_pd,

  // Unified MCIF response (65 bits = [64:0])
  input  wire         uni_rsp_vld,
  output wire         uni_rsp_rdy,
  input  wire [64:0]  uni_rsp_pd,

  // Demuxed responses back to CDMA (65 bits each)
  output reg          dat_rsp_vld,
  input  wire         dat_rsp_rdy,
  output reg  [64:0]  dat_rsp_pd,
  output reg          wt_rsp_vld,
  input  wire         wt_rsp_rdy,
  output reg  [64:0]  wt_rsp_pd
);

  // 2-bit tags
  localparam TAG_DAT = 2'b00;
  localparam TAG_WT  = 2'b01;

  // Grant ready only when the tag matches
  assign dat_req_rdy = uni_req_rdy & uni_req_vld & (uni_req_pd[64:63] == TAG_DAT);
  assign wt_req_rdy  = uni_req_rdy & uni_req_vld & (uni_req_pd[64:63] == TAG_WT);

  // Back-pressure: only accept a response when both CDMA sides are ready
  assign uni_rsp_rdy = dat_rsp_rdy & wt_rsp_rdy;

  // Arbitration: data channel has priority
  always @(*) begin
    if (dat_req_vld) begin
      uni_req_vld = 1'b1;
      // {tag[64:63], zero-pad[62:47], payload[46:0]}
      uni_req_pd  = { TAG_DAT,
                      16'b0,
                      dat_req_pd };
    end else if (wt_req_vld) begin
      uni_req_vld = 1'b1;
      uni_req_pd  = { TAG_WT,
                      16'b0,
                      wt_req_pd };
    end else begin
      uni_req_vld = 1'b0;
      uni_req_pd  = 65'b0;
    end
  end

  // Demultiplex responses by tag
  always @(posedge clk or negedge rstn) begin
    if (!rstn) begin
      dat_rsp_vld <= 1'b0;
      wt_rsp_vld  <= 1'b0;
    end else if (uni_rsp_vld && uni_rsp_rdy) begin
      case (uni_rsp_pd[64:63])
        TAG_DAT: begin
          dat_rsp_vld <= 1'b1;
          dat_rsp_pd  <= uni_rsp_pd[62:0];  // drop the tag bits
          wt_rsp_vld  <= 1'b0;
        end
        TAG_WT: begin
          wt_rsp_vld  <= 1'b1;
          wt_rsp_pd   <= uni_rsp_pd[62:0];
          dat_rsp_vld <= 1'b0;
        end
        default: begin
          dat_rsp_vld <= 1'b0;
          wt_rsp_vld  <= 1'b0;
        end
      endcase
    end else begin
      if (dat_rsp_vld && dat_rsp_rdy) dat_rsp_vld <= 1'b0;
      if (wt_rsp_vld  && wt_rsp_rdy ) wt_rsp_vld  <= 1'b0;
    end
  end

endmodule
