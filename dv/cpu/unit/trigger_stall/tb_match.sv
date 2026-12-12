// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
`include "def.vh"
// Same configuration and transactions, conventional sum versus early compare.
module tb_match;
    bit clk, resetn, valid, cancel, load, store, we, fire;
    bit [1:0] index;
    bit [2:0] size;
    bit [11:0] regno;
    bit [31:0] base, offset, data, target2, target3;
    wire [31:0] sum=base+offset;
    wire [1:0] hit, ld, st, idx[0:1];
    wire [3:0] suppressed[0:1];
    wire [31:0] readback[0:1];
    int hits, fired, conflicts;
    for (genvar i=0;i<2;i++) begin : g
        trigger #(.TRIGGER_EARLY(i)) dut(
            .clk(clk),.resetn(resetn),.csr_we(we),.csr_waddr(regno),.csr_wdata(data),
            .csr_raddr(regno),.csr_rdata(readback[i]),.debug_csr_we(1'b0),
            .debug_csr_raddr(12'b0),.debug_csr_waddr(12'b0),.debug_csr_wdata(0),
            .ex_valid(1'b0),.ex_pc(0),.ex_is_16bit(1'b0),
            .mem_valid(valid),.mem_cancel(cancel),.mem_is_load(load),.mem_is_store(store),
            .mem_size(size),.mem_addr(i ? base : sum),.mem_offset(offset),
            .mem_trigger_hit(hit[i]),.mem_trigger_idx(idx[i]),
            .mem_trigger_is_load(ld[i]),.mem_trigger_is_store(st[i]),
            .fire_valid(fire),.fire_idx(index));
        assign suppressed[i]=dut.suppress_r;
    end
    task automatic tick;
        #2 clk=1; #2 clk=0; #1;
        if (suppressed[0]!==suppressed[1] || readback[0]!==readback[1])
            $fatal(1,"trigger state mismatch");
    endtask
    task automatic put(input [11:0] a,input [31:0] d);
        regno=a; data=d; we=1; tick(); we=0;
    endtask
    initial begin
        tick(); resetn=1;
        for (int j=0;j<256;j++) begin
            valid=0; fire=0;
            target2=$urandom;
            target3=j%4==0 ? target2 : $urandom;
            put(`CSR_TSELECT,2); put(`CSR_TDATA2,target2);
            put(`CSR_TDATA1,32'h60001043 | ((j%4)<<16));
            put(`CSR_TSELECT,3); put(`CSR_TDATA2,target3);
            put(`CSR_TDATA1,32'h60001043);
            for (int k=0;k<128;k++) begin
                base=$urandom;
                case (k%4)
                    0: offset=target2-base;
                    1: offset=target3-base;
                    2: offset=(target2-base) ^ (32'd1 << (k/4));
                    3: offset=$urandom;
                endcase
                valid=k%7!=0; cancel=k%11==0;
                {load,store}=$urandom_range(3,1); size=$urandom_range(3,1);
                #1;
                if ((^{hit,ld,st,idx[0],idx[1]}===1'bx) ||
                    {hit[0],ld[0],st[0],idx[0]}!=={hit[1],ld[1],st[1],idx[1]})
                    $fatal(1,"match mismatch at %h + %h",base,offset);
                if (hit[1]) hits++;
                if (valid && sum==target2 && target2==target3 &&
                    suppressed[0][3:2]==0 && j%4==0) begin
                    if (!hit[1] || idx[1]!=2) $fatal(1,"slot priority");
                    conflicts++;
                end
                fire=hit[0] && !cancel && k%3!=0;
                index=idx[0];
                if (fire) fired++;
                tick();
            end
        end
        if (hits<1000 || fired<500 || conflicts<50) $fatal(1,"coverage");
        $display("PASS match cycles=32768 hits=%0d fired=%0d conflicts=%0d",hits,fired,conflicts);
        $finish;
    end
endmodule
