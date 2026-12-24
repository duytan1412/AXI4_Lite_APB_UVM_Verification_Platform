`timescale 1ns/1ps
module apb_scratchpad_tb;
    logic PCLK = 0;
    always #5 PCLK = ~PCLK;
    logic PRESETn = 0;
    logic [31:0] PADDR = 0, PWDATA = 0, PRDATA;
    logic PSEL = 0, PENABLE = 0, PWRITE = 0, PREADY, PSLVERR;
    logic [31:0] model [0:255];
    integer checks = 0, transfers = 0, expected_errors = 0;
    logic [31:0] rng = 32'hb125abcd;
    integer slot;
    bit inject_read_fault;
    integer previous_write_commits = 0;
    integer observed_write_commits = 0;
    bit expected_write_commit;
    apb_ram dut (.*);
    task automatic require(input logic condition, input string reason);
        if (condition !== 1'b1) $fatal(1, "CHECK_FAILED %s", reason);
        checks++;
    endtask
    always @(posedge PCLK) begin
        expected_write_commit = PRESETn && PSEL && PENABLE && PREADY &&
                                PWRITE && PADDR < 1024 && PADDR[1:0] == 0;
        #1;
        if (!PRESETn) previous_write_commits = 0;
        else begin
            require(dut.verification_write_commits == previous_write_commits +
                    (expected_write_commit ? 1 : 0), "write commit count matches legal completion");
            if (expected_write_commit) observed_write_commits++;
            previous_write_commits = dut.verification_write_commits;
        end
    end
    task automatic reset_dut;
        @(negedge PCLK);
        PRESETn = 0;
        PSEL = 0;
        PENABLE = 0;
        for (integer word_index = 0; word_index < 256; word_index++) model[word_index] = 0;
        repeat (3) @(negedge PCLK);
        require(PREADY === 0, "reset clears ready");
        PRESETn = 1;
    endtask
    task automatic transfer(input logic write_access, input logic [31:0] address, input logic [31:0] data);
        bit legal;
        logic [31:0] observed;
        legal = address < 1024 && address % 4 == 0;
        @(negedge PCLK);
        PSEL = 1;
        PENABLE = 0;
        PADDR = address;
        PWRITE = write_access;
        PWDATA = data;
        @(negedge PCLK);
        if (legal) require(dut.mem[address/4] === model[address/4], "SETUP cannot modify target word");
        PENABLE = 1;
        do @(posedge PCLK); while (PREADY !== 1'b1);
        require(PSLVERR === !legal, "address response");
        if (legal) begin
            if (write_access) model[address/4] = data;
            else begin
                observed = PRDATA ^ (inject_read_fault ? 32'h1 : 32'h0);
                require(observed === model[address/4], $sformatf("scratchpad data addr=%h expected=%h actual=%h", address, model[address/4], observed));
            end
        end else expected_errors++;
        transfers++;
    endtask
    initial begin
        #200000;
        $fatal(1, "TIMEOUT APB handshake");
    end
    initial begin
        inject_read_fault = $test$plusargs("FAULT");
        reset_dut();
        transfer(1, 0, 32'h11223344);
        @(negedge PCLK);
        PENABLE = 0;
        PADDR = 4;
        PWDATA = 32'hdeadbeef;
        @(negedge PCLK);
        PSEL = 0;
        repeat (3) @(negedge PCLK);
        transfer(0, 4, 0);
        transfer(0, 0, 0);
        transfer(1, 1020, 32'h5678abcd);
        transfer(0, 1020, 0);
        transfer(1, 1024, 32'hffffffff);
        transfer(0, 1024, 0);
        transfer(1, 2, 32'hffffffff);
        transfer(0, 2, 0);
        transfer(1, 32'hfffffffc, 32'hffffffff);
        transfer(0, 0, 0);
        transfer(1, 12, 32'h12345678);
        transfer(1, 16, 32'h87654321);
        transfer(0, 12, 0);
        transfer(0, 16, 0);
        transfer(1, 20, 32'h5a5a1234);
        transfer(1, 20, 32'h5a5a1234);
        transfer(0, 20, 0);
        for (integer operation = 0; operation < 64; operation++) begin
            rng = rng ^ (rng << 13);
            rng = rng ^ (rng >> 17);
            rng = rng ^ (rng << 5);
            slot = rng[7:0];
            transfer(1, slot*4, rng);
            transfer(0, slot*4, 0);
        end
        transfer(1, 0, 32'h5);
        transfer(1, 4, 32'd250);
        transfer(1, 8, 32'd42);
        transfer(0, 0, 0);
        transfer(0, 4, 0);
        transfer(0, 8, 0);
        $display("SCRATCHPAD_DEMO config=5 period=250 sample=42");
        @(negedge PCLK);
        PADDR = 0;
        PWRITE = 1;
        PWDATA = 32'hffffffff;
        PENABLE = 0;
        @(negedge PCLK);
        PENABLE = 1;
        reset_dut();
        for (integer word_index = 0; word_index < 256; word_index++) transfer(0, word_index*4, 0);
        @(negedge PCLK);
        PSEL = 0;
        PENABLE = 0;
        repeat (3) @(negedge PCLK);
        require(PREADY === 0, "idle ready clears");
        require(observed_write_commits > 0, "nonzero write commit observation");
        $display("BLOCK_PASS transfers=%0d checks=%0d expected_slverr=%0d write_commits=%0d",
                 transfers, checks, expected_errors, observed_write_commits);
        $finish;
    end
endmodule
