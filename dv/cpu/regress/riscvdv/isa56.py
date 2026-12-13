#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
"""Reproducible RV32A/B/Zicond programs with one independent ELF per seed."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import re
import json
from random import Random
import subprocess as sp

from generate import ROOT, WORK, SPIKE
from inject_zb import OPS

ISA = 'rv32imac_zba_zbb_zbs_zicond_zicsr_zifencei'
AMO = 'amoswap amoadd amoxor amoand amoor amomin amomax amominu amomaxu'.split()
ORDER = ['', '.aq', '.rl', '.aqrl']
EDGE = [0, 1, -1, -2147483648, 2147483647, 0x55555555, 0xaaaaaaaa, 31, 32]
MULDIV = 'mul mulh mulhu mulhsu div divu rem remu'.split()


def program(seed, stage):
    rng = Random(seed)
    out = ['.section .text', '.global _start', '.option norelax', '.option norvc', '_start:',
           f'li x1,{seed}', 'la x2,words', 'la x3,handler', 'csrw mtvec,x3']
    add = out.append
    for i in range(4,32):
        add(f'li x{i},{rng.getrandbits(32)}')
    add('li x4,0')
    add('li x5,-1')
    add('li x6,-2147483648')
    add('li x7,1')
    suffix = ORDER[seed % 4]
    # Exercise both successful and failed SC. A second SC has no reservation.
    out += ['sw x1,0(x2)', f'lr.w{suffix} x10,(x2)', 'xor x10,x10,x8',
            f'sc.w{suffix} x11,x10,(x2)', 'sc.w x12,x7,(x2)', 'lw x13,0(x2)']
    for op in rng.sample(AMO, 9 if stage == '5' else 3):
        reg = rng.randrange(8, 28)
        add(f'li x{reg},{rng.choice(EDGE+[rng.getrandbits(32)])}')
        add(f'{op}.w{rng.choice(ORDER)} x{rng.choice([0,reg,29])},x{reg},(x2)')
        add('lw x9,0(x2)')
    for op in rng.sample(OPS, len(OPS) if stage == '5' else 8):
        a = rng.randrange(4,31)
        b = rng.choice([4,7,8,9,30,31])
        dest = rng.choice([a, 31, rng.randrange(8,30)])
        if op.split()[0] in ('bclri','binvi','bseti','bexti','rori'):
            op = op.rsplit(',',1)[0] + f', {rng.randrange(32)}'
        add(op.replace('x31,', f'x{dest},', 1).replace('x30', f'x{a}', 1)
            if not op.endswith('x31') else
            f'{op.split()[0]} x{dest},x{a},x{b}')
    if stage != '5':
        out += ['.option rvc', 'li x4,0', 'li x5,-1', 'li x6,-2147483648']
        choices = 'add sub xor or and sll srl sra slt sltu'.split() + MULDIV
        for k in range(60):
            rd, a, b = rng.choices(range(8,28), k=3)
            category = rng.randrange(10)
            if category < 5:
                add(f'{rng.choice(choices)} x{rd},x{a},x{rng.choice([b,4,5,6,a])}')
            elif category == 5:
                add(f'{rng.choice(["addi","ori","andi","xori","slti","sltiu"])} x{rd},x{a},{rng.randrange(-2048,2048)}')
            elif category == 6:
                op = rng.choice(['sb','sh','sw','lb','lbu','lh','lhu','lw'])
                align = {'b':1,'h':2,'w':4}[op[1]]
                add(f'{op} x{rd},{rng.randrange(0,64,align)}(x2)')
            elif category == 7:
                add(f'{rng.choice(["beq","bne","blt","bge","bltu","bgeu"])} x{a},x{b},1f')
                add(f'addi x{rd},x{a},1')
                add('1: nop')
            elif category == 8:
                add(f'c.addi x{rd},{rng.randrange(1,32)}')
            else:
                add(f'jal x{rd},2f')
                add('sw x0,0(x2)')
                add('2: nop')
        out += ['.balign 4', '.option norvc', 'div x10,x6,x5', 'rem x11,x6,x5',
                'divu x12,x6,x4', 'remu x13,x6,x4', 'fence', 'fence.i',
                'csrw mscratch,x1', 'csrrs x14,mscratch,x6', 'csrrc x15,mscratch,x5',
                'csrrwi x16,mscratch,1', 'csrrsi x17,mscratch,2', 'csrrci x18,mscratch,1',
                rng.choice(['ecall','ebreak','lw x15,1(x2)','sw x16,2(x2)','.word 0x0000000b'])]
    if stage in ('6c','6p'):
        out += ['.option rvc','c.addi4spn x8,sp,4','c.addi16sp sp,-16','c.addi16sp sp,16',
                'c.lui x9,1','c.slli x9,3','c.srli x9,1','c.srai x9,1',
                'c.sw x9,0(x8)','c.lw x10,0(x8)','c.li x11,4','3: c.addi x11,-1',
                'c.bnez x11,3b','c.beqz x11,4f','c.nop','4: c.jal 5f','c.j 6f',
                '5: c.jr x1','6: la x8,7f','c.jalr x8','c.j 8f','7: c.jr x1',
                '8: .balign 4','.option norvc']
        # Nested calls exceed the RAS depth. Preserve return addresses in GPRs.
        for i in range(12):
            add(f'jal x1,call{i}')
            add('j done' if i == 0 else f'mv x1,x{i+7}\nret')
            add(f'call{i}: mv x{i+8},x1')
        out += ['ret','done:','srli x20,sp,2']
    if stage == '6p':
        slot = seed % 8
        for i in range(8):
            out += [f'li x21,{rng.getrandbits(32)}',f'csrw pmpaddr{i},x21',f'csrr x22,pmpaddr{i}']
        for cfg in [0x0f0f0f0f,0x17171717,0x1f1f1f1f,0]:
            out += [f'li x21,{cfg}','csrw pmpcfg0,x21','csrw pmpcfg1,x21',
                    'csrr x22,pmpcfg0','csrr x23,pmpcfg1','lw x24,4(sp)']
        out += [f'csrw pmpaddr{slot},x20', f'li x21,{0x90 << (8*(slot%4))}',
                f'csrw pmpcfg{slot//4},x21',f'csrw pmpaddr{slot},zero',
                f'csrr x22,pmpaddr{slot}','lw x23,0(sp)','sw x24,0(sp)']
    out += ['.balign 8', 'add x20,x1,x8', 'xor x21,x1,x9', 'add x22,x20,x21',
            'sub x23,x22,x20', 'li gp,1', 'write_tohost:', 'sw gp,tohost,t5',
            'fence', 'j write_tohost', 'handler:', 'csrr x28,mcause', 'csrr x29,mtval',
            'csrr x30,mepc', 'addi x30,x30,4', 'csrw mepc,x30', 'mret',
            '.section .data', '.balign 64', '.global tohost,fromhost',
            'tohost: .dword 0', 'fromhost: .dword 0', 'words: .zero 64']
    return '\n'.join(out)+'\n'


def prepare(seed):
    w = WORK / f'dv{args.stage}' / str(seed)
    w.mkdir(parents=True, exist_ok=False)
    assemble(w, seed, program(seed,args.stage))


def assemble(w, seed, src):
    (w / "firmware.S").write_text(src)
    commands = [['riscv64-unknown-elf-as','-march='+ISA,'-mabi=ilp32','firmware.S','-o','fw.o'],
                ['riscv64-unknown-elf-ld','-m','elf32lriscv','-T',ROOT/'firmware.lds','fw.o','-o','firmware.elf'],
                ['riscv64-unknown-elf-objcopy','-O','binary','firmware.elf','fw.bin'],
                [SPIKE,'--isa='+ISA+'_zicntr','--priv=m','--disable-dtb','-m0x1000:0x40000',
                 '--pc=0x1000','--log-commits','-l','--instructions=100000','--log=spike.log','firmware.elf']]
    with (w/'build.log').open('w') as log:
        for cmd in commands:
            sp.run(cmd,cwd=w,check=True,timeout=30,stdout=log,stderr=log)
    raw=(w/'fw.bin').read_bytes()
    if len(raw)>8192:
        raise ValueError('image too large')
    (w/'firmware.hex').write_text(''.join(f'{int.from_bytes(raw[i:i+4],"little"):08x}\n'
                                        for i in range(0,len(raw),4)))
    nm = sp.check_output(['riscv64-unknown-elf-nm',w/'firmware.elf'], text=True)
    symbols = {k:int(v,16) for v,k in re.findall(r'^(\w+) . (\w+)$',nm,re.M)}
    (w/'symbols.json').write_text(json.dumps(symbols))
    path = w/'spike.log'
    text = path.read_text()
    end = text.find(f'mem 0x{symbols["tohost"]:08x} 0x00000001')
    if end < 0:
        raise ValueError(f'{seed}: missing Spike exit')
    path.write_text(text[:text.index('\n',end)+1])
    (w/'fw.o').unlink()
    print(seed,flush=True)


if __name__ == '__main__':
    p=argparse.ArgumentParser()
    p.add_argument('stage',choices=('5','6','6c','6p'))
    p.add_argument('first',type=int)
    p.add_argument('count',type=int)
    p.add_argument('--jobs',type=int,default=8)
    args=p.parse_args()
    with ThreadPoolExecutor(args.jobs) as pool:
        list(pool.map(prepare,range(args.first,args.first+args.count)))
