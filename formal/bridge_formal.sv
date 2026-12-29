// Formal properties of the AXI4-Lite to APB bridge.
// Inputs are free except for the assumptions below, so the proof covers every
// address, data word, strobe, wait pattern and reset time.
module bridge_formal #(
    parameter int ADDR_WIDTH = 12,
    parameter int DATA_WIDTH = 32,
    parameter int MAX_WAIT   = 7
) (
    input logic aclk, aresetn,
    input logic [ADDR_WIDTH-1:0] s_axi_awaddr, s_axi_araddr,
    input logic [DATA_WIDTH-1:0] s_axi_wdata, prdata,
    input logic [DATA_WIDTH/8-1:0] s_axi_wstrb,
    input logic s_axi_awvalid, s_axi_wvalid, s_axi_bready, s_axi_arvalid, s_axi_rready,
    input logic pready, pslverr
);
    logic s_axi_awready, s_axi_wready, s_axi_bvalid, s_axi_arready, s_axi_rvalid;
    logic [1:0] s_axi_bresp, s_axi_rresp;
    logic [DATA_WIDTH-1:0] s_axi_rdata, pwdata;
    logic [ADDR_WIDTH-1:0] paddr;
    logic [DATA_WIDTH/8-1:0] pstrb;
    logic psel, penable, pwrite;

    axi_lite_to_apb_bridge #(.ADDR_WIDTH(ADDR_WIDTH), .DATA_WIDTH(DATA_WIDTH)) dut (.*);

    logic past_valid = 1'b0;
    always_ff @(posedge aclk) past_valid <= 1'b1;
    always_comb if (!past_valid) assume (!aresetn);

    // One clock after the reset is released, $past() refers to a running cycle.
    logic running;
    always_ff @(posedge aclk) running <= aresetn;
    wire check = past_valid && running && aresetn;

    // ---- Assumptions: what AXI and APB promise to the bridge ----
    logic [3:0] waits;
    always_ff @(posedge aclk)
        if (!aresetn || !(psel && penable) || pready) waits <= '0;
        else waits <= waits + 1'b1;

    always_ff @(posedge aclk) if (check) begin
        if ($past(s_axi_awvalid && !s_axi_awready))
            assume (s_axi_awvalid && $stable(s_axi_awaddr));
        if ($past(s_axi_wvalid && !s_axi_wready))
            assume (s_axi_wvalid && $stable(s_axi_wdata) && $stable(s_axi_wstrb));
        if ($past(s_axi_arvalid && !s_axi_arready))
            assume (s_axi_arvalid && $stable(s_axi_araddr));
    end
    always_comb if (waits == MAX_WAIT) assume (pready);

    // ---- Ledger: the one transaction that may be open ----
    wire aw_accept = s_axi_awvalid && s_axi_awready;
    wire w_accept  = s_axi_wvalid && s_axi_wready;
    wire ar_accept = s_axi_arvalid && s_axi_arready;
    wire b_done    = s_axi_bvalid && s_axi_bready;
    wire r_done    = s_axi_rvalid && s_axi_rready;
    wire apb_done  = psel && penable && pready;

    logic open_w, open_r, served, err;
    logic [ADDR_WIDTH-1:0] addr;
    logic [DATA_WIDTH-1:0] data;
    logic [DATA_WIDTH/8-1:0] strb;
    always_ff @(posedge aclk)
        if (!aresetn) {open_w, open_r, served} <= '0;
        else begin
            if (aw_accept) begin
                open_w <= 1'b1; addr <= s_axi_awaddr; data <= s_axi_wdata; strb <= s_axi_wstrb;
            end
            if (ar_accept) begin
                open_r <= 1'b1; addr <= s_axi_araddr;
            end
            if (apb_done) begin
                served <= 1'b1; err <= pslverr;
                if (!pwrite) data <= prdata;
            end
            if (b_done) {open_w, served} <= '0;
            if (r_done) {open_r, served} <= '0;
        end

    // ---- Progress counters ----
    logic [4:0] write_wait, read_wait, serve_wait;
    always_ff @(posedge aclk)
        if (!aresetn) {write_wait, read_wait, serve_wait} <= '0;
        else begin
            write_wait <= (s_axi_awvalid && s_axi_wvalid && !s_axi_awready && !open_w && !open_r)
                          ? write_wait + 1'b1 : '0;
            read_wait  <= (s_axi_arvalid && !s_axi_arready && !open_w && !open_r
                           && !(s_axi_awvalid && s_axi_wvalid)) ? read_wait + 1'b1 : '0;
            serve_wait <= ((open_w || open_r) && !served) ? serve_wait + 1'b1 : '0;
        end

    // ---- Assertions ----
    always_ff @(posedge aclk) if (past_valid && aresetn) begin
        // Handshakes and ordering
        AW_W_TOGETHER:    assert (aw_accept == w_accept);
        ONE_AT_A_TIME:    assert (!((aw_accept || ar_accept) && (open_w || open_r)));
        NOT_BOTH:         assert (!(aw_accept && ar_accept));
        B_AFTER_APB:      assert (!s_axi_bvalid || (open_w && served));
        R_AFTER_APB:      assert (!s_axi_rvalid || (open_r && served));
        ONE_APB_TRANSFER: assert (!apb_done || ((open_w || open_r) && !served));

        // Payload carried across the bridge
        APB_DIRECTION: assert (!apb_done || pwrite == open_w);
        APB_ADDRESS:   assert (!apb_done || paddr == addr);
        APB_WRITE:     assert (!(apb_done && pwrite) || (pwdata == data && pstrb == strb));
        READ_DATA:     assert (!s_axi_rvalid || s_axi_rdata == data);
        B_RESPONSE:    assert (!s_axi_bvalid || s_axi_bresp == {err, 1'b0});
        R_RESPONSE:    assert (!s_axi_rvalid || s_axi_rresp == {err, 1'b0});

        // APB protocol
        ENABLE_NEEDS_SELECT: assert (!penable || psel);
        READ_STROBE_ZERO:    assert (!psel || pwrite || pstrb == '0);

        // Progress
        WRITE_ACCEPTED: assert (write_wait <= 1);
        READ_ACCEPTED:  assert (read_wait <= 1);
        APB_FINISHES:   assert (serve_wait <= MAX_WAIT + 1);
    end

    always_ff @(posedge aclk) if (check) begin
        SETUP_FIRST:  assert (!$rose(psel) || !penable);
        SETUP_ONCE:   assert (!$past(psel && !penable) || (psel && penable));
        ACCESS_HOLDS: assert (!$past(psel && penable && !pready) || (psel && penable));
        ACCESS_ENDS:  assert (!$past(apb_done) || !penable);
        APB_STABLE:   assert (!$past(psel && !apb_done) ||
                              ($stable(paddr) && $stable(pwrite) && $stable(pwdata) && $stable(pstrb)));
        B_HOLDS: assert (!$past(s_axi_bvalid && !s_axi_bready) || (s_axi_bvalid && $stable(s_axi_bresp)));
        R_HOLDS: assert (!$past(s_axi_rvalid && !s_axi_rready) ||
                         (s_axi_rvalid && $stable(s_axi_rdata) && $stable(s_axi_rresp)));
        // Every answer comes the clock after the APB transfer ends
        RESPONSE_FOLLOWS: assert (!$past(apb_done) || (s_axi_bvalid || s_axi_rvalid));
    end

    always_ff @(posedge aclk) if (past_valid && !$past(aresetn))
        RESET_IDLE: assert (!s_axi_awready && !s_axi_wready && !s_axi_arready &&
                            !s_axi_bvalid && !s_axi_rvalid && !psel && !penable);

    // ---- Reachability: the assumptions must not rule out real traffic ----
    logic seen_werr, seen_read;
    always_ff @(posedge aclk)
        if (!aresetn) {seen_werr, seen_read} <= '0;
        else begin
            if (b_done && s_axi_bresp == 2'b10) seen_werr <= 1'b1;
            if (r_done && s_axi_rresp == 2'b00) seen_read <= 1'b1;
        end
    always_ff @(posedge aclk) if (aresetn) begin
        WRITE_ERROR_THEN_READ: cover (seen_werr && seen_read);
        LONGEST_WAIT:          cover (apb_done && waits == MAX_WAIT);
        WRITE_BEATS_READ:      cover (aw_accept && s_axi_arvalid);
    end
endmodule
