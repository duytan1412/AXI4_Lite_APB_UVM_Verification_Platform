# Bug Log

| ID | Status | Area | Symptom | Root Cause / Note |
|---|---|---|---|---|
| BUG-001 | Partial evidence item | Regression / coverage | UVM logs and source hashes now recorded; numeric coverage remains open | Verilator5.052/UVM2020.3.1 executes four tests x three seeds and two faults; incomplete bins/no measured denominator prevent coverage closure |
| BUG-002 | Functional log proof; waveform open | Wait states | Real three-cycle wait adapter and stability/early-response checks execute |32waited transfers/96cycles per seed with zero UVM errors; no UVM waveform or exhaustive wait/backpressure claim |

## Portable RTL defects reproduced and fixed on 2026-10-01

| ID | Type | Before-fix failure | Root cause and repair | Evidence |
|---|---|---|---|---|
| BUG-003 | DUT byte-enable | SET with strobe=0 changed DATA from 0x12345678 to 0xffffffff | SET/CLR bypassed byte masking; mask write data before OR/AND | `+CASE=strobe` fails before patch, passes after; all 16 masks checked on four registers |
| BUG-004 | DUT decode | Write 0x100 returned OKAY with ADDR_WIDTH=12 | Peripheral decoded only paddr[7:0]; decode full parameter width | `+CASE=decode` fails before patch, passes after |
| BUG-005 | DUT read-side control | PSTRB stayed nonzero during APB read | Bridge reused last write mask for every FSM state; zero by default, enable only write SETUP/ACCESS | `+CASE=protocol` fails before patch, passes after |

`sim_results/portable_regression.txt` preserves the observed failures, subsequent passing results and current source fingerprints. Local Icarus compilation initially exited -1073741515 before elaboration; adding its existing bin directory only to the child-process PATH allowed its packaged backend dependencies to load. No installation or system PATH change was required. This runtime issue is separate from the RTL defects.

Historical portable simulations do not prove silicon, synthesis, UVM coverage or physical-board fixes. Wave B separately measures selected native bins, not whole-design coverage or BUG-002 waveform/exhaustive requirements.

## UVM integration execution - 2026-10-04

The first native DPI build failed at Accellera `uvm_hdl.c`: `hdl vendor backend is missing`. The checked source documents `UVM_NO_DPI` as its tool-independent configuration; Verilator's own pinned regression includes a no-DPI UVM2020.3.1 path. This design uses interface front-door accesses, not HDL backdoor/polling calls. Using that configuration preserves the actual UVM driver, DUT, monitor, independent model, phases and functional checkers; its unused DPI/name-checking limitations are explicit.

The initial real smoke ran successfully but its old small PASS marker lacked seed/test/count/drain provenance and was rejected by the new runner. The maintained testbench now reports planned/sent/APB/scoreboard totals and drained outstanding state, and the runner rejects mismatches. Error stimulus now preloads DATA/DIR and reads them after rejected accesses to check side effects. The wait monitor captures SETUP payload and checks stability through every ACCESS stall. All twelve positive runs pass; read-data/response faults reach the actual scoreboard and fail, then clean smoke passes again. No RTL change was needed for this integration work.

## Wave B checker/reset/coverage - 2026-10-04

The optional old APB/bridge assertion compared SETUP address against the preceding idle cycle; a legal new nonzero address compiled successfully then failed apb_if.sv at runtime. Corrected temporal properties compare observed SETUP or ACCESS wait against next ACCESS/payload, with reset disabling obligations. Same fixture compile0/runtime0 after correction. An intermediate fixture lacked interface PREADY binding (DUT had constant ready); that fixture failure is rejected, not a DUT defect. No functional bridge logic changed to satisfy the checker.

Reset driver now handles selected phase controls and completes sequence items after reset. Monitor tracks actual acceptance/APB/response/reset events and actual GPIO store-site history; reference state updates at APB completion, not delayed response consumption.63items/60accepted/54completed/6aborted(4pre/2post)/56APB/9resets; reset clears peripheral state but not commit history. New same-address/different-data recovery checks reject stale state/response. B/R0/1/3 stalls and selected assertions execute with strict faults. First B/R/early-response controls hit collateral scoreboard errors at handshake and are rejected for isolation; final hooks perturb unconsumed responses and fail only their intended assertion. Checker acceptance was not relaxed.

Native coverage model replaces diagnostic data-low sampling with the predeclared34selected requirement bins, including abort/reset events. A complementary known-hit/miss probe verifies native export/merge. Positive-only merge reports34/34selected bins and no uncovered selected bins; exclusions are in vPlan, not post-run waivers. Mostly-two-state, unselected phases/traffic, AR-blocking antecedent, formal/board and owner gates remain separate. Full cold WIP build and seeds1/17/73/repeated17 plus9isolated controls and clean recovery are recorded in sim_results/uvm_regression.txt.

## Replay acceptance repair - 2026-10-04

The documented fault loop accepted any runner exit 1, including compile/build/tool failure or an uncaught mutation. A maintained test executing the actual shell recipe with an isolated build-failure fixture reproduced exit 0 and continuation to recovery/merge before repair. The recipe now rejects existing/stale output and checks exact test/seed/fault, literal caught flag, current executable source hashes, raw intended checker, exact run command and successful cold or matching reused-build provenance. It fails closed before recovery/merge on invalid receipts. Five maintained recipe tests include fourteen invalid-receipt variants plus valid functional/assertion controls and both build modes. These are orchestration fixtures, not new simulator runs; RTL/TB/runner/tool inputs and retained Wave B proof are unchanged.
