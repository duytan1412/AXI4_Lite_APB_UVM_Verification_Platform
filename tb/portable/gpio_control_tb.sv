`timescale 1ns/1ps

module gpio_control_tb #(parameter integer INTEGRATED = 0);
    localparam integer ADDR_WIDTH = 12;
    logic aclk = 0;
    always #5 aclk = ~aclk;
    logic aresetn = 0;
    logic [ADDR_WIDTH-1:0] s_axi_awaddr = 0, s_axi_araddr = 0;
    logic s_axi_awvalid = 0, s_axi_awready;
    logic [31:0] s_axi_wdata = 0;
    logic [3:0] s_axi_wstrb = 0;
    logic s_axi_wvalid = 0, s_axi_wready;
    logic [1:0] s_axi_bresp, s_axi_rresp;
    logic s_axi_bvalid, s_axi_bready = 0;
    logic s_axi_arvalid = 0, s_axi_arready;
    logic [31:0] s_axi_rdata;
    logic s_axi_rvalid, s_axi_rready = 0;
    logic [ADDR_WIDTH-1:0] paddr;
    logic psel, penable, pwrite;
    logic [31:0] pwdata, prdata;
    logic [3:0] pstrb;
    logic pready, pslverr, gpio_ready, gpio_error;
    logic [31:0] gpio_read_data;
    logic [31:0] gpio_data, gpio_dir;
    logic [31:0] model_data = 0, model_dir = 0;
    integer wait_cycles = 0, wait_count = 0;
    integer transfers = 0, checks = 0, write_count = 0, read_count = 0;
    integer aw_first = 0, w_first = 0, expected_slverr = 0, reset_count = 0;
    integer waited = 0, stalled_b = 0, stalled_r = 0;
    integer seed = 1;
    logic [31:0] rng_state, random_word;
    logic [11:0] random_addr;
    logic [3:0] random_mask;
    string selected_case = "all", wave_path, fault = "none";
    integer fault_code = 0;
    logic previous_wait = 0, previous_setup = 0;
    logic previous_bstall = 0, previous_rstall = 0;
    logic [48:0] previous_apb;
    logic [1:0] previous_bresp;
    logic [33:0] previous_read;

    generate
        if (INTEGRATED) begin : integrated
            axi_gpio_control #(.ADDR_WIDTH(ADDR_WIDTH)) system_dut (.*);
            assign paddr = system_dut.paddr;
            assign psel = system_dut.psel;
            assign penable = system_dut.penable;
            assign pwrite = system_dut.pwrite;
            assign pwdata = system_dut.pwdata;
            assign pstrb = system_dut.pstrb;
            assign pready = system_dut.pready;
        end else begin : delayed
            axi_lite_to_apb_bridge #(.ADDR_WIDTH(ADDR_WIDTH)) bridge (.*);
            apb_gpio #(.ADDR_WIDTH(ADDR_WIDTH)) gpio (
                .pclk(aclk), .presetn(aresetn), .paddr(paddr), .psel(psel),
                .penable(penable && pready), .pwrite(pwrite), .pwdata(pwdata),
                .pstrb(pstrb), .prdata(gpio_read_data), .pready(gpio_ready),
                .pslverr(gpio_error), .gpio_data(gpio_data), .gpio_dir(gpio_dir)
            );
            assign pready = gpio_ready && wait_count >= wait_cycles;
            assign prdata = gpio_read_data ^ (fault_code == 1 ? 32'h1 : 32'h0);
            assign pslverr = gpio_error ^ (fault_code == 2);
        end
    endgenerate
    always @(posedge aclk) begin
        if (!aresetn || !psel || !penable) wait_count <= 0;
        else if (!pready) wait_count <= wait_count + 1;
    end

    task automatic require(input logic condition, input string reason);
        if (condition !== 1'b1) $fatal(1, "CHECK_FAILED %s", reason);
        checks = checks + 1;
    endtask

    always @(posedge aclk) begin
        if (!aresetn) begin
            previous_wait = 0;
            previous_setup = 0;
            previous_bstall = 0;
            previous_rstall = 0;
        end else begin
            if (previous_wait || previous_setup)
                require(psel && penable && {paddr,pwrite,pwdata,pstrb} === previous_apb,
                        "APB SETUP/ACCESS and wait payload stability");
            if (psel && penable) begin
                require(previous_setup || previous_wait, "APB ACCESS requires SETUP");
                if (pready) transfers = transfers + 1;
                else waited = waited + 1;
            end
            if ((selected_case == "all" || selected_case == "protocol") && psel && !pwrite)
                require(pstrb === 4'b0000, "APB read PSTRB must be zero");
            if (previous_bstall)
                require(s_axi_bvalid && s_axi_bresp === previous_bresp, "B response held under backpressure");
            if (previous_rstall)
                require(s_axi_rvalid && {s_axi_rresp,s_axi_rdata} === previous_read, "R response held under backpressure");
            if (psel) require(!s_axi_bvalid && !s_axi_rvalid, "No AXI response before APB completion");
            previous_setup = psel && !penable;
            previous_wait = psel && penable && !pready;
            previous_apb = {paddr,pwrite,pwdata,pstrb};
            previous_bstall = s_axi_bvalid && !s_axi_bready;
            previous_rstall = s_axi_rvalid && !s_axi_rready;
            previous_bresp = s_axi_bresp;
            previous_read = {s_axi_rresp,s_axi_rdata};
            if (previous_bstall) stalled_b = stalled_b + 1;
            if (previous_rstall) stalled_r = stalled_r + 1;
        end
    end

    // AXI allows no combinational path from an input to an output. Every input here
    // changes on the falling edge, so the outputs must be the same before and after it.
    logic [ADDR_WIDTH+79:0] outputs, outputs_early;
    logic reset_early;
    assign outputs = {s_axi_awready, s_axi_wready, s_axi_bvalid, s_axi_bresp, s_axi_arready,
                      s_axi_rvalid, s_axi_rresp, s_axi_rdata,
                      paddr, psel, penable, pwrite, pwdata, pstrb};
    always @(posedge aclk) begin
        #1 outputs_early = outputs; reset_early = aresetn;
        #8 if (reset_early && aresetn && outputs !== outputs_early)
            $fatal(1, "CHECK_FAILED output follows an input without a clock edge");
    end

    task automatic reset_dut;
        @(negedge aclk);
        aresetn = 0;
        s_axi_awvalid = 0;
        s_axi_wvalid = 0;
        s_axi_arvalid = 0;
        s_axi_bready = 0;
        s_axi_rready = 0;
        model_data = 0;
        model_dir = 0;
        repeat (3) @(negedge aclk);
        require(!psel && !penable && !s_axi_bvalid && !s_axi_rvalid, "Reset clears controls");
        require(gpio_data === 0 && gpio_dir === 0, "Reset clears GPIO state");
        aresetn = 1;
        reset_count = reset_count + 1;
    endtask

    task automatic send_aw(input logic [11:0] address, input integer delay_cycles);
        repeat (delay_cycles) @(negedge aclk);
        s_axi_awaddr = address;
        s_axi_awvalid = 1;
        do @(posedge aclk); while (!s_axi_awready);
        @(negedge aclk);
        s_axi_awvalid = 0;
    endtask

    task automatic send_w(input logic [31:0] data, input logic [3:0] mask, input integer delay_cycles);
        repeat (delay_cycles) @(negedge aclk);
        s_axi_wdata = data;
        s_axi_wstrb = mask;
        s_axi_wvalid = 1;
        do @(posedge aclk); while (!s_axi_wready);
        @(negedge aclk);
        s_axi_wvalid = 0;
    endtask

    task automatic write_reg(input logic [11:0] address, input logic [31:0] data,
                             input logic [3:0] mask, input integer skew,
                             input integer apb_delay, input integer response_delay);
        integer before_count;
        logic invalid;
        before_count = transfers;
        invalid = !(address == 0 || address == 4 || address == 8 || address == 12);
        @(negedge aclk);
        wait_cycles = apb_delay;
        fork
            send_aw(address, skew < 0 ? -skew : 0);
            send_w(data, mask, skew > 0 ? skew : 0);
        join
        wait(s_axi_bvalid);
        repeat (response_delay + 1) @(negedge aclk);
        require(s_axi_bresp === (invalid ? 2'b10 : 2'b00), $sformatf("write response addr=%03h", address));
        require(transfers == before_count + 1, "Exactly one APB write per AXI response");
        if (!invalid) begin
            for (integer lane = 0; lane < 4; lane = lane + 1) begin
                if (mask[lane]) begin
                    case (address)
                        0: model_data[lane*8 +: 8] = data[lane*8 +: 8];
                        4: model_dir[lane*8 +: 8] = data[lane*8 +: 8];
                        8: model_data[lane*8 +: 8] = model_data[lane*8 +: 8] | data[lane*8 +: 8];
                        12: model_data[lane*8 +: 8] = model_data[lane*8 +: 8] & ~data[lane*8 +: 8];
                    endcase
                end
            end
        end
        require(gpio_data === model_data, $sformatf("GPIO DATA addr=%03h strb=%h expected=%08h actual=%08h", address, mask, model_data, gpio_data));
        require(gpio_dir === model_dir, "GPIO DIR reference model");
        s_axi_bready = 1;
        @(negedge aclk);
        s_axi_bready = 0;
        write_count = write_count + 1;
        if (skew > 0) aw_first = aw_first + 1;
        if (skew < 0) w_first = w_first + 1;
        if (invalid) expected_slverr = expected_slverr + 1;
    endtask

    task automatic read_reg(input logic [11:0] address, input integer apb_delay, input integer response_delay);
        integer before_count;
        logic [31:0] expected_data;
        logic invalid;
        before_count = transfers;
        invalid = !(address == 0 || address == 4 || address == 8 || address == 12);
        expected_data = address == 0 ? model_data : address == 4 ? model_dir : 0;
        @(negedge aclk);
        wait_cycles = apb_delay;
        s_axi_araddr = address;
        s_axi_arvalid = 1;
        do @(posedge aclk); while (!s_axi_arready);
        @(negedge aclk);
        s_axi_arvalid = 0;
        wait(s_axi_rvalid);
        repeat (response_delay + 1) @(negedge aclk);
        require(s_axi_rresp === (invalid ? 2'b10 : 2'b00), $sformatf("read response addr=%03h", address));
        require(s_axi_rdata === expected_data, $sformatf("Read data addr=%03h", address));
        require(transfers == before_count + 1, "Exactly one APB read per AXI response");
        s_axi_rready = 1;
        @(negedge aclk);
        s_axi_rready = 0;
        read_count = read_count + 1;
        if (invalid) expected_slverr = expected_slverr + 1;
    endtask

    initial begin
        #1000000;
        $fatal(1, "TIMEOUT: missing handshake or response");
    end

    initial begin
        if ($value$plusargs("CASE=%s", selected_case)) begin end
        if ($value$plusargs("SEED=%d", seed)) begin end
        if ($value$plusargs("FAULT=%s", fault)) begin end
        require(fault == "none" || fault == "read-data" || fault == "response", "Known injected fault");
        require(!INTEGRATED || fault == "none", "Fault controls require test-only APB adapter");
        if (fault == "read-data") fault_code = 1;
        if (fault == "response") fault_code = 2;
        if ($value$plusargs("VCD=%s", wave_path)) begin
            $dumpfile(wave_path);
            $dumpvars(0, gpio_control_tb);
        end
        rng_state = seed;
        require(selected_case == "all" || selected_case == "strobe" || selected_case == "decode" || selected_case == "protocol" || selected_case == "demo", "Known test case");
        reset_dut();
        if (selected_case == "all" || selected_case == "strobe") begin
            for (integer mask_value = 0; mask_value < 16; mask_value = mask_value + 1) begin
                write_reg(0, 32'h12345678, 15, 0, 0, 0);
                write_reg(0, 32'hdeadbeef, mask_value[3:0], 0, 0, 0);
                write_reg(4, 32'h12345678, 15, 0, 0, 0);
                write_reg(4, 32'hdeadbeef, mask_value[3:0], 0, 0, 0);
                write_reg(8, 32'hffffffff, mask_value[3:0], 0, 0, 0);
                write_reg(12, 32'hffffffff, mask_value[3:0], 0, 0, 0);
                read_reg(0, 0, 0);
                read_reg(4, 0, 0);
            end
        end
        if (selected_case == "all" || selected_case == "decode") begin
            write_reg(12'h100, 32'hffffffff, 15, 0, 0, 0);
            read_reg(12'h100, 2, 2);
            write_reg(12'h002, 32'hffffffff, 15, 0, 0, 0);
            read_reg(12'hffc, 0, 0);
        end
        if (selected_case == "all" || selected_case == "protocol") begin
            write_reg(0, 32'h55, 15, 0, 0, 0);
            read_reg(0, 3, 3);
        end
        if (selected_case == "all" || selected_case == "demo") begin
            reset_dut();
            write_reg(4, 32'h00000103, 15, 3, 2, 3);
            write_reg(0, 32'h00000100, 15, -3, 3, 2);
            write_reg(8, 32'h00000003, 1, 0, 1, 2);
            write_reg(12, 32'h00000001, 1, 2, 0, 1);
            read_reg(0, 3, 4);
            require((gpio_data & gpio_dir) === 32'h00000102, "Application alarm/LED output mask preserves bit8");
            $display("DEMO_PASS outputs=%08h direction=%08h", gpio_data, gpio_dir);
        end
        if (selected_case == "all") begin
            for (integer iteration = 0; iteration < 64; iteration = iteration + 1) begin
                rng_state = rng_state ^ (rng_state << 13);
                rng_state = rng_state ^ (rng_state >> 17);
                rng_state = rng_state ^ (rng_state << 5);
                random_word = rng_state;
                random_addr = (random_word[4:2] % 5) * 4;
                random_mask = random_word[8:5];
                write_reg(random_addr, random_word, random_mask, integer'(random_word[10:9])-1, random_word[12:11], random_word[14:13]);
                read_reg(random_addr, random_word[16:15], random_word[18:17]);
            end
            @(negedge aclk);
            wait_cycles = 20;
            fork
                send_aw(0, 0);
                send_w(32'hffffffff, 15, 0);
            join
            wait(psel && penable);
            reset_dut();
            repeat (4) @(negedge aclk);
            require(!s_axi_bvalid && !s_axi_rvalid && !psel, "No stale response after aborted APB transfer");
            read_reg(0, 0, 0);
            write_reg(0, 32'ha5, 15, 0, 0, 0);
            read_reg(0, 0, 0);
            require(aw_first > 0 && w_first > 0 && waited > 0 && stalled_b > 0 && stalled_r > 0 && expected_slverr > 0, "Scenario counters exercised");
        end
        $display("PORTABLE_PASS case=%s seed=%0d checks=%0d writes=%0d reads=%0d apb=%0d expected_slverr=%0d aw_first=%0d w_first=%0d wait=%0d bstall=%0d rstall=%0d resets=%0d", selected_case, seed, checks, write_count, read_count, transfers, expected_slverr, aw_first, w_first, waited, stalled_b, stalled_r, reset_count);
        $finish;
    end
endmodule
