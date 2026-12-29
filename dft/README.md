# Scan and stuck-at test

| Step | Result |
|---|---|
| Synthesis to generic gates | 513 gates, 148 flip-flops |
| Scan insertion | One chain through all 148 flip-flops |
| Scan netlist against the RTL, `scan_en` = 0 | All 157 registers and outputs proved equal |
| Stuck-at faults on the gate, register and port pins | 4,224, or 2,402 after merging equivalent ones |
| **Fault coverage** | **99.67 %**: 4,210 detected, 14 proved untestable, none undecided |
| Patterns | 73, which take 11,025 clock cycles through the chain |

## How it works

1. Random patterns find the easy faults, 66.6 % of the total.
2. For each remaining fault, a SAT solver compares the good circuit with the broken one. It returns a pattern that shows the difference, or proves that none exists.
3. A greedy pass keeps a small set of patterns that still covers every testable fault.
4. Icarus Verilog shifts the patterns through the real chain. This check does not use the fault simulator that chose them.

| Replay in Icarus Verilog | Result |
|---|---|
| Good netlist | 73 of 73 patterns pass |
| 60 netlists, each with one testable fault | 60 fail, as they must |
| 14 netlists, each with one untestable fault | 14 pass, as they must |

All 14 untestable faults sit in the GPIO write path, where the address and the write state are decoded twice. When one copy is stuck at 1, the other still blocks the write, so no output or register can change.

## Limits

- Generic Yosys gates, not a foundry library, so there is no area, timing or scan reordering.
- One stuck-at fault at a time. No transition faults, compression or memory BIST.
- Faults on the clock, the reset and the scan multiplexers are not in the count. The replay does shift a `0011` sequence through the chain first.
- The test generator is the Python script in this folder, not a commercial tool.

```bash
python dft/run_dft.py --output out/dft
```
