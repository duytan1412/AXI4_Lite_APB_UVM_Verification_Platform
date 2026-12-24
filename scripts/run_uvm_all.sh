#!/usr/bin/env bash
# Full UVM regression: 13 passing runs (7 tests, 3 seeds for the random ones), then 9 injected faults
# that must each be caught by the intended checker.
# Usage: run_uvm_all.sh <verilator> <uvm-root> <z3> <output-dir outside the repo>
set -u
verilator=$1 uvm=$2 z3=$3 out=$4
cd "$(dirname "$0")/.." || exit 2
mkdir -p "$out/console"
failed=0

run() { # name test seed fault
  python3 scripts/run_uvm.py --verilator "$verilator" --uvm-root "$uvm" --solver "$z3" \
    --jobs "$(nproc)" --build-dir "$out/build" --reuse-build --output "$out/$1" \
    --test "bridge_$2_test" --seed "$3" --fault "$4" > "$out/console/$1.log" 2>&1
}

for item in smoke:1 random_rw:1 random_rw:17 random_rw:73 error:1 error:17 error:73 \
            wait_state:1 wait_state:17 wait_state:73 reset:1 stall:1 coverage:1; do
  test=${item%:*} seed=${item#*:} name=${item/:/-}
  if run "$name" "$test" "$seed" none; then
    echo "PASS    $test seed=$seed"
  else
    echo "FAIL    $test seed=$seed"; tail -40 "$out/console/$name.log"; failed=1
  fi
done

for item in read-data:smoke response:smoke apb-stability:wait_state early-commit:wait_state \
            b-stability:stall r-stability:stall duplicate-commit:stall early-response:stall reset-control:reset; do
  fault=${item%:*} test=${item#*:}
  run "fault-$fault" "$test" 1 "$fault"
  if grep -q '"negativeControlCaught": true' "$out/fault-$fault/result.json"; then
    echo "CAUGHT  $fault"
  else
    echo "MISSED  $fault"; tail -40 "$out/console/fault-$fault.log"; failed=1
  fi
done

python3 - "$out" <<'PY'
import json, pathlib, sys
hit = {}
for path in pathlib.Path(sys.argv[1]).glob("*/result.json"):
    result = json.loads(path.read_text())
    if result["status"] == "PASS":
        for name, count in result["functionalCoverage"]["bins"].items():
            hit[name] = hit.get(name, 0) + count
print(f"COVERAGE {sum(c > 0 for c in hit.values())}/{len(hit)} functional bins hit over the passing runs")
sys.exit(not hit or any(c == 0 for c in hit.values()))
PY
[ $? -eq 0 ] || failed=1
exit $failed
