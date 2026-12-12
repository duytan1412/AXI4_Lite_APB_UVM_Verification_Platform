# AXI4-Lite to APB Bridge with GPIO — RTL and Verification

An AXI4-Lite to APB bridge driving an APB GPIO peripheral, written in SystemVerilog and verified at two levels:

- a **self-checking RTL regression on open-source Icarus Verilog** — one command, three seeds, plus fault-injection runs that prove the checkers can fail;
- a **UVM environment** (driver, monitor, scoreboard, functional coverage, SVA) that runs on Verilator with the Accellera UVM library; its last run is archived from 2026-10-04 and was not repeated for this revision (see [UVM environment](#uvm-environment)).

This is the capstone of three smaller projects: an [APB slave](https://github.com/duytan1412/AMBA_APB_UVM), an [AXI4-Lite slave](https://github.com/duytan1412/AMBA_AXI4_Lite_UVM) and a set of [FPGA labs](https://github.com/duytan1412/FPGA-PYNQ-Z2-Labs). Target audience: reviewers of a junior Design Verification / digital design profile.

## Design under test

![AXI4-Lite to APB bridge datapath](docs/axi_to_apb_datapath.png)

| Block | File | Role |
|---|---|---|
| Bridge | [`rtl/axi_lite_to_apb_bridge.sv`](rtl/axi_lite_to_apb_bridge.sv) | Converts AXI4-Lite read/write transactions into APB `SETUP`/`ACCESS` transfers and returns the APB result as the AXI response |
| GPIO | [`rtl/apb_gpio.sv`](rtl/apb_gpio.sv) | APB peripheral with `DATA`, `DIR`, `SET` and `CLR` registers and byte strobes |
| Top | [`rtl/axi_gpio_control.sv`](rtl/axi_gpio_control.sv) | Bridge and GPIO connected together |

Register map ([details](docs/register_map.md)):

| Offset | Name | Access | Function |
|---:|---|---|---|
| `0x00` | `DATA` | RW | GPIO output data |
| `0x04` | `DIR` | RW | Direction, 1 = output |
| `0x08` | `SET` | WO | Write 1 to set bits of `DATA` |
| `0x0C` | `CLR` | WO | Write 1 to clear bits of `DATA` |

Any other or unaligned offset returns `PSLVERR`, which the bridge reports as AXI `SLVERR`. The bridge processes one AXI transaction at a time — a read or a write, never both — and accepts `AW` and `W` together once both are valid.

## Quick start

Requirements: Python 3 and [Icarus Verilog](https://github.com/steveicarus/iverilog) (`iverilog`, `vvp`) on `PATH`.

```bash
python scripts/run_portable.py --output out
```

If Icarus is not on `PATH`, pass `--iverilog <path>` and `--vvp <path>`. Add `--vcd` to keep the waveform of the first seed, or `--seeds 5 9` to choose seeds (default `1 17 73`). The runner installs nothing and writes only to the chosen output directory (`out/` is git-ignored). It exits non-zero on any compile error, simulation error, timeout or missing pass marker.

## What the regression checks

[`tb/portable/gpio_control_tb.sv`](tb/portable/gpio_control_tb.sv) drives the AXI4-Lite side of the real RTL. It compares AXI responses, read data and the GPIO outputs against a register model kept inside the testbench, and checks protocol rules on the internal APB bus (payload stability, `SETUP` before `ACCESS`, transfer counts). It does not compare each APB address with the originating AXI address. The reference model used by the UVM flow, [`tb/uvm/gpio_model_pkg.sv`](tb/uvm/gpio_model_pkg.sv), is checked separately by [`tb/portable/model_contract_tb.sv`](tb/portable/model_contract_tb.sv).

| Area | Checks |
|---|---|
| Register behaviour | All 16 byte-strobe masks on all four registers, atomic set/clear, read-back |
| Address decode | Invalid, aliased and unaligned addresses return `SLVERR` with no side effect |
| AXI channel ordering | `AW` before `W`, `W` before `AW`, stalled `B` and `R` responses |
| APB protocol | Stable `SETUP`/`ACCESS` payload, wait states (inserted by a test-only adapter; the GPIO itself never stalls), `PSTRB` zero on reads, no AXI response before APB completion |
| Reset | Reset during activity, state after reset |

The runner then reuses the same build twice with a fault injected by the test-only adapter on the APB return path (`+FAULT=read-data`, `+FAULT=response`). Each run must stop at the intended checker:

| Fault | Checker that must fire |
|---|---|
| Corrupted APB read data | `Read data` |
| Corrupted APB error response | `write response` |

## Results

Run on 2026-12-12, Icarus Verilog 13.0 (Windows build). Full log with tool versions and source hashes: [`sim_results/portable_regression.txt`](sim_results/portable_regression.txt).

| Run | Checks | AXI writes / reads | APB transfers | Expected `SLVERR` | APB wait cycles | Resets |
|---|---:|---:|---:|---:|---:|---:|
| Reference-model self-check | 597 | – | – | – | – | – |
| Seed 1 | 3,232 | 168 / 102 | 270 | 24 | 222 | 3 |
| Seed 17 | 3,111 | 168 / 102 | 270 | 28 | 184 | 3 |
| Seed 73 | 3,209 | 168 / 102 | 270 | 20 | 200 | 3 |
| Integrated top-level demo | 59 | 4 / 1 | 5 | 0 | 0 | 2 |

Fault-injection runs detected: 2 of 2. APB wait cycles come from the test-only adapter, not from the GPIO.

### Bugs this regression found

| ID | Symptom | Root cause |
|---|---|---|
| BUG-003 | `SET` with all strobes low changed `DATA` | `SET`/`CLR` bypassed the byte mask |
| BUG-004 | Write to `0x100` returned `OKAY` | GPIO decoded only the low 8 address bits |
| BUG-005 | `PSTRB` non-zero during an APB read | Bridge reused the last write strobe |

Full history: [`docs/bug_log.md`](docs/bug_log.md).

## UVM environment

![UVM verification architecture](docs/verification_architecture.png)

The UVM testbench lives in [`tb/uvm/bridge_uvm_pkg.sv`](tb/uvm/bridge_uvm_pkg.sv) and [`tb/uvm/tb_top.sv`](tb/uvm/tb_top.sv), with protocol assertions in [`tb/if/`](tb/if). Tests: `bridge_smoke_test`, `bridge_random_rw_test`, `bridge_error_test`, `bridge_wait_state_test`, `bridge_reset_test`, `bridge_stall_test`, `bridge_coverage_test`.

It was run on Linux with Verilator, an Accellera UVM source tree, the Z3 solver, GNU Make and a C++ compiler. Set the three tool paths first:

```bash
VERILATOR=/path/to/verilator UVM_ROOT=/path/to/uvm Z3=/path/to/z3
python scripts/run_uvm.py --verilator "$VERILATOR" --uvm-root "$UVM_ROOT" --solver "$Z3" \
  --output out-uvm --build-dir build-uvm --test bridge_smoke_test --seed 1
```

**Status: the UVM flow was not re-run for this README.** The most recent UVM run is archived from 2026-10-04 (Verilator 5.052, Accellera UVM 2020.3.1, Ubuntu): summary in [`sim_results/uvm_regression.txt`](sim_results/uvm_regression.txt), functional coverage bins in [`docs/coverage_report.txt`](docs/coverage_report.txt), raw per-run logs in [`sim_results/waveB_evidence.json`](sim_results/waveB_evidence.json). Treat those as historical until regenerated. The plan they were measured against is [`docs/vplan.md`](docs/vplan.md); the replay procedure is in [`docs/gpio_control_demo.md`](docs/gpio_control_demo.md).

## Repository layout

```text
rtl/                        Bridge, GPIO and integrated top
tb/portable/                Self-checking testbenches (Icarus) and runner unit tests
tb/if/                      AXI4-Lite and APB interfaces with assertions
tb/uvm/                     UVM package, top, reference model, runner unit tests
scripts/run_portable.py     One-command RTL regression with fault injection
scripts/run_uvm.py          Verilator + UVM runner
scripts/run_regression.ps1  PowerShell entry point (Verilator; VCS/Xcelium templates)
scripts/check_claims.py     Blocks unsupported wording in the docs
sim_results/                Regression logs
docs/                       Verification plan, register map, bug log, diagrams
```

Further reading: [cross-bus transaction trace](docs/bridge_transaction_trace.md), [latency and error propagation](docs/latency_error_propagation.md).

## Limitations

- Simulation only: no synthesis, timing analysis or board test.
- The portable regression uses procedural checks; SVA is compiled only in the UVM flow.
- One AXI transaction in flight at a time, single clock, default parameters (32-bit data, 12-bit address).
- The UVM flow uses `UVM_NO_DPI`, so UVM backdoor access and other DPI features are not exercised.
- Functional coverage in the archived UVM run covers a selected set of bins defined in the verification plan, not the whole design.
- The CI workflow ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) lints the RTL with Verilator; the portable regression runs locally with `python scripts/run_portable.py`; the VCS/Xcelium templates have never been executed.

## Author and license

Bi Duy Tan — [github.com/duytan1412](https://github.com/duytan1412). Released under the [MIT License](LICENSE).
