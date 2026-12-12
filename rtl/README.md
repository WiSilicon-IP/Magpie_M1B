# Magpie M1B P2.0 RTL

[ASIC 暫存器檔與取指佇列的 latch 組態及驗證](../docs/latch.md)

The CPU uses a three-stage F/X/W pipeline. Use [m1b_core.core](m1b_core.core) for the core and [m1b_top.core](m1b_top.core) for native, DCLS and AXI-Lite wrappers. The compatible filelists [core.f](core.f) and [filelist.f](filelist.f) resolve from the repository root.

[SoC RTL](../soc/rtl) includes CLINT and debug.

```bash
fusesoc --cores-root . run --target=lint wisilicon:m1b:top
verilator --lint-only -Wno-fatal -f rtl/filelist.f --top-module cpu_m1b_top
```
