# M1B 28 nm pre-layout timing and reset checks

The optional `BP_EXPORT_REG=1` setting delays all four prediction monitor
outputs by one clock when `FETCH64=1`. They reset to zero. Internal prediction
and instruction issue use the current cycle. The default is zero. Narrow
fetch always uses direct outputs to preserve lockstep replay alignment.
The measured configuration used `cpu_m1b_top`, `FETCH64=1`, `ISSUE_WIDTH=2`,
`BP_EXPORT_REG=1`, and `BUS_ERR_EN=0`.

Run the RTL monitor test from the repository root with VCS in SystemVerilog
mode, using `-f rtl/filelist.f dv/cpu/unit/dual/tb_bp_export.sv -top tb_bp_export`.
The test covers wide direct, wide registered, and narrow bypass behavior.

## Optional post-synthesis steps

These scripts target hierarchical DC scan netlists with Verilog names,
the 28 HPC+ BWP40P140 cells and the configuration above. They are separate
from the generic reference flow. Keep the raw netlist for comparison.
Run inside a fresh build directory, with ECO pointing to flow/asic/reference.

```sh
python3 "$ECO/guard.py" raw_svt.v guarded_svt.v svt
python3 "$ECO/guard.py" raw_lvt.v guarded_lvt.v lvt
```

The RTL resets the next PC to reset_pc and the queue allocation pointer and
RAS pointers to zero. Mapping can combine opposite polarities of an unknown
feedback bit and obscure those values in four-state simulation. The guard
restores the synchronous D input selection for these registers, buffers reset
loads and leaves scan inputs and clock enables intact. Review any mapping
change before reuse. Re-run STA after each netlist transformation.

Generate PrimeTime `report_constraint -all_violators -nosplit -significant_digits 6`
reports for the fast corners. Run the following against the matching netlist.

```sh
python3 "$ECO/hold.py" guarded_lvt.v fixed_lvt.v ff0.rpt ffm40.rpt
```

This selects delay cells for violating D endpoints. The sizes are initial
choices. Check the reported pins, run setup and hold at every corner again,
and inspect transition, capacitance and fanout. Recheck after CTS and routing
if physical implementation is pursued. The scripts only update Verilog.
The original DDC and DC area reports remain pre-ECO.

For each final mapped netlist compile `dv/cpu/unit/dual/tb_reset_gate.sv`
with that netlist and the corresponding functional cell models. Use VCS
`-sverilog -timescale=1ns/1ps +nospecify +notimingcheck +delay_mode_zero -top tb_reset_gate`
without initreg options. Expect the cold and warm reset PASS line.
This is a zero-delay regression. Formal equivalence and physical timing
verification are separate steps.
