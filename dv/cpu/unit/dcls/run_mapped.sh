#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-WiSilicon-Proprietary
# Zero-delay D=2 campaign on the guard inside an unflattened DC netlist.
set -eo pipefail
net=$(realpath "${1:?mapped Verilog required}")
cells=$(realpath "${2:?matching standard cell Verilog required}")
cd "$(dirname "$0")/../../../.."
source flow/lib/env.sh
mkdir -p build/dcls_mapped
out=$(mktemp -d "$PWD/build/dcls_mapped/run.XXXXXXXX")
echo "$out"
export TMPDIR=$out
python3.12 - "$out" <<'PY'
import sys
from pathlib import Path

tb = Path('dv/cpu/unit/dcls/guard.sv').read_text()
tb = tb.replace('m1b_dcls_guard #(.OFFSET(D))', 'm1b_dcls_guard_OFFSET2')
tb = tb.replace('resetn=0; req=0;', 'resetn=0; req=0; repeat (6) @(negedge clk);')
tb = tb.replace('done=0;', 'done=0; resetn=1; active=0; compare_en=0; divergence=1; #1; resetn=0;')
# These are DC output nets, including the snapshot routed directly to bus_payload.
nets = [f'dut.bus_payload[{i}]' for i in range(69)]
nets += [f'dut.state[{i}]' for i in range(3)]
nets += [f'dut.remaining[{i}]' for i in range(2)]
nets.extend(['dut.saved_parity','dut.count_parity'])
cases = ['            case (n)']
for i, net in enumerate(nets):
    cases.append(f'''                {i}: begin
                    if ($isunknown({net})) $fatal(1,"unknown before injection");
                    if ({net}) force {net}=0;
                    else force {net}=1;
                    expect_stop();
                    release {net};
                end''')
cases.append('            endcase')
start = tb.index('            if (n<69)')
end = tb.index('        end\n        // Change', start)
tb = tb[:start] + '\n'.join(cases) + '\n' + tb[end:]
tb += '''
module mapped_tb;
    reg clk=0;
    wire done;
    guard_test u_test(.*);
    always #5 clk=~clk;
    always @(negedge clk) if ($time == 70) begin
        if ({u_test.dut.state,u_test.dut.remaining,u_test.dut.count_parity,
             u_test.dut.saved_parity,u_test.blocked,u_test.bus_payload,u_test.fault} !== '0)
            $fatal(1,"unknown or incorrect guard state after reset");
    end
    initial begin wait(done); $finish; end
    initial #100000 $fatal(1,"timeout");
endmodule
'''
(Path(sys.argv[1])/'mapped_tb.sv').write_text(tb)
PY
cd "$out"
vcs -full64 -sverilog -q -timescale=1ns/1ps +nospecify +notimingcheck +delay_mode_zero \
    -top mapped_tb mapped_tb.sv "$net" "$cells" -o simv >compile.log 2>&1
./simv -no_save | tee sim.log
grep -qx 'GUARD D=2 blocked=149 grants=1' sim.log
