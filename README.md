# Magpie M1B RISC-V CPU

Magpie M1B is a three-stage, in-order **32-bit RISC-V CPU** derived from
[Magpie M1A](https://github.com/WiSilicon-IP/Magpie_M1A). It starts in a
single-issue configuration by default. A 64-bit instruction port enables the
optional dual-issue pipeline while the data port stays 32 bits wide.

[Architecture](#architecture) · [CPU pipeline](#cpu-pipeline) · [Timing diagram](#timing-diagram) ·
[Performance](#performance) · [Verification](#verification) · [Getting started](#getting-started)

> **Development snapshot · SG4**
> The optimized CPU reached **4.177 CoreMark/MHz** in a short RTL simulation.
> The 28 nm LVT implementation reached an estimated **602.05 MHz** before layout.
> These results come from separate experiments. Advanced CDC and RDC checks remain open.

## Architecture

The [reference SoC](soc/rtl/magpie_m1b_soc_top.v) connects the CPU instruction port,
data port and JTAG system bus access to a 32-bit AXI4 crossbar. The default memory
configuration includes 16 KiB of boot ROM and 128 KiB of SRAM. The APB4 bridge
connects the peripherals. With `MEM_FASTPATH=1`, local ROM and SRAM requests can
bypass the AXI bridge.

![Default single-issue M1B SoC with optional shadow core, JTAG, AXI4 crossbar, memories, interrupts and APB4 peripherals](docs/images/soc.svg)

For wide fetch on the SoC, set `FETCH64=1` and `BUS_ERR_EN=1`. The
[wide fetch adapter](docs/p2a.md) supports wide and split transactions.
Set `ISSUE_WIDTH=2` for dual issue and `LOCKSTEP=1` for a delayed shadow core.
[Lockstep verification and performance](docs/safe12.md) covers both retirement
slots and the cost of checking CPU data requests before bus release.
The performance figures below use lockstep disabled.

## CPU pipeline

![Dual-issue M1B pipeline from the instruction queue through two execution slots to ordered writeback and the register file](docs/images/blockdiagram.svg)

| Stage | Operation |
|---|---|
| **F · Fetch** | Predict with the BTB and return stack, align 16- and 32-bit instructions, and check whether two instructions can issue together. |
| **X · Execute** | Slot 0 handles the older instruction. Slot 1 accepts a simple integer operation or an eligible branch or jump. Both slots share redirect logic. |
| **W · Write back** | Retire up to two instructions in program order. If both write the same register, the younger value wins. |

An independent load followed by an integer add can pair. Reversing their order
puts the load in slot 1, so it waits. A same-pair read-after-write dependency
also splits the pair. See the [pairing rules](docs/p2b.md) and [RTL](rtl/core.v).

### Timing diagram

![Five-cycle example showing two independent instructions retiring together in cycle 3 and a dependent pair split across cycles 4 and 5](docs/images/timing.svg)

The example assumes the first two instructions share a fetch block. The two
results forward to SUB in cycle 3. AND reads the result of SUB, so it issues one
cycle later. The diagram illustrates pipeline behavior with a ready instruction
queue. Memory waits and redirects can extend the schedule.

## Performance

### Configuration

**Balanced** uses the smaller general-purpose build. **Speed-tuned** uses a larger
image optimized for benchmark throughput. The columns compare software builds
on the same hardware in each row. Higher CoreMark/MHz is better.

| CPU configuration | Fetch | Issue | Balanced | Speed-tuned |
|---|---:|---:|---:|---:|
| Baseline | 32 bits | 1 | 3.078 | 3.355 |
| Wide fetch | 64 bits | 1 | 3.096 | 3.364 |
| **Optimized dual issue · SG4** | **64 bits** | **2** | **3.844** | **4.177** |

The optimized core completed the two builds in **1,040,668** and **957,599**
cycles, about **1.25×** the throughput of the original single-issue baseline.
The first two rows use the [earlier configuration sweep](docs/p2b.md).
All rows assume a single-cycle synchronous memory with bus error reporting
disabled. These four-iteration CPU simulations fall below the ten-second
minimum for an official score. The estimate is 4,000,000 divided by elapsed cycles.

[Cycle counts and build IDs](docs/results/coremark.csv) · [SoC and bus-error tests](docs/verification.md)

### Core area and timing

<details>
<summary>Optimized native CPU parameters used for the 28 nm comparison</summary>

```verilog
.FETCH64(1), .ISSUE_WIDTH(2), .BP_EXPORT_REG(1),
.RF_LATCH(1), .IBUF_LATCH(1),
.Y_CARRY_SELECT(1), .PIPELINED_BTB(1),
.MUL_FAST_WB(1), .IBUF_SPARSE(1),
.DBG_PARALLEL(1), .INSTRET_FAST(1),
.TRIGGER_EARLY(1), .STALL_PARALLEL(1)
```

Use these overrides on `cpu_m1b_top`. The latch implementation also requires
a technology-specific clock gate. See the [latch integration notes](docs/latch.md).

</details>

TSMC 28 nm HPC+ estimates for the optimized dual-issue CPU with latch-based
register file and instruction buffer. Area comes from Design Compiler before
ECOs. Frequency and hold margins come from PrimeTime after ECOs across six corners
per cell family. The measurements exclude SoC memories and peripherals.

| CPU metric | LVT · speed target | SVT · power target |
|---|---:|---:|
| Worst-corner period | 1.661 ns | 5.991 ns |
| Estimated maximum clock | **602.05 MHz** | **166.92 MHz** |
| Minimum hold slack | +10.43 ps | +20.29 ps |
| Cell area | 24,828.4 µm² | 22,840.1 µm² |
| NAND2 equivalents | 65.7 kGE | 60.4 kGE |

The LVT limiting path runs from the debug register selector to debug read data.
Both builds remain pre-layout. Endpoint warnings and capacitance, fanout and
transition violations remain open. [Corner results](docs/results/timing.csv) ·
[Constraints and ECO details](docs/spyglass.md)

### Power

SVT at TT, 0.8 V and 25 °C, using gate-level VCS activity and PrimeTime.
Active and wait-for-interrupt tests use 100 MHz. The stopped test removes the clock.

| CPU state | P7 + P8 | SG4 | Change |
|---|---:|---:|---:|
| CoreMark active | 551.68 µW | **546.61 µW** | −0.92% |
| Wait for interrupt | 102.36 µW | 104.30 µW | +1.89% |
| Clock stopped | 11.02 µW | 10.99 µW | −0.34% |

[Power and leakage data](docs/results/power.csv) · [Sampling method](docs/trigger-stall.md)

## Supported instruction sets

RV32IMC with Zba, Zbb, Zbs, Zicond, Zicsr and Zifencei. RV32A is optional.
The [CPU integration guide](rtl/README.md) covers the native interfaces and parameters.

## Top-level modules

| Integration | Module | FuseSoC core |
|---|---|---|
| Native instruction and data ports | `cpu_m1b_top` | `wisilicon:m1b:top` |
| AXI4-Lite wrapper | `cpu_m1b_axil_top` | `wisilicon:m1b:top` |
| Dual-core lockstep wrapper | `cpu_m1b_dcls_top` | `wisilicon:m1b:top` |
| Reference SoC with AXI4 and APB4 | `magpie_m1b_soc_top` | `wisilicon:m1b:soc` |

## Verification

| Check | SG4 result |
|---|---|
| VCS against Spike | 99/99 passed |
| Register file × instruction buffer | All four FF/latch combinations passed dual retirement, fetch and both CoreMark builds |
| Cold and warm reset | Passed on LVT and SVT gate netlists |
| Yosys equivalence | DIV, BMU and compressed decoder passed |
| SpyGlass RTL lint | Four profiles passed after reviewed waivers |
| Advanced CDC / RDC | Incomplete due to missing feature licenses |

The optimized profile has 44 reviewed warnings and 43 intentional latch findings.
[Raw and audited counts](docs/results/lint.csv) · [Warning inventory](flow/lint/spyglass/reviewed.csv) ·
[Verification report](docs/spyglass.md)

## Getting started

Install Python 3.12, PyYAML, FuseSoC, Verilator, a C++17 compiler and GNU Make.
Run these checks from the repository root.

```bash
python3.12 tools/check_fusesoc.py
python3.12 tools/gen_config.py --check
fusesoc --cores-root=. run --target=lint_dual wisilicon:m1b:top
```

See [test commands and dependencies](docs/verification.md) for VCS, Spike,
formal checks and CoreMark. Supply your own benchmark images, licensed tools
and foundry libraries. Compile M1A and M1B separately because they share some
internal module names.

## Documentation

- [Design plan](docs/p2.md) · [Pairing study](docs/pairing-review.md) · [Source revision](docs/upstream.json)
- [Latch arrays](docs/latch.md) · [Latch timing](docs/latch-eco.md)
- [ALU and BTB](docs/alu-btb.md) · [Multiplier and instruction buffer](docs/mul-ibuf.md)
- [Debug and counters](docs/debug-counter.md) · [Triggers and stalls](docs/trigger-stall.md)
- [ASIC implementation notes](flow/asic/reference/ECO.md) · [SoC IP-XACT](release/ipxact/index.html)

## Repository layout

| Directory | Contents |
|---|---|
| `rtl/` | CPU RTL, wrappers and FuseSoC definitions |
| `soc/`, `ip/` | SoC integration, buses, memories and peripherals |
| `dv/`, `flow/` | Verification, lint and ASIC reference flows |
| `sw/`, `tools/` | Firmware, examples and configuration tools |
| `docs/`, `release/` | Design notes, measurement summaries and IP-XACT |

## License

WiSilicon proprietary IP. See the [license](LICENSE) and
[third-party notices](THIRD_PARTY_NOTICES.html).
