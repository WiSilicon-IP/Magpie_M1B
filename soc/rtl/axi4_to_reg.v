// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
// Copyright (c) 2026 WiSilicon. All rights reserved.
// Magpie_M1B — see LICENSE for terms.
// =============================================================================
// axi4_to_reg.v -- AXI4 slave to simple register bus (Magpie_M1B baseline SoC)
// -----------------------------------------------------------------------------
// Register bus (same contract as the M1A clint/plic/soc memories):
//   reg_en=1, reg_wstrb==0 : read,  reg_rdata is combinational in that cycle
//   reg_en=1, reg_wstrb!=0 : write, committed on the next rising edge
// reg_en is a ONE-cycle pulse per AXI beat, so read side effects (e.g. PLIC
// claim) happen exactly once even if RREADY is held low.
//
// * One transaction at a time; AW and AR alternate (round-robin) when both wait.
// * 32-bit FIXED and INCR bursts are supported. WRAP, reserved bursts,
//   and sizes other than 2 return SLVERR without register
//   accesses. Rejected writes consume the burst; rejected reads return one
//   SLVERR per beat. The master must obey AXI burst and WLAST rules.
// * Write beat with WSTRB == 0 is accepted without a register access (an AXI
//   null write must not look like a read to the register bus).
// * reg_err sampled with each beat -> SLVERR (write: sticky over the burst).
// * Read beat costs 2 cycles (access, then RVALID with latched data);
//   write beat costs 1 cycle + B response.
// * READ_LATENCY=1 (synchronous-read memories, e.g. SRAM macros): reg_rdata is
//   sampled one cycle after the reg_en read pulse (reg_addr held stable);
//   reg_err is still sampled in the reg_en cycle. Read beat costs 3 cycles.
// * Optional slave handshakes (tie to 0 when unused; ECC memories use them):
//   reg_busy  : the slave cannot take a new access; reg_en is held off.
//   reg_rhold : READ_LATENCY=1 only, read data not valid yet in the data cycle.
//   reg_rerr  : READ_LATENCY=1 only, read data is bad -> SLVERR for this beat.
// =============================================================================
module axi4_to_reg #(
    parameter integer IDW = 5,
    parameter integer AW  = 32,
    parameter integer READ_LATENCY = 0   // 0: combinational reg_rdata, 1: next cycle
) (
    input  wire           clk,
    input  wire           rst_n,
    // AXI4 slave
    input  wire [IDW-1:0] s_axi_awid,
    input  wire [AW-1:0]  s_axi_awaddr,
    input  wire [7:0]     s_axi_awlen,
    input  wire [2:0]     s_axi_awsize,
    input  wire [1:0]     s_axi_awburst,
    input  wire           s_axi_awvalid,
    output reg            s_axi_awready,
    input  wire [31:0]    s_axi_wdata,
    input  wire [3:0]     s_axi_wstrb,
    input  wire           s_axi_wlast,
    input  wire           s_axi_wvalid,
    output reg            s_axi_wready,
    output reg  [IDW-1:0] s_axi_bid,
    output reg  [1:0]     s_axi_bresp,
    output reg            s_axi_bvalid,
    input  wire           s_axi_bready,
    input  wire [IDW-1:0] s_axi_arid,
    input  wire [AW-1:0]  s_axi_araddr,
    input  wire [7:0]     s_axi_arlen,
    input  wire [2:0]     s_axi_arsize,
    input  wire [1:0]     s_axi_arburst,
    input  wire           s_axi_arvalid,
    output reg            s_axi_arready,
    output reg  [IDW-1:0] s_axi_rid,
    output reg  [31:0]    s_axi_rdata,
    output reg  [1:0]     s_axi_rresp,
    output reg            s_axi_rlast,
    output reg            s_axi_rvalid,
    input  wire           s_axi_rready,
    // register bus
    output wire           reg_en,
    output wire [AW-1:0]  reg_addr,
    output wire [3:0]     reg_wstrb,
    output wire [31:0]    reg_wdata,
    input  wire [31:0]    reg_rdata,
    input  wire           reg_err,
    input  wire           reg_busy,
    input  wire           reg_rhold,
    input  wire           reg_rerr
);
    localparam [2:0] S_IDLE = 3'd0, S_WDATA = 3'd1, S_BRESP = 3'd2,
                     S_RACC = 3'd3, S_RRESP = 3'd4, S_RWAIT = 3'd5;

    reg [2:0]     state;
    reg [AW-1:0]  addr_q;
    reg [7:0]     cnt_q;       // beats remaining - 1
    reg [1:0]     burst_q;
    reg [IDW-1:0] id_q;
    reg           wr_err_q;
    reg           reject_q;
    reg           prefer_rd;   // round-robin between AW and AR

    wire w_hs = (state == S_WDATA) && s_axi_wvalid && !reg_busy;   // = wvalid && wready

    wire [AW-1:0] addr_next = (burst_q == 2'b00) ? addr_q :
                              {addr_q[AW-1:12], addr_q[11:0] + 12'd4};

    assign reg_en    = !reject_q && (((state == S_RACC) && !reg_busy) || (w_hs && (s_axi_wstrb != 4'b0000)));
    assign reg_addr  = addr_q;
    assign reg_wstrb = (state == S_WDATA) ? s_axi_wstrb : 4'b0000;
    assign reg_wdata = s_axi_wdata;

    always @(*) begin
        s_axi_awready = 1'b0;
        s_axi_arready = 1'b0;
        if (state == S_IDLE) begin
            if (s_axi_awvalid && (!s_axi_arvalid || !prefer_rd)) s_axi_awready = 1'b1;
            else if (s_axi_arvalid)                              s_axi_arready = 1'b1;
        end
        s_axi_wready = (state == S_WDATA) && !reg_busy;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= S_IDLE;
            addr_q       <= {AW{1'b0}};
            cnt_q        <= 8'd0;
            burst_q      <= 2'b01;
            id_q         <= {IDW{1'b0}};
            wr_err_q     <= 1'b0;
            reject_q     <= 1'b0;
            prefer_rd    <= 1'b0;
            s_axi_bvalid <= 1'b0;
            s_axi_bresp  <= 2'b00;
            s_axi_bid    <= {IDW{1'b0}};
            s_axi_rvalid <= 1'b0;
            s_axi_rdata  <= 32'h0;
            s_axi_rresp  <= 2'b00;
            s_axi_rlast  <= 1'b0;
            s_axi_rid    <= {IDW{1'b0}};
        end else begin
            case (state)
            S_IDLE: begin
                if (s_axi_awready) begin
                    addr_q    <= s_axi_awaddr;
                    cnt_q     <= s_axi_awlen;
                    burst_q   <= s_axi_awburst;
                    id_q      <= s_axi_awid;
                    wr_err_q  <= 1'b0;
                    reject_q <= (s_axi_awsize != 3'd2) || s_axi_awburst[1];
                    prefer_rd <= 1'b1;
                    state     <= S_WDATA;
                end else if (s_axi_arready) begin
                    addr_q    <= s_axi_araddr;
                    cnt_q     <= s_axi_arlen;
                    burst_q   <= s_axi_arburst;
                    id_q      <= s_axi_arid;
                    reject_q <= (s_axi_arsize != 3'd2) || s_axi_arburst[1];
                    prefer_rd <= 1'b0;
                    state     <= S_RACC;
                end
            end
            S_WDATA: if (w_hs) begin
                if ((s_axi_wstrb != 4'b0000) && reg_err) wr_err_q <= 1'b1;
                addr_q <= addr_next;
                cnt_q  <= cnt_q - 8'd1;
                if (s_axi_wlast || (cnt_q == 8'd0)) begin
                    s_axi_bvalid <= 1'b1;
                    s_axi_bid    <= id_q;
                    s_axi_bresp  <= (reject_q || wr_err_q || ((s_axi_wstrb != 4'b0000) && reg_err)) ? 2'b10 : 2'b00;
                    state        <= S_BRESP;
                end
            end
            S_BRESP: if (s_axi_bready) begin
                s_axi_bvalid <= 1'b0;
                state        <= S_IDLE;
            end
            S_RACC: if (!reg_busy) begin
                s_axi_rresp  <= (reject_q || reg_err) ? 2'b10 : 2'b00;
                s_axi_rlast  <= (cnt_q == 8'd0);
                s_axi_rid    <= id_q;
                if (READ_LATENCY == 0) begin
                    s_axi_rvalid <= 1'b1;
                    s_axi_rdata  <= reject_q ? 32'h0 : reg_rdata;
                    state        <= S_RRESP;
                end else begin
                    state        <= S_RWAIT;
                end
            end
            S_RWAIT: if (!reg_rhold || reject_q) begin   // READ_LATENCY=1: data cycle
                s_axi_rvalid <= 1'b1;
                s_axi_rdata  <= reject_q ? 32'h0 : reg_rdata;
                if (reg_rerr && !reject_q) s_axi_rresp <= 2'b10;
                state        <= S_RRESP;
            end
            S_RRESP: if (s_axi_rready) begin
                s_axi_rvalid <= 1'b0;
                if (cnt_q == 8'd0) begin
                    state <= S_IDLE;
                end else begin
                    addr_q <= addr_next;
                    cnt_q  <= cnt_q - 8'd1;
                    state  <= S_RACC;
                end
            end
            default: state <= S_IDLE;
            endcase
        end
    end
endmodule
