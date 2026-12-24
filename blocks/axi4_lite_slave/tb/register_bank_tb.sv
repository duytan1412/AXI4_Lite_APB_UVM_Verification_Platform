`timescale 1ns/1ps
module register_bank_tb;
    logic aclk = 0;
    always #5 aclk = ~aclk;
    logic aresetn = 0;
    logic [4:0] s_axi_awaddr = 0, s_axi_araddr = 0;
    logic [2:0] s_axi_awprot = 0, s_axi_arprot = 0;
    logic s_axi_awvalid = 0, s_axi_awready, s_axi_wvalid = 0, s_axi_wready;
    logic [31:0] s_axi_wdata = 0, s_axi_rdata;
    logic [3:0] s_axi_wstrb = 0;
    logic s_axi_bvalid, s_axi_bready = 0, s_axi_arvalid = 0, s_axi_arready;
    logic s_axi_rvalid, s_axi_rready = 0;
    logic [1:0] s_axi_bresp, s_axi_rresp;
    logic [31:0] model [0:3];
    logic [31:0] rng = 32'h7839abcd;
    integer checks = 0, writes = 0, reads = 0, expected_errors = 0;
    integer aw_count = 0, w_count = 0, b_count = 0, ar_count = 0, r_count = 0;
    integer aw_early = 0, w_early = 0, b_stalls = 0, r_stalls = 0;
    integer same_address_collisions = 0;
    logic b_stalled = 0, r_stalled = 0;
    logic [1:0] saved_b;
    logic [33:0] saved_r;
    bit inject_read_fault;
    string selected_case = "all";
    axi4_lite_slave dut (.*);
    task automatic require(input logic condition, input string reason);
        if (condition !== 1'b1) $fatal(1, "CHECK_FAILED %s", reason);
        checks++;
    endtask
    always @(posedge aclk) begin
        if (!aresetn) begin
            b_stalled = 0;
            r_stalled = 0;
        end else begin
            if (b_stalled) require(s_axi_bvalid && s_axi_bresp === saved_b, "B stalled payload");
            if (r_stalled) require(s_axi_rvalid && {s_axi_rresp,s_axi_rdata} === saved_r, "R stalled payload");
            b_stalled = s_axi_bvalid && !s_axi_bready;
            r_stalled = s_axi_rvalid && !s_axi_rready;
            saved_b = s_axi_bresp;
            saved_r = {s_axi_rresp,s_axi_rdata};
            if (b_stalled) b_stalls++;
            if (r_stalled) r_stalls++;
            if (s_axi_awvalid && s_axi_awready) aw_count++;
            if (s_axi_wvalid && s_axi_wready) w_count++;
            if (s_axi_bvalid && s_axi_bready) b_count++;
            if (s_axi_arvalid && s_axi_arready) ar_count++;
            if (s_axi_rvalid && s_axi_rready) r_count++;
        end
    end
    task automatic reset_dut;
        @(negedge aclk);
        aresetn = 0;
        s_axi_awvalid = 0;
        s_axi_wvalid = 0;
        s_axi_arvalid = 0;
        s_axi_bready = 0;
        s_axi_rready = 0;
        for (integer slot = 0; slot < 4; slot++) model[slot] = 0;
        repeat (3) @(negedge aclk);
        require(!s_axi_bvalid && !s_axi_rvalid && !s_axi_awready && !s_axi_arready, "reset clears channels");
        aresetn = 1;
    endtask
    task automatic send_aw(input logic [4:0] address, input integer delay_cycles);
        repeat (delay_cycles) @(negedge aclk);
        s_axi_awaddr = address;
        s_axi_awvalid = 1;
        do @(posedge aclk); while (!s_axi_awready);
        @(negedge aclk);
        s_axi_awvalid = 0;
    endtask
    task automatic send_w(input logic [31:0] data, input logic [3:0] strobe, input integer delay_cycles);
        repeat (delay_cycles) @(negedge aclk);
        s_axi_wdata = data;
        s_axi_wstrb = strobe;
        s_axi_wvalid = 1;
        do @(posedge aclk); while (!s_axi_wready);
        @(negedge aclk);
        s_axi_wvalid = 0;
    endtask
    task automatic write_reg(input logic [4:0] address, input logic [31:0] data,
                             input logic [3:0] strobe, input integer skew, input integer stall);
        bit legal;
        legal = address < 16 && address % 4 == 0;
        @(negedge aclk);
        fork
            send_aw(address, skew < 0 ? -skew : 0);
            send_w(data, strobe, skew > 0 ? skew : 0);
        join
        wait (s_axi_bvalid);
        repeat (stall+1) @(negedge aclk);
        require(s_axi_bresp === (legal ? 2'b00 : 2'b10), $sformatf("write response addr=%h", address));
        if (legal) begin
            for (integer lane = 0; lane < 4; lane++)
                if (strobe[lane]) model[address/4][lane*8 +: 8] = data[lane*8 +: 8];
        end else expected_errors++;
        s_axi_bready = 1;
        @(negedge aclk);
        s_axi_bready = 0;
        writes++;
        if (skew > 0) aw_early++;
        if (skew < 0) w_early++;
    endtask
    task automatic read_reg(input logic [4:0] address, input integer stall);
        bit legal;
        logic [31:0] observed;
        legal = address < 16 && address % 4 == 0;
        @(negedge aclk);
        s_axi_araddr = address;
        s_axi_arvalid = 1;
        do @(posedge aclk); while (!s_axi_arready);
        @(negedge aclk);
        s_axi_arvalid = 0;
        wait (s_axi_rvalid);
        repeat (stall+1) @(negedge aclk);
        observed = s_axi_rdata ^ (inject_read_fault ? 32'h1 : 32'h0);
        require(s_axi_rresp === (legal ? 2'b00 : 2'b10), $sformatf("read response addr=%h", address));
        require(observed === (legal ? model[address/4] : 32'h0), $sformatf("register data addr=%h", address));
        if (!legal) expected_errors++;
        s_axi_rready = 1;
        @(negedge aclk);
        s_axi_rready = 0;
        reads++;
    endtask
    task automatic collide_same_address(input logic [4:0] address, input logic [31:0] data,
                                        input logic [3:0] strobe);
        logic [31:0] before_write;
        before_write = model[address/4];
        @(negedge aclk);
        s_axi_awaddr = address;
        s_axi_araddr = address;
        s_axi_wdata = data;
        s_axi_wstrb = strobe;
        s_axi_awvalid = 1;
        s_axi_wvalid = 1;
        s_axi_arvalid = 1;
        do @(posedge aclk); while (!(s_axi_awready && s_axi_wready && s_axi_arready));
        require(!s_axi_bvalid && !s_axi_rvalid, "collision channels accept together before response");
        @(negedge aclk);
        s_axi_awvalid = 0;
        s_axi_wvalid = 0;
        s_axi_arvalid = 0;
        wait (s_axi_bvalid && s_axi_rvalid);
        repeat (4) @(negedge aclk);
        require(s_axi_bresp === 0 && s_axi_rresp === 0, "collision responses OKAY");
        require(s_axi_rdata === before_write, "same-address collision returns pre-write snapshot");
        for (integer lane = 0; lane < 4; lane++)
            if (strobe[lane]) model[address/4][lane*8 +: 8] = data[lane*8 +: 8];
        s_axi_bready = 1;
        s_axi_rready = 1;
        @(negedge aclk);
        s_axi_bready = 0;
        s_axi_rready = 0;
        writes++;
        reads++;
        same_address_collisions++;
        read_reg(address, 2);
    endtask
    initial begin
        #200000;
        $fatal(1, "TIMEOUT AXI handshake");
    end
    initial begin
        inject_read_fault = $test$plusargs("FAULT");
        if ($value$plusargs("CASE=%s", selected_case)) begin end
        reset_dut();
        write_reg(0, 32'h12345678, 15, 2, 3);
        if (selected_case != "alignment") begin
            write_reg(16, 32'hffffffff, 15, -2, 3);
            read_reg(0, 3);
        end
        write_reg(2, 32'hffffffff, 15, 0, 0);
        read_reg(2, 2);
        read_reg(16, 2);
        read_reg(0, 0);
        for (integer slot = 0; slot < 4; slot++) begin
            for (integer mask = 0; mask < 16; mask++) begin
                write_reg(slot*4, 32'h12345678, 15, 0, 0);
                write_reg(slot*4, 32'habcdef01, mask[3:0], (mask % 3)-1, mask % 4);
                read_reg(slot*4, mask % 4);
            end
        end
        for (integer operation = 0; operation < 32; operation++) begin
            rng = rng ^ (rng << 13);
            rng = rng ^ (rng >> 17);
            rng = rng ^ (rng << 5);
            write_reg(rng[3:2]*4, rng, rng[7:4], integer'(rng[9:8])-1, rng[11:10]);
            read_reg(rng[3:2]*4, rng[13:12]);
        end
        fork
            write_reg(0, 32'h76543210, 15, 2, 4);
            read_reg(4, 5);
        join
        read_reg(0, 0);
        for (integer slot = 0; slot < 4; slot++) begin
            for (integer mask_case = 0; mask_case < 3; mask_case++) begin
                write_reg(slot*4, 32'h12345678, 15, 0, 0);
                collide_same_address(slot*4, 32'habcdef01,
                                     mask_case == 0 ? 4'h0 : mask_case == 1 ? 4'h5 : 4'hf);
            end
        end
        write_reg(0, 1, 15, 0, 0);
        write_reg(4, 250, 15, 0, 0);
        write_reg(8, 42, 15, 0, 0);
        read_reg(0, 0);
        read_reg(4, 0);
        read_reg(8, 0);
        $display("REGISTER_DEMO enable=1 period=250 sample_shadow=42");
        require(aw_count == writes && w_count == writes && b_count == writes, "one write response per accepted AW/W");
        require(ar_count == reads && r_count == reads, "one read response per AR");
        reset_dut();
        for (integer slot = 0; slot < 4; slot++) read_reg(slot*4, 0);
        require(aw_early > 0 && w_early > 0 && b_stalls > 0 && r_stalls > 0, "skew and stall cases exercised");
        require(same_address_collisions == 12, "all four words and three collision strobe masks exercised");
        $display("BLOCK_PASS writes=%0d reads=%0d checks=%0d expected_slverr=%0d aw_first=%0d w_first=%0d bstall=%0d rstall=%0d collisions=%0d", writes, reads, checks, expected_errors, aw_early, w_early, b_stalls, r_stalls, same_address_collisions);
        $finish;
    end
endmodule
