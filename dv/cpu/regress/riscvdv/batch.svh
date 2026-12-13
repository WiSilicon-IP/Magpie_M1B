// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// One VCS process per batch. Load a fresh image and reset before each case.
integer manifest, count, rc;
reg finished = 0;
string folder;
initial begin
    manifest = $fopen("cases.txt","r");
    if (!manifest) $fatal(1,"missing case list");
    if ($fscanf(manifest, "%d", count) != 1 || count < 1) $fatal(1,"invalid batch size");
    repeat (count) begin
        @(negedge clk);
        resetn = 0;
        repeat (3) @(negedge clk);
        rc = $fscanf(manifest,"%d %h %h %s", seed, tohost, stop_pc, folder);
        if (rc != 4) $fatal(1,"invalid case");
        rng=seed;
        finished=0;
        commit_count=0; watchdog=0; host_seen=0;
        iq_h=0; iq_n=0; dq_h=0; dq_n=0;
        last_i_t=0; last_d_t=0;
        deny_cycles=0; hazard_cycles=0; redirects=0; outstanding_redirects=0;
        data_max=0; fetch_max=0; dropped_pairs=0; load_replays=0; held=0; i_pending=0;
        for (j=0;j<2048;j=j+1) memory[j]=0;
        $readmemh({folder,"/firmware.hex"},memory,0,2047);
        trace_fd=$fopen({folder,"/dut_commit.trace"},"w");
        if (!trace_fd) $fatal(1,"trace open failed");
        $fdisplay(trace_fd,"idx,pc,instr,rd,wdata");
        $display("START %0d",seed);
        $display("M1B_CORE ISSUE_WIDTH=%0d",ISSUE);
        repeat (3) @(negedge clk);
        resetn <= 1;
        wait(finished);
    end
    @(negedge clk);
    $display("BATCH PASS");
    $finish;
end
