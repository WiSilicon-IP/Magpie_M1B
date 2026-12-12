#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
"""Generate integration examples from the Magpie configuration."""
import argparse
import html
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
import gen_ipxact as rtl

ROOT = Path(__file__).resolve().parent.parent
HEADER = 'SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary\nCopyright (c) 2026 WiSilicon. All rights reserved.\nMagpie_M1B — see LICENSE for terms.'

def header(style):
    if style == 'xml': return '<!-- ' + HEADER.replace('\n', '\n     ') + ' -->\n'
    pre = '// ' if style == 'c' else '# '
    return ''.join(pre + line + '\n' for line in HEADER.splitlines())

def flatten(path, stack=None):
    stack = (stack or []) + [path]
    out = []
    for line in (ROOT / path).read_text().splitlines():
        line = line.split('//')[0].split('#')[0].strip()
        if not line: continue
        if line.startswith('-f '):
            child = line[3:].strip()
            if child in stack: raise ValueError('recursive filelist: ' + child)
            out.extend(flatten(child, stack))
        elif not line.startswith('+'): out.append(line)
    return out

def constants(c):
    values = {}
    for r in c['memory_map']:
        values[r['name']+'_BASE'] = r['base']; values[r['name']+'_SIZE'] = r['size']
    for slot in c['apb_slots']:
        if slot['name'] != 'DECERR': values[slot['name']+'_BASE'] = slot['base']
    for irq in c['interrupts']: values['IRQ_'+irq['name']] = irq['id']
    for name, value in c['cpu']['parameters'].items():
        n = rtl.number(value,{})
        if n is not None: values['CPU_'+name] = n
    for ip in c['peripherals']+c['bus_ip']:
        for name, value in ip['parameters'].items():
            n = rtl.number(value,{})
            if n is not None: values[ip['name'].upper()+'_'+name] = n
    return values

def output(c, dest):
    dest.mkdir(parents=True, exist_ok=True)
    vals = constants(c)
    vh = header('c') + '// Generated configuration; not wired into RTL.\n`ifndef MAGPIE_SOC_CONFIG_VH\n`define MAGPIE_SOC_CONFIG_VH\n'
    ch = header('c') + '/* Generated configuration. */\n#ifndef MAGPIE_SOC_CONFIG_H\n#define MAGPIE_SOC_CONFIG_H\n'
    for name, val in sorted(vals.items()):
        vh += '`define MAGPIE_%s 32\'h%08X\n' % (name, val)
        ch += '#define MAGPIE_%s 0x%08Xu\n' % (name,val)
    (dest/'magpie_soc_config.vh').write_text(vh+'`endif\n')
    (dest/'magpie_soc_config.h').write_text(ch+'#endif\n')
    ips = c['peripherals']+c['bus_ip']
    for ip in ips:
        files = flatten(ip['filelist']) if 'filelist' in ip else ip['rtl_files']
        (dest/(ip['name']+'.f')).write_text(header('shell')+''.join('${MAGPIE_HOME}/'+f+'\n' for f in files))
    (dest/'magpie_soc.f').write_text(header('shell')+''.join('${MAGPIE_HOME}/'+f+'\n' for f in flatten(c['soc']['filelist'])))
    t=c['target']
    for ip in ips+[{'name':c['soc']['top'],'rtl':c['soc']['rtl']}]:
        _, ports=rtl.module(ip['rtl'],ip['name']); names={x[0] for x in ports}
        clk=next((x for x in ('clk','pclk','aclk') if x in names),None)
        if not clk: raise ValueError('clock not found: '+ip['name'])
        reset=[x for x in ('presetn','resetn','rst_n','por_n') if x in names]
        skip=[clk]+reset+(['tck','tms','tdi'] if 'tck' in names else [])
        s=header('shell')+'# Block-level constraints, example budget.\n'
        s+='create_clock -name %s -period %s [get_ports %s]\n' % (clk,t['period_ns'],clk)
        s+='set_clock_uncertainty -setup %s [get_clocks %s]\nset_clock_uncertainty -hold %s [get_clocks %s]\n' % (t['setup_uncertainty_ns'],clk,t['hold_uncertainty_ns'],clk)
        if 'tck' in names:
            s+='create_clock -name tck -period %s [get_ports tck]\nset_clock_uncertainty %s [get_clocks tck]\nset_clock_groups -asynchronous -group {%s} -group {tck}\n' % (t['tck_period_ns'],t['tck_uncertainty_ns'],clk)
            s+='set_input_delay %s -clock tck [get_ports {tms tdi}]\nset_output_delay %s -clock tck -clock_fall [get_ports tdo]\n' % (t['tck_period_ns']*t['io_budget_fraction'],t['tck_period_ns']*t['io_budget_fraction'])
        s+='set_input_delay %s -clock %s [remove_from_collection [all_inputs] [get_ports {%s}]]\n' % (t['period_ns']*t['io_budget_fraction'],clk,' '.join(skip))
        outs='[remove_from_collection [all_outputs] [get_ports tdo]]' if 'tck' in names else '[all_outputs]'
        s+='set_output_delay %s -clock %s %s\n' % (t['period_ns']*t['io_budget_fraction'],clk,outs)
        for x in reset: s+='set_false_path -from [get_ports %s]\n' % x
        (dest/(ip['name']+'.sdc')).write_text(s)
    tables=[('address_map',['Region','Base','Size','Fetchable'],[[r['name'],hex(r['base']),hex(r['size']),str(r['fetchable'])] for r in c['memory_map']]+[[x['name']+' slot '+str(x['slot']),hex(x['base']),hex(x['size']),'False'] for x in c['apb_slots']]),('parameters',['Block','Parameter','Default'],[[block['name'],k,v] for block in c['peripherals']+c['bus_ip'] for k,v in block['parameters'].items()]+[['CPU',k,v] for k,v in c['cpu']['parameters'].items()]),('irq_map',['Source','ID'],[[x['name'],x['id']] for x in c['interrupts']])]
    for name, headings, rows in tables:
        h=header('xml')+'<style>table{border-collapse:collapse;color:var(--text,#222)}th,td{border:1px solid var(--border,#aaa);padding:.35em}th{background:var(--surface,#eee)}</style>\n<table><thead><tr>'+''.join('<th>'+html.escape(str(x))+'</th>' for x in headings)+'</tr></thead><tbody>\n'
        h+=''.join('<tr>'+''.join('<td>'+html.escape(str(x))+'</td>' for x in row)+'</tr>\n' for row in rows)+'</tbody></table>\n'
        (dest/(name+'.html')).write_text(h)

def check(c, dest):
    if dict(rtl.module(c['soc']['rtl'],c['soc']['top'])[0]) != c['cpu']['parameters']: raise ValueError('SoC parameters differ')
    text=(ROOT/c['soc']['rtl']).read_text(); clean=re.sub(r'/\*.*?\*/|//[^\n]*','',text,flags=re.S)
    lp=re.search(r'localparam\s+integer\s+NM\s*=\s*([^;]+);',clean).group(0)
    found=dict(re.findall(r'(\w+)\s*=\s*([^,;]+)',lp))
    if found != c['soc']['localparams']: raise ValueError('SoC local parameters differ')
    allfiles=flatten(c['soc']['filelist'])
    if allfiles != c['soc']['source_files']: raise ValueError('SoC source list differs')
    for ip in c['peripherals']+c['bus_ip']:
        if dict(rtl.module(ip['rtl'],ip['name'])[0]) != ip['parameters']: raise ValueError('IP parameters differ: '+ip['name'])
        if ip['rtl'] not in allfiles: raise ValueError('IP missing from SoC filelist: '+ip['name'])
        if 'filelist' in ip and flatten(ip['filelist']) != ip['source_files']: raise ValueError('IP source list differs: '+ip['name'])
    for ip in c['bus_ip']:
        m=re.search(r'\b'+re.escape(ip['name'])+r'\s*#\s*\(',clean)
        content,_=rtl.balanced(clean,m.end()-1); overrides={}
        for item in rtl.split(content):
            q=re.match(r'\.(\w+)\s*\((.*)\)\s*$',item,re.S)
            if not q: raise ValueError('bad override')
            overrides[q.group(1)]=q.group(2).strip()
        if overrides != ip['overrides']: raise ValueError('bus overrides differ: '+ip['name'])
    instances=[]
    for n in [x['name'] for x in c['bus_ip']]+[c['memory_ip']['name']]+[x['name'] for x in c['peripherals']]:
        pat=r'\b'+n+r'\s*(?:#\s*\((?P<params>(?:[^()]|\([^()]*\))*)\)\s*)?(?P<inst>\w+)\s*\('
        for m in re.finditer(pat,clean):
            instances.append({'component':n,'instance':m.group('inst'),'parameters':[list(x) for x in re.findall(r'\.(\w+)\s*\(([^()]*)\)',m.group('params') or '')]})
    if instances != c['soc']['instances']: raise ValueError('SoC instances differ')
    regions=c['memory_map']
    for i,a in enumerate(regions):
        for b in regions[i+1:]:
            if a['base']<b['base']+b['size'] and b['base']<a['base']+a['size']: raise ValueError('overlapping regions')
    ids=[x['id'] for x in c['interrupts']]
    if len(set(ids))!=len(ids): raise ValueError('duplicate IRQ')
    bsp=(ROOT/'sw/bsp/include/magpie_soc.h').read_text(); vals=constants(c)
    checks={'SOC_ROM_BASE':'ROM_BASE','SOC_ROM_SIZE':'ROM_SIZE','SOC_SRAM_BASE':'SRAM_BASE','SOC_SRAM_SIZE':'SRAM_SIZE','SOC_CLINT_BASE':'CLINT_BASE','SOC_PLIC_BASE':'PLIC_BASE','SOC_APB_BASE':'APB_BASE'}
    for x in c['apb_slots'][:8]: checks['SOC_'+x['name']+('' if x['name']=='SYSCTL' else '0')+'_BASE']=x['name']+'_BASE'
    for x in c['interrupts']: checks['IRQ_'+x['name']+('' if x['name']=='BUSERR' else '0')]='IRQ_'+x['name']
    known={}
    for line in bsp.splitlines():
        m=re.match(r'#define\s+(\w+)\s+(.+?)(?:\s*/\*.*)?$',line)
        if not m: continue
        name,expr=m.groups(); expr=re.sub(r'(?<=\w)[uUlL]+\b','',expr)
        if name in checks:
            if not re.match(r'^[\w\s()+-]+$',expr): raise ValueError('unsupported BSP expression '+name)
            for key in sorted(known,key=len,reverse=True): expr=re.sub(r'\b'+key+r'\b',str(known[key]),expr)
            if not re.match(r'^[0-9a-fA-FxX\s()+-]+$',expr): raise ValueError('unresolved BSP expression '+name)
            value=eval(expr,{'__builtins__':{}},{})
            if value != vals[checks[name]]: raise ValueError('BSP mismatch '+name)
            known[name]=value
    if set(checks)-set(known): raise ValueError('missing BSP definitions '+str(set(checks)-set(known)))
    verilator=shutil.which('verilator') or Path.home()/'tools/src/verilator/bin/verilator'
    with tempfile.TemporaryDirectory() as tmp:
        wrapper=Path(tmp)/'wrapper.v'; wrapper.write_text('`include "magpie_soc_config.vh"\nmodule wrapper; endmodule\n')
        subprocess.check_call([str(verilator),'--lint-only','-I'+str(dest.resolve()),str(wrapper)])
    print('Configuration, BSP, RTL, filelists and Verilator checks passed')

def main():
    ap=argparse.ArgumentParser(); ap.add_argument('--config',default='soc/config/magpie_soc.json'); ap.add_argument('--out',default='build/config'); ap.add_argument('--check',action='store_true'); ap.add_argument('--write-generated',action='store_true'); args=ap.parse_args()
    c=rtl.load_config(args.config); dest=Path(args.out); output(c,dest)
    if args.write_generated: output(c,ROOT/'soc/config/generated')
    if args.check: check(c,dest)
if __name__ == '__main__': main()
