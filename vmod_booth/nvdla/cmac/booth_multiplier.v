module booth_multiplier #(parameter WIDTH=8, OUT_WIDTH=18) (
    input signed [WIDTH-1:0] multiplicand,
    input signed [WIDTH-1:0] multiplier,
    output reg signed [OUT_WIDTH-1:0] product
);
    
    integer i;
    reg signed [WIDTH:0] multiplicand_ext;
    reg [2:0] booth_bits;
    reg signed [OUT_WIDTH-1:0] temp_product;
    
    always @(*) begin
        multiplicand_ext = {multiplicand[WIDTH-1], multiplicand};
        temp_product = 0;

        for (i = 0; i < WIDTH; i = i + 2) begin
            if (i == 0) begin
                booth_bits = {multiplier[1:0], 1'b0};
            end else begin
                booth_bits = {multiplier[i+1], multiplier[i], multiplier[i-1]};
            end

            case (booth_bits)
                3'b001, 3'b010: temp_product = temp_product + (multiplicand_ext <<< i);
                3'b011: temp_product = temp_product + (multiplicand_ext <<< (i+1));
                3'b100: temp_product = temp_product - (multiplicand_ext <<< (i+1));
                3'b101, 3'b110: temp_product = temp_product - (multiplicand_ext <<< i);
                default: temp_product = temp_product;
            endcase
        end
    end

    always @(*) begin
        product = temp_product;
    end
    
endmodule
