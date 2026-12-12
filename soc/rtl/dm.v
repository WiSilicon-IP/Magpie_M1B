// rtl/debug/dm.v — a first-party design RISC-V Debug Module (Phase 7b-1, ADR-0025).
// Adapted for Magpie_M1 ADR-0021 Slice A:
//   - RV32 abstract register access (aarsize=2) with data0..1.
//   - DMI-direct 7-bit address / 32-bit data.
//   - Single hart, no program buffer; 32-bit system-bus access.
//
// Original first-party source:
//   rtl/debug/dm.v
//
// Clean-room basis in original: riscv-debug-spec v0.13.2 ratified.
//
// AUTH (ASIL B plan R13/R14, HSR: HSR-DBG-01, HSR-DBG-02). AUTH = 0 (default):
// the auth_* / sba_en_i inputs are ignored and the DM behaves exactly as before.
// AUTH = 1: authentication comes from soc_sec. While auth_ok_i = 0 the DM is
// unauthenticated (dmstatus.authenticated = 0): every DMI write is dropped
// except dmcontrol.dmactive and authdata, every read except dmstatus,
// dmcontrol and authdata returns 0, and halt/resume/ndmreset/abstract access
// are forced off. System-bus access needs sba_en_i (sbcs.sbasize reads 0 and
// no access starts without it). authdata (0x30) writes go to soc_sec while
// dmactive = 1; authbusy_i is reported in dmstatus.authbusy.

`default_nettype none

module dm #(
    parameter AUTH = 0
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        sys_rst_n,

    input  wire        dmi_req_en,
    input  wire [6:0]  dmi_req_addr,
    input  wire        dmi_req_write,
    input  wire [31:0] dmi_req_data,
    output wire [31:0] dmi_resp_data,
    output wire [1:0]  dmi_resp_op,

    output wire        halt_req,
    output wire        resume_req,
    output wire        ndmreset,
    input  wire        hart_halted,
    input  wire        hart_havereset,

    output wire        acc_en,
    output wire        acc_write,
    output wire [15:0] acc_regno,
    output wire [31:0] acc_wdata,
    input  wire [31:0] acc_rdata,
    input  wire        acc_err,

    output wire [31:0] sba_awaddr, output wire sba_awvalid, input wire sba_awready,
    output wire [31:0] sba_wdata, output wire [3:0] sba_wstrb,
    output wire sba_wvalid, input wire sba_wready,
    input wire [1:0] sba_bresp, input wire sba_bvalid, output wire sba_bready,
    output wire [31:0] sba_araddr, output wire sba_arvalid, input wire sba_arready,
    input wire [31:0] sba_rdata, input wire [1:0] sba_rresp,
    input wire sba_rvalid, output wire sba_rready,
    output wire sba_busy,

    output wire [63:0] dmi_reads,
    output wire [63:0] dmi_writes,

    // authentication (AUTH = 1 only; ignored when AUTH = 0)
    input  wire        auth_ok_i,
    input  wire        authbusy_i,
    input  wire        sba_en_i,
    output wire        authdata_we_o,
    output wire [31:0] authdata_wdata_o,
    input  wire [31:0] authdata_rdata_i
);
    localparam [6:0] ADDR_DATA0      = 7'h04;
    localparam [6:0] ADDR_DATA1      = 7'h05;
    localparam [6:0] ADDR_DMCONTROL  = 7'h10;
    localparam [6:0] ADDR_DMSTATUS   = 7'h11;
    localparam [6:0] ADDR_HARTINFO   = 7'h12;
    localparam [6:0] ADDR_ABSTRACTCS = 7'h16;
    localparam [6:0] ADDR_COMMAND    = 7'h17;
    localparam [6:0] ADDR_SBCS = 7'h38, ADDR_SBADDRESS0 = 7'h39, ADDR_SBDATA0 = 7'h3c;
    localparam [6:0] ADDR_NEXTDM     = 7'h1d;

    localparam [1:0] OP_SUCCESS = 2'd0;

    reg dmcontrol_haltreq_r;
    reg dmcontrol_resumereq_r;
    reg dmcontrol_ndmreset_r;
    reg dmcontrol_dmactive_r;
    reg havereset_latch_r;
    reg resumeack_latch_r;
    reg resume_pending_r;

    reg [31:0] data0_r;
    reg [31:0] data1_r;

    reg [2:0] abstractcs_cmderr_r;
    reg       abstractcs_busy_r;
    reg [31:0] command_r;

    localparam [1:0] AC_IDLE = 2'd0;
    localparam [1:0] AC_RUN  = 2'd1;
    reg [1:0]  ac_state_r;
    reg        ac_write_r;
    reg [15:0] ac_regno_r;
    reg [31:0] ac_wdata_r;

    reg [63:0] dmi_reads_r;
    reg [63:0] dmi_writes_r;

    localparam [6:0] ADDR_AUTHDATA   = 7'h30;

    // ---- authentication gate (constant-true when AUTH = 0)
    wire authed = (AUTH == 0) ? 1'b1 : auth_ok_i;
    wire sba_ok = (AUTH == 0) ? 1'b1 : sba_en_i;
    wire auth_visible = (dmi_req_addr == ADDR_DMCONTROL) || (dmi_req_addr == ADDR_DMSTATUS) ||
                        (dmi_req_addr == ADDR_AUTHDATA);
    wire dmi_en = dmi_req_en && (authed || dmi_req_addr == ADDR_DMCONTROL);
    wire [31:0] dmi_wd = authed ? dmi_req_data : {31'd0, dmi_req_data[0]};
    assign authdata_we_o    = (AUTH != 0) && dmi_req_en && dmi_req_write &&
                              dmi_req_addr == ADDR_AUTHDATA && dmcontrol_dmactive_r;
    assign authdata_wdata_o = dmi_req_data;

    assign dmi_reads  = dmi_reads_r;
    assign dmi_writes = dmi_writes_r;

    assign halt_req   = dmcontrol_haltreq_r   & dmcontrol_dmactive_r & sys_rst_n & authed;
    assign resume_req = dmcontrol_resumereq_r & dmcontrol_dmactive_r & sys_rst_n & authed;
    assign ndmreset   = dmcontrol_ndmreset_r  & dmcontrol_dmactive_r & authed;

    assign acc_en     = (ac_state_r == AC_RUN) & sys_rst_n & authed;
    assign acc_write  = ac_write_r;
    assign acc_regno  = ac_regno_r;
    assign acc_wdata  = ac_wdata_r;

    wire [31:0] dmcontrol_read =
          {dmcontrol_haltreq_r, 1'b0, 1'b0, 1'b0,
           2'd0, 1'b0, 1'b0, 10'd0, 5'd0, 1'b0, 4'd0, 1'b0, 1'b0,
           dmcontrol_ndmreset_r, dmcontrol_dmactive_r};

    wire [31:0] dmstatus_read = {
        9'd0, 1'b0, 2'd0,
        havereset_latch_r, havereset_latch_r,
        resumeack_latch_r, resumeack_latch_r,
        1'b0, 1'b0, ~sys_rst_n, ~sys_rst_n,
        (sys_rst_n & ~hart_halted), (sys_rst_n & ~hart_halted),
        (sys_rst_n & hart_halted), (sys_rst_n & hart_halted),
        authed, ((AUTH != 0) & authbusy_i), 1'b0, 1'b0, 4'd2
    };

    wire [31:0] hartinfo_read = {
        8'd0, 4'd1, 3'd0, 1'b0, 4'd2, 12'h7B0
    };

    wire [31:0] abstractcs_read = {
        3'd0, 5'd0, 11'd0, abstractcs_busy_r, 1'b0,
        abstractcs_cmderr_r, 4'd0, 4'd2
    };

    // SBA state and transaction payload are separated: disabling the DM
    // resets the visible registers but does not withdraw an AXI transaction.
    reg [31:0] sbaddress_r, sbdata_r;
    reg [2:0] sbaccess_r, sberror_r;
    reg sbreadonaddr_r, sbreadondata_r, sbautoincrement_r, sbbusyerror_r;
    reg [2:0] sbstate_r;
    localparam [2:0] SB_IDLE=0, SB_READ_ADDR=1, SB_READ_RESP=2,
                     SB_WRITE=3, SB_WRITE_RESP=4;
    reg [31:0] sbtxn_addr_r, sbtxn_data_r;
    reg [2:0] sbtxn_size_r;
    reg sbaw_done_r, sbw_done_r, sbdrop_r;
    wire sbactive = sbstate_r != SB_IDLE;
    wire sbdisable = !dmcontrol_dmactive_r ||
        (dmi_en && dmi_req_write && dmi_req_addr == ADDR_DMCONTROL && !dmi_wd[0]);
    wire [31:0] sbcs_read = {3'd1, 6'd0, sbbusyerror_r, (sbactive && dmcontrol_dmactive_r),
        sbreadonaddr_r, sbaccess_r, sbautoincrement_r, sbreadondata_r,
        sberror_r, (sba_ok ? 7'd32 : 7'd0), 2'b00, (sba_ok ? 3'b111 : 3'b000)};
    assign sba_busy = sbactive;
    assign sba_awaddr = {sbtxn_addr_r[31:2],2'b00};
    assign sba_araddr = {sbtxn_addr_r[31:2],2'b00};
    assign sba_awvalid = (sbstate_r == SB_WRITE) && !sbaw_done_r;
    assign sba_wvalid = (sbstate_r == SB_WRITE) && !sbw_done_r;
    assign sba_wdata = sbtxn_data_r << (8 * sbtxn_addr_r[1:0]);
    assign sba_wstrb = (sbtxn_size_r == 0 ? 4'b0001 :
                         sbtxn_size_r == 1 ? 4'b0011 : 4'b1111) << sbtxn_addr_r[1:0];
    assign sba_bready = sbstate_r == SB_WRITE_RESP;
    assign sba_arvalid = sbstate_r == SB_READ_ADDR;
    assign sba_rready = sbstate_r == SB_READ_RESP;

    wire sb_addr_write = dmi_en && dmi_req_write && dmi_req_addr == ADDR_SBADDRESS0;
    wire sb_data_write = dmi_en && dmi_req_write && dmi_req_addr == ADDR_SBDATA0;
    wire sb_data_read  = dmi_en && !dmi_req_write && dmi_req_addr == ADDR_SBDATA0;
    wire sb_start = sba_ok && ((sb_addr_write && sbreadonaddr_r) || sb_data_write ||
                    (sb_data_read && sbreadondata_r));
    wire [31:0] sb_start_addr = sb_addr_write ? dmi_wd : sbaddress_r;
    wire sb_bad_align = (sbaccess_r == 1 && sb_start_addr[0]) ||
                        (sbaccess_r == 2 && |sb_start_addr[1:0]);
    wire [31:0] sb_shifted_read = sba_rdata >> (8 * sbtxn_addr_r[1:0]);
    always @(posedge clk) begin
        if (rst) begin
            sbstate_r <= SB_IDLE;
            sbtxn_addr_r <= 0; sbtxn_data_r <= 0; sbtxn_size_r <= 0;
            sbaw_done_r <= 0; sbw_done_r <= 0; sbdrop_r <= 0;
        end else begin
            if (sbdisable && sbactive) sbdrop_r <= 1'b1;
            case (sbstate_r)
                SB_READ_ADDR: if (sba_arready) sbstate_r <= SB_READ_RESP;
                SB_READ_RESP: if (sba_rvalid) sbstate_r <= SB_IDLE;
                SB_WRITE: begin
                    if (sba_awready && sba_awvalid) sbaw_done_r <= 1'b1;
                    if (sba_wready && sba_wvalid) sbw_done_r <= 1'b1;
                    if ((sbaw_done_r || (sba_awready && sba_awvalid)) &&
                        (sbw_done_r || (sba_wready && sba_wvalid))) sbstate_r <= SB_WRITE_RESP;
                end
                SB_WRITE_RESP: if (sba_bvalid) sbstate_r <= SB_IDLE;
                default: ;
            endcase
            if (!sbdisable && !sbactive && !sberror_r && !sbbusyerror_r && sb_start &&
                sbaccess_r <= 2 && !sb_bad_align && !dmcontrol_ndmreset_r && sys_rst_n) begin
                sbtxn_addr_r <= sb_start_addr;
                sbtxn_data_r <= dmi_wd;
                sbtxn_size_r <= sbaccess_r;
                sbaw_done_r <= 0; sbw_done_r <= 0; sbdrop_r <= 0;
                sbstate_r <= sb_data_write ? SB_WRITE : SB_READ_ADDR;
            end
        end
    end
    always @(posedge clk) begin
        if (rst || sbdisable) begin
            sbaddress_r <= 0; sbdata_r <= 0; sbaccess_r <= 2; sberror_r <= 0;
            sbreadonaddr_r <= 0; sbreadondata_r <= 0; sbautoincrement_r <= 0; sbbusyerror_r <= 0;
        end else begin
            if (dmi_en && dmi_req_write && dmi_req_addr == ADDR_SBCS && !sbactive) begin
                sbreadonaddr_r <= dmi_wd[20]; sbaccess_r <= dmi_wd[19:17];
                sbautoincrement_r <= dmi_wd[16]; sbreadondata_r <= dmi_wd[15];
                sbbusyerror_r <= sbbusyerror_r & ~dmi_wd[22];
                sberror_r <= sberror_r & ~dmi_wd[14:12];
            end
            if (sbactive && (sb_addr_write || sb_data_write || sb_data_read)) sbbusyerror_r <= 1'b1;
            if (!sbactive && sb_addr_write) sbaddress_r <= dmi_wd;
            if (!sbactive && !sberror_r && !sbbusyerror_r) begin
                if (sb_data_write) sbdata_r <= dmi_wd;
                if (sb_start) begin
                    if (dmcontrol_ndmreset_r || !sys_rst_n) sberror_r <= 7;
                    else if (sbaccess_r > 2) sberror_r <= 4;
                    else if (sb_bad_align) sberror_r <= 3;
                end
            end
            if (!sbdrop_r && ((sbstate_r == SB_READ_RESP && sba_rvalid) ||
                              (sbstate_r == SB_WRITE_RESP && sba_bvalid))) begin
                if ((sbstate_r == SB_READ_RESP && sba_rresp[1]) ||
                    (sbstate_r == SB_WRITE_RESP && sba_bresp[1])) sberror_r <= 2;
                else begin
                    if (sbstate_r == SB_READ_RESP)
                        sbdata_r <= sbtxn_size_r == 0 ? {24'b0,sb_shifted_read[7:0]} :
                                    sbtxn_size_r == 1 ? {16'b0,sb_shifted_read[15:0]} : sb_shifted_read;
                    if (sbautoincrement_r) sbaddress_r <= sbtxn_addr_r + (32'd1 << sbtxn_size_r);
                end
            end
        end
    end

    reg [31:0] dmi_read_data;
    always @* begin
        case (dmi_req_addr)
            ADDR_DATA0:      dmi_read_data = data0_r;
            ADDR_DATA1:      dmi_read_data = data1_r;
            ADDR_DMCONTROL:  dmi_read_data = dmcontrol_read;
            ADDR_DMSTATUS:   dmi_read_data = dmstatus_read;
            ADDR_HARTINFO:   dmi_read_data = hartinfo_read;
            ADDR_ABSTRACTCS: dmi_read_data = abstractcs_read;
            ADDR_COMMAND:    dmi_read_data = command_r;
            ADDR_SBCS:       dmi_read_data = sbcs_read;
            ADDR_SBADDRESS0: dmi_read_data = sbaddress_r;
            ADDR_SBDATA0:    dmi_read_data = sbdata_r;
            ADDR_NEXTDM:     dmi_read_data = 32'd0;
            ADDR_AUTHDATA:   dmi_read_data = (AUTH != 0) ? authdata_rdata_i : 32'd0;
            default:         dmi_read_data = 32'd0;
        endcase
    end

    assign dmi_resp_data = (authed || auth_visible) ? dmi_read_data : 32'd0;
    assign dmi_resp_op   = OP_SUCCESS;

    always @(posedge clk) begin
        if (rst) begin
            dmcontrol_haltreq_r   <= 1'b0;
            dmcontrol_resumereq_r <= 1'b0;
            dmcontrol_ndmreset_r  <= 1'b0;
            dmcontrol_dmactive_r  <= 1'b0;
            havereset_latch_r     <= 1'b0;
            resumeack_latch_r     <= 1'b0;
            resume_pending_r      <= 1'b0;
            data0_r               <= 32'd0;
            data1_r               <= 32'd0;
            abstractcs_cmderr_r   <= 3'd0;
            abstractcs_busy_r     <= 1'b0;
            command_r             <= 32'd0;
            ac_state_r            <= AC_IDLE;
            ac_write_r            <= 1'b0;
            ac_regno_r            <= 16'd0;
            ac_wdata_r            <= 32'd0;
            dmi_reads_r           <= 64'd0;
            dmi_writes_r          <= 64'd0;
        end else begin
            if (hart_havereset)
                havereset_latch_r <= 1'b1;
            dmcontrol_resumereq_r <= 1'b0;
            if (sys_rst_n && resume_pending_r && !hart_halted) begin
                resumeack_latch_r <= 1'b1;
                resume_pending_r  <= 1'b0;
            end

            if (sys_rst_n && ac_state_r == AC_RUN) begin
                if (acc_err) begin
                    abstractcs_cmderr_r <= 3'd2;
                end else if (!ac_write_r) begin
                    data0_r <= acc_rdata;
                    data1_r <= 32'd0;
                end
                abstractcs_busy_r <= 1'b0;
                ac_state_r        <= AC_IDLE;
            end

            if (dmi_en) begin
                if (dmi_req_write) begin
                    dmi_writes_r <= dmi_writes_r + 64'd1;
                    case (dmi_req_addr)
                        ADDR_DATA0: data0_r <= dmi_wd;
                        ADDR_DATA1: data1_r <= dmi_wd;
                        ADDR_DMCONTROL: begin
                            dmcontrol_haltreq_r   <= dmi_wd[31];
                            dmcontrol_resumereq_r <= dmi_wd[30] && !dmi_wd[31];
                            if (dmi_wd[30] && !dmi_wd[31]) begin
                                resume_pending_r <= 1'b1;
                                resumeack_latch_r <= 1'b0;
                            end
                            dmcontrol_ndmreset_r  <= dmi_wd[1];
                            dmcontrol_dmactive_r  <= dmi_wd[0];
                            if (dmi_wd[28])
                                havereset_latch_r <= 1'b0;
                        end
                        ADDR_ABSTRACTCS: begin
                            if (dmi_wd[10:8] != 3'd0)
                                abstractcs_cmderr_r <= abstractcs_cmderr_r & ~dmi_wd[10:8];
                        end
                        ADDR_COMMAND: begin
                            command_r <= dmi_wd;
                            if (abstractcs_cmderr_r != 3'd0) begin
                            end else if (dmi_wd[31:24] != 8'd0) begin
                                abstractcs_cmderr_r <= 3'd2;
                            end else if (dmi_wd[18] || dmi_wd[22:20] != 3'd2) begin
                                abstractcs_cmderr_r <= 3'd2;
                            end else if (dmi_wd[17] == 1'b0) begin
                            end else if (!hart_halted) begin
                                abstractcs_cmderr_r <= 3'd4;
                            end else begin
                                ac_write_r <= dmi_wd[16];
                                ac_regno_r <= dmi_wd[15:0];
                                ac_wdata_r <= data0_r;
                                ac_state_r <= AC_RUN;
                                abstractcs_busy_r <= 1'b1;
                            end
                        end
                        default: ;
                    endcase
                end else begin
                    dmi_reads_r <= dmi_reads_r + 64'd1;
                end
            end
            // dmactive holds all DM state in reset. Only its bit is writable
            // while inactive, including on the write which enables the DM.
            if (!dmcontrol_dmactive_r ||
                (dmi_en && dmi_req_write && dmi_req_addr == ADDR_DMCONTROL && !dmi_wd[0])) begin
                dmcontrol_haltreq_r   <= 1'b0;
                dmcontrol_resumereq_r <= 1'b0;
                dmcontrol_ndmreset_r  <= 1'b0;
                havereset_latch_r     <= 1'b0;
                resumeack_latch_r     <= 1'b0;
                resume_pending_r      <= 1'b0;
                data0_r               <= 32'd0;
                data1_r               <= 32'd0;
                abstractcs_cmderr_r   <= 3'd0;
                abstractcs_busy_r     <= 1'b0;
                command_r             <= 32'd0;
                ac_state_r            <= AC_IDLE;
                ac_write_r            <= 1'b0;
                ac_regno_r            <= 16'd0;
                ac_wdata_r            <= 32'd0;
            end
            // The DM survives system reset; discard every handshake whose hart
            // endpoint is being reset. DMI and ndmreset remain accessible.
            if (!sys_rst_n && dmcontrol_dmactive_r &&
                !(dmi_en && dmi_req_write && dmi_req_addr == ADDR_DMCONTROL && !dmi_wd[0])) begin
                dmcontrol_haltreq_r   <= 1'b0;
                dmcontrol_resumereq_r <= 1'b0;
                resume_pending_r      <= 1'b0;
                resumeack_latch_r     <= 1'b0;
                havereset_latch_r     <= 1'b1;
                ac_state_r            <= AC_IDLE;
                abstractcs_busy_r     <= 1'b0;
                if ((abstractcs_busy_r ||
                     (dmi_en && dmi_req_write && dmi_req_addr == ADDR_COMMAND)) &&
                    abstractcs_cmderr_r == 3'd0)
                    abstractcs_cmderr_r <= 3'd4; // halt/resume: hart unavailable
            end
        end
    end
endmodule

`default_nettype wire
