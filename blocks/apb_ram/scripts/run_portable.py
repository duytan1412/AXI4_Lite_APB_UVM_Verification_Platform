import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ("rtl/apb_ram.sv", "tb/apb_scratchpad_tb.sv", "scripts/run_portable.py")
TOP = "apb_scratchpad_tb"
FAILURE = "scratchpad data"
COMMIT_FAILURE = "write commit count matches legal completion"
WRITE_SITE = """                            mem[PADDR[ADDR_WIDTH-1:2]] <= PWDATA;
`ifdef APB_COMMIT_OBSERVATION
                            record_write_commit();
`endif"""

def fingerprints():
    return {name: hashlib.sha256((ROOT / name).read_bytes()).hexdigest() for name in SOURCES}

def execute(command, output, environment):
    try:
        completed = subprocess.run(command, cwd=ROOT, env=environment, capture_output=True,
                                   text=True, encoding="utf-8", errors="replace", timeout=30)
        code, text = completed.returncode, completed.stdout + completed.stderr
    except subprocess.TimeoutExpired:
        code, text = 124, "TIMEOUT: child exceeded 30 seconds\n"
    except OSError as error:
        code, text = 127, f"EXECUTION_ERROR: {error}\n"
    output.write_text(text, encoding="utf-8")
    return {"command": [str(argument) for argument in command], "exit": code, "log": output.name}, text

def mutated_source(kind):
    source = (ROOT / SOURCES[0]).read_text(encoding="utf-8")
    if source.count(WRITE_SITE) != 1:
        raise ValueError("Write-store mutation requires exactly one instrumented store site")
    if kind == "duplicate":
        return source.replace(WRITE_SITE, WRITE_SITE + "\n" + WRITE_SITE, 1)
    anchor = "                SETUP: begin\n                    addr_reg <= PADDR;"
    if kind != "early" or source.count(anchor) != 1:
        raise ValueError("Early-store mutation requires exactly one SETUP output branch")
    injected = """                SETUP: begin
                    if (PWRITE && valid_address) begin
                        mem[PADDR[ADDR_WIDTH-1:2]] <= PWDATA;
`ifdef APB_COMMIT_OBSERVATION
                        record_write_commit();
`endif
                    end
                    addr_reg <= PADDR;"""
    return source.replace(anchor, injected, 1)

def compile_run(compiler, environment, output, build, label, commit_fault="none"):
    binary = str(Path(build) / f"{label}.vvp")
    rtl = ROOT / SOURCES[0]
    mutation_hash = None
    if commit_fault != "none":
        rtl = Path(build) / f"apb_ram_{commit_fault}.sv"
        rtl.write_text(mutated_source(commit_fault), encoding="utf-8")
        mutation_hash = hashlib.sha256(rtl.read_bytes()).hexdigest()
    step, text = execute([compiler, "-g2012", "-DAPB_COMMIT_OBSERVATION", "-s", TOP,
                          "-o", binary, rtl, ROOT / SOURCES[1]], output / f"{label}-compile.txt", environment)
    if mutation_hash:
        step.update({"mutation": commit_fault, "mutatedSourceSha256": mutation_hash})
    return step, text, binary

def main():
    parser = argparse.ArgumentParser(description="APB scratchpad contract, real store-site observation and functional controls")
    parser.add_argument("--iverilog", default="iverilog")
    parser.add_argument("--vvp", default="vvp")
    parser.add_argument("--output", type=Path, required=True, help="Owned run directory; named outputs replaced on rerun")
    parser.add_argument("--fault", action="store_true", help="Inject wrong observed data; this invocation must fail")
    parser.add_argument("--commit-fault", choices=("none", "early", "duplicate"), default="none",
                        help="Mutate actual DUT stores; this invocation must fail at the commit checker")
    args = parser.parse_args()
    if args.fault and args.commit_fault != "none":
        parser.error("Run data and commit corruption controls separately")
    compiler, runtime = shutil.which(args.iverilog), shutil.which(args.vvp)
    if compiler is None or runtime is None:
        parser.error("Supply existing Icarus compiler and runtime paths; no automatic installation")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    environment = os.environ.copy()
    environment["PATH"] = str(Path(compiler).parent) + os.pathsep + environment.get("PATH", "")
    report = {"kind": "apb_scratchpad_tb-portable-rtl", "generatedAt": datetime.now(timezone.utc).isoformat(),
              "sourceSha256": fingerprints(), "status": "FAIL", "steps": [],
              "observation": "APB_COMMIT_OBSERVATION counts executions of actual DUT store sites, not value changes",
              "limits": ["Not a UVM/coverage/SVA execution", "Not synthesis, STA or physical board evidence"]}
    try:
        for name, executable in (("compiler", compiler), ("runtime", runtime)):
            step, text = execute([executable, "-V"], output / f"{name}-version.txt", environment)
            report["steps"].append(step)
            report[name] = text.splitlines()[0] if text else "unknown"
            if step["exit"] != 0:
                return 1
        with tempfile.TemporaryDirectory(prefix="build-", dir=output) as build:
            step, text, binary = compile_run(compiler, environment, output, build, "positive", args.commit_fault)
            report["steps"].append(step)
            if step["exit"] != 0:
                print(text, file=sys.stderr)
                return 1
            command = [runtime, binary] + (["+FAULT"] if args.fault else [])
            step, text = execute(command, output / "run.txt", environment)
            report["steps"].append(step)
            print(text, end="")
            markers = [line for line in text.splitlines() if line.startswith("BLOCK_PASS ")]
            if step["exit"] != 0 or len(markers) != 1 or "CHECK_FAILED" in text:
                return 1
            step, text = execute([runtime, binary, "+FAULT"], output / "mutation.txt", environment)
            step["kind"] = "checker-negative-control"
            step["detected"] = step["exit"] == 1 and f"CHECK_FAILED {FAILURE}" in text and "BLOCK_PASS " not in text
            report["steps"].append(step)
            if not step["detected"]:
                report["error"] = "Deliberate data corruption did not fail at the expected checker"
                return 1
            print(f"MUTATION_DETECTED exit={step['exit']} checker={FAILURE}")
            for kind in ("early", "duplicate"):
                step, text, binary = compile_run(compiler, environment, output, build, kind, kind)
                report["steps"].append(step)
                if step["exit"] != 0:
                    print(text, file=sys.stderr)
                    return 1
                step, text = execute([runtime, binary], output / f"mutation-{kind}.txt", environment)
                step["kind"] = f"store-site-negative-control-{kind}"
                step["detected"] = step["exit"] == 1 and f"CHECK_FAILED {COMMIT_FAILURE}" in text and "BLOCK_PASS " not in text
                report["steps"].append(step)
                if not step["detected"]:
                    report["error"] = f"Actual DUT {kind} store mutation did not fail at the commit checker"
                    return 1
                print(f"COMMIT_MUTATION_DETECTED kind={kind} exit={step['exit']} checker={COMMIT_FAILURE}")
        if fingerprints() != report["sourceSha256"]:
            report["error"] = "Source changed during run; rerun stable revision"
            return 1
        report["status"] = "PASS"
        return 0
    finally:
        (output / "result.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print(f"Evidence: {output / 'result.json'}")

if __name__ == "__main__":
    raise SystemExit(main())
