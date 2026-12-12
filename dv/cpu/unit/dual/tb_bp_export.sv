// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Run from the repository root with rtl/filelist.f and top tb_bp_export.
module tb_bp_export;
    bit clk, resetn;
    always #5 clk = !clk;
    for (genvar mode=0; mode<3; mode++) begin : check_mode
        localparam WIDE = (mode != 0);
        wire req;
        wire [31:0] addr;
        wire [34:0] observed;
        bit rvalid;
        reg [34:0] sampled;
        bit seen;
        cpu_m1b_top #(.FETCH64(WIDE), .ISSUE_WIDTH(WIDE ? 2 : 1),
                      .BP_EXPORT_REG(mode != 1)) dut (
            .clk(clk), .resetn(resetn), .reset_pc(32'h108),
            .ibus_req(req), .ibus_addr(addr), .ibus_gnt(1'b1),
            .ibus_ready(rvalid), .ibus_rdata({(1+WIDE){32'h0000006f}}), .ibus_err('0),
            .dbus_gnt(1'b1), .dbus_ready(1'b0), .dbus_rdata('0), .dbus_err(1'b0),
            .irq_external_pulse(1'b0), .mtip(1'b0), .msip(1'b0), .meip(1'b0), .nmi_i(1'b0),
            .dm_halt_req(1'b0), .dm_resume_req(1'b0), .dm_acc_en(1'b0), .dm_acc_write(1'b0),
            .dm_acc_regno('0), .dm_acc_wdata('0), .bp_ext_taken_i(1'b0),
            .bp_ext_target_i('0), .bp_ext_slot_i(1'b0), .bp_ext_len32_i(1'b0),
            .bp_pred_taken_o(observed[34]), .bp_pred_target_o(observed[33:2]),
            .bp_pred_slot_o(observed[1]), .bp_pred_len32_o(observed[0]));
        wire [34:0] raw = {dut.u_core.bp_pred_taken_o, dut.u_core.bp_pred_target_o,
                           dut.u_core.bp_pred_slot_o, dut.u_core.bp_pred_len32_o};
        always @(posedge clk) begin
            rvalid <= resetn && req;
            sampled <= resetn ? raw : '0;
        end
        always @(negedge clk) if ($time > 5) begin
            if (observed !== (mode==2 ? sampled : raw) || $isunknown(observed))
                $fatal(1,"BP observation mismatch mode %0d",mode);
            if (resetn && observed[34]) seen = 1;
        end
    end
    initial begin
        repeat (2) begin
            repeat (4) @(negedge clk);
            #1 resetn = 1;
            repeat (60) @(negedge clk);
            #1 resetn = 0;
        end
        if (!check_mode[0].seen || !check_mode[1].seen || !check_mode[2].seen)
            $fatal(1,"no predicted jump");
        $display("PASS bp export direct, registered and narrow bypass");
        $finish;
    end
endmodule
