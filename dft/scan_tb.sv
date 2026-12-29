// Applies the generated patterns through the scan chain, as a tester would.
// Each line of the pattern file: inputs _ scan-in _ expected outputs _ expected scan-out.
`timescale 1ns/1ps
module scan_tb;
    localparam int IN = 65, FF = 148, OUT = 105;

    logic aclk = 1'b0, aresetn = 1'b0, scan_en = 1'b0, scan_in = 1'b0;
    wire scan_out;
    logic [IN-1:0] in = '0;
    wire [OUT-1:0] out;
    logic [IN+FF+OUT+FF-1:0] pattern;
    logic [FF-1:0] load, captured = '0;
    logic [OUT-1:0] expected_out;
    logic [FF-1:0] expected_scan, next_expected;
    integer file, code, count = 0, errors = 0, first_bad = -1;
    reg [1023:0] name;

    axi_gpio_control_scan dut (
        .aclk(aclk), .aresetn(aresetn), .scan_en(scan_en), .scan_in(scan_in), .scan_out(scan_out),
        .s_axi_awaddr(in[11:0]), .s_axi_awvalid(in[12]), .s_axi_wdata(in[44:13]), .s_axi_wstrb(in[48:45]),
        .s_axi_wvalid(in[49]), .s_axi_bready(in[50]), .s_axi_araddr(in[62:51]), .s_axi_arvalid(in[63]),
        .s_axi_rready(in[64]),
        .s_axi_awready(out[0]), .s_axi_wready(out[1]), .s_axi_bresp(out[3:2]), .s_axi_bvalid(out[4]),
        .s_axi_arready(out[5]), .s_axi_rdata(out[37:6]), .s_axi_rresp(out[39:38]), .s_axi_rvalid(out[40]),
        .gpio_data(out[72:41]), .gpio_dir(out[104:73])
    );

    task clock;
        begin #5 aclk = 1'b1; #5 aclk = 1'b0; end
    endtask

    task mismatch;
        begin errors = errors + 1; if (first_bad < 0) first_bad = count; end
    endtask

    // Shift one word in while the previous one comes out. Bit 0 is next to scan_in.
    task shift(input logic [FF-1:0] word);
        begin
            scan_en = 1'b1;
            for (int i = FF - 1; i >= 0; i--) begin
                captured[i] = scan_out;
                scan_in = word[i];
                clock();
            end
            scan_en = 1'b0;
        end
    endtask

    initial begin
        if (!$value$plusargs("PATTERNS=%s", name)) $fatal(1, "PATTERNS is missing");
        file = $fopen(name, "r");
        if (file == 0) $fatal(1, "cannot open the pattern file");
        #20 aresetn = 1'b1;
        #5;
        // The chain itself: 0011 must come out unchanged
        shift({FF/4{4'b0011}});
        shift('0);
        if (captured !== {FF/4{4'b0011}}) mismatch();
        expected_scan = '0;
        code = $fscanf(file, "%b\n", pattern);
        while (code == 1) begin
            count = count + 1;
            {in, load, expected_out, next_expected} = pattern;
            shift(load);
            if (captured !== expected_scan) mismatch();
            #1 if (out !== expected_out) mismatch();
            clock();
            expected_scan = next_expected;
            code = $fscanf(file, "%b\n", pattern);
        end
        shift('0);
        if (captured !== expected_scan) mismatch();
        if (count == 0) $fatal(1, "no patterns were read");
        if (errors == 0) $display("REPLAY_PASS %0d patterns", count);
        else $display("REPLAY_FAIL %0d mismatches, first at pattern %0d", errors, first_bad);
        $finish;
    end
endmodule
