# syn — ASIC synthesis

Reference logic synthesis with **Synopsys Design Compiler**, targeting a **28 nm** standard-cell library (configured in `flow/asic/tech/*.cfg`).

- `run_dc.tcl` — DC-shell script: reads `rtl/filelist.f`, applies a single-clock constraint
  (`target_period_ns`), runs `compile_ultra`, and writes QoR / area / timing / power reports.

Requirements (not included — proprietary):

- A Design Compiler license.
- A 28 nm standard-cell library. Point the `PDK_DB` environment variable at the `.db`
  timing library before running:

  ```bash
  export PDK_DB=/path/to/<stdcell_svt>_tt0p9v25c.db
  dc_shell -f flow/asic/reference/run_dc.tcl        # run from the repository root
  ```

- `m1b_top.f` — cpu_m1b_top (v2.0, 3-stage core) synthesis filelist; `m1b_dcls.f` + `m1b_dcls_syn.v` —
  DCLS synthesis wrapper (main core + lockstep shadow on one clock).

v2.0 synthesis estimate (SVT, SS 0.81 V 125 °C, 1.50 ns, default configuration): cpu_m1b_top ≈ 64.3 kGE,
WNS −0.237 ns; cpu_m1b_dcls_top (LOCKSTEP=1) ≈ 112.9 kGE, WNS −0.102 ns. Not a production sign-off;
see the CPU datasheet section 9.
