# GPIO output-control application

## Useful behavior, bounded claim

AXI master stimulus in the testbench simulates software register accesses to a GPIO control bank; no processor or firmware is integrated. The portable application configures output directions, preserves bit 8, sets bits 0 and 1, clears bit 0 and reads back 0x00000102. SET/CLR commands avoid a software read-modify-write sequence. The design is a peripheral subsystem for a future board design, not a finished physical alarm/medical device. There are no sampled sensor inputs or safety certifications.

`rtl/axi_gpio_control.sv` connects the bridge to the real GPIO peripheral. The integrated demo drives the top's actual AXI ports and checks the output state. The longer regression separately inserts a test-only APB delay adapter so it can exercise wait handling; the integrated peripheral itself is always ready.

## Reproduce

Requirements: Python 3 and installed Icarus Verilog compiler/runtime. Locally verified with Icarus 13.0 on Windows; CI is configured for Linux but has not been run remotely for these edits.

```bash
python -B scripts/run_portable.py --iverilog /path/to/iverilog --vvp /path/to/vvp \
  --output /path/to/owned/portable-run --vcd
python -B -m unittest discover -s tb/portable -p test_runner.py -v
```

For another machine, supply its installed paths or place the tools on PATH. Choose an owned output directory. The runner does not install packages, activate a service or alter persistent environment settings. Its child PATH includes the compiler's existing bin directory for packaged backend libraries. Icarus may use native temporary preprocessor files; the runner does not globally redirect TEMP.

Expected artifacts: `result.json`, version/compile logs, `seed-1.txt`, `seed-17.txt`, `seed-73.txt`, `integrated-demo.txt`, and optional `gpio.vcd`. A nonzero compile/run exit, timeout or missing pass marker fails the command. Keep the evidence while its CV/acceptance claims rely on it; supersede intentionally on a later verified revision. Do not use a prior PASS after editing source: compare `sourceSha256` or rerun.

## What to inspect in an interview

1. Explain the direction/data/set/clear register map and why zero-strobe writes must not change state.
2. Run the integrated demo; locate `DEMO_PASS outputs=00000102 direction=00000103`.
3. Explain BUG-003/004/005 using before-fix failures and the small RTL diff.
4. In the waveform inspect SETUP, ACCESS stalls, transfer completion, and B/R stability under backpressure.
5. Explain why a model match count is not UVM functional coverage and why a simulated output is not a board measurement.

## Counter definitions and checker acceptance

`expected_slverr` (previously ambiguously printed as `errors`) counts invalid-address operations only after the expected response and data/state checks pass. The three seeds produce 24/28/20 such expected responses, not failing assertions. A mismatch calls `$fatal` and fails the run. The 815 completed APB transfers across three seeds and the integrated demo are not 815 independent tests or a coverage percentage. Eight Python runner tests validate process/output handling, not eight DUT features.

Every normal run also deliberately flips APB read-data bit 0 and, separately, APB error polarity. Both negative-control simulations must exit 1 at the specific data/response checker, without a PASS marker. A timeout or compiler failure does not satisfy that gate. `--fault read-data` or `--fault response` injects the same fault into the main regression and must make the runner itself exit 1 with JSON status FAIL. Use a separate owned output directory for these failures. None of these hooks modifies synthesizable RTL.

The standalone shared UVM model package has an Icarus contract test (597 comparisons). This verifies package functions, not the UVM monitor, scoreboard class, phases, covergroups or simulator integration. The portable DUT reference model remains separate, byte-based code.

## Real UVM replay and acceptance

Requirements: existing Verilator 5.052, Accellera UVM 2020.3.1 source (root contains `src/uvm_pkg.sv`), Z3 and a C++ compiler/make. The verified configuration used Z3 4.15.4, GCC 15.2 and Ubuntu 26.04.1 VMware. No private Windows path, SSH identity or task hub is needed by the repo runner. On Linux invoke the helper for the maintained `run_regression.ps1` Verilator backend; with PowerShell the same options are exposed as `-Simulator verilator`. It installs nothing.

```bash
python -B scripts/run_uvm.py --verilator /path/to/verilator --uvm-root /path/to/uvm \
  --solver /path/to/z3 --output /path/to/owned/positive/smoke \
  --build-dir /path/to/owned/uvm-build --test bridge_smoke_test --seed 1
for seed in 1 17 73; do
  for test in bridge_smoke_test bridge_random_rw_test bridge_error_test bridge_wait_state_test; do
    python -B scripts/run_uvm.py --verilator /path/to/verilator --uvm-root /path/to/uvm \
      --solver /path/to/z3 --output "/path/to/owned/$test-seed$seed" \
      --build-dir /path/to/owned/uvm-build --test "$test" --seed "$seed" --reuse-build || exit 1
  done
done
```

The runner separates SV compile/elaboration, native build and execution, bounds stage/overall timeouts, records commands, tools, dependency/source hashes and exit codes in `result.json`, and rejects missing/duplicate/stale completion. Reuse requires an exact build contract and binary hash; an old PASS is not reused after source/tool/library changes. Run artifacts stay outside the source checkout. Supply `--source-revision <HEAD>` when replaying a source snapshot without Git metadata; WIP hashes, not HEAD alone, identify executed bytes.

Each positive run requires one `UVM_RESULT_PASS` for the requested test/seed/fault, bounded counts, zero outstanding requests and no unexpected UVM errors/fatals. Without reset, planned/sent/APB/scoreboard counts agree. The reset test instead requires 63 items, 60 accepted requests = 54 completed + 6 reset-aborted + 0 outstanding, 56 APB completions and 9 selected reset events; the three unaccepted idle/AW-only/W-only controls are not accepted requests. Four aborts occur before APB, two after APB but before response consumption. Reset clears current DATA/DIR, not historical APB/store counts. Error stimulus initializes DATA/DIR and checks six invalid accesses plus no-side-effect readbacks. Wait stimulus inserts three ACCESS waits. Randomization failure is fatal, never substituted. `UVM_ACCEPT`, `UVM_OBS` and `UVM_RESET` are actual monitor traces.

Run smoke again with `--fault read-data` and, separately, `--fault response`, each in another output directory with the same verified build. Both invocations must return1 / JSON FAIL with `negativeControlCaught=true`, the specific DATA/RESPONSE checker error and no PASS marker. Compiler errors, solver failures or timeouts are not caught-functional-corruption evidence. Finally rerun smoke with no fault in a fresh output directory; positive recovery must pass.

Historical Wave A observed 2026-10-04: 12 positive runs, 240 completed transactions checked; each error run has six expected SLVERR and each wait run has32 waited transfers/96 wait cycles. Both faults fail correctly; restored smoke adds2 checked transactions. `sim_results/uvm_regression.txt` retains this historical public evidence snapshot separately from current Wave B. These are reference executions by the AI, not owner mastery.

Historical Wave A limit: `UVM_NO_DPI` is the documented front-door library configuration; unused backdoor/polling/C-regex/name checking remain unexercised. Wave A did not measure coverage or selected SVA/reset/stalls. Current Wave B proof follows; it does not claim all reset phases, formal proof, whole-design coverage or board operation.

## Wave B selected replay contract

The Verilator backend includes FORMAL_OR_SIM_ASSERT, UVM_COMMIT_OBSERVATION and native --coverage-user. Assertions are enabled by default in the verified 5.052 tool; the macro controls property inclusion, not a missing --assert flag. The old SETUP $stable(address) check compared a new transaction with the previous idle address; corrected properties require next-cycle ACCESS/held payload only after observed SETUP or ACCESS wait. Store observation increments at the actual GPIO write branch, including same-value/zero-mask stores, and survives reset for historical accounting; it is test-only, not synthesizable behavior change.

After the first build, run bridge_reset_test, bridge_stall_test and bridge_coverage_test once each with --reuse-build and separate positive output directories. The reset test targets the nine reachable phases/outcomes fixed in vPlan; it is not an all-state sweep. Stalls exercise 0/1/3 cycles on both response channels. Recovery uses zero-state reads and new same-address/different-data writes/reads, not queue clearing as proof.

Explicit fault/test pairs: read-data/response with smoke; apb-stability and early-commit with wait; b-stability, r-stability and duplicate-commit with stall; early-response with stall (test-only wait adapter); reset-control with reset. Every invocation must exit1/JSON FAIL, build successfully, contain its named assertion or intended DATA/RESPONSE/COMMIT checker, set negativeControlCaught=true and contain no PASS. Timeout/build failure/another checker alone does not count. Run clean smoke afterward. Faults do not contribute acceptance coverage.

Native per-run coverage.dat and result.json retain all 34 v1 bins, including misses, and native file hashes. Merge only positive inputs with the existing verilator_coverage --write <positive-merged.dat> <positive-run>/coverage.dat ... . Report group numerator/denominator and exclusions from vPlan; do not include fault-run files or confuse native functional bins with line/toggle counts. Random seed replay compares UVM_ACCEPT/UVM_OBS lines at identical source/tool/config; strip unrelated timestamps/paths, not payload differences. First cold replay uses a full WIP snapshot (including untracked dependencies), fresh build/output directories and no --reuse-build; later reuse requires the exact contract/binary.

Observed2026-10-04 Wave B:15positive runs/350checked completions,9isolated controls caught and clean recovery;34/34selected native bins (group breakdown/exclusions in coverage_report.txt), normalized seed17 identical repeat and3distinct seed traces. Full37-file WIP matched before reporting-only edits;240run input comparisons and142raw transfer hashes match. First cold compile/build/run exits0; no reused objects/binary. See sim_results/uvm_regression.txt for technical fingerprints and limits. AR-blocking assertion is included but not independently exercised here.

The15positive runs include13scenario runs/316completions, one same-seed repeat/32completions and one post-fault recovery/2completions. They are not15independent scenarios. Coverage merges all15positive exports, never faults; its requirement denominator is34bins, not the run or transaction count.

## Owner replay, not yet assessed

**Portable RTL waveform route:** use the existing `scripts/run_portable.py` recipes earlier in this document. Before running, independently predict DATA/DIR after the five demo transfers and one masked SET/CLR. Run normal, inspect `gpio.vcd`, rerun with `--fault read-data` in another output directory, and explain the failing read versus expected invalid-address responses. Change one stimulus on a private working copy and predict/compare its result.

**Real UVM transaction-trace route:** use the Real UVM first-build recipe, its fault commands and clean recovery in separate outputs. Predict one DATA write/read and the intended fault checker before executing. Explain actual `UVM_ACCEPT`/`UVM_OBS`/`UVM_RESET` traces, accepted/completed/aborted accounting, and the distinction between APB commit and response consumption. Change one byte mask on a private working copy and predict/compare readback. This UVM recipe does not promise a VCD; do not confuse portable waveform evidence with UVM execution.

Record the owner's actual predictions, commands, results and explanation later; AI reference runs do not fill in this assessment or block independent engineering work. Owner assessment remains NOT_ASSESSED until participation.

## Local release candidate and review disposition

Prepared locally on 2026-10-04; publication and owner assessment are separate. No stage/commit/push/tag/release or remote CI is implied.

| Requirement | Source / guard | Inspectable retained evidence | Limit / disposition |
|---|---|---|---|
| AC13 front-door integration; AC19 contract | filelist, model, driver/monitor/scoreboard | Wave A dated snapshot; current Wave B raw logs/source hashes | Accepted bounded behavior; original criterion preserved |
| AC20 selected reset/stalls/assertions | interface properties, event ledger, UVM_COMMIT_OBSERVATION | reset/stall logs and nine intended-checker failures | Accepted selected cases; AR-blocking antecedent not exercised |
| AC21 native functional model | bridge_coverage.bridge_cg sampling | 15 positive native exports and native merge | 34 fixed v1 bins; no fault input or post-run removal |
| AC22 cold WIP replay | seven filelist inputs plus both runners and filelist | cold compile/build/run exits, 10 input hashes, macro-off portable logs | Accepted declared tool/config only; no synthesis/STA equivalence |
| AC23 / AC26 truthful career baseline | dated technical evidence and separate personal-contribution provenance | project evidence here; private owner-reviewed CV draft, not redistributed | Prepared; owner NOT_ASSESSED / CV unreleased |
| AC24 / AC25 review and local candidate | dependency closure, warning/privacy/license/CI review | this contract and waveB_evidence.json | Autonomous preparation; publication requires owner approval |
| AC27 observed owner practice | actual prediction -> run -> explain -> transfer | no owner response yet | NOT_ASSESSED, not an AI-generated PASS |

### Warning disposition, not suppression

Cold compile has 186 entries: TIMESCALEMOD 1, WIDTHEXPAND 93 and WIDTHTRUNC 92. Header/source sites are retained in the public bundle. Of these, 178 originate in UVM field-macro expansion at bridge_uvm_pkg.sv:29-34 (87 expansion / 91 truncation), not 178 new DUT datapath defects. Field widths are supplied through the macros; flag-to-boolean and generic pack/compare conversions remain visible, with no library rewrite or blanket warning removal. The library package has the one timescale warning.

The other six expansion warnings are the unsigned 8-bit transaction address passed to 32-bit gpio_valid/gpio_next/gpio_read at lines 392/455/456/461/473/527. Zero extension preserves the bounded 8-bit address value; do not extrapolate to wider address tests. The remaining warning at line 86 is the Boolean success check of randomize(), whose return type is 32 bits; failure still calls UVM fatal. No semantic release blocker was established at these sites. This is not a warning-free certificate or proof for future type/contract changes.

Runtime NO_DPI_USED and NO_VISIT_CHECK are disclosed limits: unused HDL backdoor/polling/C-regex APIs and component-name constraints are untested. Ordinary front-door/model/assertion checks stay active. Warnings are retained, not newly disabled to obtain acceptance.

Against the exact pre-Wave-B source archive, both RTL files are byte-equivalent after excluding their existing FORMAL_OR_SIM_ASSERT and UVM_COMMIT_OBSERVATION guarded regions (line-ending normalization only). Current-source portable compile/run evidence with both macros off matches all seven recorded inputs. This is simulation/control separation, not synthesized netlist or timing equivalence. Earlier functional address/byte-strobe/read-strobe repairs are prior WIP dependencies, not new Wave B RTL changes.

The v1 exclusions (startup/unselected reset phases, aliases/other invalid addresses, data-bit patterns, wait lengths outside 0/3, stalls outside 0/1/3 and omitted crosses) bound the selected model. They need not be unreachable to be legitimate scope limits; no waiver, denominator shrink or universal protocol claim follows.

### Candidate dependency closure

Include the complete current WIP dependency set, not just the last Wave B diff:
- RTL: axi_lite_to_apb_bridge.sv, apb_gpio.sv, axi_gpio_control.sv.
- UVM: both tb/if interfaces; tb/uvm/gpio_model_pkg.sv, bridge_uvm_pkg.sv, tb_top.sv, test_runner.py and test_replay_recipe.py; filelist.f.
- Portable: tb/portable/gpio_control_tb.sv, model_contract_tb.sv, test_runner.py; scripts/run_portable.py.
- Entrypoints/checks: scripts/run_uvm.py, run_regression.ps1, check_claims.py; .github/workflows/ci.yml and .gitignore.
- Evidence/docs: README, existing docs and their four drawio/PNG assets, the three existing sim_results text snapshots and waveB_evidence.json; LICENSE.

Retain but exclude unrelated AGENTS.md instruction WIP from the candidate change set. No generated binary/object/VCD, VM workspace, private task hub, CV/contact/FACT_LOCK, credentials or third-party tool/UVM source is included. The owner's MIT LICENSE remains unchanged; Accellera/Verilator/Z3 remain separately obtained and licensed dependencies, and the UVM release/NOTICE banner is preserved in runtime logs. This review is not a blanket third-party-license or secret certification.

The existing CI workflow covers two RTL lint commands, portable runner checks/simulation and claim scanning, not UVM/native coverage. No new UVM CI job is required for this bounded candidate. Remote GitHub Actions and other simulator backends remain NOT_RUN; do not use the badge as proof of this unpublished WIP.

### Inspect retained public evidence without a simulator

The single public bundle keeps all 24 runtime logs, all 15 positive native exports and their native merge, cold command/exit/warning headers, exact source hashes and current portable macro-off outputs. Only private absolute prefixes are replaced. Each payload records distinct original/public SHA256; sealed private originals stay unchanged. This is inspectable retained proof, not a new simulation.

Run from the repository root with existing Python; it uses maintained parsers, not a second verification framework:

```bash
python -B - <<'PY'
import hashlib, json, sys
from pathlib import Path
sys.path.insert(0, 'scripts')
from run_uvm import simulation_passed, mutation_detected, native_coverage
bundle = json.loads(Path('sim_results/waveB_evidence.json').read_text())
for source in (bundle['sourceSha256'], bundle['portableMacroOff']['sourceSha256']):
    for filename, expected in source.items():
        assert hashlib.sha256(Path(filename).read_bytes()).hexdigest() == expected, filename
positive_bins = []
for run in bundle['runs']:
    text = '\n'.join(run['rawRun']['lines'])
    assert hashlib.sha256(text.encode()).hexdigest() == run['rawRun']['publicSha256']
    if run['fault'] == 'none':
        assert simulation_passed(run['runtimeExit'], text, run['test'], run['seed'], 'none')
        native = '\n'.join(run['nativeCoverage']['lines'])
        assert hashlib.sha256(native.encode()).hexdigest() == run['nativeCoverage']['publicSha256']
        positive_bins.append(native_coverage(native))
    else:
        assert run['negativeControlCaught'] and mutation_detected(run['runtimeExit'], text, run['fault'])
merged_text = '\n'.join(bundle['positiveMerged']['lines'])
assert hashlib.sha256(merged_text.encode()).hexdigest() == bundle['positiveMerged']['publicSha256']
merged = native_coverage(merged_text)
assert len(bundle['runs']) == 24 and len(positive_bins) == 15 and len(merged) == 34
assert all(count > 0 and count == sum(counts[name] for counts in positive_bins)
           for name, count in merged.items())
print('Retained evidence audit: 15 positives, 9 intended controls, 34 native bins; source hashes match')
PY
```

### Replay the exact bounded matrix

Use fresh owned output/build directories outside the checkout and existing tools. Replace the five paths below for this machine. This intentionally runs 13 primary positives plus repeat/recovery, not the older four-test-per-seed Wave A loop. Native coverage merge excludes every fault directory.

```bash
VERILATOR=/path/to/verilator
UVM_ROOT=/path/to/uvm
Z3=/path/to/z3
RUNS=/path/to/owned/new-runs
BUILD=/path/to/owned/new-build
run_case() {
  label="$1"; test="$2"; seed="$3"; fault="$4"; shift 4
  if [ -e "$RUNS/$label" ]; then
    echo "Refusing existing output: $RUNS/$label" >&2; return 2
  fi
  python -B scripts/run_uvm.py --verilator "$VERILATOR" --uvm-root "$UVM_ROOT" \
    --solver "$Z3" --output "$RUNS/$label" --build-dir "$BUILD" \
    --test "$test" --seed "$seed" --fault "$fault" "$@"
}
run_case positive/smoke bridge_smoke_test 1 none || exit 1
for seed in 1 17 73; do
  for test in bridge_random_rw_test bridge_error_test bridge_wait_state_test; do
    run_case "positive/$test-seed$seed" "$test" "$seed" none --reuse-build || exit 1
  done
done
for test in bridge_reset_test bridge_stall_test bridge_coverage_test; do
  run_case "positive/$test" "$test" 1 none --reuse-build || exit 1
done
run_case positive/random-seed17-repeat bridge_random_rw_test 17 none --reuse-build || exit 1
for pair in read-data:bridge_smoke_test response:bridge_smoke_test \
  early-commit:bridge_wait_state_test apb-stability:bridge_wait_state_test \
  duplicate-commit:bridge_stall_test b-stability:bridge_stall_test \
  r-stability:bridge_stall_test early-response:bridge_stall_test reset-control:bridge_reset_test; do
  fault="${pair%%:*}"; test="${pair#*:}"
  started=$(python -B -c 'import time; print(time.time())') || exit 1
  if run_case "negative/$fault" "$test" 1 "$fault" --reuse-build; then
    echo 'Unexpected fault PASS'; exit 1
  else
    status=$?; [ "$status" -eq 1 ] || exit "$status"
  fi
  python -B - "$RUNS/negative/$fault" "$BUILD" "$test" "$fault" 1 "$started" <<'PY' || exit 1
import hashlib
import json
from datetime import datetime, timezone
from pathlib import Path
import sys
sys.path.insert(0, 'scripts')
from run_uvm import digest, mutation_detected, reusable_build

try:
    output, build = (Path(value).resolve() for value in sys.argv[1:3])
    test, fault, seed, started = sys.argv[3], sys.argv[4], int(sys.argv[5]), float(sys.argv[6])
    report = json.loads((output / 'result.json').read_text(encoding='utf-8'))
    if (report['kind'] != 'uvm-functional-simulation' or report['status'] != 'FAIL' or
            report['negativeControlCaught'] is not True or type(report['seed']) is not int or report.get('error') or
            (report['test'], report['fault'], report['seed']) != (test, fault, seed)):
        raise ValueError('Fault result identity/status/caught flag mismatch')
    generated = datetime.fromisoformat(report['generatedAt'])
    if generated.tzinfo is None or not started <= generated.timestamp() <= datetime.now(timezone.utc).timestamp():
        raise ValueError('Stale or invalid result timestamp')
    root = Path.cwd().resolve()
    names = [line.strip() for line in (root / 'filelist.f').read_text().splitlines() if line.strip()]
    source = {name: digest(root / name) for name in
              names + ['filelist.f', 'scripts/run_uvm.py', 'scripts/run_regression.ps1']}
    if report['sourceSha256'] != source:
        raise ValueError('Current executable source does not match result')
    steps = report['steps']
    phases = [step['phase'] for step in steps]
    if len(phases) != len(set(phases)) or phases[-1:] != ['run']:
        raise ValueError('Missing/duplicate/final run stage')
    if any(step['exit'] != 0 for step in steps if step['phase'] != 'run'):
        raise ValueError('Tool/compile/build stage failed')
    run = steps[-1]
    if Path(run['log']).resolve() != output / 'run.log' or Path(run['cwd']).resolve() != root:
        raise ValueError('Run log/source directory mismatch')
    binary, manifest = build / 'Vtb_top', build / 'build.json'
    saved = json.loads(manifest.read_text(encoding='utf-8'))
    contract = saved['contract']
    info = report['build']
    if (Path(info['manifest']).resolve() != manifest or info['manifestSha256'] != digest(manifest) or
            info['contractSha256'] != hashlib.sha256(json.dumps(contract, sort_keys=True).encode()).hexdigest() or
            report['binarySha256'] != digest(binary) or not reusable_build(binary, manifest, contract)):
        raise ValueError('Build manifest/contract/binary mismatch')
    for name, value in (('source', source), ('uvm', report['uvm']), ('tool', report['compiler']),
                        ('solver', report['solver']), ('command', info['command'])):
        if contract[name] != value:
            raise ValueError('Build contract mismatch: ' + name)
    build_steps = saved['steps']
    if (any(step['exit'] != 0 for step in build_steps) or
            [step['phase'] for step in build_steps][-2:] != ['compile', 'build'] or
            build_steps[-2]['command'] != info['command']):
        raise ValueError('Original compile/build did not succeed')
    if info['reused'] is False:
        if phases[-3:] != ['compile', 'build', 'run'] or steps[-3]['command'] != info['command']:
            raise ValueError('Cold compile/build proof missing')
    elif info['reused'] is not True or any(phase in phases for phase in ('compile', 'build')):
        raise ValueError('Invalid reused-build disposition')
    expected = [str(binary), '+UVM_TESTNAME=' + test, '+verilator+seed+' + str(seed),
                '+SEED=' + str(seed), '+FAULT=' + fault,
                '+verilator+coverage+file+' + str(output / 'coverage.dat')]
    if run['command'] != expected:
        raise ValueError('Run command does not match requested fault/test/seed/build')
    text = (output / 'run.log').read_text(encoding='utf-8')
    if not mutation_detected(run['exit'], text, fault):
        raise ValueError('Expected checker absent, PASS, timeout or execution failure')
    print('Accepted intended negative control: ' + fault)
except (OSError, ValueError, KeyError, TypeError, IndexError) as error:
    print('Rejected negative control: ' + str(error), file=sys.stderr)
    sys.exit(1)

PY
done
run_case positive/recovery bridge_smoke_test 1 none --reuse-build || exit 1
/path/to/verilator_coverage --write "$RUNS/positive-merged.dat" "$RUNS"/positive/*/coverage.dat
```

The recipe rejects existing output and automatically validates fresh fault identity, literal negativeControlCaught=true, current source fingerprints, the exact run command/raw checker and successful cold or hash-matching reused build. Missing/malformed/stale results, PASS, timeout and tool/build failures stop before recovery/merge; runner exit 1 alone is never acceptance. The reused branch validates the original successful build manifest instead of requiring new compile stages. Run the maintained recipe fixtures with python -B -m unittest tb.uvm.test_replay_recipe -v (on Windows set REPLAY_TEST_BASH to an existing Git Bash executable); these test the real shell block with synthetic runner outputs, not simulator behavior.

Compare normalized UVM_ACCEPT/UVM_OBS lines for random seed17 versus repeat, and report the fixed bins/exclusions, not a universal percentage. Run artifacts from a future simulator replay are new proof, separate from the retained bundle. The 2026-10-04 gate repair changes recipe/test orchestration only; the retained Wave B executable-input fingerprints remain unchanged.

## Next release gates

- **Mandatory before publication:** owner approves the exact candidate file/hunk/evidence set, license/privacy limitations and disclosure; observe remote CI after authorized publication. Neither a prepared recipe nor the CI badge proves a remote run.
- **Mandatory before personal interview-mastery claims:** actual owner prediction, normal/fault/recovery replay, explanation and one stimulus transfer. Until then owner assessment stays NOT_ASSESSED; the truthful AI-assisted CV draft can still be reviewed.
- **Optional engineering backlog, not blockers to this bounded candidate:** additional arbitration/reset phases, AR-blocking antecedent exercise, wider address/X-Z/fairness cases, expanded assertion/coverage models and commercial backend execution. Do not lower criteria or call them universally verified.
- **Separate hardware milestone:** select/confirm board, checkout, top, pins, clock/reset and safe connections, then obtain synthesis/STA/physical evidence under explicit scope. This candidate contains no board/XDC flow.
