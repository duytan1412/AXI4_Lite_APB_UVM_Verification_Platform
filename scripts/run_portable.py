import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone


ROOT = Path(__file__).resolve().parents[1]
SOURCES = (
    "tb/uvm/gpio_model_pkg.sv",
    "rtl/axi_lite_to_apb_bridge.sv",
    "rtl/apb_gpio.sv",
    "rtl/axi_gpio_control.sv",
    "tb/portable/gpio_control_tb.sv",
    "tb/portable/model_contract_tb.sv",
    "scripts/run_portable.py",
)


def source_hashes():
    return {name: hashlib.sha256((ROOT / name).read_bytes()).hexdigest() for name in SOURCES}

def simulation_passed(code, text):
    markers = [line for line in text.splitlines() if line.startswith("PORTABLE_PASS ")]
    return code == 0 and len(markers) == 1 and "DEMO_PASS " in text and "CHECK_FAILED" not in text

def mutation_detected(code, text, reason):
    return code == 1 and f"CHECK_FAILED {reason}" in text and "PORTABLE_PASS " not in text


def run_command(command, output, environment, timeout=30):
    try:
        result = subprocess.run(command, cwd=ROOT, env=environment, text=True,
                                encoding="utf-8", errors="replace", capture_output=True,
                                timeout=timeout, check=False)
        text = result.stdout + result.stderr
        code = result.returncode
    except subprocess.TimeoutExpired as error:
        text = f"TIMEOUT after {timeout}s: {error.cmd}\n"
        code = 124
    except OSError as error:
        text = f"EXECUTION_ERROR: {error}\n"
        code = 127
    output.write_text(text, encoding="utf-8")
    return {"command": [str(part) for part in command], "exit": code,
            "log": output.name}, text


def main():
    parser = argparse.ArgumentParser(description="Run actual RTL GPIO-control regressions; no UVM/hardware claim.")
    parser.add_argument("--iverilog", default="iverilog")
    parser.add_argument("--vvp", default="vvp")
    parser.add_argument("--output", type=Path, required=True, help="Owned run directory; named run files are replaced on rerun.")
    parser.add_argument("--seeds", type=int, nargs="+", default=[1, 17, 73])
    parser.add_argument("--vcd", action="store_true", help="Keep first-seed waveform in the selected output directory.")
    parser.add_argument("--fault", choices=["none", "read-data", "response"], default="none",
                        help="Deliberately corrupt the APB return path; the normal regression must fail.")
    args = parser.parse_args()
    if any(seed <= 0 or seed > 2147483647 for seed in args.seeds):
        parser.error("Seeds must be in 1..2147483647")
    compiler = shutil.which(args.iverilog)
    runtime = shutil.which(args.vvp)
    if compiler is None or runtime is None:
        parser.error("Icarus compiler/runtime missing: supply existing executable paths; nothing is installed automatically.")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    environment = os.environ.copy()
    environment["PATH"] = str(Path(compiler).parent) + os.pathsep + environment.get("PATH", "")
    report = {"generatedAt": datetime.now(timezone.utc).isoformat(), "kind": "portable-rtl-simulation",
              "sourceSha256": source_hashes(), "status": "FAIL", "steps": [],
              "limits": ["Not a UVM run or functional-coverage database", "Not FPGA implementation or board evidence",
                         "Single-clock GPIO shadow registers; external APB wait adapter is test-only",
                         "Icarus ignores unique-case runtime semantics; optional SVA macro is not enabled"]}
    try:
        version, text = run_command([compiler, "-V"], output / "compiler-version.txt", environment)
        report["compiler"] = {"path": compiler, "version": text.splitlines()[0] if text else "unknown"}
        if version["exit"] != 0:
            report["steps"].append(version)
            return 1
        runtime_version, text = run_command([runtime, "-V"], output / "runtime-version.txt", environment)
        report["runtime"] = {"path": runtime, "version": text.splitlines()[0] if text else "unknown"}
        if runtime_version["exit"] != 0:
            report["steps"].append(runtime_version)
            return 1
        with tempfile.TemporaryDirectory(prefix="build-", dir=output) as build:
            executable = str(Path(build) / "gpio.vvp")
            rtl_sources = [name for name in SOURCES if name.endswith(".sv")]
            step, text = run_command([compiler, "-g2012", "-s", "model_contract_tb", "-o", executable,
                                      *rtl_sources], output / "model-compile.txt", environment)
            report["steps"].append(step)
            if step["exit"] != 0:
                print(text, file=sys.stderr)
                return 1
            step, text = run_command([runtime, executable], output / "model-contract.txt", environment)
            step["kind"] = "shared-model-contract-not-uvm-execution"
            report["steps"].append(step)
            if step["exit"] != 0 or "MODEL_PASS " not in text:
                return 1
            print(text.splitlines()[0])
            command = [compiler, "-g2012", "-s", "gpio_control_tb", "-o", executable, *rtl_sources]
            step, text = run_command(command, output / "compile.txt", environment)
            report["steps"].append(step)
            if step["exit"] != 0:
                print(text, file=sys.stderr)
                return 1
            for index, seed in enumerate(args.seeds):
                command = [runtime, executable, "+CASE=all", f"+SEED={seed}", f"+FAULT={args.fault}"]
                if args.vcd and index == 0:
                    command.append(f"+VCD={(output / 'gpio.vcd').as_posix()}")
                step, text = run_command(command, output / f"seed-{seed}.txt", environment)
                markers = [line for line in text.splitlines() if line.startswith("PORTABLE_PASS ")]
                step["seed"] = seed
                step["result"] = markers
                report["steps"].append(step)
                if not simulation_passed(step["exit"], text):
                    print(text, file=sys.stderr)
                    return 1
                print(markers[0])
            for fault, reason in (("read-data", "Read data"), ("response", "write response")):
                step, text = run_command([runtime, executable, "+CASE=demo", f"+FAULT={fault}"],
                                         output / f"mutation-{fault}.txt", environment)
                step["kind"] = "checker-negative-control"
                step["detected"] = mutation_detected(step["exit"], text, reason)
                report["steps"].append(step)
                if not step["detected"]:
                    report["error"] = f"Mutation {fault} did not fail at its expected checker"
                    return 1
                print(f"MUTATION_DETECTED fault={fault} exit={step['exit']} checker={reason}")
            command = [compiler, "-g2012", "-s", "gpio_control_tb", "-Pgpio_control_tb.INTEGRATED=1",
                       "-o", executable, *rtl_sources]
            step, text = run_command(command, output / "integrated-compile.txt", environment)
            report["steps"].append(step)
            if step["exit"] != 0:
                print(text, file=sys.stderr)
                return 1
            step, text = run_command([runtime, executable, "+CASE=demo"], output / "integrated-demo.txt", environment)
            markers = [line for line in text.splitlines() if line.startswith("PORTABLE_PASS ")]
            step["result"] = markers
            report["steps"].append(step)
            if not simulation_passed(step["exit"], text):
                print(text, file=sys.stderr)
                return 1
            print(markers[0])
        if report["sourceSha256"] != source_hashes():
            report["error"] = "Source changed during execution; rerun against stable inputs."
            return 1
        report["status"] = "PASS"
        return 0
    finally:
        (output / "result.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print(f"Evidence: {output / 'result.json'}")


if __name__ == "__main__":
    raise SystemExit(main())
