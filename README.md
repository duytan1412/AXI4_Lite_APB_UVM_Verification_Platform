# AXI4-Lite to APB Bridge: RTL and UVM Verification

[![RTL regression](https://github.com/duytan1412/AXI4_Lite_APB_UVM_Verification_Platform/actions/workflows/ci.yml/badge.svg)](https://github.com/duytan1412/AXI4_Lite_APB_UVM_Verification_Platform/actions/workflows/ci.yml)
[![UVM regression](https://github.com/duytan1412/AXI4_Lite_APB_UVM_Verification_Platform/actions/workflows/uvm.yml/badge.svg)](https://github.com/duytan1412/AXI4_Lite_APB_UVM_Verification_Platform/actions/workflows/uvm.yml)

A SystemVerilog bridge that turns AXI4-Lite accesses into APB transfers and drives a GPIO peripheral. It is verified twice with open-source tools: a UVM environment on Verilator and a self-checking RTL regression on Icarus Verilog.

| | Result |
|---|---|
| UVM | 7 tests, 13 passing runs, 316 checked transactions, 34 of 34 planned functional coverage bins |
| Injected faults, UVM | 9 of 9 caught by the intended checker or assertion |
| RTL regression | 3 seeds, more than 3,100 checks per seed, 2 of 2 injected faults caught |
| RTL bugs found and fixed | 3 in the bridge and GPIO, 3 in the two smaller blocks ([bug log](docs/bug_log.md)) |

## Design

![Bridge datapath](docs/axi_to_apb_datapath.png)

| Block | File |
|---|---|
| AXI4-Lite to APB bridge, 7-state FSM | [`rtl/axi_lite_to_apb_bridge.sv`](rtl/axi_lite_to_apb_bridge.sv) |
| APB GPIO with `DATA`, `DIR`, `SET`, `CLR` and byte strobes ([register map](docs/register_map.md)) | [`rtl/apb_gpio.sv`](rtl/apb_gpio.sv) |
| Top level | [`rtl/axi_gpio_control.sv`](rtl/axi_gpio_control.sv) |

The bridge handles one transaction at a time. It accepts `AW` and `W` together once both are valid, holds the APB payload stable through wait states, and returns `PSLVERR` as AXI `SLVERR`.

## UVM environment

![UVM architecture](docs/verification_architecture.png)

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

## Run it

RTL regression (Python 3 and Icarus Verilog 13.0):

```bash
python scripts/run_portable.py --output out
```

UVM regression (Linux, Verilator 5.052, Accellera UVM 2020.3.1, Z3):

```bash
bash scripts/run_uvm_all.sh /path/to/verilator /path/to/uvm-core /path/to/z3 /tmp/uvm-out
```

## Smaller blocks

Two standalone slaves came before the bridge, each with its own self-checking testbench:

| Block | Result |
|---|---|
| [`blocks/apb_ram`](blocks/apb_ram): 256-word APB memory | 408 transfers, 2,789 checks, 3 of 3 injected faults caught |
| [`blocks/axi4_lite_slave`](blocks/axi4_lite_slave): four-register AXI4-Lite slave | 191 writes, 133 reads, 1,201 checks, 1 of 1 injected fault caught |

## Scope

Simulation only: no synthesis, timing or board run. One clock, 32-bit data, 12-bit address, one transaction in flight. UVM runs without DPI, so backdoor access is not used.

Bi Duy Tan · [github.com/duytan1412](https://github.com/duytan1412) · [MIT License](LICENSE)
