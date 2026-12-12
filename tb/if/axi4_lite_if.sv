`timescale 1ns/1ps

interface axi4_lite_if #(parameter int ADDR_WIDTH = 8, parameter int DATA_WIDTH = 32) (input logic aclk, input logic aresetn);
    logic [ADDR_WIDTH-1:0] awaddr;
    logic awvalid;
    logic awready;
    logic [DATA_WIDTH-1:0] wdata;
    logic [DATA_WIDTH/8-1:0] wstrb;
    logic wvalid;
    logic wready;
    logic [1:0] bresp;
    logic bvalid;
    logic bready;
    logic [ADDR_WIDTH-1:0] araddr;
    logic arvalid;
    logic arready;
    logic [DATA_WIDTH-1:0] rdata;
    logic [1:0] rresp;
    logic rvalid;
    logic rready;
    logic reset_request = 0;

`ifdef FORMAL_OR_SIM_ASSERT
    assert property (@(posedge aclk) disable iff (!aresetn)
        awvalid && !awready |=> awvalid && $stable(awaddr))
        else $fatal(1, "ASSERT_AW_STABILITY");
    assert property (@(posedge aclk) disable iff (!aresetn)
        wvalid && !wready |=> wvalid && $stable({wdata, wstrb}))
        else $fatal(1, "ASSERT_W_STABILITY");
    assert property (@(posedge aclk) disable iff (!aresetn)
        arvalid && !arready |=> arvalid && $stable(araddr))
        else $fatal(1, "ASSERT_AR_STABILITY");
    assert property (@(posedge aclk) disable iff (!aresetn)
        bvalid && !bready |=> bvalid && $stable(bresp))
        else $fatal(1, "ASSERT_B_STABILITY");
    assert property (@(posedge aclk) disable iff (!aresetn)
        rvalid && !rready |=> rvalid && $stable({rdata, rresp}))
        else $fatal(1, "ASSERT_R_STABILITY");
`endif
endinterface
