#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Copyright (c) 2026 WiSilicon. All rights reserved.
# Magpie_M1B — see LICENSE for terms.
"""Generate IP-XACT (IEEE 1685-2009) for the Magpie_M1B SoC, bus IP and peripherals.

Usage: python3 tools/gen_ipxact.py [--out ipxact] [--check]

Schema validation (xmllint) runs whenever the 1685-2009 index.xsd is found: env IPXACT_XSD, else
$SYNOPSYS/fusioncompiler/rtl_restruct_gensys/SPYGLASS_HOME/auxi/SpiritXSD/1685-2009/index.xsd
(Design Compiler install; `source flow/lib/env.sh` sets SYNOPSYS)."""
import argparse
import ast
import math
import html
import importlib.util
import json
import os
import re
import subprocess
import sys
import xml.etree.ElementTree as E
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
S = 'http://www.spiritconsortium.org/XMLSchema/SPIRIT/1685-2009'
E.register_namespace('spirit', S)
XSD = os.path.join(os.environ.get('SYNOPSYS', ''), 'fusioncompiler/rtl_restruct_gensys/SPYGLASS_HOME/auxi/SpiritXSD/1685-2009/index.xsd')
CONFIG = {}
IPS = []
spec = importlib.util.spec_from_file_location('regtool', str(ROOT / 'ip/common/regs/regtool.py'))
regtool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(regtool)

def load_config(path):
    """Load soc/config/magpie_soc.json; package versions written as "@ip.json" follow the root ip.json
    release version (Integration 2026-11-26: the reference SoC version = Magpie_M1B release version)."""
    c=json.loads(Path(path).read_text(encoding='utf-8'))
    rel=json.loads((ROOT/'ip.json').read_text(encoding='utf-8'))['version']
    for k in ('cpu_version','soc_version'):
        if c.get('package',{}).get(k)=='@ip.json': c['package'][k]=str(rel)
    return c

def tag(n): return '{%s}%s' % (S,n)
def el(parent, n, val=None, attrs=None):
    e = E.SubElement(parent, tag(n), attrs or {})
    if val is not None: e.text = str(val)
    return e

def ref(parent, n, name, version, vendor=None, library=None):
    vendor = vendor or CONFIG['package']['vendor']; library = library or CONFIG['package']['library']
    return el(parent,n,attrs={tag('vendor'):vendor,tag('library'):library,tag('name'):name,tag('version'):version})
def ident(e,n,v):
    for k,x in [('vendor',CONFIG['package']['vendor']),('library',CONFIG['package']['library']),('name',n),('version',v)]: el(e,k,x)
def named(e,n,desc=''):
    el(e,'name',n)
    if desc: el(e,'description',desc)
def flat(path, stack=None):
    stack = (stack or []) + [path]
    result = []
    for line in (ROOT / path).read_text().splitlines():
        line = line.split('//')[0].strip()
        if not line: continue
        if line.startswith('-f '):
            child = line[3:].strip()
            if child in stack: raise ValueError('recursive filelist: '+child)
            result += flat(child,stack)
        elif not line.startswith('+'): result.append(line)
    return result

def balanced(s,start):
    depth=0
    for i in range(start,len(s)):
        if s[i]=='(': depth+=1
        if s[i]==')':
            depth-=1
            if depth==0: return s[start+1:i],i+1
    raise ValueError('unbalanced module header')
def split(s):
    out=[]; start=0; depth=0; quote=False
    for i,c in enumerate(s):
        if c=='"': quote=not quote
        if not quote:
            if c in '([{': depth+=1
            if c in ')]}': depth-=1
            if c==',' and depth==0: out.append(s[start:i].strip()); start=i+1
    out.append(s[start:].strip()); return out

def module(path,name):
    text=(ROOT/path).read_text(); text=re.sub(r'/\*.*?\*/|//[^\n]*','',text,flags=re.S)
    m=re.search(r'\bmodule\s+'+re.escape(name)+r'\b',text)
    if not m: raise ValueError('missing module '+name)
    pos=m.end(); params=[]
    m=re.match(r'\s*#\s*\(',text[pos:])
    if m:
        p,pos=balanced(text,pos+m.end()-1)
        for x in split(p):
            q=re.search(r'(\w+)\s*=\s*(.*)$',x,re.S)
            if q: params.append((q.group(1),q.group(2).strip()))
    pos=text.index('(',pos); p,_=balanced(text,pos); ports=[]
    for x in split(p):
        q=re.search(r'\b(input|output|inout)\b\s*(?:(?:wire|reg|logic|signed)\s*)*(?:\[([^:]+):([^\]]+)\]\s*)?(\w+)\s*$',x)
        if not q: raise ValueError('unparsed port '+name+': '+x)
        ports.append((q.group(4),{'input':'in','output':'out','inout':'inout'}[q.group(1)],q.group(2),q.group(3)))
    return params,ports

def registers(parent,regs):
    for r in regs:
        e=el(parent,'register'); named(e,r['name'],r.get('desc','')); el(e,'addressOffset',hex(r['offset'])); el(e,'size',32)
        modes=set(f['access'] for f in r['fields'])
        el(e,'access','read-only' if modes <= {'RO','RC'} else 'write-only' if modes <= {'WO','W1P'} else 'read-write')
        reset=el(e,'reset'); el(reset,'value',hex(regtool.reg_reset(r))); el(reset,'mask',hex(sum(f['mask'] for f in r['fields'])))
        for f in r['fields']:
            z=el(e,'field'); named(z,f['name'],f.get('desc','')); el(z,'bitOffset',f['lo']); el(z,'bitWidth',f['width'])
            a=f['access']; el(z,'access', 'read-only' if a in ('RO','RC') else 'write-only' if a in ('WO','W1P') else 'read-write')
            if f.get('enum'):
                es=el(z,'enumeratedValues')
                for enum in f['enum']:
                    ee=el(es,'enumeratedValue'); named(ee,enum['name'],enum['desc']); el(ee,'value',enum['value'])
            if a in ('W1C','W1S'): el(z,'modifiedWriteValue','oneToClear' if a=='W1C' else 'oneToSet')
            if a=='RC': el(z,'readAction','clear')
def block(parent,n,base,size,regs):
    b=el(parent,'addressBlock'); named(b,n); el(b,'baseAddress',hex(base)); el(b,'range',hex(size)); el(b,'width',32); el(b,'usage','register' if regs else 'memory'); registers(b,regs)
def mkreg(name,off,fields,desc=''):
    fs=[]
    for n,lo,width,access,reset in fields:
        fs.append(dict(name=n,lo=lo,hi=lo+width-1,width=width,mask=((1<<width)-1)<<lo,access=access,reset=reset,value=None,ro_reset=True,desc='',enum=[]))
    return dict(name=name,offset=off,desc=desc,fields=fs)
def simple(name,off,access='RW',reset=0): return mkreg(name,off,[('VALUE',0,32,access,reset)])

def buses(root,ports,n,periph=False):
    names=set(p[0] for p in ports); configs=[]
    if periph: configs=[('apb','APB4','slave','',True)]
    elif n=='axi_xbar': configs=[('s_axi','AXI4','slave','s_axi_',False),('m_axi','AXI4','master','m_axi_',False)]
    elif n=='axi2apb': configs=[('s_axi','AXI4','slave','s_axi_',False),('apb','APB4','master','',False)]
    if not configs: return
    bs=el(root,'busInterfaces')
    for name,protocol,mode,prefix,hasmap in configs:
        b=el(bs,'busInterface'); named(b,name); ref(b,'busType',protocol,'r0p0_0','amba.com','AMBA4'); ref(b,'abstractionType',protocol+'_rtl','r0p0_0','amba.com','AMBA4'); md=el(b,mode)
        if hasmap: el(md,'memoryMapRef',attrs={tag('memoryMapRef'):'registers'})
        pairs=[]
        if protocol=='APB4':
            for logical,physical in [('PCLK','pclk'),('PRESETn','presetn'),('PCLKEN','pclken'),('PADDR','paddr'),('PSELx','psel'),('PENABLE','penable'),('PWRITE','pwrite'),('PWDATA','pwdata'),('PSTRB','pstrb'),('PPROT','pprot'),('PRDATA','prdata'),('PREADY','pready'),('PSLVERR','pslverr')]:
                if physical in names: pairs.append((logical,physical))
        else:
            for p in ports:
                if p[0].startswith(prefix): pairs.append((p[0][len(prefix):].upper(),p[0]))
        if pairs:
            maps=el(b,'portMaps')
            for l,p in pairs:
                pm=el(maps,'portMap'); el(el(pm,'logicalPort'),'name',l); el(el(pm,'physicalPort'),'name',p)

def number(expr, values):
    expr = expr.strip().replace('_','')
    expr = re.sub(r"\d+'[hH]([0-9a-fA-F]+)", lambda m: str(int(m.group(1),16)), expr)
    expr = re.sub(r"\d+'[dD](\d+)", lambda m: m.group(1), expr)
    expr = re.sub(r'\$clog2\(([^()]*)\)', r'clog2(\1)', expr)
    q = re.match(r'^\(([^()]*)\)\s*\?\s*(.*?)\s*:\s*(.*)$',expr)
    if q: expr = '(%s if %s else %s)' % (q.group(2),q.group(1),q.group(3))
    try:
        tree=ast.parse(expr,mode='eval')
        allowed=(ast.Expression,ast.BinOp,ast.UnaryOp,ast.Add,ast.Sub,ast.Mult,ast.Div,ast.FloorDiv,ast.USub,ast.UAdd,ast.Name,ast.Load,(ast.Num if sys.version_info < (3, 8) else ast.Constant),ast.Call,ast.IfExp,ast.Compare,ast.Gt)
        if not all(isinstance(x,allowed) for x in ast.walk(tree)): return None
        val=eval(compile(tree,'<expression>','eval'),{'__builtins__':{}},dict(values,clog2=lambda x: int(math.ceil(math.log(x,2)))))
        return int(val) if val >= 0 else None
    except (ValueError,TypeError,NameError,SyntaxError,ZeroDivisionError): return None

def component(n,version,path,files,regs=None,regions=None):
    rtlparams,ports=module(path,n); values={}
    entry=next((x for x in CONFIG['peripherals']+CONFIG['bus_ip'] if x['name']==n),None)
    params=list(entry['parameters'].items()) if entry else list(CONFIG['cpu']['parameters'].items()) if n==CONFIG['soc']['top'] else rtlparams
    for key,value in params:
        result=number(value,values)
        if result is not None: values[key.replace('_','')]=result
    c=E.Element(tag('component')); ident(c,n,version); buses(c,ports,n,regs is not None)
    if regions is not None:
        sp=el(el(c,'addressSpaces'),'addressSpace'); named(sp,'cpu'); el(sp,'range',hex(1<<32)); el(sp,'width',32); lm=el(sp,'localMemoryMap'); named(lm,'soc');
        for x in regions: block(lm,*x)
    if regs is not None:
        mm=el(el(c,'memoryMaps'),'memoryMap'); named(mm,'registers'); block(mm,n,0,4096,regs)
    model=el(c,'model'); views=el(model,'views'); v=el(views,'view'); named(v,'rtl'); el(v,'envIdentifier','*:*:*'); el(v,'language','verilog'); el(v,'modelName',n); el(el(v,'fileSetRef'),'localName','source')
    if regions is not None:
        v=el(views,'view'); named(v,'hierarchical'); el(v,'envIdentifier','*:*:*'); ref(v,'hierarchyRef','magpie_m1b_soc_design',CONFIG['package']['soc_version'])
    ps=el(model,'ports')
    for pn,d,left,right in ports:
        p=el(ps,'port'); bounds=(number(left,values),number(right,values)) if left is not None else None
        named(p,pn,('RTL vector [%s:%s]' % (left,right)) if bounds and None in bounds else ''); w=el(p,'wire'); el(w,'direction',d)
        if bounds and None not in bounds:
            vec=el(w,'vector'); el(vec,'left',bounds[0]); el(vec,'right',bounds[1])
    if params:
        pp=el(model,'modelParameters')
        for pn,pv in params:
            p=el(pp,'modelParameter'); named(p,pn); el(p,'value',pv,attrs={tag('id'):'MODELPARAM_VALUE.'+pn})
    fs=el(el(c,'fileSets'),'fileSet'); named(fs,'source')
    for f,typ in files:
        e=el(fs,'file'); el(e,'name',os.path.relpath(str(ROOT/f),str(ROOT/'release/ipxact'))); el(e,'userFileType' if typ=='html' else 'fileType',typ)
    return c

def design(versions):
    root=E.Element(tag('design')); ident(root,'magpie_m1b_soc_design',CONFIG['package']['soc_version']); items=el(root,'componentInstances')
    for instance in CONFIG['soc']['instances']:
        n=instance['component']; i=el(items,'componentInstance'); el(i,'instanceName',instance['instance']); ref(i,'componentRef',n,versions[n])
        if instance['parameters']:
            cv=el(i,'configurableElementValues')
            for k,v in instance['parameters']: el(cv,'configurableElementValue',v.strip(),{tag('referenceId'):'MODELPARAM_VALUE.'+k})
    return root

def main():
    global CONFIG, IPS
    ap=argparse.ArgumentParser(); ap.add_argument('--config',default='soc/config/magpie_soc.json'); ap.add_argument('--out',default='release/ipxact'); ap.add_argument('--check',action='store_true'); args=ap.parse_args(); out=Path(args.out).resolve(); out.mkdir(parents=True,exist_ok=True)
    CONFIG=load_config(args.config); IPS=[x['name'] for x in CONFIG['peripherals']]
    models={}; versions={}; configs={}
    for ip in CONFIG['peripherals']:
        n=ip['name']; models[n]=regtool.build_model(regtool.load_yaml(str(ROOT/ip['regs_spec']))); versions[n]=str(ip['version']); files=[(x,'verilogSource') for x in ip['source_files']]; files += [(ip['c_header'],'cSource')]+[(x,'html') for x in ip['docs']]; configs[n]=(ip['rtl'],files)
    for ip in CONFIG['bus_ip']:
        versions[ip['name']]=ip['version']; configs[ip['name']]=(ip['rtl'],[(x,'verilogSource') for x in ip['rtl_files']])
    mem=CONFIG['memory_ip']; versions[mem['name']]=mem['version']; configs[mem['name']]=(mem['rtl'],[(mem['rtl'],'verilogSource')])
    layouts=CONFIG['register_layouts']; mmap={x['name']:x for x in CONFIG['memory_map']}
    regions=[(n,mmap[n]['base'],mmap[n]['size'],layouts.get(n,[])) for n in ('ROM','CLINT','PLIC')]
    by_name={x['name'].replace('apb_','').upper():x['name'] for x in CONFIG['peripherals']}
    for slot in CONFIG['apb_slots']:
        n=slot['name']
        if n in by_name: regions.append((by_name[n].upper(),slot['base'],slot['size'],models[by_name[n]]['regs']))
        elif n in layouts: regions.append((n,slot['base'],slot['size'],layouts[n]))
    regions.append(('SRAM',mmap['SRAM']['base'],mmap['SRAM']['size'],[]))
    trees={}
    for n in IPS+[x['name'] for x in CONFIG['bus_ip']]+[CONFIG['memory_ip']['name']]:
        path,files=configs[n]; trees[n]=component(n,versions[n],path,files,models[n]['regs'] if n in models else None)
    trees['magpie_m1b_soc_top']=component(CONFIG['soc']['top'],CONFIG['package']['soc_version'],CONFIG['soc']['rtl'],[(x,'verilogSource') for x in CONFIG['soc']['source_files']],regions=regions)
    trees['magpie_m1b_soc_design']=design(versions)
    for n,t in trees.items():
        # minidom indentation is available in Python 3.6, unlike ElementTree.indent.
        from xml.dom import minidom
        
        for node in t.iter():
            attrs=sorted(node.attrib.items()); node.attrib.clear(); node.attrib.update(attrs)
        raw=E.tostring(t,encoding='utf-8'); xml=minidom.parseString(raw).toprettyxml(indent='  ',encoding='utf-8'); xml=xml.replace(b'?>\n',b'?>\n<!-- SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary\n     Copyright (c) 2026 WiSilicon. All rights reserved. Magpie_M1B \xe2\x80\x94 see LICENSE for terms. -->\n',1); (out/(n+'.xml')).write_bytes(xml)
    status='not checked'
    if args.check:
        for a in regions:
            for b in regions:
                if a is not b and a[1]<b[1]+b[2] and b[1]<a[1]+a[2]: raise ValueError('overlapping blocks '+a[0]+' '+b[0])
        for n,t in trees.items():
            for b in t.findall('.//'+tag('addressBlock')):
                size=int(b.findtext(tag('range')),0); offsets=set()
                for r in b.findall(tag('register')):
                    off=int(r.findtext(tag('addressOffset')),0)
                    if off in offsets or off<0 or off+4>size: raise ValueError('bad register offset '+n)
                    offsets.add(off); used=0
                    for f in r.findall(tag('field')):
                        lo=int(f.findtext(tag('bitOffset'))); width=int(f.findtext(tag('bitWidth'))); mask=((1<<width)-1)<<lo
                        if lo<0 or width<1 or lo+width>32 or used&mask: raise ValueError('bad field '+n)
                        used|=mask
            portnames=set(x.findtext(tag('name')) for x in t.findall('.//'+tag('ports')+'/'+tag('port')))
            for p in t.findall('.//'+tag('physicalPort')+'/'+tag('name')):
                if p.text not in portnames: raise ValueError('unknown port '+p.text)
            for f in t.findall('.//'+tag('fileSet')+'/'+tag('file')+'/'+tag('name')):
                if not (ROOT/'release/ipxact'/f.text).is_file(): raise ValueError('missing file '+f.text)
        for name, model in models.items():
            header=(ROOT/next(x['c_header'] for x in CONFIG['peripherals'] if x['name']==name)).read_text()
            pattern=r'^#define\s+'+name.upper()+r'_(\w+)_OFFSET\s+(0x[0-9a-fA-F]+|[0-9]+)u?\b'
            offsets={k:int(v,0) for k,v in re.findall(pattern,header,re.M)}
            expected={r['name']:r['offset'] for r in model['regs']}
            if offsets != expected: raise ValueError('header register mismatch '+name)
            print('%s: model %d, header %d (offsets match)' % (name,len(expected),len(offsets)))
    # one source of truth for forbidden third-party names: the release scrubber
    sys.path.insert(0, str(ROOT / 'tools')); import scrub_release
    # Schema validation always runs when the XSD is available, so index.html does not depend on --check.
    schema=os.environ.get('IPXACT_XSD',XSD)
    if Path(schema).is_file() and Path('/bin/xmllint').is_file():
        for n in trees:
            p=subprocess.run(['/bin/xmllint','--noout','--schema',schema,str(out/(n+'.xml'))],stdout=subprocess.PIPE,stderr=subprocess.PIPE,universal_newlines=True)
            if p.returncode: raise ValueError(p.stderr)
        status='valid (IEEE 1685-2009 XSD)'
    else: print('warning: schema not found: '+schema,file=sys.stderr); status='schema unavailable'
    rows=[]
    for n in trees:
        ver=versions.get(n,CONFIG['package']['soc_version']); count=len(models[n]['regs']) if n in models else sum(len(x[3]) for x in regions) if n=='magpie_m1b_soc_top' else 0
        rows.append('<tr><td><a href="%s.xml">%s.xml</a></td><td>%s:%s:%s:%s</td><td>%s</td><td>%d</td><td>%s</td></tr>'%(n,n,CONFIG['package']['vendor'],CONFIG['package']['library'],n,ver,'design' if n.endswith('_design') else 'component',count,status))
    (out/'index.html').write_text('<!doctype html><!-- SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary\n     Copyright (c) 2026 WiSilicon. All rights reserved. Magpie_M1B — see LICENSE for terms. --><html lang="en"><meta charset="utf-8"><title>IP-XACT index</title><style>body{font-family:sans-serif}td,th{border:1px solid #888;padding:.3em}table{border-collapse:collapse}</style><h1>IP-XACT index</h1><table><tr><th>File</th><th>VLNV</th><th>Kind</th><th>Registers</th><th>Schema</th></tr>'+''.join(rows)+'</table></html>\n',encoding='utf-8')
    if args.check:
        for path in out.rglob('*'):
            if path.is_file():
                m=scrub_release.PROPRIETARY.search(path.read_text(encoding='utf-8',errors='replace'))
                if m: raise ValueError('forbidden text %r in %s' % (m.group(0), path))
    print('Generated %d XML files; schema: %s' % (len(trees),status))
if __name__=='__main__': main()
