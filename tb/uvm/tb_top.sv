`timescale 1ns/1ps

module tb_top;
    import uvm_pkg::*;
    import bridge_uvm_pkg::*;

    logic clk;
    logic resetn;
    logic initial_resetn;
    logic [7:0] raw_paddr;
    logic [1:0] raw_bresp;
    logic raw_bvalid, raw_rvalid;
    logic [31:0] raw_rdata;
    integer b_stall_count = 0, r_stall_count = 0;
    bit write_pending, read_pending, write_apb_done, read_apb_done;
    logic [31:0] gpio_data;
    logic [31:0] gpio_dir;
    logic [31:0] gpio_read_data;
    logic gpio_ready, gpio_error;
    integer wait_cycles = 0, wait_count = 0, fault_code = 0;
    string test_name, fault = "none";
    int run_seed = 1;

    axi4_lite_if axi_if(.aclk(clk), .aresetn(resetn));
    apb_if apb_bus(.pclk(clk), .presetn(resetn));
    assign resetn = initial_resetn && !axi_if.reset_request;
    assign apb_bus.paddr = raw_paddr ^ (fault_code == 3 && wait_count >= 1 ? 8'h2 : 8'h0);
    assign axi_if.bvalid = raw_bvalid || (fault_code == 6 && apb_bus.psel && apb_bus.penable && !apb_bus.pready && apb_bus.pwrite) ||
                          (fault_code == 7 && axi_if.reset_request);
    assign axi_if.bresp = raw_bresp ^ (fault_code == 4 && b_stall_count >= 1 && !axi_if.bready ? 2'h2 : 2'h0);
    assign axi_if.rvalid = raw_rvalid;
    assign axi_if.rdata = raw_rdata ^ (fault_code == 5 && r_stall_count >= 1 && !axi_if.rready ? 32'h1 : 32'h0);
`ifdef UVM_COMMIT_OBSERVATION
    assign apb_bus.commit_count = dut_gpio.write_commit_count;
`endif
    assign apb_bus.pready = gpio_ready && wait_count >= wait_cycles;
    assign apb_bus.prdata = gpio_read_data ^ (fault_code == 1 ? 32'h1 : 32'h0);
    assign apb_bus.pslverr = gpio_error ^ (fault_code == 2);
    always @(posedge clk) begin
        if (!resetn || !apb_bus.psel || !apb_bus.penable) wait_count <= 0;
        else if (!apb_bus.pready) wait_count <= wait_count + 1;
        if (!resetn || !raw_bvalid || axi_if.bready) b_stall_count <= 0;
        else b_stall_count <= b_stall_count + 1;
        if (!resetn || !raw_rvalid || axi_if.rready) r_stall_count <= 0;
        else r_stall_count <= r_stall_count + 1;
        if (!resetn) begin
            write_pending <= 0; read_pending <= 0;
            write_apb_done <= 0; read_apb_done <= 0;
        end else begin
            if (axi_if.awvalid && axi_if.awready && axi_if.wvalid && axi_if.wready) write_pending <= 1;
            if (axi_if.arvalid && axi_if.arready) read_pending <= 1;
            if (apb_bus.psel && apb_bus.penable && apb_bus.pready) begin
                if (apb_bus.pwrite) write_apb_done <= 1;
                else read_apb_done <= 1;
            end
            if (axi_if.bvalid && axi_if.bready) begin write_pending <= 0; write_apb_done <= 0; end
            if (axi_if.rvalid && axi_if.rready) begin read_pending <= 0; read_apb_done <= 0; end
        end
    end

`ifdef FORMAL_OR_SIM_ASSERT
    initial $display("UVM_ASSERTIONS_INCLUDED version=1");
    assert property (@(posedge clk) !resetn |->
        !apb_bus.psel && !apb_bus.penable && !axi_if.bvalid && !axi_if.rvalid && gpio_data == 0 && gpio_dir == 0)
        else $fatal(1, "ASSERT_RESET_CONTROLS");
    assert property (@(posedge clk) disable iff (!resetn)
        (axi_if.bvalid |-> write_pending && write_apb_done))
        else $fatal(1, "ASSERT_RESPONSE_CORRELATION");
    assert property (@(posedge clk) disable iff (!resetn)
        (axi_if.rvalid |-> read_pending && read_apb_done))
        else $fatal(1, "ASSERT_RESPONSE_CORRELATION");
`endif

    axi_lite_to_apb_bridge dut_bridge (
        .aclk(clk),
        .aresetn(resetn),
        .s_axi_awaddr(axi_if.awaddr),
        .s_axi_awvalid(axi_if.awvalid),
        .s_axi_awready(axi_if.awready),
        .s_axi_wdata(axi_if.wdata),
        .s_axi_wstrb(axi_if.wstrb),
        .s_axi_wvalid(axi_if.wvalid),
        .s_axi_wready(axi_if.wready),
        .s_axi_bresp(raw_bresp),
        .s_axi_bvalid(raw_bvalid),
        .s_axi_bready(axi_if.bready),
        .s_axi_araddr(axi_if.araddr),
        .s_axi_arvalid(axi_if.arvalid),
        .s_axi_arready(axi_if.arready),
        .s_axi_rdata(raw_rdata),
        .s_axi_rresp(axi_if.rresp),
        .s_axi_rvalid(raw_rvalid),
        .s_axi_rready(axi_if.rready),
        .paddr(raw_paddr),
        .psel(apb_bus.psel),
        .penable(apb_bus.penable),
        .pwrite(apb_bus.pwrite),
        .pwdata(apb_bus.pwdata),
        .pstrb(apb_bus.pstrb),
        .prdata(apb_bus.prdata),
        .pready(apb_bus.pready),
        .pslverr(apb_bus.pslverr)
    );

    apb_gpio dut_gpio (
        .pclk(clk),
        .presetn(resetn),
        .paddr(apb_bus.paddr),
        .psel(apb_bus.psel || (fault_code == 9 && raw_bvalid)),
        .penable((apb_bus.penable && (apb_bus.pready || fault_code == 8)) || (fault_code == 9 && raw_bvalid)),
        .pwrite(apb_bus.pwrite || (fault_code == 9 && raw_bvalid)),
        .pwdata(apb_bus.pwdata),
        .pstrb(apb_bus.pstrb),
        .prdata(gpio_read_data),
        .pready(gpio_ready),
        .pslverr(gpio_error),
        .gpio_data(gpio_data),
        .gpio_dir(gpio_dir)
    );

    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    initial begin
        initial_resetn = 1'b0;
        repeat (5) @(negedge clk);
        initial_resetn = 1'b1;
    end

    initial begin
        if ($value$plusargs("UVM_TESTNAME=%s", test_name)) begin end
        if (test_name == "bridge_wait_state_test" || test_name == "bridge_reset_test") wait_cycles = 3;
        if ($value$plusargs("FAULT=%s", fault)) begin end
        if (fault == "read-data") fault_code = 1;
        else if (fault == "response") fault_code = 2;
        else if (fault == "apb-stability") fault_code = 3;
        else if (fault == "b-stability") fault_code = 4;
        else if (fault == "r-stability") fault_code = 5;
        else if (fault == "early-response") fault_code = 6;
        else if (fault == "reset-control") fault_code = 7;
        else if (fault == "early-commit") fault_code = 8;
        else if (fault == "duplicate-commit") fault_code = 9;
        else if (fault != "none") $fatal(1, "Unknown FAULT control");
        if (fault_code == 6) wait_cycles = 3;
        if ($value$plusargs("SEED=%d", run_seed)) begin end
        if (run_seed <= 0) $fatal(1, "SEED must be positive");
        $display("UVM_RUN_CONTEXT test=%s seed=%0d fault=%s", test_name, run_seed, fault);
        uvm_config_db#(int)::set(null, "uvm_test_top", "seed", run_seed);
        uvm_config_db#(string)::set(null, "uvm_test_top", "fault", fault);
        uvm_config_db#(virtual axi4_lite_if)::set(null, "uvm_test_top.env.*", "axi_vif", axi_if);
        uvm_config_db#(virtual apb_if)::set(null, "uvm_test_top.env.*", "apb_vif", apb_bus);
        run_test();
    end
    initial begin
        #1000000;
        $fatal(1, "UVM_TIMEOUT missing handshake or response");
    end
endmodule
