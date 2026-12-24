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
SOURCES = ("rtl/axi4_lite_slave.sv", "tb/register_bank_tb.sv", "scripts/run_portable.py")
TOP = "register_bank_tb"
FAILURE = "register data"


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


def main():
    parser = argparse.ArgumentParser(description="AXI register bank contract and data-checker negative control")
    parser.add_argument("--iverilog", default="iverilog")
    parser.add_argument("--vvp", default="vvp")
    parser.add_argument("--output", type=Path, required=True, help="Owned run directory; named outputs replaced on rerun")
    parser.add_argument("--fault", action="store_true", help="Inject wrong observed data; this invocation must fail")
    args = parser.parse_args()
    compiler, runtime = shutil.which(args.iverilog), shutil.which(args.vvp)
    if compiler is None or runtime is None:
        parser.error("Supply existing Icarus compiler and runtime paths; no automatic installation")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    environment = os.environ.copy()
    environment["PATH"] = str(Path(compiler).parent) + os.pathsep + environment.get("PATH", "")
    report = {"kind": "register_bank_tb-portable-rtl", "generatedAt": datetime.now(timezone.utc).isoformat(),
              "sourceSha256": fingerprints(), "status": "FAIL", "steps": [],
              "limits": ["Not a UVM/coverage/SVA execution", "Not synthesis, STA or physical board evidence"]}
    try:
        for name, executable in (("compiler", compiler), ("runtime", runtime)):
            step, text = execute([executable, "-V"], output / f"{name}-version.txt", environment)
            report["steps"].append(step)
            report[name] = text.splitlines()[0] if text else "unknown"
            if step["exit"] != 0:
                return 1
        with tempfile.TemporaryDirectory(prefix="build-", dir=output) as build:
            binary = str(Path(build) / "simulation.vvp")
            step, text = execute([compiler, "-g2012", "-s", TOP, "-o", binary, *SOURCES[:2]], output / "compile.txt", environment)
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
