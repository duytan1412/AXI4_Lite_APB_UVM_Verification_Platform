`timescale 1ns/1ps

interface apb_if #(parameter int ADDR_WIDTH = 8, parameter int DATA_WIDTH = 32) (input logic pclk, input logic presetn);
    logic [ADDR_WIDTH-1:0] paddr;
    logic psel;
    logic penable;
    logic pwrite;
    logic [DATA_WIDTH-1:0] pwdata;
    logic [DATA_WIDTH/8-1:0] pstrb;
    logic [DATA_WIDTH-1:0] prdata;
    logic pready;
    logic pslverr;
    int unsigned commit_count;

`ifdef FORMAL_OR_SIM_ASSERT
    assert property (@(posedge pclk) disable iff (!presetn)
        psel && (!penable || !pready) |=>
        psel && penable && $stable({paddr, pwrite, pwdata, pstrb}))
        else $fatal(1, "ASSERT_APB_STABILITY");
    assert property (@(posedge pclk) disable iff (!presetn) penable |-> psel)
        else $fatal(1, "ASSERT_APB_PHASE");
`endif
endinterface
