"""Prove the bridge properties, then break the RTL on purpose to show that they can fail.

Needs yosys, sby, abc and yices on PATH (OSS CAD Suite has all four).
"""
import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
RTL = HERE.parent / "rtl" / "axi_lite_to_apb_bridge.sv"

# name, original text, broken text, property that must catch it
FAULTS = [
    ("read-strobe", "psel = 1'b1;\n                state_d = ST_READ_ACCESS;",
     "psel = 1'b1;\n                pstrb = wstrb_q;\n                state_d = ST_READ_ACCESS;", "READ_STROBE_ZERO"),
    ("write-ignores-pready", "pstrb = wstrb_q;\n                if (pready) begin",
     "pstrb = wstrb_q;\n                if (1'b1) begin", "ACCESS_HOLDS"),
    ("write-skips-setup", "state_d = ST_WRITE_SETUP;", "state_d = ST_WRITE_ACCESS;", "SETUP_FIRST"),
    ("bvalid-drops", "if (s_axi_bready) begin", "if (1'b1) begin", "B_HOLDS"),
    ("read-error-lost", "rdata_d = prdata;\n                    slverr_d = pslverr;",
     "rdata_d = prdata;", "R_RESPONSE"),
    ("read-data-not-stored", "s_axi_rdata   = rdata_q;", "s_axi_rdata   = prdata;", "READ_DATA"),
    ("write-address-lost", "addr_d = s_axi_awaddr;", "", "APB_ADDRESS"),
    ("read-waits-for-lone-aw", "else if (s_axi_arvalid)", "else if (s_axi_arvalid && !s_axi_awvalid)",
     "READ_ACCEPTED"),
]
# The real bug from the bug log. It obeys every clocked rule, so only the path check sees it.
EARLY_READY = ("if (s_axi_awvalid && s_axi_wvalid) begin",
               "if (s_axi_awvalid && s_axi_wvalid) begin\n                    s_axi_awready = 1'b1;"
               "\n                    s_axi_wready  = 1'b1;")


def run(command, cwd, log):
    done = subprocess.run(command, cwd=cwd, text=True, encoding="utf-8", errors="replace",
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (cwd / log).write_text(done.stdout, encoding="utf-8")
    return done.returncode, done.stdout


def replaced(text, old, new):
    if text.count(old) != 1:
        sys.exit(f"The RTL changed: expected this text once:\n{old}")
    return text.replace(old, new)


def input_to_output_paths(rtl, folder):
    """Output ports that depend on an input port without a flip-flop in between."""
    (folder / "paths.sv").write_text(rtl, encoding="utf-8")
    code, text = run(["yosys", "-q", "-p", "read_verilog -sv paths.sv; prep -flatten -top axi_lite_to_apb_bridge; "
                      "simplemap; opt_clean; write_json paths.json"], folder, "paths.log")
    if code:
        sys.exit(text)
    module = json.loads((folder / "paths.json").read_text(encoding="utf-8"))["modules"]["axi_lite_to_apb_bridge"]
    drivers = {}
    for cell in module["cells"].values():
        if "DFF" in cell["type"].upper():
            continue
        inputs = [bit for port, bits in cell["connections"].items()
                  if cell["port_directions"][port] == "input" for bit in bits]
        for port, bits in cell["connections"].items():
            if cell["port_directions"][port] == "output":
                drivers.update({bit: inputs for bit in bits})
    sources = {bit for port in module["ports"].values() if port["direction"] == "input" for bit in port["bits"]}
    found = []
    for name, port in module["ports"].items():
        if port["direction"] != "output":
            continue
        stack, seen = list(port["bits"]), set()
        while stack:
            bit = stack.pop()
            if bit not in seen:
                seen.add(bit)
                stack.extend(drivers.get(bit, ()))
        if seen & sources:
            found.append(name)
    return found


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    output = parser.parse_args().output.resolve()
    for tool in ("yosys", "sby"):
        if not shutil.which(tool):
            parser.error(f"{tool} is not on PATH")
    work = output / "work"
    if work.exists():
        shutil.rmtree(work)
    work.mkdir(parents=True)
    rtl = RTL.read_text(encoding="utf-8").replace("\r\n", "\n")
    harness = (HERE / "bridge_formal.sv").read_text(encoding="utf-8")
    ok = True

    for task in ("prove", "cover"):
        code, text = run(["sby", "-f", "-d", str(work / task), "bridge.sby", task], HERE, work / f"{task}.log")
        ok &= code == 0
        if task == "prove":
            count = len(re.findall(r"^\s*\w+:\s*assert \(", harness, re.M))
            print(f"PROVE {'PASS' if code == 0 else 'FAIL'} {count} assertions, unbounded", flush=True)
        else:
            reached = sorted(set(re.findall(r"reached cover statement bridge_formal\.(\w+)", text)))
            print(f"COVER {'PASS' if code == 0 else 'FAIL'} reached {', '.join(reached)}", flush=True)

    paths = input_to_output_paths(rtl, work)
    ok &= not paths
    print(f"PATHS {'FAIL ' + ', '.join(paths) if paths else 'PASS no input reaches an output without a flip-flop'}")

    script = ("[options]\nmode bmc\ndepth 20\n[engines]\nsmtbmc yices\n[script]\n"
              "read_verilog -sv -formal bridge.sv bridge_formal.sv\nprep -top bridge_formal\n"
              f"[files]\nbridge.sv\n{(HERE / 'bridge_formal.sv').as_posix()}\n")
    for name, old, new, expected in FAULTS:
        folder = work / name
        folder.mkdir()
        (folder / "bridge.sv").write_text(replaced(rtl, old, new), encoding="utf-8")
        (folder / "bridge.sby").write_text(script, encoding="utf-8")
        code, text = run(["sby", "-f", "-d", "run", "bridge.sby"], folder, "sby.log")
        failed = sorted(set(re.findall(r"failed assertion bridge_formal\.(\w+)", text)))
        caught = code == 2 and expected in failed
        ok &= caught
        print(f"FAULT {'CAUGHT' if caught else 'MISSED'} {name}: {', '.join(failed) or 'no assertion failed'}",
              flush=True)

    paths = input_to_output_paths(replaced(rtl, *EARLY_READY), work)
    caught = paths == ["s_axi_awready", "s_axi_wready"]
    ok &= caught
    print(f"FAULT {'CAUGHT' if caught else 'MISSED'} ready-from-valid: path check found {', '.join(paths) or 'nothing'}")
    print("FORMAL_PASS" if ok else "FORMAL_FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
