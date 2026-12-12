// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
`include "def.vh"
module tb_counter;
    bit clk, resetn, retire, pair, undo, both, we;
    logic [11:0] addr;
    logic [31:0] data;
    logic [63:0] expected;
    bit inhibit;
    wire [63:0] count[0:1];
    for (genvar i=0; i<2; i++) begin : g
        csr #(.INSTRET_FAST(i)) dut(
            .clk(clk), .resetn(resetn), .instr_retired(retire), .retire_pair(pair),
            .instr_unretire(undo), .undo_pair(both), .csr_we(we), .csr_waddr(addr),
            .csr_wdata(data), .csr_op(`CSR_OP_W), .csr_old_val(0), .debug_csr_we(1'b0),
            .trap_enter(1'b0), .trap_exit(1'b0), .debug_halt_enter(1'b0));
        assign count[i] = dut.instret_cnt;
    end
    task automatic tick(input [3:0] action, input [11:0] wr, input [31:0] value);
        {retire,pair,undo,both}=action;
        addr=wr; we=wr!=0; data=value;
        if (!resetn) begin
            expected=0; inhibit=0;
        end else begin
            if (!inhibit) begin
                if (retire) expected=expected+1+pair;
                else if (undo) expected=expected-1-both;
            end
            case (addr)
                12'hb02: expected[31:0]=value;
                12'hb82: expected[63:32]=value;
                12'h320: inhibit=value[2];
            endcase
        end
        #2 clk=1; #2 clk=0;
        if (count[0]!==expected || count[1]!==expected)
            $fatal(1,"action=%h addr=%h expected=%h original=%h fast=%h",action,addr,expected,count[0],count[1]);
    endtask
    initial begin
        tick(0,0,0); resetn=1;
        for (int j=0;j<16;j++) begin
            for (int k=0;k<8;k++) begin
                tick(0,12'hb82,k[2] ? '1 : 0);
                tick(0,12'hb02,k[1] ? 32'hffff_fffe+k[0] : k[0]);
                tick(j,0,0);
            end
        end
        repeat (50000) begin
            case ($urandom_range(15))
                0: tick($urandom,12'h320,$urandom);
                1: tick($urandom,12'hb02,$urandom);
                2: tick($urandom,12'hb82,$urandom);
                default: tick($urandom,0,0);
            endcase
        end
        resetn=0; tick(15,12'hb02,'1);
        $display("PASS instret boundary=128 random=50000");
        $finish;
    end
endmodule
