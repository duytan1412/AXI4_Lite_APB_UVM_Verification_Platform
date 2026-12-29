# AXI4-Lite to APB Bridge: RTL, UVM, Formal and Scan Test

[![RTL regression](https://github.com/duytan1412/AXI4_Lite_APB_UVM_Verification_Platform/actions/workflows/ci.yml/badge.svg)](https://github.com/duytan1412/AXI4_Lite_APB_UVM_Verification_Platform/actions/workflows/ci.yml)
[![Formal and DFT](https://github.com/duytan1412/AXI4_Lite_APB_UVM_Verification_Platform/actions/workflows/formal_dft.yml/badge.svg)](https://github.com/duytan1412/AXI4_Lite_APB_UVM_Verification_Platform/actions/workflows/formal_dft.yml)
[![UVM regression](https://github.com/duytan1412/AXI4_Lite_APB_UVM_Verification_Platform/actions/workflows/uvm.yml/badge.svg)](https://github.com/duytan1412/AXI4_Lite_APB_UVM_Verification_Platform/actions/workflows/uvm.yml)

A SystemVerilog bridge that turns AXI4-Lite accesses into APB transfers and drives a GPIO peripheral. It is verified three ways with open-source tools: a UVM environment, a self-checking RTL regression and a formal proof. It then gets a scan chain and a generated stuck-at test.

| | Result |
|---|---|
| UVM | 7 tests, 13 passing runs, 316 checked transactions, 34 of 34 planned functional coverage bins |
| Injected faults, UVM | 9 of 9 caught by the intended checker or assertion |
| RTL regression | 3 seeds, more than 3,100 checks per seed, 2 of 2 injected faults caught |
| Formal proof | 26 assertions proved for any number of cycles, 9 of 9 injected faults caught |
| Scan test | 148 flip-flops in one chain, 99.67 % stuck-at coverage with 73 patterns |
| Timing on a Zynq-7020, 125 MHz | Setup slack 2.573 ns, hold slack 0.115 ns, 99 LUTs, 148 flip-flops |
| RTL bugs found and fixed | 4 in the bridge and GPIO, 3 in the two smaller blocks ([bug log](docs/bug_log.md)) |

## Design

![Bridge datapath and state machine](docs/bridge_datapath.svg)

| Block | File |
|---|---|
| AXI4-Lite to APB bridge, 7-state FSM | [`rtl/axi_lite_to_apb_bridge.sv`](rtl/axi_lite_to_apb_bridge.sv) |
| APB GPIO with `DATA`, `DIR`, `SET`, `CLR` and byte strobes ([register map](docs/register_map.md)) | [`rtl/apb_gpio.sv`](rtl/apb_gpio.sv) |
| Top level | [`rtl/axi_gpio_control.sv`](rtl/axi_gpio_control.sv) |

The bridge handles one transaction at a time. It accepts `AW` and `W` together once both are valid, holds the APB payload stable through wait states, and returns `PSLVERR` as AXI `SLVERR`. Every output comes from registers alone, so no path runs from an input to an output, as AXI requires.

![Write with wait states, and a read that returns SLVERR](docs/bridge_waveforms.svg)

## UVM environment

![UVM environment](docs/verification_architecture.svg)

Driver, monitor, scoreboard with a reference model, functional coverage and protocol assertions: [`tb/uvm/bridge_uvm_pkg.sv`](tb/uvm/bridge_uvm_pkg.sv), [`tb/if/`](tb/if).

| Test | What it exercises |
|---|---|
| `bridge_smoke_test` | One write and one read |
| `bridge_random_rw_test` | 32 random accesses, seeds 1, 17 and 73 |
| `bridge_error_test` | Invalid addresses return `SLVERR` and change nothing |
| `bridge_wait_state_test` | Three APB wait cycles on every transfer |
| `bridge_reset_test` | Reset in nine different transaction phases |
| `bridge_stall_test` | `B` and `R` held for 0, 1 and 3 cycles |
| `bridge_coverage_test` | Every register, direction and strobe class |

Requirements, coverage bins and what is left out are in the [verification plan](docs/vplan.md). Results are in [`sim_results/uvm_regression.txt`](sim_results/uvm_regression.txt).

## Formal proof

[`formal/`](formal) proves the bridge against free inputs: any address, data, wait pattern and reset time. The assertions cover ordering, data, the APB protocol and progress. The same run breaks the RTL nine ways, and each fault is caught by the intended check.

## Scan and stuck-at test

[`dft/`](dft) maps the design to gates, links all 148 flip-flops into a scan chain and proves that the result still equals the RTL. It then generates patterns for 4,224 stuck-at faults: 4,210 are detected and the other 14 are proved untestable. Icarus Verilog replays the patterns on the good netlist and on 60 netlists with a fault built in, and all 60 fail. The log is in [`sim_results/formal_dft.txt`](sim_results/formal_dft.txt).

## Timing

[`vivado/`](vivado) places and routes the bridge and GPIO on their own, out of context, for the `xc7z020clg400-1` at 8 ns. The blocks on each side may use 2 ns of the clock, and setup is met with that budget. Hold is checked between the flip-flops inside. Hold at the ports has to be checked in the full design, because it depends on where the neighbours are placed. The [reports](vivado/reports) also confirm that no path runs from an input to an output.

## Run it

RTL regression (Python 3 and Icarus Verilog 13.0):

```bash
python scripts/run_portable.py --output out
```

Formal proof and scan test (Python 3 and [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build)):

```bash
python formal/run_formal.py --output out/formal
python dft/run_dft.py --output out/dft
```

UVM regression (Linux, Verilator 5.052, Accellera UVM 2020.3.1, Z3):

```bash
bash scripts/run_uvm_all.sh /path/to/verilator /path/to/uvm-core /path/to/z3 /tmp/uvm-out
```

Timing (Vivado 2026.1):

```bash
vivado -mode batch -source vivado/timing.tcl -tclargs out/timing
```

## Smaller blocks

Two standalone slaves came before the bridge, each with its own self-checking testbench:

| Block | Result |
|---|---|
| [`blocks/apb_ram`](blocks/apb_ram): 256-word APB memory | 408 transfers, 2,789 checks, 3 of 3 injected faults caught |
| [`blocks/axi4_lite_slave`](blocks/axi4_lite_slave): four-register AXI4-Lite slave | 191 writes, 133 reads, 1,201 checks, 1 of 1 injected fault caught |

## Scope

Simulated, proved, mapped to gates and routed out of context. It has not run on a board. One clock, 32-bit data, 12-bit address, one transaction in flight. UVM runs without DPI, so backdoor access is not used.

Bi Duy Tan · [github.com/duytan1412](https://github.com/duytan1412) · [MIT License](LICENSE)
