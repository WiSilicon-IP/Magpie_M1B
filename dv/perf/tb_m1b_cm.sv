`timescale 1ns/1ps
// core on the Magpie SoC fastpath memory conditions (copied from the Ibex harness: identical memory model), same CoreMark binary as tb_soc_cm (64 KB ROM):
//   ROM 0x0000_0000 64 KB, SRAM 0x2000_0000 128 KB; each a single-port synchronous memory (address in cycle N,
//   data in N+1). Per memory per cycle one access; data has priority over fetch (soc_mem_fastpath rule:
//   i_grant = i_want & ~d_want per memory). OBI: gnt in the request cycle, rvalid the next cycle.
//   UART putchar at 0x1000_0000 and other peripherals: 1-cycle response (only used outside the timed region).
// Ibex resets to {boot_addr[31:8], 8'h80}: boot_addr = 0xFFFF_FF00 and the tb answers 0xFFFF_FF80 with
// `jal x0, +0x80`, which wraps to 0x0, so the binary is unchanged.
module tb_m1b_cm #(parameter integer RF_LATCH = 0, IBUF_LATCH = 0, Y_CARRY_SELECT = 0, PIPELINED_BTB = 0,
    MUL_FAST_WB = 0, IBUF_SPARSE = 0, DBG_PARALLEL = 0, INSTRET_FAST = 0,
    TRIGGER_EARLY = 0, STALL_PARALLEL = 0);
`ifdef M1B_FETCH64
    localparam WIDE = 1;
`else
    localparam WIDE = 0;
`endif
`ifdef M1B_DUAL
    localparam ISSUE = 2;
`else
    localparam ISSUE = 1;
`endif
    wire c1_valid;
    wire [31:0] c1_pc, c1_insn, c1_wdata;
    wire [4:0] c1_rd;
    localparam IW = 32*(1+WIDE);
    longint retired = 0;
    reg clk = 0, rst_n = 0; always #1 clk = ~clk;
    reg [31:0] rom  [0:16383];
    reg [31:0] sram [0:32767];
    initial begin $readmemh("rom.hex", rom); end

    wire        i_req, d_req, d_we; wire [31:0] i_addr, d_addr, d_wdata; wire [3:0] d_be;
    reg         i_rvalid = 0, d_rvalid = 0; reg [IW-1:0] i_rdata; reg [31:0] d_rdata;
    function automatic [1:0] sel(input [31:0] a);   // 0 = ROM, 1 = SRAM, 2 = other
        sel = (a[31:16] == 16'h0000) ? 2'd0 : (a[31:17] == 15'h1000) ? 2'd1 : 2'd2;
    endfunction
    wire [1:0] dsel = sel(d_addr), isel = sel(i_addr);
    wire       d_gnt = d_req;
    wire       i_boot = 1'b0;   // m1b resets to 0x0 (no boot jump needed)
    wire       i_gnt = i_req && (i_boot || isel == 2'd2 || !(d_req && dsel == isel));
    longint    cyc = 0, i_conf = 0;
    always @(posedge clk) begin
        i_rvalid <= rst_n && i_gnt;
        d_rvalid <= rst_n && d_gnt;
        if (rst_n) cyc <= cyc + 1;
        if (rst_n && i_req && !i_gnt) i_conf <= i_conf + 1;
        if (i_gnt && WIDE) i_rdata <= (isel == 0) ? {rom[i_addr[15:2]+1],rom[i_addr[15:2]]} :
                                      (isel == 1) ? {sram[i_addr[16:2]+1],sram[i_addr[16:2]]} : '0;
        else if (i_gnt) i_rdata <= i_boot ? 32'h0800_006f : (isel == 0) ? rom[i_addr[15:2]] : (isel == 1) ? sram[i_addr[16:2]] : 32'h0;
        if (d_gnt) begin
            d_rdata <= (dsel == 0) ? rom[d_addr[15:2]] : (dsel == 1) ? sram[d_addr[16:2]] : 32'h0;
            if (d_we && dsel == 1) for (int b = 0; b < 4; b++) if (d_be[b]) sram[d_addr[16:2]][b*8 +: 8] <= d_wdata[b*8 +: 8];
            if (d_we && d_addr == 32'h1000_0000) $write("%c", d_wdata[7:0]);
            if (d_we && d_addr == 32'h2001_FFF0) begin
                $display("\nM1B_CM %s cycles=%0d fetch_conflict_waits=%0d", d_wdata == 32'hC0DE_D00E ? "DONE" : "TRAP", cyc, i_conf);
                // leanflow coremark parser contract (same line as the SoC harness)
                $display("SOC_CM %s cycles=%0d retired=%0d", d_wdata == 32'hC0DE_D00E ? "DONE" : "TRAP", cyc, retired);
                $finish;
            end
        end
        if (cyc > 100_000_000) begin $display("M1B_CM TIMEOUT"); $finish; end
    end
    initial begin repeat (5) @(negedge clk); rst_n = 1; end   // away from the active edge (no race with port sampling)

    wire c_valid, t_valid, t_stop, core_wfi; wire [31:0] c_pc, c_insn, c_wdata, t_pc, t_cause; wire [4:0] c_rd;
`ifdef M1B_BUS_ERR
    localparam PRECISE = 1;
`else
    localparam PRECISE = 0;
`endif
`ifdef M1B_CM_DCLS
    wire [1:0] rails;
    cpu_m1b_dcls_top #(.LOCKSTEP(1), .LOCKSTEP_OFFSET(`M1B_CM_DCLS),
        .ISSUE_WIDTH(ISSUE), .FETCH64(WIDE), .BUS_ERR_EN(PRECISE),
        .MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE),
        .DBG_PARALLEL(DBG_PARALLEL), .INSTRET_FAST(INSTRET_FAST),
        .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
        .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB),
        .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH)) pair_cpu (
        .clk(clk),.clk_free(clk),.shadow_clk(clk),.clk_en(1'b1),.resetn(rst_n),.reset_pc(0),
        .ibus_req(i_req),.ibus_addr(i_addr),.ibus_gnt(i_gnt),.ibus_ready(i_rvalid),.ibus_rdata(i_rdata),
        .dbus_req(d_req),.dbus_we(d_we),.dbus_addr(d_addr),.dbus_wstrb(d_be),.dbus_wdata(d_wdata),
        .dbus_gnt(d_gnt),.dbus_ready(d_rvalid),.dbus_rdata(d_rdata),
        .irq_external_pulse(1'b0),.mtip(1'b0),.msip(1'b0),.meip(1'b0),.nmi_i(1'b0),
        .ibus_err('0),.dbus_err(1'b0),.dm_halt_req(1'b0),.dm_resume_req(1'b0),
        .dm_acc_en(1'b0),.dm_acc_write(1'b0),.dm_acc_regno(16'b0),.dm_acc_wdata(0),
        .test_mode_i(1'b0),.lockstep_selftest_i(1'b0),.lockstep_err_clr_i(1'b0),
        .lockstep_err_o(rails),.trap(),.core_wfi(),.dm_hart_halted(),.debug_mode(),
        .dm_acc_rdata(),.dm_acc_err(),.dbg_pc(),.dbg_instr(),.dbg_state(),.shadow_clk_en(),
        .lockstep_cmp_en_o(),.lockstep_err_pulse_o());
    always @(posedge clk) if (rst_n && rails!==2'b01) $fatal(1,"DCLS error");
    assign {c_valid,c_pc,c_insn,c_rd,c_wdata,c1_valid,c1_pc,c1_insn,c1_rd,c1_wdata,
            t_valid,t_pc,t_cause} = pair_cpu.retire[300:32];
    `define CM_CORE pair_cpu.u_main.u_core
`else
    `define CM_CORE dut
    core #(.MUL_FAST_WB(MUL_FAST_WB), .IBUF_SPARSE(IBUF_SPARSE),
           .DBG_PARALLEL(DBG_PARALLEL), .INSTRET_FAST(INSTRET_FAST),
           .TRIGGER_EARLY(TRIGGER_EARLY), .STALL_PARALLEL(STALL_PARALLEL),
           .Y_CARRY_SELECT(Y_CARRY_SELECT), .PIPELINED_BTB(PIPELINED_BTB), .RF_LATCH(RF_LATCH), .IBUF_LATCH(IBUF_LATCH),
           .ISSUE_WIDTH(ISSUE), .FETCH64(WIDE), .BUS_ERR_EN(PRECISE)) dut (
        .clk(clk), .resetn(rst_n),
        .i_req(i_req), .i_addr(i_addr), .i_gnt(i_gnt), .i_rvalid(i_rvalid), .i_rdata(i_rdata), .i_err('0),
        .d_req(d_req), .d_we(d_we), .d_be(d_be), .d_addr(d_addr), .d_wdata(d_wdata),
        .d_gnt(d_gnt), .d_rvalid(d_rvalid), .d_rdata(d_rdata),
        .irq_external_pulse(1'b0), .mtip(1'b0), .msip(1'b0), .meip(1'b0),
        // Fault-free memory for both error-handling policies.
        .d_err(1'b0), .nmi_i(1'b0), .reset_pc(32'h0),
        .dm_halt_req(1'b0), .dm_resume_req(1'b0), .dm_acc_en(1'b0), .dm_acc_write(1'b0),
        .dm_acc_regno(16'h0), .dm_acc_wdata(32'h0),
        .bp_ext_taken_i(1'b0), .bp_ext_target_i(32'h0), .bp_ext_slot_i(1'b0), .bp_ext_len32_i(1'b0),
        .c1_valid(c1_valid), .c1_pc(c1_pc), .c1_insn(c1_insn), .c1_rd(c1_rd), .c1_wdata(c1_wdata),
        .c_valid(c_valid), .c_pc(c_pc), .c_insn(c_insn), .c_rd(c_rd), .c_wdata(c_wdata),
        .t_valid(t_valid), .t_pc(t_pc), .t_cause(t_cause), .t_stop(t_stop), .core_wfi(core_wfi)
    );
`endif
    always @(posedge clk) if ($test$plusargs("TRACE_IF") && cyc < 60)
        $display("cyc=%0d ireq=%b igt=%b ia=%08x irv=%b ird=%08x | dreq=%b da=%08x | fd_v=%b fd_pc=%08x fd_i=%08x take=%b bad=%b | x_v=%b x_pc=%08x adv=%b redir=%b", cyc, i_req, i_gnt, i_addr, i_rvalid, i_rdata, d_req, d_addr,
                 `CM_CORE.fd_valid, `CM_CORE.fd_pc, `CM_CORE.fd_instr, `CM_CORE.fd_take, `CM_CORE.fd_bad_span, `CM_CORE.x_valid, `CM_CORE.x_pc, `CM_CORE.x_adv, `CM_CORE.x_redirect);
    always @(posedge clk) if (rst_n && c_valid) retired <= retired + (c1_valid ? 2 : 1);
    always @(posedge clk) if (rst_n && t_valid) $display("TRAP pc=%08x cause=%08x", t_pc, t_cause);
    // Compare instruction order independently of bus timing. Store traces
    // use a separate file because W retirement can coincide with an X store.
    integer commits, stores;
    bit measuring, trace_enable, first_store;
    logic [31:0] start_stamp;
    initial begin
        trace_enable = $test$plusargs("TRACE_WINDOW");
        if (trace_enable) begin
            commits = $fopen("commits.txt","w");
            stores = $fopen("stores.txt","w");
            if (!commits || !stores) $fatal(1,"trace open failed");
        end
    end
    always @(posedge clk) if (rst_n) begin
        if (c_valid && (c_insn & 32'hfffff07f) == 32'hc0002073)
        begin
            measuring <= !measuring;
            if (!measuring) begin
                start_stamp <= c_wdata;
                first_store <= 1;
            end
        end
        if (trace_enable && measuring) begin
            if (c_valid) $fdisplay(commits,"%08h %08h",c_pc,c_insn);
            if (c1_valid) $fdisplay(commits,"%08h %08h",c1_pc,c1_insn);
            if (d_gnt && d_we) begin
                // The benchmark saves rdcycle to start_time. Validate that
                // value against this run before comparing the two traces.
                if (first_store && d_addr == 32'h20000024 && d_be == 4'hf &&
                    !$isunknown(start_stamp) && d_wdata === start_stamp)
                    $fdisplay(stores,"%08h %h START_CYCLE",d_addr,d_be);
                else
                    $fdisplay(stores,"%08h %h %08h",d_addr,d_be,d_wdata);
                first_store <= 0;
            end
        end
    end
    if (WIDE) begin : supply
        longint dual_commits=0, commits0=0, raw_blocks=0;
        always @(posedge clk) if (rst_n && measuring) begin
            if (c_valid) commits0 <= commits0+1;
            if (c1_valid) dual_commits <= dual_commits+1;
            if (`CM_CORE.fd_take && `CM_CORE.fy_valid && `CM_CORE.raw_pair) raw_blocks <= raw_blocks+1;
        end
        final $display("ISSUE width=%0d first=%0d second=%0d raw=%0d",ISSUE,commits0,dual_commits,raw_blocks);
        longint heads=0, pairs=0, empty=0, redirects=0;
        always @(posedge clk) if (rst_n && measuring) begin
            if (`CM_CORE.fd_take) begin
                heads <= heads+1;
                if (`CM_CORE.g_block.valid[1]) pairs <= pairs+1;
            end
            if (`CM_CORE.fx_open && !`CM_CORE.fd_valid) empty <= empty+1;
            if (`CM_CORE.x_redirect) redirects <= redirects+1;
        end
        final $display("SUPPLY heads=%0d pairs=%0d empty=%0d redirects=%0d",heads,pairs,empty,redirects);
    end
    final $display("M1B_CM retired=%0d", retired);
`undef CM_CORE
endmodule
