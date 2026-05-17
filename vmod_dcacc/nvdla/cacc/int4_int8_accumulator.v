// int 4 
module int4_int8_accumulator #(
    parameter OUT_WIDTH = 19
)(
    input  wire                  precision_int4_en,

    input  wire signed [7:0]     in_a,
    input  wire signed [7:0]     in_b,
    input  wire signed [OUT_WIDTH-1:0] acc_in,

    output reg  signed [OUT_WIDTH-1:0] acc_out
);

    wire signed [7:0] int8_product;
    wire signed [3:0] a_low4, a_high4;
    wire signed [3:0] b_low4, b_high4;

    wire signed [7:0] int4_product_low;
    wire signed [7:0] int4_product_high;

    assign int8_product = in_a * in_b;

    assign a_low4  = in_a[3:0];
    assign a_high4 = in_a[7:4];
    assign b_low4  = in_b[3:0];
    assign b_high4 = in_b[7:4];

    assign int4_product_low  = a_low4  * b_low4;
    assign int4_product_high = a_high4 * b_high4;

    always @(*) begin
        if (precision_int4_en) begin
            acc_out = acc_in
                    + {{(OUT_WIDTH-8){int4_product_low[7]}},  int4_product_low}
                    + {{(OUT_WIDTH-8){int4_product_high[7]}}, int4_product_high};
        end else begin
            acc_out = acc_in
                    + {{(OUT_WIDTH-8){int8_product[7]}}, int8_product};
        end
    end

endmodule
