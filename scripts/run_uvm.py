import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
TEST_COUNTS = {"bridge_smoke_test": 2, "bridge_random_rw_test": 32,
               "bridge_error_test": 14, "bridge_wait_state_test": 32,
               "bridge_reset_test": 63, "bridge_stall_test": 6, "bridge_coverage_test": 20}
ASSERTION_FAULTS = {"apb-stability": "ASSERT_APB_STABILITY", "b-stability": "ASSERT_B_STABILITY",
                    "r-stability": "ASSERT_R_STABILITY", "early-response": "ASSERT_RESPONSE_CORRELATION",
                    "reset-control": "ASSERT_RESET_CONTROLS"}
FUNCTIONAL_FAULTS = {"read-data": "DATA", "response": "RESPONSE",
                     "early-commit": "COMMIT", "duplicate-commit": "COMMIT"}
MARKER = re.compile(r"^(?:#\s*)?UVM_RESULT_PASS (.+)$", re.MULTILINE)
ERROR = re.compile(r"\bUVM_(?:ERROR|FATAL)\b(?!\s*:\s*0\b)")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2) + "\n", encoding="utf-8")


def run_command(command, output, environment, cwd, timeout):
    started = time.monotonic()
    try:
        child = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                 cwd=cwd, env=environment, start_new_session=os.name != "nt")
        try:
            raw, _ = child.communicate(timeout=max(0.01, timeout))
            code = child.returncode
        except subprocess.TimeoutExpired:
            if os.name == "nt":
                child.kill()
            else:
                os.killpg(child.pid, signal.SIGKILL)
            raw, _ = child.communicate()
            raw += b"\nTIMEOUT\n"
            code = 124
        text = raw.decode("utf-8", errors="replace")
    except OSError as error:
        text = f"EXECUTION_ERROR: {error}\n"
        code = 127
    output.write_text(text, encoding="utf-8")
    return {"command": [str(part) for part in command], "cwd": str(cwd), "exit": code,
            "seconds": round(time.monotonic() - started, 3), "log": str(output)}, text


def simulation_passed(exit_code, text, test, seed, fault):
    matches = MARKER.findall(text)
    if exit_code != 0 or len(matches) != 1 or ERROR.search(text) or \
            re.search(r"UVM_CHECK_FAILED|UVM_TIMEOUT|TIMEOUT|EXECUTION_ERROR", text):
        return False
    fields = dict(re.findall(r"(\w+)=([^\s]+)", matches[0]))
    if fields.get("test") != test or fields.get("seed") != str(seed) or \
            fields.get("fault") != fault or fault != "none":
        return False
    try:
        counts = {name: int(fields[name]) for name in
                  ("planned", "sent", "checked", "apb", "reads", "expected_slverr",
                   "waited", "wait_cycles", "outstanding")}
    except (KeyError, ValueError):
        return False
    if test not in TEST_COUNTS or any(counts[name] != TEST_COUNTS[test] for name in ("planned", "sent")):
        return False
    if test == "bridge_reset_test":
        try:
            ledger = {name: int(fields[name]) for name in
                      ("accepted", "aborted", "pre_abort", "post_abort", "resets")}
        except (KeyError, ValueError):
            return False
        if ledger != {"accepted": 60, "aborted": 6, "pre_abort": 4, "post_abort": 2, "resets": 9} or \
                counts["checked"] != 54 or counts["apb"] != 56 or \
                ledger["accepted"] != counts["checked"] + ledger["aborted"] + counts["outstanding"]:
            return False
    elif any(counts[name] != TEST_COUNTS[test] for name in ("checked", "apb")):
        return False
    return (counts["outstanding"] == 0 and 0 < counts["reads"] <= counts["checked"] and
            counts["expected_slverr"] == (6 if test == "bridge_error_test" else 0) and
            (test != "bridge_wait_state_test" or
             (counts["waited"] == counts["checked"] and counts["wait_cycles"] >= 3 * counts["checked"])))


def mutation_detected(exit_code, text, fault):
    if fault in ASSERTION_FAULTS:
        checks = re.findall(r"ASSERT_[A-Z_]+", text)
        return (exit_code not in (0, 124, 127) and bool(checks) and set(checks) == {ASSERTION_FAULTS[fault]} and
                not MARKER.search(text) and not ERROR.search(text) and
                not re.search(r"UVM_TIMEOUT|TIMEOUT|EXECUTION_ERROR", text))
    checker = FUNCTIONAL_FAULTS[fault]
    errors = re.findall(r"UVM_ERROR[^\n]*\[([^\]]+)\]", text)
    return (exit_code not in (0, 124, 127) and bool(errors) and set(errors) == {checker} and
            "UVM_CHECK_FAILED" in text and not MARKER.search(text) and
            not re.search(r"UVM_TIMEOUT|TIMEOUT|EXECUTION_ERROR|UVM_FATAL(?!\s*:\s*0\b)", text))


def reusable_build(binary, manifest, contract):
    try:
        saved = json.loads(manifest.read_text(encoding="utf-8"))
        return (saved["contract"] == contract and binary.is_file() and
                saved["binarySha256"] == digest(binary))
    except (OSError, ValueError, KeyError):
        return False

def native_coverage(text):
    bins = {}
    for metadata, count in re.findall(r"^C '([^']+)' (\d+)$", text, re.MULTILINE):
        fields = dict(field.split("\x02", 1) for field in metadata.split("\x01") if "\x02" in field)
        if fields.get("t") != "covergroup":
            continue
        name = fields.get("h")
        if not name or name in bins:
            raise ValueError("Missing/duplicate native functional coverage identity")
        bins[name] = int(count)
    if not bins:
        raise ValueError("No native covergroup bins exported")
    return bins


def main():
    parser = argparse.ArgumentParser(description="Verilator backend for run_regression.ps1; real UVM front-door execution.")
    parser.add_argument("--verilator", default="verilator")
    parser.add_argument("--uvm-root", type=Path, required=True)
    parser.add_argument("--solver", default="z3")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--build-dir", type=Path)
    parser.add_argument("--test", choices=TEST_COUNTS, default="bridge_smoke_test")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--fault", choices=("none", *FUNCTIONAL_FAULTS, *ASSERTION_FAULTS), default="none")
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("--compile-timeout", type=float, default=300)
    parser.add_argument("--build-timeout", type=float, default=1800)
    parser.add_argument("--run-timeout", type=float, default=120)
    parser.add_argument("--overall-timeout", type=float, default=2400)
    parser.add_argument("--reuse-build", action="store_true")
    parser.add_argument("--source-revision", default="unknown")
    args = parser.parse_args()
    if not 1 <= args.seed <= 2147483647 or args.jobs <= 0 or any(value <= 0 for value in
            (args.compile_timeout, args.build_timeout, args.run_timeout, args.overall_timeout)):
        parser.error("Positive timeouts/jobs and seed in 1..2147483647 required")
    output = args.output.resolve()
    build = (args.build_dir or output / "build").resolve()
    if output.is_relative_to(ROOT) or build.is_relative_to(ROOT):
        parser.error("Output/build directories must be outside the source repo")
    output.mkdir(parents=True, exist_ok=True)
    build.mkdir(parents=True, exist_ok=True)
    environment = os.environ.copy()
    environment.update(TMPDIR=str(build / "tmp"), CCACHE_DIR=str(build / "ccache"))
    for directory in (build / "tmp", build / "ccache"):
        directory.mkdir(exist_ok=True)
    deadline = time.monotonic() + args.overall_timeout
    report = {"generatedAt": datetime.now(timezone.utc).isoformat(), "kind": "uvm-functional-simulation",
              "sourceRevision": args.source_revision, "host": os.uname().nodename if os.name != "nt" else os.environ.get("COMPUTERNAME"),
              "platform": sys.platform, "test": args.test, "seed": args.seed, "fault": args.fault,
              "status": "FAIL", "steps": [], "limits": ["UVM_NO_DPI: unused HDL backdoor/polling and C regex APIs are not exercised",
              "Selected assertions/native functional bins, not whole-design coverage, four-state X propagation, synthesis/STA or board proof"]}

    def stage(name, command, limit):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise RuntimeError("Overall timeout before " + name)
        result, text = run_command(command, output / (name + ".log"), environment, ROOT, min(limit, remaining))
        result["phase"] = name
        report["steps"].append(result)
        return result, text

    try:
        verilator = shutil.which(args.verilator)
        solver = shutil.which(args.solver)
        if verilator is None or solver is None:
            raise RuntimeError("Existing Verilator/Z3 executable required; no automatic install")
        tool_root = Path(verilator).resolve().parent.parent
        if (tool_root / "include/verilated.h").is_file():
            environment["VERILATOR_ROOT"] = str(tool_root)
        environment["PATH"] = os.pathsep.join((str(Path(verilator).parent), str(Path(solver).parent), environment.get("PATH", "")))
        result, version = stage("version", [verilator, "--version"], 15)
        if result["exit"] != 0:
            return 1
        result, solver_version = stage("solver-version", [solver, "--version"], 15)
        if result["exit"] != 0:
            return 1
        uvm = args.uvm_root.resolve() / "src"
        if not (uvm / "uvm_pkg.sv").is_file():
            raise RuntimeError("--uvm-root must contain src/uvm_pkg.sv")
        names = [line.strip() for line in (ROOT / "filelist.f").read_text(encoding="utf-8").splitlines() if line.strip()]
        source = {name: digest(ROOT / name) for name in names + ["filelist.f", "scripts/run_uvm.py", "scripts/run_regression.ps1"]}
        dependencies = {str(path.relative_to(uvm)): digest(path) for path in sorted(uvm.rglob("*")) if path.is_file()}
        report.update(sourceSha256=source, compiler={"path": verilator, "version": version.strip()},
                      solver={"path": solver, "version": solver_version.strip()},
                      uvm={"root": str(args.uvm_root.resolve()), "files": len(dependencies),
                           "sourceSha256": hashlib.sha256(json.dumps(dependencies, sort_keys=True).encode()).hexdigest()})
        command = [verilator, "--cc", "--exe", "--main", "--timing", "-sv", "-Wno-fatal",
                   "--output-groups", "16", "--top-module", "tb_top", "--prefix", "Vtb_top",
                   "--Mdir", str(build), "--coverage-user", "+define+FORMAL_OR_SIM_ASSERT",
                   "+define+UVM_NO_DPI", "+define+UVM_COMMIT_OBSERVATION", "+incdir+" + str(uvm),
                   str(uvm / "uvm_pkg.sv"), "-f", "filelist.f", "-CFLAGS", "-O0"]
        tool_inputs = [Path(verilator)]
        native_tool = Path(verilator).parent / "verilator_bin"
        if native_tool.is_file():
            tool_inputs.append(native_tool)
        tool_inputs.extend(path for path in sorted((tool_root / "include").rglob("*")) if path.is_file())
        tool_hashes = {str(path): digest(path) for path in tool_inputs}
        contract = {"source": source, "uvm": report["uvm"], "tool": report["compiler"],
                    "toolSha256": tool_hashes, "solver": report["solver"], "command": command}
        binary = build / "Vtb_top"
        manifest = build / "build.json"
        if args.reuse_build and reusable_build(binary, manifest, contract):
            report["build"] = {"reused": True, "manifest": str(manifest)}
        else:
            result, text = stage("compile", command, args.compile_timeout)
            if result["exit"] != 0:
                print(text[-4000:], file=sys.stderr)
                return 1
            result, text = stage("build", ["make", "-C", str(build), "-f", "Vtb_top.mk", f"-j{args.jobs}",
                                           "OPT_FAST=-O0", "OPT_SLOW=-O0"], args.build_timeout)
            if result["exit"] != 0:
                print(text[-4000:], file=sys.stderr)
                return 1
            write_json(manifest, {"contract": contract, "binarySha256": digest(binary), "steps": report["steps"]})
            report["build"] = {"reused": False, "manifest": str(manifest)}
        report["binarySha256"] = digest(binary)
        report["build"].update(contractSha256=hashlib.sha256(json.dumps(contract, sort_keys=True).encode()).hexdigest(),
                               manifestSha256=digest(manifest), command=command)
        result, text = stage("run", [str(binary), "+UVM_TESTNAME=" + args.test, f"+verilator+seed+{args.seed}",
                                     f"+SEED={args.seed}", "+FAULT=" + args.fault,
                                     "+verilator+coverage+file+" + str(output / "coverage.dat")], args.run_timeout)
        print(text)
        if any(digest(ROOT / name) != value for name, value in source.items()):
            raise RuntimeError("Source changed during build/run; result rejected")
        if args.fault != "none":
            report["negativeControlCaught"] = mutation_detected(result["exit"], text, args.fault)
            return 1
        if not simulation_passed(result["exit"], text, args.test, args.seed, args.fault):
            return 1
        coverage = native_coverage((output / "coverage.dat").read_text(encoding="utf-8"))
        report["functionalCoverage"] = {"version": 1, "bins": coverage,
                                        "hit": sum(count > 0 for count in coverage.values()),
                                        "total": len(coverage), "positiveOnly": True,
                                        "nativeFile": str(output / "coverage.dat"),
                                        "nativeSha256": digest(output / "coverage.dat")}
        report["status"] = "PASS"
        return 0
    except (OSError, RuntimeError) as error:
        report["error"] = str(error)
        print(str(error), file=sys.stderr)
        return 1
    finally:
        write_json(output / "result.json", report)


if __name__ == "__main__":
    raise SystemExit(main())
