module NV_NVDLA_CDMA_engine_fifo (
    input           nvdla_core_clk,
    input           nvdla_core_rstn,

    //– MCIF read‐response side (push into FIFO)
    input           mcif2cdma_rd_rsp_valid,
    output          mcif2cdma_rd_rsp_ready,
    input  [64:0]   mcif2cdma_rd_rsp_pd,        // 64-bit data + 1-bit mask

    //– Engine‐side pop (shared among all three engines)
    input           engine_rd_rsp_pop,          // consumed by whichever engine is reading
    output          engine_rd_rsp_valid,
    output [66:0]   engine_rd_rsp_pd,           // {engine_id[1:0], 65-bit data}

    // debug / debug reset, etc.
    input   [1:0]   dbg_engine_id_enable         // (optional) to enable debug printing per engine
);
  // depth = 8 entries. Each entry = {2-bit tag, 65-bit data} = 67 bits wide.
  reg [66:0] mem [0:7];

  // write side pointers & count
  reg [2:0] wr_adr;
  reg [3:0] wr_count, wr_count_next;
  wire      wr_push = mcif2cdma_rd_rsp_valid & mcif2cdma_rd_rsp_ready;
  // when wc < 8, ready=1; when wc==8, stall
  assign mcif2cdma_rd_rsp_ready = (wr_count != 4'd8);

  wire wr_pop = engine_rd_rsp_valid & engine_rd_rsp_pop;
  wire [3:0] wr_count_next_if_pop   = wr_push ? wr_count : (wr_count - 1'd1);
  wire [3:0] wr_count_next_if_nopop = wr_push ? (wr_count + 1'd1) : wr_count;
  assign wr_count_next = wr_pop ? wr_count_next_if_pop
                                : wr_count_next_if_nopop;

  wire [2:0] wr_adr_next = wr_push ? (wr_adr + 1'b1) : wr_adr;

  always @(posedge nvdla_core_clk or negedge nvdla_core_rstn) begin
    if (!nvdla_core_rstn) begin
      wr_count <= 4'd0;
      wr_adr   <= 3'd0;
    end else begin
      if (wr_push ^ wr_pop) begin
        wr_count <= wr_count_next;
      end
      if (wr_push) begin
        wr_adr <= wr_adr_next;
      end
    end
  end

  // Pop side pointers & count (mirrors write side; one read‐pointer)
  reg [2:0] rd_adr;
  reg [3:0] rd_count, rd_count_next;
  wire rd_push = wr_push;    // from mcif side
  wire rd_pop  = engine_rd_rsp_valid & engine_rd_rsp_pop;

  wire [3:0] rd_count_next_if_pop   = rd_push ? rd_count : (rd_count - 1'd1);
  wire [3:0] rd_count_next_if_nopop = rd_push ? (rd_count + 1'd1) : rd_count;
  assign rd_count_next = rd_pop ? rd_count_next_if_pop
                                : rd_count_next_if_nopop;

  wire [2:0] rd_adr_next = rd_pop ? (rd_adr + 1'b1) : rd_adr;

  always @(posedge nvdla_core_clk or negedge nvdla_core_rstn) begin
    if (!nvdla_core_rstn) begin
      rd_count <= 4'd0;
      rd_adr   <= 3'd0;
    end else begin
      if (rd_push ^ rd_pop) begin
        rd_count <= rd_count_next;
      end
      if (rd_pop) begin
        rd_adr <= rd_adr_next;
      end
    end
  end

  // RAM write: at wr_adr, store {engine_tag, mcif2cdma_rd_rsp_pd}
  //   (But *where* does engine_tag come from?  We need to modify mcif→engine initiator to carry a 2-bit tag on the request side.)
  wire [1:0] wr_engine_tag = mcif2cdma_rd_rsp_pd[66:65];   // assume upper‐bits carry tag
  // Actually, you’ll feed mcif2cdma_rd_rsp_pd as {tag, 65b data} from the arbiter.

  always @(posedge nvdla_core_clk) begin
    if (wr_push) begin
      mem[wr_adr] <= {wr_engine_tag, mcif2cdma_rd_rsp_pd[64:0]}; 
    end
  end

  // RAM read: at rd_adr, produce output
  wire [66:0] ram_out = mem[rd_adr];
  assign engine_rd_rsp_pd    = ram_out;
  assign engine_rd_rsp_valid = (rd_count != 4'd0);

endmodule
