// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Four-state zero-delay GLS for the mapped 64-bit dual-issue CPU.
// No register initialization switches, force, or hierarchical writes.
module tb_reset_gate;
    bit clk, resetn;
    bit [31:0] vector;
    always #5 clk = !clk;
    wire req, dreq, trap, idle;
    wire [31:0] addr;
    logic valid;
    cpu_m1b_top dut (
        .clk(clk), .resetn(resetn), .reset_pc(vector), .trap(trap), .core_wfi(idle),
        .ibus_req(req), .ibus_addr(addr), .ibus_gnt(1'b1),
        .ibus_ready(valid), .ibus_rdata({2{32'h10500073}}), .ibus_err(2'b0),
        .dbus_req(dreq), .dbus_gnt(1'b1), .dbus_ready(1'b0), .dbus_rdata(32'b0), .dbus_err(1'b0),
        .irq_external_pulse(1'b0), .mtip(1'b0), .msip(1'b0), .meip(1'b0), .nmi_i(1'b0),
        .dm_halt_req(1'b0), .dm_resume_req(1'b0), .dm_acc_en(1'b0), .dm_acc_write(1'b0),
        .dm_acc_regno(16'b0), .dm_acc_wdata(32'b0), .bp_ext_taken_i(1'b0),
        .bp_ext_target_i(32'b0), .bp_ext_slot_i(1'b0), .bp_ext_len32_i(1'b0));
    always @(posedge clk) begin
        valid <= resetn && req;
        if (resetn && ($isunknown(req) || trap !== 0 || dreq !== 0 || (req && $isunknown(addr))))
            $fatal(1,"bad bus or trap at %t vector=%h",$time,vector);
    end
    task automatic boot(input [31:0] pc);
        @(negedge clk);
        resetn = 0;
        vector = pc;
        repeat (5) @(negedge clk);
        resetn = 1;
        @(posedge clk);
        if (req !== 1 || addr !== {pc[31:3],3'b000}) $fatal(1,"first fetch %h expected %h",addr,pc);
        repeat (32) @(negedge clk);
        if (idle !== 1) $fatal(1,"no WFI");
    endtask
    initial begin
        boot(0);
        boot(32'h8000000c);
        boot(32'h55555550);
        boot(32'haaaaaaa8);
        boot(0);
        $display("PASS cold and warm reset vectors");
        $finish;
    end
endmodule
