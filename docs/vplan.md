# Verification plan

| Requirement | UVM test | Checked by |
|---|---|---|
| A joint `AW`/`W` handshake produces exactly one APB write | smoke, random, coverage | Scoreboard, write-commit counter |
| An `AR` handshake returns the matching APB read data | smoke, random, coverage | Scoreboard against the reference model |
| An invalid address returns `SLVERR` with no side effect | error | Response check and read-back of `DATA` and `DIR` |
| APB wait states delay the AXI response and keep the payload stable | wait state | `ASSERT_APB_STABILITY`, `ASSERT_RESPONSE_CORRELATION` |
| `B` and `R` hold until the master is ready | stall | `ASSERT_B_STABILITY`, `ASSERT_R_STABILITY` |
| Reset cancels the open transaction and clears the peripheral | reset | `ASSERT_RESET_CONTROLS`, transaction ledger, read-back after reset |

In every run, accepted transactions must equal completed plus reset-aborted, with none left open.

## Functional coverage: 34 bins

| Coverpoint | Bins |
|---|---:|
| Register × direction | 8 |
| Write strobe: none, one byte, some bytes, all bytes | 4 |
| Response: `OKAY`, `SLVERR` | 2 |
| APB wait cycles: 0, 3 | 2 |
| Direction × response stall: 0, 1, 3 cycles | 6 |
| Reset phase: idle, `AW` only, `W` only, write setup, write access, `B` stall, read setup, read access, `R` stall | 9 |
| Reset outcome: nothing accepted, aborted before APB, aborted after APB | 3 |

Left out: start-up reset, other wait and stall lengths, address aliases beyond the tested ones, data bit patterns, and larger crosses.

## Injected faults

| Fault | Must be caught by |
|---|---|
| Wrong read data, wrong response | Scoreboard |
| Early commit, duplicate commit | Write-commit check |
| Unstable APB, `B` or `R` payload | The matching stability assertion |
| Response before APB completion | `ASSERT_RESPONSE_CORRELATION` |
| Control signals active in reset | `ASSERT_RESET_CONTROLS` |

## RTL regression on Icarus Verilog

`tb/portable/gpio_control_tb.sv` covers all 16 strobe masks on all four registers, address decode, `AW`-first and `W`-first writes, 0 to 3 wait cycles, stalled responses, reset during a stalled access, and 64 random write/read pairs for each seed.
