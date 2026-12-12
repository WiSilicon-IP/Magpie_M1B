// SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
#include "Vm1b_fetch64.h"
#include <algorithm>
#include <cstdint>
#include <deque>
#include <iostream>
#include <random>
#include <stdexcept>

static Vm1b_fetch64 d;
static unsigned cycle;
static void check(bool ok) {
    if (!ok) throw std::runtime_error("fetch64 mismatch at cycle " + std::to_string(cycle));
}
static void tick() {
    d.clk=1; d.eval(); d.clk=0; d.eval(); ++cycle;
}
static void directed() {
    d.resetn=0; d.flush=0; d.cmd_valid=0; d.rvalid=0; d.gnt=0; d.take_count=0;
    tick(); d.resetn=1;
    // Predicted 32-bit instruction at +6, followed by its sequential tail.
    d.cmd_pc=3; d.cmd_pred_taken=1; d.cmd_pred_len32=1; d.cmd_pred_slot=3;
    d.cmd_pred_target=0x204; d.cmd_valid=1; d.cmd_tail=0; d.gnt=1; tick();
    d.cmd_pc=4; d.cmd_tail=1; d.cmd_pred_taken=0;
    d.rvalid=1; d.rerr = 0; d.rdata=0x0093000000000000ULL; tick();
    d.cmd_valid=0; d.rerr = 0; d.rdata=0x1234; tick();
    d.rvalid=0; d.eval();
    check(d.out_valid==1 && d.out_pc0==6 && d.out_raw0==0x12340093 &&
          d.out_pred_taken==1 && d.out_pred_target0==0x204 && !d.out_bad_span);
    d.take_count=1; tick(); check(!d.out_valid);
    d.cmd_tail=0; d.cmd_pred_len32=0;
    d.flush=1; tick(); d.flush=0;
}
struct Block { uint32_t pc; uint64_t bits; bool dead; };
static void random_test(unsigned width) {
    std::mt19937 rng(1024+width);
    std::deque<Block> reads, queue;
    unsigned consumed=0, discarded=0, blocked=0, paired=0, simultaneous=0;
    uint32_t pc=0;
    // Each block holds two different 32-bit instructions. The independent
    // aligner test exercises mixed compressed streams and stale predictions.
    for (unsigned i=0; i<50050; ++i) {
        bool drain=i>=50000;
        d.flush=!drain && (rng()%19==0);
        d.cmd_valid=!drain;
        d.cmd_pc=pc>>1; d.gnt=rng()%4!=0;
        d.rvalid=!reads.empty() && (drain || rng()%4!=0);
        d.rerr = 0; d.rdata=reads.empty()?0:reads.front().bits;
        d.take_count=drain?width:rng()%(width+1);
        d.eval();
        const bool send=d.cmd_valid && !d.flush && reads.size()+queue.size()<4;
        check(d.req==send && (!send || d.addr==pc));
        check((d.cmd_valid && d.cmd_ready)==(send && d.gnt));
        blocked+=!send && d.cmd_valid && !d.flush;
        if (d.flush) {
            simultaneous+=d.rvalid;
            queue.clear(); for(auto& r:reads) r.dead=true;
        }
        check(d.out_bad_span==0);
        if (queue.empty()) check(d.out_valid==0);
        else {
            auto& b=queue.front();
            bool both=(b.pc & 4)==0;
            check(d.out_valid==(both?3:1) && d.out_pc0==b.pc &&
                  d.out_raw0==uint32_t(b.bits) && !(d.out_is16 & d.out_valid));
            if (both) check(d.out_pc1==b.pc+4 && d.out_raw1==uint32_t(b.bits>>32));
            unsigned count=std::min<unsigned>(d.take_count,both?2:1);
            consumed+=count; paired+=count==2;
            if (count && both && count==1) { b.pc+=4; b.bits>>=32; }
            else if (count) queue.pop_front();
        }
        if (d.rvalid) {
            if (!reads.front().dead) queue.push_back(reads.front());
            else ++discarded;
            reads.pop_front();
        }
        if (send && d.gnt) {
            uint64_t bits=(uint64_t(rng())<<32)|rng()|0x300000003ULL;
            reads.push_back({pc,bits,false}); pc+=8;
        }
        if (d.flush) pc=(rng() & 0x00fffff8);
        tick();
    }
    check(reads.empty() && queue.empty() && !d.out_valid && consumed>5000 &&
          discarded>500 && blocked>500 && simultaneous>100 && (width==1?paired==0:paired>500));
    std::cout<<"PASS width="<<width<<" taken="<<consumed<<" pairs="<<paired
             <<" stale="<<discarded<<" full="<<blocked<<" flush_with_response="<<simultaneous<<"\n";
}
int main() { directed(); random_test(1); random_test(2); d.final(); }
