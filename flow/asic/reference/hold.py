# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Insert LVT delay cells only on reported violating D pins of a DC netlist.
Usage: hold.py input.v output.v violations.rpt [more violations.rpt ...]
Use the union of fast corners. Recheck all corners on output.
"""
import re,sys
from pathlib import Path

def endpoints(reports):
    bad={}
    for report in reports:
        data=report.read_text()
        if 'Report : constraint' not in data:
            raise ValueError(report)
        lines=[]
        active=False
        for line in data.splitlines():
            if re.match(r'^   [a-z_]+(?:/| |$)',line) and not line.endswith('(VIOLATED)'):
                active='min_delay/hold' in line
            if active and '(VIOLATED)' in line:
                lines.append(line)
        data='\n'.join(lines)
        for path,slack in re.findall(r'^\s*(\S+/D)\s+(-[\d.]+)\s+\(VIOLATED\)',data,re.M):
            bad[path]=min(bad.get(path,0),float(slack))
    return bad

def insert(s,bad):
    if 'BWP40P140LVT' not in s: raise ValueError('LVT netlist required')
    modules={m[1]:m[0] for m in re.finditer(r'(?ms)^[ \t]*module[ \t]+(\w+)\b.*?^endmodule',s)}
    original=modules.copy()
    for path,slack in sorted(bad.items()):
        mod='cpu_m1b_top'
        *steps,reg,pin=path.split('/')
        for inst in steps:
            m=re.search(r'\n\s*(\w+)\s+'+re.escape(inst)+r'\s*\(',modules[mod])
            if not m or m[1] not in modules: raise ValueError(path)
            mod=m[1]
        block=modules[mod]
        ff=re.search(r'\bSDF\w+\s+'+re.escape(reg)+r'\s*\(\s*\.D\(\s*([\w\[\]]+)\s*\)',block)
        if not ff or pin!='D' or not re.fullmatch(r'\w+',reg): raise ValueError(path)
        key='hold_d_'+reg
        if key in block: raise ValueError('duplicate '+key)
        cell='DEL050MD1' if slack>=-0.015 else 'DEL075MD1'
        add=f'  {cell}BWP40P140LVT delay_{reg} ( .I({ff[1]}), .Z({key}) );\n'
        block=block[:ff.start(1)]+key+block[ff.end(1):]
        block=re.sub(r'(?m)^  SDF',f'  wire {key};\n  SDF',block,count=1)
        modules[mod]=block.replace('endmodule',add+'endmodule')
        print(path,slack,cell)
    for name,old in original.items():
        if modules[name]!=old:s=s.replace(old,modules[name])
    return s

if __name__=='__main__':
    src,dst,*reports=map(Path,sys.argv[1:])
    if not reports or src.resolve()==dst.resolve(): raise ValueError('specify new output and reports')
    dst.write_text(insert(src.read_text(),endpoints(reports)))
