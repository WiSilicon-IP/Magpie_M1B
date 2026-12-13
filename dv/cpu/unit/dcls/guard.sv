// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Check the real storage/control bits of the request guard independently
// from the full-core observation vector campaign.
module guard_test #(parameter integer D=2)(input wire clk, output reg done);
    reg resetn=0, active=1, compare_en=1, divergence=0;
    reg req=0, checked_req=0, bus_gnt=0;
    reg [68:0] payload=0, checked_payload=0;
    wire cpu_gnt, bus_req, fault, blocked;
    wire [68:0] bus_payload;
    m1b_dcls_guard #(.OFFSET(D)) dut (.*);
    integer n, offers=0, faults=0;
    always @(posedge clk) if (bus_req && bus_gnt) offers <= offers+1;

    task start(input write_en);
        begin
            resetn=0; req=0; checked_req=0; bus_gnt=0;
            divergence=0; compare_en=1; active=1;
            @(negedge clk);
            resetn=1; req=1;
            payload={32'h10000004,write_en,write_en ? 4'hf : 4'h0,write_en ? 32'h1234 : 32'h0};
            checked_payload=payload;
            @(negedge clk);
        end
    endtask

    task expect_stop;
        begin
            bus_gnt=1;
            repeat (D+6) begin
                @(posedge clk);
                if (bus_req!==0 || cpu_gnt!==0) $fatal(1,"fault escaped D=%0d n=%0d",D,n);
            end
            @(negedge clk);
            if (blocked!==1) $fatal(1,"not blocked");
            faults=faults+1;
        end
    endtask

    initial begin
        done=0;
        @(negedge clk);
        // 69 payload, 3 state, 2 count and 2 parity bits.
        for (n=0;n<76;n=n+1) begin
            start(1);
            if (n<69) dut.saved[n]=~dut.saved[n];
            else if (n<72) dut.state[n-69]=~dut.state[n-69];
            else if (n<74) dut.remaining[n-72]=~dut.remaining[n-72];
            else if (n==74) dut.saved_parity=~dut.saved_parity;
            else dut.count_parity=~dut.count_parity;
            expect_stop();
        end
        // Change one aligned request field without relying on global mismatch.
        for (n=0;n<70;n=n+1) begin
            start(1);
            checked_req=(n!=69);
            if (n<69) checked_payload[n]=~checked_payload[n];
            expect_stop();
        end
        start(0); checked_req=1; divergence=1; expect_stop();
        start(0); checked_req=1; req=0; expect_stop();
        start(1); checked_req=1; payload[0]=~payload[0]; expect_stop();
        if (offers!=0 || faults!=149) $fatal(1,"fault totals");
        // Reset cancels an unverified write. Masked comparisons authorize nothing.
        start(1); checked_req=1;
        start(0); checked_req=1; compare_en=0; active=0;
        repeat (D+5) begin
            @(negedge clk);
            if (bus_req || cpu_gnt || blocked) $fatal(1,"bad masked state");
        end
        compare_en=1; active=1;
        repeat (D+2) @(negedge clk);
        if (bus_req!==1 || bus_payload!==payload) $fatal(1,"verified read missing");
        // A later unrelated mismatch cannot retract a valid held request.
        divergence=1;
        repeat (4) begin
            @(negedge clk);
            if (!bus_req || bus_payload!==payload || cpu_gnt) $fatal(1,"backpressure");
        end
        bus_gnt=1;
        @(negedge clk);
        repeat (5) begin
            if (bus_req || cpu_gnt || !blocked || offers!=1) $fatal(1,"duplicate");
            @(negedge clk);
        end
        $display("GUARD D=%0d blocked=%0d grants=%0d",D,faults,offers);
        done=1;
    end
endmodule
