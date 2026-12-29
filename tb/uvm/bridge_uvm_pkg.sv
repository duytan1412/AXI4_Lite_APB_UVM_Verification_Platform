`timescale 1ns/1ps

package bridge_uvm_pkg;
    import uvm_pkg::*;
    import gpio_model_pkg::*;
    `include "uvm_macros.svh"

    typedef enum {AXI_READ, AXI_WRITE} axi_dir_e;
    typedef enum {EV_COMPLETE, EV_ACCEPT, EV_APB, EV_RESET} bridge_event_e;

    class bridge_txn extends uvm_sequence_item;
        rand axi_dir_e dir;
        rand bit [7:0] addr;
        rand bit [31:0] data;
        rand bit [3:0] strb;
        logic [31:0] observed_data;
        logic [1:0] observed_resp;
        logic [31:0] apb_data;
        logic apb_error;
        bit apb_seen;
        bit is_reset;
        int unsigned wait_cycles;
        int unsigned stall_cycles, reset_phase, reset_outcome;
        bridge_event_e event_kind = EV_COMPLETE;

        constraint aligned_c { addr[1:0] == 2'b00; }

        `uvm_object_utils_begin(bridge_txn)
            `uvm_field_enum(axi_dir_e, dir, UVM_ALL_ON)
            `uvm_field_int(addr, UVM_ALL_ON)
            `uvm_field_int(data, UVM_ALL_ON)
            `uvm_field_int(strb, UVM_ALL_ON)
            `uvm_field_int(observed_data, UVM_ALL_ON)
            `uvm_field_int(observed_resp, UVM_ALL_ON)
        `uvm_object_utils_end

        function new(string name = "bridge_txn");
            super.new(name);
        endfunction
    endclass

    class bridge_sequencer extends uvm_sequencer #(bridge_txn);
        `uvm_component_utils(bridge_sequencer)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
    endclass

    class bridge_smoke_seq extends uvm_sequence #(bridge_txn);
        `uvm_object_utils(bridge_smoke_seq)
        function new(string name = "bridge_smoke_seq");
            super.new(name);
        endfunction

        task body();
            bridge_txn tx;
            tx = bridge_txn::type_id::create("write_data");
            start_item(tx);
            tx.dir = AXI_WRITE;
            tx.addr = 8'h00;
            tx.data = 32'h0000_00a5;
            tx.strb = 4'hf;
            finish_item(tx);

            tx = bridge_txn::type_id::create("read_data");
            start_item(tx);
            tx.dir = AXI_READ;
            tx.addr = 8'h00;
            tx.data = '0;
            tx.strb = 4'hf;
            finish_item(tx);
        endtask
    endclass

    class bridge_random_seq extends uvm_sequence #(bridge_txn);
        `uvm_object_utils(bridge_random_seq)
        function new(string name = "bridge_random_seq");
            super.new(name);
        endfunction

        task body();
            bridge_txn tx;
            repeat (32) begin
                tx = bridge_txn::type_id::create("random_access");
                start_item(tx);
                if (!tx.randomize() with { addr inside {8'h00, 8'h04, 8'h08, 8'h0c}; })
                    `uvm_fatal("RANDOMIZE", "Failed to create register stimulus")
                finish_item(tx);
            end
        endtask
    endclass

    class bridge_error_seq extends uvm_sequence #(bridge_txn);
        `uvm_object_utils(bridge_error_seq)
        function new(string name = "bridge_error_seq");
            super.new(name);
        endfunction
        task body();
            bridge_txn tx;
            for (int initial_write = 0; initial_write < 2; initial_write++) begin
                tx = bridge_txn::type_id::create("initial_state");
                start_item(tx);
                tx.dir = AXI_WRITE;
                tx.addr = initial_write == 0 ? 8'h00 : 8'h04;
                tx.data = initial_write == 0 ? 32'h000000a5 : 32'h0000005a;
                tx.strb = 4'hf;
                finish_item(tx);
            end
            for (int operation = 0; operation < 6; operation++) begin
                tx = bridge_txn::type_id::create("error_access");
                start_item(tx);
                tx.dir = operation[0] ? AXI_READ : AXI_WRITE;
                case (operation / 2)
                    0: tx.addr = 8'h10;
                    1: tx.addr = 8'h02;
                    2: tx.addr = 8'hfc;
                endcase
                tx.data = 32'h12345678;
                tx.strb = 4'hf;
                finish_item(tx);
                if (operation[0]) begin
                    for (int readback = 0; readback < 2; readback++) begin
                        tx = bridge_txn::type_id::create("invalid_no_side_effect");
                        start_item(tx);
                        tx.dir = AXI_READ;
                        tx.addr = readback == 0 ? 8'h00 : 8'h04;
                        tx.strb = 0;
                        finish_item(tx);
                    end
                end
            end
        endtask
    endclass

    class bridge_driver extends uvm_driver #(bridge_txn);
        `uvm_component_utils(bridge_driver)
        virtual axi4_lite_if vif;
        virtual apb_if apb_vif;
        int unsigned sent_count;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual axi4_lite_if)::get(this, "", "axi_vif", vif))
                `uvm_fatal("NOVIF", "axi_vif not configured")
            if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", apb_vif))
                `uvm_fatal("NOVIF", "apb_vif not configured")
        endfunction

        task drive_idle();
            vif.awvalid <= 0;
            vif.wvalid <= 0;
            vif.arvalid <= 0;
            vif.bready <= 1;
            vif.rready <= 1;
        endtask

        task pulse_reset();
            @(negedge vif.aclk);
            vif.reset_request <= 1;
            drive_idle();
            repeat (3) @(negedge vif.aclk);
            vif.reset_request <= 0;
            wait (vif.aresetn);
            @(negedge vif.aclk);
        endtask

        task run_phase(uvm_phase phase);
            bridge_txn tx;
            drive_idle();
            wait (vif.aresetn);
            forever begin
                seq_item_port.get_next_item(tx);
                if (tx.reset_phase inside {1, 2, 3}) begin
                    @(negedge vif.aclk);
                    vif.awaddr <= tx.addr;
                    vif.wdata <= tx.data;
                    vif.wstrb <= tx.strb;
                    vif.awvalid <= tx.reset_phase == 2;
                    vif.wvalid <= tx.reset_phase == 3;
                    repeat (2) @(posedge vif.aclk);
                    pulse_reset();
                end else if (tx.dir == AXI_WRITE) drive_write(tx);
                else drive_read(tx);
                sent_count++;
                seq_item_port.item_done();
            end
        endtask

        task drive_write(bridge_txn tx);
            @(negedge vif.aclk);
            vif.awaddr <= tx.addr;
            vif.wdata <= tx.data;
            vif.wstrb <= tx.strb;
            vif.awvalid <= 1;
            vif.wvalid <= 1;
            vif.bready <= tx.stall_cycles == 0 && tx.reset_phase == 0;
            do @(posedge vif.aclk); while (vif.aresetn && !(vif.awready && vif.wready));
            if (!vif.aresetn) begin drive_idle(); return; end
            // The AXI handshake and the APB SETUP phase share this clock.
            if (tx.reset_phase == 4) begin pulse_reset(); return; end
            @(negedge vif.aclk);
            vif.awvalid <= 0;
            vif.wvalid <= 0;
            if (tx.reset_phase == 5) begin
                do @(posedge vif.aclk); while (!(apb_vif.psel && apb_vif.penable && !apb_vif.pready));
                pulse_reset();
                return;
            end
            do @(posedge vif.aclk); while (vif.aresetn && !vif.bvalid);
            if (!vif.aresetn) begin drive_idle(); return; end
            if (tx.reset_phase == 6) begin pulse_reset(); return; end
            if (tx.stall_cycles > 0) begin
                repeat (tx.stall_cycles - 1) @(posedge vif.aclk);
                @(negedge vif.aclk); vif.bready <= 1;
                do @(posedge vif.aclk); while (vif.aresetn && !(vif.bvalid && vif.bready));
            end
            tx.observed_resp = vif.bresp;
            @(negedge vif.aclk);
        endtask

        task drive_read(bridge_txn tx);
            @(negedge vif.aclk);
            vif.araddr <= tx.addr;
            vif.arvalid <= 1;
            vif.rready <= tx.stall_cycles == 0 && tx.reset_phase == 0;
            do @(posedge vif.aclk); while (vif.aresetn && !vif.arready);
            if (!vif.aresetn) begin drive_idle(); return; end
            if (tx.reset_phase == 7) begin pulse_reset(); return; end
            @(negedge vif.aclk); vif.arvalid <= 0;
            if (tx.reset_phase == 8) begin
                do @(posedge vif.aclk); while (!(apb_vif.psel && apb_vif.penable && !apb_vif.pready));
                pulse_reset();
                return;
            end
            do @(posedge vif.aclk); while (vif.aresetn && !vif.rvalid);
            if (!vif.aresetn) begin drive_idle(); return; end
            if (tx.reset_phase == 9) begin pulse_reset(); return; end
            if (tx.stall_cycles > 0) begin
                repeat (tx.stall_cycles - 1) @(posedge vif.aclk);
                @(negedge vif.aclk); vif.rready <= 1;
                do @(posedge vif.aclk); while (vif.aresetn && !(vif.rvalid && vif.rready));
            end
            tx.observed_data = vif.rdata;
            tx.observed_resp = vif.rresp;
            @(negedge vif.aclk);
        endtask
    endclass

    class bridge_monitor extends uvm_component;
        `uvm_component_utils(bridge_monitor)
        virtual axi4_lite_if vif;
        virtual apb_if apb_vif;
        uvm_analysis_port #(bridge_txn) ap;
        bridge_txn pending_write, pending_read;
        bit have_aw, have_w, setup_seen, previous_reset = 1;
        int unsigned access_waits, apb_count, accepted_count, completed_count;
        int unsigned aborted_count, pre_abort, post_abort, reset_count, expected_commits;
        int unsigned setup_checks, wait_checks, b_stall_checks, r_stall_checks;
        int unsigned last_phase = 1;
        logic [7:0] setup_addr;
        logic [31:0] setup_data;
        logic [3:0] setup_strb;
        logic setup_write;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            ap = new("ap", this);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            if (!uvm_config_db#(virtual apb_if)::get(this, "", "apb_vif", apb_vif))
                `uvm_fatal("NOVIF", "apb_vif not configured")
            if (!uvm_config_db#(virtual axi4_lite_if)::get(this, "", "axi_vif", vif))
                `uvm_fatal("NOVIF", "axi_vif not configured")
        endfunction

        function int outstanding();
            return int'(pending_write != null) + int'(pending_read != null);
        endfunction

        function void ledger_check();
            if (accepted_count != completed_count + aborted_count + outstanding())
                `uvm_error("LEDGER", "accepted != completed + aborted + outstanding")
        endfunction

        task run_phase(uvm_phase phase);
            bridge_txn tx;
            forever begin
                @(posedge vif.aclk);
`ifdef UVM_COMMIT_OBSERVATION
                if (apb_vif.commit_count != expected_commits)
                    `uvm_error("COMMIT", $sformatf("store-site count=%0d expected=%0d", apb_vif.commit_count, expected_commits))
`endif
                if (!vif.aresetn) begin
                    if (!previous_reset) begin
                        tx = bridge_txn::type_id::create("reset_event");
                        tx.is_reset = 1;
                        tx.event_kind = EV_RESET;
                        tx.reset_phase = last_phase;
                        if (outstanding() != 0) begin
                            tx.reset_outcome = (pending_write != null ? pending_write.apb_seen : pending_read.apb_seen) ? 2 : 1;
                            aborted_count++;
                            if (tx.reset_outcome == 2) post_abort++;
                            else pre_abort++;
                        end
                        reset_count++;
                        $display("UVM_RESET phase=%0d outcome=%0d accepted=%0d apb=%0d completed=%0d aborted=%0d commits=%0d",
                                 last_phase, tx.reset_outcome, accepted_count, apb_count, completed_count, aborted_count, expected_commits);
                        ap.write(tx);
                    end
                    previous_reset = 1;
                    pending_write = null;
                    pending_read = null;
                    have_aw = 0;
                    have_w = 0;
                    access_waits = 0;
                    setup_seen = 0;
                    ledger_check();
                    continue;
                end
                previous_reset = 0;
                last_phase = 1;
                if (vif.awvalid && !vif.wvalid) last_phase = 2;
                if (vif.wvalid && !vif.awvalid) last_phase = 3;
                if (apb_vif.psel && !apb_vif.penable) last_phase = apb_vif.pwrite ? 4 : 7;
                if (apb_vif.psel && apb_vif.penable && !apb_vif.pready) last_phase = apb_vif.pwrite ? 5 : 8;
                if (vif.bvalid && !vif.bready) begin last_phase = 6; b_stall_checks++; end
                if (vif.rvalid && !vif.rready) begin last_phase = 9; r_stall_checks++; end
                if (vif.awvalid && vif.awready) begin
                    if (pending_write != null) `uvm_fatal("CORRELATION", "Multiple AW requests")
                    pending_write = bridge_txn::type_id::create("write");
                    pending_write.dir = AXI_WRITE;
                    pending_write.addr = vif.awaddr;
                    have_aw = 1;
                end
                if (vif.wvalid && vif.wready) begin
                    if (pending_write == null || !have_aw || have_w)
                        `uvm_fatal("CORRELATION", "Expected simultaneous AW/W acceptance")
                    pending_write.data = vif.wdata;
                    pending_write.strb = vif.wstrb;
                    have_w = 1;
                    accepted_count++;
                    pending_write.event_kind = EV_ACCEPT;
                    ap.write(pending_write);
                    $display("UVM_ACCEPT dir=1 addr=%02h data=%08h strb=%01h", vif.awaddr, vif.wdata, vif.wstrb);
                end
                if (vif.arvalid && vif.arready) begin
                    if (pending_read != null) `uvm_fatal("CORRELATION", "Multiple AR requests")
                    pending_read = bridge_txn::type_id::create("read");
                    pending_read.dir = AXI_READ;
                    pending_read.addr = vif.araddr;
                    accepted_count++;
                    pending_read.event_kind = EV_ACCEPT;
                    ap.write(pending_read);
                    $display("UVM_ACCEPT dir=0 addr=%02h", vif.araddr);
                end
                if (apb_vif.psel && !apb_vif.penable) begin
                    setup_seen = 1;
                    setup_checks++;
                    setup_addr = apb_vif.paddr;
                    setup_data = apb_vif.pwdata;
                    setup_strb = apb_vif.pstrb;
                    setup_write = apb_vif.pwrite;
                end
                if (apb_vif.psel && apb_vif.penable) begin
                    if (!setup_seen) `uvm_error("CORRELATION", "ACCESS without SETUP")
`ifndef FORMAL_OR_SIM_ASSERT
                    if (apb_vif.paddr !== setup_addr || apb_vif.pwdata !== setup_data ||
                        apb_vif.pstrb !== setup_strb || apb_vif.pwrite !== setup_write)
                        `uvm_error("STABILITY", "APB payload changed after SETUP")
`endif
                    if (!apb_vif.pready) begin access_waits++; wait_checks++; end
                end
                if (apb_vif.psel && apb_vif.penable && apb_vif.pready) begin
                    tx = apb_vif.pwrite ? pending_write : pending_read;
                    if (tx == null) `uvm_fatal("CORRELATION", "APB without request")
                    if (tx.apb_seen) `uvm_fatal("CORRELATION", "Duplicate APB completion")
                    if (apb_vif.paddr !== tx.addr) `uvm_error("CORRELATION", "AXI/APB address mismatch")
                    if (apb_vif.pwrite && (!have_aw || !have_w || apb_vif.pwdata !== tx.data || apb_vif.pstrb !== tx.strb))
                        `uvm_error("CORRELATION", "AXI/APB write mismatch")
                    if (!apb_vif.pwrite && apb_vif.pstrb !== 0) `uvm_error("CORRELATION", "Read PSTRB nonzero")
                    tx.apb_data = apb_vif.prdata;
                    tx.apb_error = apb_vif.pslverr;
                    tx.apb_seen = 1;
                    tx.wait_cycles = access_waits;
                    tx.event_kind = EV_APB;
                    apb_count++;
                    if (tx.dir == AXI_WRITE && gpio_valid(tx.addr)) expected_commits++;
                    access_waits = 0;
                    setup_seen = 0;
                    ap.write(tx);
                end
                if (vif.bvalid && !vif.bready && pending_write != null) pending_write.stall_cycles++;
                if (vif.rvalid && !vif.rready && pending_read != null) pending_read.stall_cycles++;
                if (vif.bvalid && vif.bready) begin
                    if (pending_write == null || !have_aw || !have_w) `uvm_fatal("CORRELATION", "Unsolicited B")
                    pending_write.observed_resp = vif.bresp;
                    pending_write.event_kind = EV_COMPLETE;
                    ap.write(pending_write);
                    completed_count++;
                    pending_write = null;
                    have_aw = 0;
                    have_w = 0;
                end
                if (vif.rvalid && vif.rready) begin
                    if (pending_read == null) `uvm_fatal("CORRELATION", "Unsolicited R")
                    pending_read.observed_data = vif.rdata;
                    pending_read.observed_resp = vif.rresp;
                    pending_read.event_kind = EV_COMPLETE;
                    ap.write(pending_read);
                    completed_count++;
                    pending_read = null;
                end
                ledger_check();
            end
        endtask

        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            ledger_check();
            if (outstanding() != 0 || have_aw || have_w) `uvm_error("CORRELATION", "Unanswered requests")
            $display("UVM_ASSERTIONS_EXERCISED setup=%0d wait=%0d b_stall=%0d r_stall=%0d reset_events=%0d correlated=%0d commits=%0d",
                     setup_checks, wait_checks, b_stall_checks, r_stall_checks, reset_count, completed_count, expected_commits);
        endfunction
    endclass

    class bridge_scoreboard extends uvm_component;
        `uvm_component_utils(bridge_scoreboard)
        uvm_analysis_imp #(bridge_txn, bridge_scoreboard) analysis_export;
        int unsigned observed_count;
        int unsigned expected_slverr, waited_transfers;
        int unsigned read_count, total_wait_cycles;
        logic [31:0] model_data = 0, model_dir = 0;

        function new(string name, uvm_component parent);
            super.new(name, parent);
            analysis_export = new("analysis_export", this);
        endfunction

        function void write(bridge_txn tx);
            logic [1:0] expected_resp;
            logic [31:0] expected_data;
            if (tx.is_reset) begin
                model_data = 0;
                model_dir = 0;
                return;
            end
            if (tx.event_kind == EV_ACCEPT) return;
            if (tx.event_kind == EV_APB) begin
                if (tx.dir == AXI_WRITE) begin
                    if (tx.addr == 4) model_dir = gpio_next(tx.addr, model_dir, tx.data, tx.strb);
                    else model_data = gpio_next(tx.addr, model_data, tx.data, tx.strb);
                end
                return;
            end
            observed_count++;
            expected_resp = gpio_valid(tx.addr) ? 2'b00 : 2'b10;
            if (!tx.apb_seen) `uvm_error("CORRELATION", "AXI response before APB completion")
            if (tx.observed_resp !== expected_resp || tx.apb_error !== expected_resp[1])
                `uvm_error("RESPONSE", $sformatf("addr=%02h expected=%02b actual=%02b APBerr=%b", tx.addr, expected_resp, tx.observed_resp, tx.apb_error))
            if (expected_resp == 2'b10) expected_slverr++;
            if (tx.wait_cycles > 0) waited_transfers++;
            total_wait_cycles += tx.wait_cycles;
            $display("UVM_OBS txn=%0d dir=%0d addr=%02h strb=%01h data=%08h resp=%02b waits=%0d",
                     observed_count, tx.dir, tx.addr, tx.strb,
                     tx.dir == AXI_WRITE ? tx.data : tx.observed_data, tx.observed_resp, tx.wait_cycles);
            if (tx.dir == AXI_READ) begin
                read_count++;
                expected_data = gpio_read(tx.addr, model_data, model_dir);
                if (tx.observed_data !== expected_data || tx.apb_data !== expected_data)
                    `uvm_error("DATA", $sformatf("addr=%02h expected=%08h AXI=%08h APB=%08h", tx.addr, expected_data, tx.observed_data, tx.apb_data))
            end
        endfunction

        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (observed_count == 0) `uvm_error("EMPTY", "No completed transactions checked")
        endfunction
    endclass

    class bridge_coverage extends uvm_subscriber #(bridge_txn);
        `uvm_component_utils(bridge_coverage)
        bit completed, valid_write, valid_address, reset_event;
        int register_direction, mask_class, response, waits, stall_direction, reset_phase, reset_outcome;

        covergroup bridge_cg;
            option.per_instance = 1;
            register_cp: coverpoint register_direction iff (completed && valid_address) {
                bins data_read = {0}; bins dir_read = {1}; bins set_read = {2}; bins clr_read = {3};
                bins data_write = {4}; bins dir_write = {5}; bins set_write = {6}; bins clr_write = {7};
            }
            mask_cp: coverpoint mask_class iff (completed && valid_write) {
                bins zero = {0}; bins single = {1}; bins partial = {2}; bins full = {3};
            }
            response_cp: coverpoint response iff (completed) {
                bins okay = {0}; bins slverr = {2};
            }
            wait_cp: coverpoint waits iff (completed) {
                bins zero = {0}; bins three = {3};
            }
            stall_cp: coverpoint stall_direction iff (completed) {
                bins read_zero = {0}; bins read_one = {1}; bins read_three = {3};
                bins write_zero = {4}; bins write_one = {5}; bins write_three = {7};
            }
            reset_phase_cp: coverpoint reset_phase iff (reset_event) {
                bins idle = {1}; bins aw_offer = {2}; bins w_offer = {3};
                bins write_setup = {4}; bins write_wait = {5}; bins b_stall = {6};
                bins read_setup = {7}; bins read_wait = {8}; bins r_stall = {9};
            }
            reset_outcome_cp: coverpoint reset_outcome iff (reset_event) {
                bins unaccepted = {0}; bins pre_apb = {1}; bins post_apb = {2};
            }
        endgroup

        function new(string name, uvm_component parent);
            super.new(name, parent);
            bridge_cg = new();
        endfunction

        function void write(bridge_txn tx);
            if (!(tx.event_kind inside {EV_COMPLETE, EV_RESET})) return;
            completed = tx.event_kind == EV_COMPLETE;
            valid_address = gpio_valid(tx.addr);
            valid_write = valid_address && tx.dir == AXI_WRITE;
            register_direction = int'(tx.dir) * 4 + int'(tx.addr) / 4;
            case ($countones(tx.strb))
                0: mask_class = 0;
                1: mask_class = 1;
                4: mask_class = 3;
                default: mask_class = 2;
            endcase
            response = int'(tx.observed_resp);
            waits = tx.wait_cycles;
            stall_direction = int'(tx.dir) * 4 + tx.stall_cycles;
            reset_event = tx.is_reset && tx.reset_phase != 0;
            reset_phase = tx.reset_phase;
            reset_outcome = tx.reset_outcome;
            bridge_cg.sample();
        endfunction
    endclass

    class bridge_env extends uvm_env;
        `uvm_component_utils(bridge_env)
        bridge_sequencer sequencer;
        bridge_driver driver;
        bridge_monitor monitor;
        bridge_scoreboard scoreboard;
        bridge_coverage coverage;

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            sequencer = bridge_sequencer::type_id::create("sequencer", this);
            driver = bridge_driver::type_id::create("driver", this);
            monitor = bridge_monitor::type_id::create("monitor", this);
            scoreboard = bridge_scoreboard::type_id::create("scoreboard", this);
            coverage = bridge_coverage::type_id::create("coverage", this);
        endfunction

        function void connect_phase(uvm_phase phase);
            driver.seq_item_port.connect(sequencer.seq_item_export);
            monitor.ap.connect(scoreboard.analysis_export);
            monitor.ap.connect(coverage.analysis_export);
        endfunction
    endclass

    class bridge_base_test extends uvm_test;
        `uvm_component_utils(bridge_base_test)
        bridge_env env;
        int planned_count = 2, run_seed = 1;
        string fault_name = "none";

        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        function void build_phase(uvm_phase phase);
            super.build_phase(phase);
            env = bridge_env::type_id::create("env", this);
            if (get_type_name() == "bridge_error_test") planned_count = 14;
            else if (get_type_name() == "bridge_random_rw_test" ||
                     get_type_name() == "bridge_wait_state_test") planned_count = 32;
            else if (get_type_name() == "bridge_reset_test") planned_count = 63;
            else if (get_type_name() == "bridge_stall_test") planned_count = 6;
            else if (get_type_name() == "bridge_coverage_test") planned_count = 20;
            if (!uvm_config_db#(int)::get(this, "", "seed", run_seed))
                `uvm_fatal("SEED", "Run seed not configured")
            if (!uvm_config_db#(string)::get(this, "", "fault", fault_name))
                `uvm_fatal("FAULT", "Fault mode not configured")
        endfunction
        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (env.driver.sent_count != planned_count)
                `uvm_error("COUNTS", "Stimulus/APB/scoreboard count differs from planned transfers")
            if (get_type_name() == "bridge_reset_test") begin
                if (env.monitor.accepted_count != 60 || env.monitor.completed_count != 54 ||
                    env.scoreboard.observed_count != 54 || env.monitor.apb_count != 56 ||
                    env.monitor.aborted_count != 6 || env.monitor.pre_abort != 4 ||
                    env.monitor.post_abort != 2 || env.monitor.reset_count != 9)
                    `uvm_error("COUNTS", "Reset ledger/phase contract not exercised")
            end else if (env.scoreboard.observed_count != planned_count || env.monitor.apb_count != planned_count)
                `uvm_error("COUNTS", "Completed/APB count differs from planned transfers")
        endfunction
        function void report_phase(uvm_phase phase);
            uvm_report_server report_server;
            super.report_phase(phase);
            report_server = uvm_report_server::get_server();
            if (report_server.get_severity_count(UVM_ERROR) != 0 ||
                report_server.get_severity_count(UVM_FATAL) != 0)
                $fatal(1, "UVM_CHECK_FAILED see scoreboard/correlation reports");
            $display("UVM_RESULT_PASS test=%s seed=%0d fault=%s planned=%0d sent=%0d checked=%0d apb=%0d reads=%0d expected_slverr=%0d waited=%0d wait_cycles=%0d outstanding=%0d accepted=%0d aborted=%0d pre_abort=%0d post_abort=%0d resets=%0d",
                     get_type_name(), run_seed, fault_name, planned_count,
                     env.driver.sent_count, env.scoreboard.observed_count, env.monitor.apb_count,
                     env.scoreboard.read_count, env.scoreboard.expected_slverr,
                     env.scoreboard.waited_transfers, env.scoreboard.total_wait_cycles,
                     env.monitor.outstanding(), env.monitor.accepted_count, env.monitor.aborted_count,
                     env.monitor.pre_abort, env.monitor.post_abort, env.monitor.reset_count);
        endfunction
    endclass

    class bridge_smoke_test extends bridge_base_test;
        `uvm_component_utils(bridge_smoke_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            bridge_smoke_seq seq;
            phase.raise_objection(this);
            seq = bridge_smoke_seq::type_id::create("seq");
            seq.start(env.sequencer);
            phase.drop_objection(this);
        endtask
    endclass

    class bridge_random_rw_test extends bridge_base_test;
        `uvm_component_utils(bridge_random_rw_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction

        task run_phase(uvm_phase phase);
            bridge_random_seq seq;
            phase.raise_objection(this);
            seq = bridge_random_seq::type_id::create("seq");
            seq.start(env.sequencer);
            phase.drop_objection(this);
        endtask
    endclass

    class bridge_error_test extends bridge_base_test;
        `uvm_component_utils(bridge_error_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        task run_phase(uvm_phase phase);
            bridge_error_seq seq;
            phase.raise_objection(this);
            seq = bridge_error_seq::type_id::create("seq");
            seq.start(env.sequencer);
            phase.drop_objection(this);
        endtask
        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (env.scoreboard.expected_slverr != 6)
                `uvm_error("STIMULUS", "Expected six checked invalid accesses")
        endfunction
    endclass

    class bridge_wait_state_test extends bridge_random_rw_test;
        `uvm_component_utils(bridge_wait_state_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (env.scoreboard.waited_transfers != planned_count ||
                env.scoreboard.total_wait_cycles < 3 * planned_count)
                `uvm_error("STIMULUS", "Not every transfer exercised three APB wait cycles")
        endfunction
    endclass
    class bridge_directed_seq extends uvm_sequence #(bridge_txn);
        `uvm_object_utils(bridge_directed_seq)
        int mode;
        function new(string name = "bridge_directed_seq");
            super.new(name);
        endfunction

        task access(axi_dir_e direction, bit [7:0] address, bit [31:0] value,
                    bit [3:0] mask = 15, int reset_at = 0, int stalls = 0);
            bridge_txn tx = bridge_txn::type_id::create("directed_access");
            start_item(tx);
            tx.dir = direction;
            tx.addr = address;
            tx.data = value;
            tx.strb = mask;
            tx.reset_phase = reset_at;
            tx.stall_cycles = stalls;
            finish_item(tx);
        endtask

        task body();
            int stalls;
            bit [3:0] mask;
            if (mode == 1) begin
                for (int phase_index = 1; phase_index <= 9; phase_index++) begin
                    access(phase_index >= 7 ? AXI_READ : AXI_WRITE, 0, 32'ha5000000 + phase_index, 15, phase_index);
                    access(AXI_READ, 0, 0);
                    access(AXI_READ, 4, 0);
                    access(AXI_WRITE, 0, 32'h10203000 + phase_index);
                    access(AXI_READ, 0, 0);
                    access(AXI_WRITE, 4, 32'h40506000 + phase_index);
                    access(AXI_READ, 4, 0);
                end
            end else if (mode == 2) begin
                for (int length_index = 0; length_index < 3; length_index++) begin
                    stalls = length_index == 0 ? 1 : length_index == 1 ? 3 : 0;
                    access(AXI_WRITE, 0, 32'hff00aa00 + length_index, 15, 0, stalls);
                    access(AXI_READ, 0, 0, 15, 0, stalls);
                end
            end else begin
                for (int register_index = 0; register_index < 4; register_index++) begin
                    for (int mask_index = 0; mask_index < 4; mask_index++) begin
                        case (mask_index)
                            0: mask = 0;
                            1: mask = 1;
                            2: mask = 3;
                            3: mask = 15;
                        endcase
                        access(AXI_WRITE, 8'(register_index * 4), 32'h5a01c3fe, mask);
                    end
                    access(AXI_READ, 8'(register_index * 4), 0);
                end
            end
        endtask
    endclass

    class bridge_reset_test extends bridge_base_test;
        `uvm_component_utils(bridge_reset_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        task run_phase(uvm_phase phase);
            bridge_directed_seq seq = bridge_directed_seq::type_id::create("seq");
            phase.raise_objection(this);
            seq.mode = 1;
            seq.start(env.sequencer);
            phase.drop_objection(this);
        endtask
    endclass

    class bridge_stall_test extends bridge_base_test;
        `uvm_component_utils(bridge_stall_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        task run_phase(uvm_phase phase);
            bridge_directed_seq seq = bridge_directed_seq::type_id::create("seq");
            phase.raise_objection(this);
            seq.mode = 2;
            seq.start(env.sequencer);
            phase.drop_objection(this);
        endtask
        function void check_phase(uvm_phase phase);
            super.check_phase(phase);
            if (env.monitor.b_stall_checks != 4 || env.monitor.r_stall_checks != 4)
                `uvm_error("STIMULUS", "B/R one/three/zero stalls not exercised")
        endfunction
    endclass

    class bridge_coverage_test extends bridge_base_test;
        `uvm_component_utils(bridge_coverage_test)
        function new(string name, uvm_component parent);
            super.new(name, parent);
        endfunction
        task run_phase(uvm_phase phase);
            bridge_directed_seq seq = bridge_directed_seq::type_id::create("seq");
            phase.raise_objection(this);
            seq.mode = 3;
            seq.start(env.sequencer);
            phase.drop_objection(this);
        endtask
    endclass
endpackage
