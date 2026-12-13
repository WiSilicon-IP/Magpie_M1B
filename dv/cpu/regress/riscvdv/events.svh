// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Stimulus changes on negative edges. IRQ pins stay asserted until accepted.
reg [11:0] irqs=0;
reg halt_req=0, resume_req=0, acc=0, wr=0;
reg [15:0] regno=0;
reg [31:0] wdata=0;
wire halted, acc_err;
wire [31:0] rdata;
reg [31:0] irq0,irq1,irq2,irq3,dbg_pc,step_pc;
integer before_step;
reg events_done=0;

task automatic interrupt_at(input [31:0] pc, input [11:0] mask, input [31:0] cause);
    begin
        do @(negedge clk); while (!(`M1B_MAIN.x_valid && `M1B_MAIN.x_pc == pc));
        if (`M1B_MAIN.y_valid !== (ISSUE==2)) $fatal(1,"interrupt was not at expected pair");
        irqs = mask;
        do @(posedge clk); while (!t_valid);
        if (t_pc !== pc || t_cause !== cause || `M1B_MAIN.x_adv)
            $fatal(1,"interrupt entry mismatch %h %h", t_pc,t_cause);
        @(negedge clk);
        irqs = 0;
        if (`M1B_MAIN.mepc_o !== pc || `M1B_MAIN.u_csr.mcause_reg !== cause ||
            `M1B_MAIN.u_csr.mstatus_mie !== 0 || `M1B_MAIN.u_csr.mstatus_mpie !== 1)
            $fatal(1,"bad interrupt CSRs");
        $display("IRQ %08x %08x",pc,cause);
    end
endtask

task automatic check_halt(input [31:0] expected, input [2:0] cause);
    begin
        acc=1; wr=0; regno=16'h7b1;
        #1;
        if (!halted || acc_err || rdata !== expected) $fatal(1,"DPC %h expected %h",rdata,expected);
        regno=16'h7b0;
        #1;
        if (acc_err || rdata[8:6] !== cause) $fatal(1,"bad DCSR %h",rdata);
        $display("HALT %08x %0d", expected,cause);
    end
endtask

task automatic resume_debug(input enable_step);
    begin
        wr=1; wdata=enable_step ? 4 : 0;
        @(negedge clk);
        wr=0; acc=0; resume_req=1;
        @(negedge clk);
        resume_req=0;
        if (halted) $fatal(1,"resume failed");
    end
endtask

initial begin
    if (!$value$plusargs("irq_timer=%h", irq0) || !$value$plusargs("irq_soft=%h", irq1) ||
        !$value$plusargs("irq_external=%h", irq2) || !$value$plusargs("irq_priority=%h", irq3) ||
        !$value$plusargs("debug_pair=%h", dbg_pc)) $fatal(1,"event symbols missing");
    wait(resetn);
    interrupt_at(irq0,12'h080,32'h80000007);
    interrupt_at(irq1,12'h008,32'h80000003);
    interrupt_at(irq2,12'h800,32'h8000000b);
    interrupt_at(irq3,12'h888,32'h8000000b);
    do @(negedge clk); while (!(`M1B_MAIN.x_valid && `M1B_MAIN.x_pc == dbg_pc));
    if (`M1B_MAIN.y_valid !== (ISSUE==2)) $fatal(1,"debug pair absent");
    halt_req=1;
    do @(negedge clk); while (!halted);
    halt_req=0;
    step_pc=dbg_pc+4*ISSUE;
    check_halt(step_pc,3);
    before_step=commit_count;
    resume_debug(1);
    do @(negedge clk); while (!halted);
    check_halt(step_pc+4,4);
    if (commit_count != before_step+1) $fatal(1,"single step retired wrong count");
    resume_debug(0);
    events_done=1;
end

always @(posedge clk) if (resetn) begin
    if (d_req && d_addr==32'h30000) $fatal(1,"PMP access reached memory");
    if (c_valid && c_pc==stop_pc && !events_done) $fatal(1,"events incomplete");
end
