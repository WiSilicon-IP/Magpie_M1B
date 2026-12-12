# Dual-issue pairing review

Historical M1A study. Paths refer to the M1A workspace. Trace data and replay scripts are excluded from M1B.

This sensitivity study uses committed-path instruction order. It measures the
effect of pairing policy in a trace model. No dual-issue RTL is implemented.

## Reproduction of the original study

Running `asym.py` with `base/o2/trace.txt` and `base/ibex/trace.txt` in the local
`.skill/out/perf_1212` workspace gives the following ratios of modeled single-issue
cycles to modeled dual-issue cycles. Slot 1 denotes the younger instruction.

| Allowed in slot 1 | -O2 | Ibex options |
| --- | ---: | ---: |
| ALU | 1.218 | 1.255 |
| ALU and control transfer | 1.282 | 1.312 |
| Also load/store | 1.328 | 1.399 |
| Also MUL | 1.328 | 1.419 |

A fixed ALU slot loses 33.5% and 39.1% of the incremental speedup over
single issue. The corresponding overall throughput losses relative to the
most flexible option are 8.3% and 11.6%. This distinction matters when
estimating an acceptable frequency reduction.

The baseline script reuses observed single-issue gaps after subtracting
adjacent load/MUL dependencies. It has no fetch-width or queue model.
Its taken boundary uses actual direction (flag bit 1), while P2b specifies
predicted direction (bit 2). Its counter for system restrictions counts
blocked attempts, including DIV. The model blocks a second operation of the
same resource class, so a branch and a load can issue together. Limiting
each pair to a single complex instruction would exclude such pairs.

## Revised pipeline sensitivity

A separate replay uses the revised RTL between the two cycle CSR reads.
The recorded X-stage instruction counts are 1,139,275 and 1,088,780.
They use a different sampling window from the benchmark's instret CSR.
The one-wide replay reproduces both timed cycle counts. The greedy in-order
model keeps measured non-dependency gaps, rejects intra-pair RAWs, honors
the younger WAW result, treats DIV and system operations as serializing,
and ends the pair on predicted taken. It accounts for the new load bypass
to BEQ/BNE and store data. Timing, queue contention, exceptions, backpressure
and incorrect-path side effects are outside the replay.

| Pairing policy | -O2 | Ibex options |
| --- | ---: | ---: |
| Younger ALU only | 1.246 | 1.290 |
| Younger ALU or control transfer | 1.316 | 1.360 |
| Also younger load after older ALU only | 1.331 | 1.372 |
| Younger ALU, control transfer or any legal load/store | 1.335 | 1.418 |
| At most one non-ALU instruction in the whole pair, either position | 1.316 | 1.358 |
| One operation per resource class, either position | 1.335 | 1.440 |
| Same, permitting pairs across predicted taken | 1.434 | 1.503 |

The full pairing policy uses 16,279 and 51,875 pairs containing two non-ALU
operations. It achieves modeled IPC of 1.171 and 1.315. The average instruction
lengths are 2.922 and 3.389 bytes, so a sequential 32-bit port delivers at most
1.369 and 1.180 instructions per cycle before alignment and redirect losses.
The faster build therefore needs more sustained fetch bandwidth to realize its
modeled IPC. A 64-bit front end is a practical choice. Test the 32-bit design
as a control.

## Design decision to test

Keep two ALUs, one branch unit, one LSU and one multiplier. Start by allowing
a younger control transfer, with store, MUL and BMU fixed to the older slot.
Measure younger loads following an ALU next. A branch preceding a younger memory
request requires a kill or delayed issue before any observable access, including
MMIO reads. A faulting older load must suppress the younger branch's architectural
effects. Keep the pair boundary on predicted taken until the queue, RAS, exception
and replay behavior are verified. Evaluate the additional muxes, bypass, register
ports and commit logic with the same synthesis constraints. The trace results do
not establish an area or clock-frequency cost.
