`timescale 1ns/1ps

module apb_gpio #(
    parameter int ADDR_WIDTH = 8,
    parameter int DATA_WIDTH = 32
) (
    input  logic                  pclk,
    input  logic                  presetn,
    input  logic [ADDR_WIDTH-1:0] paddr,
    input  logic                  psel,
    input  logic                  penable,
    input  logic                  pwrite,
    input  logic [DATA_WIDTH-1:0] pwdata,
    input  logic [DATA_WIDTH/8-1:0] pstrb,
    output logic [DATA_WIDTH-1:0] prdata,
    output logic                  pready,
    output logic                  pslverr,
    output logic [DATA_WIDTH-1:0] gpio_data,
    output logic [DATA_WIDTH-1:0] gpio_dir
);

    localparam logic [ADDR_WIDTH-1:0] ADDR_DATA = 'h00;
    localparam logic [ADDR_WIDTH-1:0] ADDR_DIR  = 'h04;
    localparam logic [ADDR_WIDTH-1:0] ADDR_SET  = 'h08;
    localparam logic [ADDR_WIDTH-1:0] ADDR_CLR  = 'h0c;

    logic transfer;
`ifdef UVM_COMMIT_OBSERVATION
    int unsigned write_commit_count = 0;
`endif
    assign transfer = psel && penable;
    assign pready = 1'b1;

    always_comb begin
        prdata = '0;
        pslverr = 1'b0;
        unique case (paddr)
            ADDR_DATA: prdata = gpio_data;
            ADDR_DIR:  prdata = gpio_dir;
            ADDR_SET:  prdata = '0;
            ADDR_CLR:  prdata = '0;
            default: begin
                prdata = '0;
                pslverr = transfer;
            end
        endcase
    end

    always_ff @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            gpio_data <= '0;
            gpio_dir <= '0;
        end else if (transfer && pwrite && !pslverr) begin
`ifdef UVM_COMMIT_OBSERVATION
            if (paddr inside {ADDR_DATA, ADDR_DIR, ADDR_SET, ADDR_CLR})
                write_commit_count <= write_commit_count + 1;
`endif
            unique case (paddr)
                ADDR_DATA: gpio_data <= apply_wstrb(gpio_data, pwdata, pstrb);
                ADDR_DIR:  gpio_dir  <= apply_wstrb(gpio_dir, pwdata, pstrb);
                ADDR_SET:  gpio_data <= gpio_data | apply_wstrb('0, pwdata, pstrb);
                ADDR_CLR:  gpio_data <= gpio_data & ~apply_wstrb('0, pwdata, pstrb);
                default: begin end
            endcase
        end
    end

    function automatic logic [DATA_WIDTH-1:0] apply_wstrb(
        input logic [DATA_WIDTH-1:0] old_value,
        input logic [DATA_WIDTH-1:0] new_value,
        input logic [DATA_WIDTH/8-1:0] strobe
    );
        logic [DATA_WIDTH-1:0] merged;
        merged = old_value;
        for (int byte_idx = 0; byte_idx < DATA_WIDTH/8; byte_idx++) begin
            if (strobe[byte_idx]) begin
                merged[byte_idx*8 +: 8] = new_value[byte_idx*8 +: 8];
            end
        end
        apply_wstrb = merged;
    endfunction

endmodule
