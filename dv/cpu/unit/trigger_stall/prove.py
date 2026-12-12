# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Prove local combinational identities using the actual RTL expressions."""
from pathlib import Path
import re
import subprocess
import sys

out = Path(sys.argv[1]).resolve()
out.mkdir(parents=True, exist_ok=True)
rtl = Path(__file__).resolve().parents[4] / 'rtl'
core = (rtl / 'core.v').read_text()
trigger = (rtl / 'trigger.v').read_text()


def extract(pattern, text=core):
    found = re.findall(pattern, text, re.S)
    if len(found) != 1:
        raise ValueError(pattern)
    return found[0]


function = extract(r'function automatic addr_match;.*?endfunction', trigger)
equations = '\n'.join(extract(r'\b' + name + r'\s*=.*?;') for name in
                      ['wire w_free', 'assign x_trap', 'wire block_advance',
                       'assign x_adv', 'wire x_blocked'])
for name in ("idu.v", "def.vh", "alu.v"):
    (out / name).write_bytes((rtl / name).read_bytes())
design = f"""
`include "def.vh"
module check_addr(input [31:0] a,b,t, output ok);
    localparam TRIGGER_EARLY=1;
    {function}
    wire [31:0] sum;
    alu adder(.op_a(a),.op_b(b),.alu_op(`ALU_ADD),.result(sum));
    assign ok=addr_match(a,b,t)==(sum==t);
endmodule
module check_decode(input [31:0] instr, output ok);
    wire [1:0] valid;
    for (genvar i=0;i<2;i=i+1) begin
        wire load,store,amo,use_imm;
        wire [3:0] op;
        idu #(.RV32A(i)) decoder(.instr(instr),.alu_op(op),.alu_b_use_imm(use_imm),
            .is_load(load),.is_store(store),.is_amo(amo));
        assign valid[i]=!(load || store || amo) || (use_imm && op==`ALU_ADD);
    end
    assign ok=&valid;
endmodule
module check_stall(input x_valid,x_stall,x_irq,x_exc,x_dbg_req,x_mem_issued,
                         w_valid,w_done,w_berr, output ok);
    wire [1:0] advance,blocked;
    for (genvar i=0;i<2;i=i+1) begin
        localparam STALL_PARALLEL=i;
        wire x_adv,x_trap;
        {equations}
        assign advance[i]=x_adv;
        assign blocked[i]=x_blocked;
    end
    assign ok=(advance[0]==advance[1]) && (blocked[0]==blocked[1]);
endmodule
"""
(out / 'checks.v').write_text(design)
for top in ('check_addr', 'check_decode', 'check_stall'):
    with (out / (top + '.log')).open('w') as log:
        subprocess.run(['yosys', '-p',
                        f'read_verilog -sv idu.v alu.v checks.v; '
                        f'prep -top {top} -flatten; memory_map; opt; '
                        'sat -verify -prove ok 1 -show-inputs'],
                       cwd=out, stdout=log, check=True)
    print('PASS', top)
