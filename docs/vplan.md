# Verification Plan — AXI4-Lite to APB Bridge

## Scope

Verify an AXI4-Lite slave front-end that converts register accesses into APB transfers targeting a small GPIO-style APB peripheral.

## Requirement Traceability

| ID | Requirement | Test | Coverage | Assertion / Check | Evidence |
|---|---|---|---|---|---|
| REQ-RESET-01 | Selected reset phases cancel responses and clear peripheral state | `bridge_reset_test` | phase/outcome bins below | ledger, recovery readbacks, reset assertions | Wave B PASS:60accepted/54completed/6aborted,9events |
| REQ-WR-01 | Accepted AW/W produces one APB write | smoke/random/error/wait | write x register | monitor correlation/model | `sim_results/uvm_regression.txt`: Wave A bounded PASS |
| REQ-RD-01 | Accepted AR returns matching APB read data | smoke/random/error/wait | read x register | independent model | `sim_results/uvm_regression.txt`: Wave A bounded PASS |
| REQ-ERR-01 | Invalid address returns SLVERR without write side effect | `bridge_error_test` | OKAY/SLVERR | initialized readbacks | `sim_results/uvm_regression.txt`: Wave A bounded PASS |
| REQ-WAIT-01 | APB waits postpone response and preserve payload | `bridge_wait_state_test` | zero/three waits | SETUP/ACCESS stability | `sim_results/uvm_regression.txt`: Wave A bounded PASS |
| REQ-STALL-01 | B/R VALID and payload hold until handshake | `bridge_stall_test` | direction x zero/one/three stalls | assertions, exactly-one completion | Wave B PASS:6transactions, isolated B/R controls |
| REQ-COV-01 | Measure requirement-directed native bins | positive tests only | fixed v1 bins below | known-hit/miss probe, export and merge | Wave B PASS:34/34selected bins, `docs/coverage_report.txt` |

## Test Intent

## Wave B Contract v1 — fixed before regression (2026-10-04)

AW/W are accepted together only when both VALID signals are high. AW-only/W-only offers are not partial acceptance. A logical request is that joint handshake or an AR handshake. Reset cancels any unconsumed response, including after APB completion; it never erases the historical APB/commit count. Peripheral DATA/DIR separately reset to zero. No reset-time drain is required.

| Observed selected phase | Accepted | APB completed | Response consumed | Reset outcome |
|---|---|---|---|---|
| Idle | no | no | no | unaccepted |
| AW-only offer | no | no | no | unaccepted |
| W-only offer | no | no | no | unaccepted |
| Write SETUP | joint AW/W | no | no | pre-APB abort |
| Write ACCESS wait | joint AW/W | no | no | pre-APB abort |
| B stall | joint AW/W | yes | no | post-APB abort; commit retained |
| Read SETUP | AR | no | no | pre-APB abort |
| Read ACCESS wait | AR | no | no | pre-APB abort |
| R stall | AR | yes | no | post-APB abort |

Monitor events define acceptance, APB completion, response handshake and one event per reset assertion, not every reset-held cycle. Startup reset is separate. Check accepted = completed + aborted_by_reset + outstanding; pre/post-APB aborts, no unsolicited/early/stale response, no duplicate APB completion and same-address/different-data recovery. READY release consumes a held response once. Bounds assume APB eventually ready and READY eventually released, not fairness/throughput guarantees.

Functional denominator v1: register x direction (8), valid write mask {zero,single-byte,partial-multi-byte,full} (4), response {OKAY,SLVERR} (2), completed APB waits {zero,three} (2), direction x response stall {zero,one,three} (6), selected observed reset phase (9), reset outcome {unaccepted,pre-APB,post-APB} (3): 34 bins. Abort/reset events are sampled separately from completed responses. Startup reset, address aliases, unselected invalid addresses, data-bit patterns, waits/stalls other than 0/1/3, other reset phases and unnecessary Cartesian crosses are explicit exclusions. Native sampling/export must be proven; counters/line/toggle are not native functional coverage substitutes.

Original task AC13 remains accepted and unchanged. Wave B reset/assertion/coverage gates are separate. UVM_NO_DPI and mostly-two-state initialization do not prove backdoor/DPI or four-state X propagation.

- `bridge_smoke_test`: minimal write/read path to prove the harness is connected.
- `bridge_random_rw_test`: random aligned accesses across valid registers.
- `bridge_error_test`: out-of-map address and error response propagation.
- `bridge_wait_state_test`: delayed `pready` with stable APB controls.

## Closure Criteria

- All planned tests complete with zero UVM errors.
- Functional coverage bins for valid addresses, read/write directions, OKAY/error responses, and wait states are hit.
- Assertions report zero failures.
- Any waived item is documented in `docs/bug_log.md`.

## Current Status

The real UVM class/interface integration executed on 2026-10-04 with Verilator 5.052, Accellera UVM 2020.3.1 and Z3 4.15.4 on Ubuntu VMware. Smoke/random/error/wait each pass seeds1/17/73; stimulus/APB/scoreboard counts agree and pending queues drain. The 14-transfer error test checks six invalid responses plus DATA/DIR readbacks against pre-initialized model state. Every wait-test transfer has three ACCESS waits and unchanged payload. Read-data/response faults fail their actual scoreboard checker, not compilation or timeout. Evidence: `sim_results/uvm_regression.txt`.

Wave B adds source-matched selected reset/stall/assertion/native coverage proof:15positive runs,350checked completions,6reset aborts;9intended-checker controls and clean recovery. Native34/34selected bins merge from positive runs only, with fixed exclusions and no missing selected bins. Optional properties are included and selected antecedents exercised; AR-blocking property is included but not independently exercised, so there is no blanket assertion/formal closure. Evidence: `sim_results/uvm_regression.txt`, `docs/coverage_report.txt`. The separate model/portable suite remains independent evidence. `UVM_NO_DPI`, mostly-two-state initialization, unselected phases/traffic, owner mastery and board gates remain explicit limits.

## Executed portable requirements

Evidence for these checks is `sim_results/portable_regression.txt`; implementation is `tb/portable/gpio_control_tb.sv`.

| ID | Requirement / stimulus | Independent check | Scope |
|---|---|---|---|
| GPIO-APP | Configure DIR, DATA, SET and CLR; preserve an unrelated status bit | Masked output is 0x00000102; readback matches reference state | Real integrated `axi_gpio_control` top plus delayed-slave harness |
| GPIO-BYTE | All 16 strobes on DATA/DIR/SET/CLR, including zero | Per-byte model checks state after every write | Directed exhaustive strobe values, not exhaustive state space |
| GPIO-DECODE | Invalid high address, unaligned address, unmapped offset | SLVERR and no state change; read returns zero | ADDR_WIDTH=12 |
| BUS-SKEW | Address-first and data-first writes | Exactly one completed APB transfer per response | Single outstanding serialized access |
| BUS-WAIT | APB delays 0..3 cycles and stalled AXI B/R | Setup/access payload stability, no early response, stable response | Test-only APB delay adapter, no RTL clock-domain crossing |
| RESET-ABORT | Reset during a stalled APB access | GPIO/control reset, no stale response, subsequent access succeeds | One abort point; not exhaustive reset phase coverage |
| BUS-RANDOM | 64 deterministic write/read pairs per seed | Independent expected state and response | Seeds 1, 17, 73 |
| CHECKER-FAULT | Flip APB read-data bit0 or error polarity | Specific data/response checker fails with exit1 and no PASS | Negative controls; not extra passing DUT cases |
| MODEL-CONTRACT | All strobes, valid/invalid address functions and readback | 597 standalone package comparisons | Shared UVM model functions only; not UVM integration |

Scenario/check counters are not functional coverage percentages. Simultaneous AR versus writes, continuous throughput/fairness, all reset phases, formal proof, whole-design coverage, synthesis/STA and physical-board behavior remain unverified. Wave B separately executes selected assertions and native requirement bins; this does not establish complete protocol verification.
