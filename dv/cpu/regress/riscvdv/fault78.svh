// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Independent response tags, queued with the matching memory data.
reg [1:0] iq_err[0:15], ierr78=0;
reg dq_err[0:15], derr78=0;
wire bad_data = d_addr>=32'h50000 && d_addr<32'h50010;
reg nmi78=0;
reg [31:0] div_pc, after_div;
integer nmis=0;
initial begin
    if (!$value$plusargs("nmi_div=%h",div_pc) ||
        !$value$plusargs("after_div=%h",after_div)) $fatal(1,"NMI symbols");
    wait(resetn);
    do @(negedge clk); while (!(`M1B_MAIN.x_valid && `M1B_MAIN.x_pc==div_pc && `M1B_MAIN.div_started));
    repeat (seed%20) @(negedge clk);
    if (`M1B_MAIN.u_div.state!==1 || `M1B_MAIN.u_csr.mstatus_mie!==0) $fatal(1,"NMI injection");
    nmi78=1;
    @(negedge clk); nmi78=0;
    wait(nmis==1);
    @(negedge clk);
    if (!`M1B_MAIN.u_csr.nmi_mask_q) $fatal(1,"missing NMI mask");
    nmi78=1;
    @(negedge clk); nmi78=0;
end
always @(posedge clk) if (resetn) begin
    if (t_valid && t_cause==32'h80000010) begin
        if (t_pc!==after_div || `M1B_MAIN.u_csr.nmi_mask_q || `M1B_MAIN.x_adv) $fatal(1,"NMI boundary %h",t_pc);
        nmis <= nmis+1;
        $display("NMI %08x",t_pc);
    end
    if (`M1B_MAIN.w_berr) $display("WERR %08x %0d",`M1B_MAIN.w_addr,`M1B_MAIN.u_div.state);
    if (d_req && d_gnt_r && bad_data) $display("BADREQ %08x %0d",d_addr,d_we);
    if (c_valid && c_pc==stop_pc && nmis!=2) $fatal(1,"NMI count");
end
