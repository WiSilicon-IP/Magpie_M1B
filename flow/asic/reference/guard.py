# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Restore explicit synchronous reset at the D pin of binary counters.
Targets are non-inverted Q registers with synchronous reset per M1B RTL.
No changes to scan pins or clock enables. Fail on unexpected mapping.
"""
import re,sys
from pathlib import Path

def guard(s,vt):
    if 'sync_d_' in s or 'guard_resetn_' in s or 'md_resetn_buf' in s:
        raise ValueError('reserved names already present')
    if 'SDF' not in s or ('BWP40P140LVT' in s) != bool(vt):
        raise ValueError('expected a matching 28nm scan netlist')
    groups={'core_': [('g_block_next_pc',range(1,32))],
            'm1b_fetch64_':[('alloc',range(2))],
            'ras ':[('ptr',range(3)),('count',range(4))]}
    # In the late-prediction netlist a factored stale counter can retain
    # X through reset. Preserve the RTL's synchronous zero on all three bits.
    if re.search(r'^module m1b_fetch64_\w*LATE_PRED1(?:_|\b)',s,re.M):
        groups['m1b_fetch64_'].append(('stale',range(3)))
    for prefix,regs in groups.items():
        p='module '+prefix
        if s.count(p)!=1: raise ValueError(p)
        a,b=s.split(p)
        block,c=b.split('endmodule',1)
        cells=[]
        # Split reset loads locally. Each added buffer drives at most
        # sixteen D-pin guards. Preserve the original module reset port.
        for branch in range(2 if prefix=='core_' else 1):
            buf=f'guard_resetn_{branch}'
            block=re.sub(r'(?m)^  SDF',f'  wire {buf};\n  SDF',block,count=1)
            cells.append(f'  BUFFD8BWP40P140{vt} guard_buf_{branch} ( .I(resetn), .Z({buf}) );')
        if prefix=='core_':
            # The M/D pair shares a reset driver with the RAS. Isolate
            # those loads so new reset guards do not overload the driver.
            pattern=r'(\b(?:div u_div|mul u_mul)\s*\(\s*\.clk\(clk\),\s*\.resetn\()(\w+)\)'
            pins=re.findall(pattern,block)
            if len(pins)!=2:
                raise ValueError('expected mul/div reset pins')
            # DC can split these loads already. Preserve separate drivers.
            if pins[0][1]==pins[1][1]:
                block=re.sub(pattern,r'\g<1>md_resetn_buf)',block)
                block=re.sub(r'(?m)^  SDF','  wire md_resetn_buf;\n  SDF',block,count=1)
                cells.append(f'  BUFFD8BWP40P140{vt} md_reset_buf ( .I({pins[0][1]}), .Z(md_resetn_buf) );')
        for name,bits in regs:
            for bit in bits:
                reg=f'{name}_reg_{bit}_'
                m=re.search(r'\b(SDF\w+) '+reg+r'\s*\(\s*\.D\(\s*(\w+)\s*\)[^;]*;',block)
                # DC may choose the registered BTB lookup alias as Q.
                # Still require the exact instance, bit and non-inverted pin.
                qname = r'(?:g_block_next_pc|g_block_lookup_pc)' if name == 'g_block_next_pc' else name
                if not m or not re.search(r'\.Q\(\s*'+qname+r'\['+str(bit)+r'\]\s*\)',m[0]):
                    raise ValueError(reg)
                wire='sync_d_'+reg
                block=block[:m.start(2)]+wire+block[m.end(2):]
                block=re.sub(r'(?m)^  SDF',f'  wire {wire};\n  SDF',block,count=1)
                if name=='g_block_next_pc':
                    cells.append(f'  MUX2D1BWP40P140{vt} rst_{reg} ( .S(guard_resetn_{bit//16}), .I0(reset_pc[{bit}]), .I1({m[2]}), .Z({wire}) );')
                else:
                    cells.append(f'  AN2D1BWP40P140{vt} rst_{reg} ( .A1(guard_resetn_0), .A2({m[2]}), .Z({wire}) );')
        s=a+p+block+'\n'.join(cells)+'\nendmodule'+c
    return s

if __name__=='__main__':
    src,dst=map(Path,sys.argv[1:3])
    if src.resolve()==dst.resolve(): raise ValueError('use a new output file')
    dst.write_text(guard(src.read_text(),{'lvt':'LVT','svt':''}[sys.argv[3]]))
