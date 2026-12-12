// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary

`ifdef CHECK_OWNERSHIP
    // Transfer a token with the instruction instance, independent of PC reuse.
    reg x_token, w_token, amo_read_token;
    wire read_accept = d_accept && dut.x_amo && !d_we;
    wire final_accept = d_accept && !read_accept;
    wire needs_request = dut.id_is_load || dut.id_is_store || dut.x_lr || dut.x_amo ||
                         (dut.x_sc && dut.res_valid && dut.res_addr == dut.alu_res[31:2]);
    always @(posedge clk) begin
        if (!resetn) begin
            x_token <= 0;
            w_token <= 0;
            amo_read_token <= 0;
        end else begin
            if (dut.x_adv || dut.x_trap || dut.w_berr || dut.x_dbg_enter)
                x_token <= 0;
            else if (final_accept)
                x_token <= 1;
            if (dut.x_adv)
                w_token <= x_token || final_accept;
            else if (d_rvalid && w_token)
                w_token <= 0;
            if (read_accept)
                amo_read_token <= 1;
            else if (d_rvalid && amo_read_token)
                amo_read_token <= 0;
        end
    end
    always @* if (resetn) begin
        accepted_request_has_x: assert (!d_accept || (dut.x_valid && needs_request));
        pending_tokens: assert (d_pending == ({2'b0, x_token} + {2'b0, w_token} +
                                               {2'b0, amo_read_token}));
        w_owns_response: assert (w_token == (dut.w_valid && dut.w_mem));
        w_consumes_only_its_response: assert (!(dut.w_valid && dut.w_mem) ||
                                              (dut.w_done == (w_token && d_rvalid)));
        amo_owns_response: assert (amo_read_token ==
                                  (dut.x_valid && dut.x_amo && dut.amo_ph == 1 && !dut.amo_rerr));
        response_has_one_owner: assert (!d_rvalid || (w_token ^ amo_read_token));
        x_issues_before_advance: assert (!(dut.x_adv && needs_request) || x_token || final_accept);
        x_never_drops_request: assert (!(x_token || amo_read_token) ||
                                      !(dut.x_trap || dut.w_berr || dut.x_dbg_enter));
        x_accepts_once: assert (!(final_accept && x_token));
        ordered_w_turnover: cover (w_token && d_rvalid && final_accept && dut.x_adv);
        amo_read_response: cover (amo_read_token && d_rvalid);
    end
`endif

`ifdef CHECK_FAULTS
    wire w_error = dut.w_valid && dut.w_mem && d_rvalid && d_err;
    wire x_ifault = dut.x_valid && (dut.x_ferr || dut.x_pfault);
    wire x_data_fault = dut.x_valid && dut.x_is_mem && !dut.x_hz &&
                        (dut.x_misaligned || dut.pmp_d_fault);
    wire x_access_fault = x_ifault || (dut.x_valid && dut.amo_rerr) ||
                          (x_data_fault && !(dut.x_illegal || dut.x_is_ecall || dut.x_is_ebreak));
    // an interrupt pending at the same X instruction is taken first (its cause, mtval 0); the
    // instruction's own fault recurs after the handler returns
    wire x_fault_taken = dut.x_trap && x_access_fault && !dut.x_irq;
    wire [31:0] access_cause = dut.x_st_like ? 32'd7 : 32'd5;
    wire [31:0] fault_cause = w_error ? (dut.w_store ? 32'd7 : 32'd5) :
                             x_ifault ? 32'd1 : dut.amo_rerr ? 32'd7 :
                             dut.x_misaligned ? (dut.x_st_like ? 32'd6 : 32'd4) : access_cause;
    wire [31:0] fault_pc = w_error ? dut.w_pc : dut.x_pc;
    wire fault_hi = dut.x_pfault ? dut.x_pfault_hi : dut.x_ferr_hi;
    wire [31:0] fault_addr = w_error ? dut.w_addr :
                             x_ifault ? dut.x_pc + (fault_hi ? 32'd2 : 32'd0) : dut.alu_res;
    always @* if (resetn) begin
        no_younger_accept: assert (!(dut.w_valid && dut.w_mem && !(d_rvalid && !d_err)) || !d_accept);
        no_faulting_request: assert (!(x_ifault || x_data_fault || (dut.x_valid && dut.amo_rerr)) ||
                                     !d_req);
        fault_or_entry_has_no_side_effect: assert (!(w_error || dut.x_trap || dut.x_dbg_enter) ||
                                                   (!d_accept && !dut.x_adv && !dut.x_csr_wr_now));
        x_fault_must_trap: assert (!(x_access_fault && !dut.x_dbg_req &&
                                    (!dut.w_valid || (dut.w_done && !w_error))) || dut.x_trap);
        w_fault_no_commit: assert (!w_error || (!c_valid && !dut.rf_we && !dut.x_dbg_enter));
        interrupt_wins: assert (!(dut.x_trap && dut.x_irq && !w_error) ||
                                (t_cause == dut.irq_cause && dut.trap_mtval == 32'h0));
        interrupt_over_fault: cover (dut.x_trap && dut.x_irq && x_access_fault);
        fault_report: assert (!(w_error || x_fault_taken) ||
                              (t_valid && t_cause == fault_cause && t_pc == fault_pc &&
                               dut.x_redirect && dut.x_redirect_pc == dut.mtvec_o));
        load_bus_error: cover (w_error && !dut.w_store && dut.x_valid && dut.x_is_mem);
        store_bus_error: cover (w_error && dut.w_store);
        fetch_bus_error: cover (x_fault_taken && dut.x_ferr && !dut.x_pfault);
        fetch_bus_error_high_half: cover (x_fault_taken && dut.x_ferr_hi && !dut.x_pfault);
        pmp_data_fault: cover (x_fault_taken && dut.x_dfault && !x_ifault);
        pmp_fetch_fault: cover (x_fault_taken && dut.x_pfault);
        misaligned_fault: cover (x_fault_taken && dut.x_misaligned && !x_ifault);
        amo_read_error: cover (x_fault_taken && dut.amo_rerr);
    end
    always @(posedge clk) if (resetn && $past(resetn)) begin
        fault_csrs: assert (!$past(w_error || x_fault_taken) ||
                           (dut.mepc_o == $past(fault_pc) &&
                            dut.u_csr.mcause_reg == $past(fault_cause) &&
                            dut.u_csr.mtval_reg == $past(fault_addr)));
        w_fault_rolls_back_retirement: assert (!$past(w_error) ||
                             dut.u_csr.instret_cnt == $past(dut.u_csr.instret_cnt) -
                                 ($past(dut.u_csr.mcountinhibit[2]) ? 64'd0 : 64'd1));
        fault_flushes_x: assert (!$past(w_error || x_fault_taken) || !dut.x_valid);
    end
`endif

`ifdef CHECK_ATOMICS
    reg reservation, amo_read_sent, amo_read_ok, amo_write_sent;
    reg [31:2] reservation_word;
    reg [31:0] amo_address, amo_read_data, expected_rd_data;
    reg [4:0] expected_rd;
    reg check_atomic_w, check_lr_w;
    wire sc_success = reservation && reservation_word == dut.alu_res[31:2];
    wire amo_accept = d_accept && dut.x_amo;
    wire lr_commit = c_valid && check_lr_w;
    wire atomic_leaves = dut.x_adv && (dut.x_sc || dut.x_amo);
    wire clear_reservation = t_valid || atomic_leaves ||
                             (c_valid && dut.w_mem && dut.w_store &&
                              dut.w_addr[31:2] == reservation_word);
    always @(posedge clk) begin
        if (!resetn) begin
            reservation <= 0;
            reservation_word <= 0;
            amo_read_sent <= 0;
            amo_read_ok <= 0;
            amo_write_sent <= 0;
            amo_address <= 0;
            amo_read_data <= 0;
            expected_rd <= 0;
            expected_rd_data <= 0;
            check_atomic_w <= 0;
            check_lr_w <= 0;
        end else begin
            if (t_valid || atomic_leaves || dut.x_dbg_enter)   // debug entry clears it (as M1A v1.x)
                reservation <= 0;
            else if (lr_commit) begin
                reservation <= 1;
                reservation_word <= dut.w_addr[31:2];
            end else if (clear_reservation)
                reservation <= 0;

            if (dut.x_adv || t_valid || dut.x_dbg_enter) begin
                amo_read_sent <= 0;
                amo_read_ok <= 0;
                amo_write_sent <= 0;
            end else begin
                if (amo_accept && !d_we) begin
                    amo_read_sent <= 1;
                    amo_address <= d_addr;
                end
                if (amo_read_sent && !amo_read_ok && d_rvalid && !d_err) begin
                    amo_read_ok <= 1;
                    amo_read_data <= d_rdata;
                end
                if (amo_accept && d_we)
                    amo_write_sent <= 1;
            end
            if (dut.x_adv) begin
                check_atomic_w <= dut.x_lr || dut.x_sc || dut.x_amo;
                check_lr_w <= dut.x_lr;
                expected_rd <= dut.id_rd;
                expected_rd_data <= dut.x_sc ? {31'b0, !sc_success} : amo_read_data;
            end else if (dut.w_done) begin
                check_atomic_w <= 0;
                check_lr_w <= 0;
            end
        end
    end
    always @* if (resetn) begin
        reservation_matches: assert (dut.res_valid == reservation &&
                                     (!reservation || dut.res_addr == reservation_word));
        amo_first_beat: assert (!(amo_accept && !d_we) || (!amo_read_sent && !dut.w_valid && !dut.x_adv));
        amo_second_beat: assert (!(amo_accept && d_we) ||
                                 (amo_read_ok && !amo_write_sent && d_addr == amo_address));
        amo_leaves_after_write: assert (!(dut.x_adv && dut.x_amo) ||
                                        (amo_read_ok && (amo_write_sent || (amo_accept && d_we))));
        sc_store_only_with_reservation: assert (!(dut.x_sc && d_req) ||
                                               (sc_success && d_we && !dut.w_valid));
        successful_sc_issues: assert (!(dut.x_adv && dut.x_sc && sc_success) || (d_accept && d_we));
        atomic_rd: assert (!(c_valid && check_atomic_w) ||
                           (c_rd == expected_rd &&
                            c_wdata == (expected_rd == 0 ? 32'd0 :
                                        check_lr_w ? d_rdata : expected_rd_data)));
        lr_rd: cover (lr_commit && c_rd != 0);
        sc_success_rd: cover (c_valid && check_atomic_w && !check_lr_w && dut.w_mem &&
                              dut.w_raw[31:27] == 5'b00011 && c_rd != 0 && c_wdata == 0);
        sc_failure_rd: cover (c_valid && check_atomic_w && !dut.w_mem && c_rd != 0 && c_wdata == 1);
        amo_read_write_commit: cover (c_valid && check_atomic_w && !check_lr_w && dut.w_mem &&
                                      dut.w_raw[31:27] != 5'b00011 && c_rd != 0);
        reservation_cleared_by_trap: cover (reservation && t_valid);
        reservation_cleared_by_amo: cover (reservation && dut.x_adv && dut.x_amo);
        reservation_cleared_by_sc: cover (reservation && dut.x_adv && dut.x_sc);
        reservation_cleared_by_store: cover (reservation && clear_reservation && !t_valid &&
                                              !atomic_leaves && !check_atomic_w);
    end
`endif

`ifdef CHECK_PMP_REFETCH
    wire cfg_write = dut.x_csr_wr_now &&
                     (dut.id_csr_addr == 12'h3a0 ||
                      (PMP_ENTRIES > 4 && dut.id_csr_addr == 12'h3a1));
    wire addr_write = dut.x_csr_wr_now && dut.id_csr_addr >= 12'h3b0 &&
                      dut.id_csr_addr < 12'h3b0 + PMP_ENTRIES;
    wire pmp_write = cfg_write || addr_write;
    reg awaiting_f, target_requested, target_returned, wrote_cfg;
    reg [31:0] refetch_pc;
    reg [5:0] old_fetches;
    always @(posedge clk) begin
        if (!resetn) begin
            awaiting_f <= 0;
            target_requested <= 0;
            target_returned <= 0;
            wrote_cfg <= 0;
            refetch_pc <= 0;
            old_fetches <= 0;
        end else if (pmp_write) begin
            awaiting_f <= 1;
            target_requested <= i_accept;
            target_returned <= 0;
            wrote_cfg <= cfg_write;
            refetch_pc <= dut.x_pc_next;
            old_fetches <= i_pending - i_rvalid;
        end else if (awaiting_f) begin
            if (i_accept)
                target_requested <= 1;
            if (i_rvalid && old_fetches != 0)
                old_fetches <= old_fetches - 1'b1;
            if (i_rvalid && old_fetches == 0 && target_requested)
                target_returned <= 1;
            if (dut.fd_take)
                awaiting_f <= 0;
        end
    end
    always @* if (resetn) begin
        pmp_write_redirect: assert (!pmp_write ||
                                    (dut.x_redirect && dut.x_redirect_pc == dut.x_pc_next &&
                                     (!i_accept || i_addr == {dut.x_pc_next[31:2], 2'b00})));
        pmp_target_request: assert (!(awaiting_f && !target_requested && i_accept) ||
                                    i_addr == {refetch_pc[31:2], 2'b00});
        pmp_drops_prefetch: assert (!(awaiting_f && i_rvalid && old_fetches != 0) || !dut.g_word.u_fetch.push);
        pmp_fresh_instruction: assert (!awaiting_f ||
                                       (!dut.x_adv && (!dut.fd_take ||
                                        (target_returned && dut.fd_pc == refetch_pc))));
        pmpcfg_refetched: cover (awaiting_f && dut.fd_take && target_returned && wrote_cfg);
        pmpaddr_refetched: cover (awaiting_f && dut.fd_take && target_returned && !wrote_cfg);
    end
`endif

`ifdef CHECK_DEBUG
    wire supported_regno = dm_acc_regno[15:12] == 0 || dm_acc_regno[15:5] == 11'h080;
    wire abstract_write = dm_hart_halted && dm_acc_en && dm_acc_write;
    wire dpc_write = abstract_write && dm_acc_regno == 16'h07b1;
    reg awaiting_resume_fetch;
    reg [31:0] resume_pc;
    wire entering = dut.x_dbg_enter;
    wire resuming = dm_hart_halted && dm_resume_req;
    wire [2:0] expected_cause = (dut.trig_x_hit || dut.trig_m_hit) ? 3'd2 :
                                (dut.x_is_ebreak && dut.dcsr_ebreakm) ? 3'd1 :
                                (dut.halt_pend || dm_halt_req) ? 3'd3 : 3'd4;   // haltreq at the step boundary
    always @(posedge clk) begin
        if (!resetn) begin
            awaiting_resume_fetch <= 0;
            resume_pc <= 0;
        end else if (resuming) begin
            awaiting_resume_fetch <= 1;
            resume_pc <= dut.dpc_o;
        end else if (dut.fd_take) begin
            awaiting_resume_fetch <= 0;
        end
    end
    always @* if (resetn) begin
        halted_quiet: assert (!dm_hart_halted || (!c_valid && !dut.rf_we && !i_req && !d_req &&
                                                !dut.x_adv && !t_valid));
        debug_access_error: assert (!dm_acc_en ||
                                    dm_acc_err == (!dm_hart_halted || !supported_regno));
        abstract_write_gate: assert (dut.u_csr.debug_csr_we ==
                                     (abstract_write && dm_acc_regno[15:12] == 0) &&
                                     (dut.u_rf.dbg_acc_en && dm_acc_write) ==
                                     (abstract_write && dm_acc_regno[15:5] == 11'h080));
        debug_entry_precise: assert (!entering || (!dut.x_started && !dut.x_adv && !dut.x_csr_wr_now &&
                                                 !d_req && !i_req && !t_valid &&
                                                 (!dut.w_valid || c_valid)));
        debug_resume_target: assert (!resuming || (dut.x_redirect && dut.x_redirect_pc == dut.dpc_o));
        debug_resume_first_pc: assert (!(awaiting_resume_fetch && dut.fd_take) ||
                                      dut.fd_pc == resume_pc);
        debug_resumed_instruction: cover (awaiting_resume_fetch && dut.fd_take);
        debug_haltreq: cover (entering && expected_cause == 3);
        debug_trigger: cover (entering && expected_cause == 2);
        debug_ebreak: cover (entering && expected_cause == 1);
        debug_abstract_gpr_write: cover (abstract_write && dm_acc_regno == 16'h1001);
        debug_abstract_running_error: cover (dm_acc_en && !dm_hart_halted && dm_acc_err);
    end
    always @(posedge clk) if (resetn && $past(resetn)) begin
        debug_abstract_csr_write_resume: cover (resuming && $past(dpc_write));
        debug_halt_state: assert (dm_hart_halted == ($past(entering) ||
                                                   ($past(dm_hart_halted) && !$past(resuming))));
        debug_entry_csrs: assert (!$past(entering) ||
                                  (dut.dpc_o == $past(dut.x_pc) &&
                                   dut.u_csr.dcsr_cause_reg == $past(expected_cause)));
        debug_abstract_dpc_write: assert (!$past(dpc_write) ||
                                         dut.dpc_o == {$past(dm_acc_wdata[31:1]), 1'b0});
    end
`endif

`ifdef CHECK_STEP
    reg stepping, executed, stepped_trap, committed;
    wire step_resume = dm_hart_halted && dm_resume_req && dut.dcsr_step;
    wire step_entry = dut.x_dbg_enter && dut.dbg_cause == 3'd4;
    always @(posedge clk) begin
        if (!resetn || step_resume) begin
            stepping <= resetn && step_resume;
            executed <= 0;
            stepped_trap <= 0;
            committed <= 0;
        end else if (dut.x_dbg_enter) begin
            stepping <= 0;
        end else if (stepping) begin
            executed <= executed || dut.x_adv || dut.x_trap;
            stepped_trap <= stepped_trap || t_valid;
            committed <= committed || c_valid;
        end
    end
    always @* if (resetn) begin
        step_advances_at_most_once: assert (!(stepping && executed) || !dut.x_adv);
        step_commits_at_most_once: assert (!(stepping && committed) || !c_valid);
        step_entry_after_one: assert (!step_entry || (stepping && executed &&
                                                    (committed || c_valid || stepped_trap)));
        step_stops_at_next_boundary: assert (!(stepping && executed && dut.x_valid &&
                                              (!dut.w_valid || dut.w_done) &&
                                              !dut.x_irq && !dut.w_berr) || dut.x_dbg_enter);
        step_one_commit: cover (step_entry && (committed || c_valid));
        step_one_trap: cover (step_entry && stepped_trap && !committed && !c_valid);
    end
`endif
