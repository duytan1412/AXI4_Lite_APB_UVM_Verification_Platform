`timescale 1ns/1ps
module model_contract_tb;
    import gpio_model_pkg::*;
    logic [31:0] expected_mask;
    logic [31:0] old_data = 32'h12345678;
    logic [31:0] new_data = 32'hfedcba98;
    integer checks = 0;
    task automatic require(input logic condition);
        if (condition !== 1'b1) $fatal(1, "MODEL_CHECK_FAILED check=%0d", checks);
        checks++;
    endtask
    initial begin
        for (integer strobe = 0; strobe < 16; strobe++) begin
            expected_mask = 0;
            for (integer lane = 0; lane < 4; lane++)
                if (strobe & (1 << lane)) expected_mask[lane*8 +: 8] = 8'hff;
            require(gpio_next(0, old_data, new_data, strobe[3:0]) === ((old_data & ~expected_mask) | (new_data & expected_mask)));
            require(gpio_next(4, old_data, new_data, strobe[3:0]) === ((old_data & ~expected_mask) | (new_data & expected_mask)));
            require(gpio_next(8, old_data, new_data, strobe[3:0]) === (old_data | (new_data & expected_mask)));
            require(gpio_next(12, old_data, new_data, strobe[3:0]) === (old_data & ~(new_data & expected_mask)));
            require(gpio_next(16, old_data, new_data, strobe[3:0]) === old_data);
        end
        for (integer address = 0; address < 512; address++)
            require(gpio_valid(address) == (address == 0 || address == 4 || address == 8 || address == 12));
        require(gpio_read(0, old_data, new_data) === old_data);
        require(gpio_read(4, old_data, new_data) === new_data);
        require(gpio_read(8, old_data, new_data) === 0);
        require(gpio_read(12, old_data, new_data) === 0);
        require(gpio_read(256, old_data, new_data) === 0);
        $display("MODEL_PASS checks=%0d", checks);
        $finish;
    end
endmodule
