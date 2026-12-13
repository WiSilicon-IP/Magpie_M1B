// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Include in the lockstep TB with M1B_STRESS. Sample pre-edge handshakes.
integer deny_cycles=0, hazard_cycles=0, redirects=0, outstanding_redirects=0;
integer data_max=0, fetch_max=0, dropped_pairs=0, load_replays=0;
integer i_pending=0;
always @(posedge clk) if (resetn) i_pending <= i_pending + (i_req ? 1 : 0) - (i_rvalid ? 1 : 0);
reg held=0;
reg [68:0] request;
always @(posedge clk) if (resetn) begin
    if (held && (!d_req || {d_addr,d_we,d_be,(d_we ? d_wdata : 32'b0)} !== request))
        $fatal(1, "changed data request while grant withheld");
    held <= d_req && !d_gnt_r;
    request <= {d_addr,d_we,d_be,(d_we ? d_wdata : 32'b0)};
    if (d_req && !d_gnt_r) deny_cycles <= deny_cycles + 1;
    if (`M1B_MAIN.x_hz) hazard_cycles <= hazard_cycles + 1;
    if (`M1B_MAIN.load_miss) load_replays <= load_replays + 1;
    if (`M1B_MAIN.x_redirect) begin
        redirects <= redirects + 1;
        if (i_pending > 0) outstanding_redirects <= outstanding_redirects + 1;
    end
    if (`M1B_MAIN.x_adv && `M1B_MAIN.y_valid && !`M1B_MAIN.y_advance)
        dropped_pairs <= dropped_pairs + 1;
    if (c_valid && c_pc == stop_pc)
        $display("STRESS %0d %0d %0d %0d %0d %0d %0d %0d", deny_cycles, hazard_cycles,
                 redirects, outstanding_redirects, data_max, fetch_max, dropped_pairs, load_replays);
end
