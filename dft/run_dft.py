"""Scan insertion and stuck-at test generation for axi_gpio_control.

1. Yosys maps the RTL to simple gates and flip-flops.
2. Every flip-flop gets a scan multiplexer; all of them form one chain.
3. Yosys proves that the scan netlist still equals the RTL when scan_en is 0.
4. Random patterns, then a SAT solver, find a test for each stuck-at fault
   or prove that no test exists.
5. Icarus Verilog replays the patterns through the real scan chain, on the good
   netlist and on netlists with a fault built in.

Needs yosys, yices-sat, iverilog and vvp on PATH.
"""
import argparse
import heapq
import json
from pathlib import Path
import random
import re
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
TOP = "axi_gpio_control"
RTL = ["rtl/axi_lite_to_apb_bridge.sv", "rtl/apb_gpio.sv", "rtl/axi_gpio_control.sv"]
# Same order as the concatenations in scan_tb.sv
INPUTS = ["s_axi_awaddr", "s_axi_awvalid", "s_axi_wdata", "s_axi_wstrb", "s_axi_wvalid", "s_axi_bready",
          "s_axi_araddr", "s_axi_arvalid", "s_axi_rready"]
OUTPUTS = ["s_axi_awready", "s_axi_wready", "s_axi_bresp", "s_axi_bvalid", "s_axi_arready", "s_axi_rdata",
           "s_axi_rresp", "s_axi_rvalid", "gpio_data", "gpio_dir"]
BATCH = 256

VERILOG = {"$_AND_": "{A} & {B}", "$_NAND_": "~({A} & {B})", "$_OR_": "{A} | {B}", "$_NOR_": "~({A} | {B})",
           "$_XOR_": "{A} ^ {B}", "$_XNOR_": "~({A} ^ {B})", "$_NOT_": "~{A}", "$_MUX_": "{S} ? {B} : {A}"}


def evaluate(kind, v, mask):
    if kind == "$_AND_":
        return v[0] & v[1]
    if kind == "$_NAND_":
        return mask ^ (v[0] & v[1])
    if kind == "$_OR_":
        return v[0] | v[1]
    if kind == "$_NOR_":
        return mask ^ (v[0] | v[1])
    if kind == "$_XOR_":
        return v[0] ^ v[1]
    if kind == "$_XNOR_":
        return mask ^ v[0] ^ v[1]
    if kind == "$_NOT_":
        return mask ^ v[0]
    return (v[0] & (mask ^ v[2])) | (v[1] & v[2])  # $_MUX_


def gate_clauses(kind, y, v):
    """CNF of y = gate(v)."""
    if kind in ("$_NAND_", "$_NOR_", "$_XNOR_"):
        y, kind = -y, {"$_NAND_": "$_AND_", "$_NOR_": "$_OR_", "$_XNOR_": "$_XOR_"}[kind]
    if kind == "$_AND_":
        return [[-y, v[0]], [-y, v[1]], [y, -v[0], -v[1]]]
    if kind == "$_OR_":
        return [[y, -v[0]], [y, -v[1]], [-y, v[0], v[1]]]
    if kind == "$_XOR_":
        a, b = v
        return [[-y, a, b], [-y, -a, -b], [y, -a, b], [y, a, -b]]
    if kind == "$_NOT_":
        return [[y, v[0]], [-y, -v[0]]]
    a, b, s = v
    return [[s, -a, y], [s, a, -y], [-s, -b, y], [-s, b, -y]]


class Netlist:
    """Combinational view: ports and flip-flop outputs in, ports and flip-flop inputs out."""

    def __init__(self, path):
        module = json.loads(path.read_text(encoding="utf-8"))["modules"][TOP]
        ports = {name: port["bits"] for name, port in module["ports"].items()}
        self.gates, self.flops = [], []
        for cell in module["cells"].values():
            c, kind = cell["connections"], cell["type"]
            if kind == "$_DFF_PN0_":
                if c["C"] != ports["aclk"] or c["R"] != ports["aresetn"]:
                    sys.exit("A flip-flop has a different clock or reset")
                self.flops.append((c["D"][0], c["Q"][0]))
            elif kind in VERILOG:
                self.gates.append((kind, c["Y"][0], [c[p][0] for p in ("A", "B", "S") if p in c]))
            else:
                sys.exit(f"Unexpected cell {kind}")
        names = {}
        for name, net in module["netnames"].items():
            for index, bit in enumerate(net["bits"]):
                if not net.get("hide_name"):
                    names.setdefault(bit, []).append(f"{name}[{index}]" if len(net["bits"]) > 1 else name)
        # Chain order follows the register names, so a failing bit is easy to find.
        self.flop_name = {q: min(names[q], key=lambda n: ("." not in n, n)) for _, q in self.flops}
        self.flops.sort(key=lambda f: self.sort_key(self.flop_name[f[1]]))

        driver = {gate[1]: gate for gate in self.gates}
        order, done = [], set()

        def visit(net):
            stack = [(net, False)]
            while stack:
                n, ready = stack.pop()
                if n in done or n not in driver:
                    continue
                if ready:
                    done.add(n)
                    order.append(driver[n])
                else:
                    stack.append((n, True))
                    stack.extend((i, False) for i in driver[n][2])
        for gate in self.gates:
            visit(gate[1])
        self.gates = order
        self.level = {gate[1]: index for index, gate in enumerate(order)}

        self.pi = [bit for name in INPUTS for bit in ports[name]]
        self.po = [bit for name in OUTPUTS for bit in ports[name]]
        self.sources = self.pi + [q for _, q in self.flops]
        # Observation points: (net, label)
        self.observed = ([bit for bit in self.po], [d for d, _ in self.flops])
        self.sinks = {}
        for index, (_, _, inputs) in enumerate(self.gates):
            for pin, net in enumerate(inputs):
                self.sinks.setdefault(net, []).append(("gate", index, pin))
        for index, net in enumerate(self.po):
            self.sinks.setdefault(net, []).append(("po", index, 0))
        for index, (d, _) in enumerate(self.flops):
            self.sinks.setdefault(d, []).append(("d", index, 0))
        self.observable = {n for n in self.observed[0] + self.observed[1] if not isinstance(n, str)}

    @staticmethod
    def sort_key(name):
        base, _, index = name.partition("[")
        return base, int(index.rstrip("]") or 0) if index else 0

    # ---- Faults: every connected pin, stuck at 0 and at 1 ----
    def faults(self):
        """Return {representative: number of pin faults it stands for}."""
        parent = {}

        def find(x):
            parent.setdefault(x, x)
            while parent[x] != x:
                parent[x] = parent[parent[x]]
                x = parent[x]
            return x

        nets = [n for n in self.sources + [g[1] for g in self.gates] if n in self.sinks]
        for net in nets:
            for value in (0, 1):
                find(("stem", net, value))
                for sink in self.sinks[net]:
                    find((sink, value))
                    if len(self.sinks[net]) == 1:
                        parent[find((sink, value))] = find(("stem", net, value))
        same = {"$_AND_": [(0, 0)], "$_NAND_": [(0, 1)], "$_OR_": [(1, 1)], "$_NOR_": [(1, 0)],
                "$_NOT_": [(0, 1), (1, 0)]}
        for index, (kind, out, inputs) in enumerate(self.gates):
            for value_in, value_out in same.get(kind, []):
                for pin, net in enumerate(inputs):
                    if not isinstance(net, str) and out in self.sinks:
                        parent[find((("gate", index, pin), value_in))] = find(("stem", out, value_out))
        classes = {}
        for fault in list(parent):
            root = find(fault)
            classes[root] = classes.get(root, 0) + 1
        return classes

    # ---- Simulation, BATCH patterns at a time ----
    def simulate(self, value, mask):
        for kind, out, inputs in self.gates:
            value[out] = evaluate(kind, [value[n] for n in inputs], mask)
        return value

    def detects(self, fault, good, mask):
        """Bit mask of the patterns that show this fault at an output or a scan cell."""
        faulty, queue, queued = {}, [], set()
        stuck = mask if fault[-1] else 0

        def push(net):
            for sink in self.sinks.get(net, ()):
                if sink[0] == "gate" and sink[1] not in queued:
                    queued.add(sink[1])
                    heapq.heappush(queue, sink[1])
        found = 0
        pin_fault = None
        if fault[0] == "stem":
            if stuck == good[fault[1]]:
                return 0
            faulty[fault[1]] = stuck
            if fault[1] in self.observable:
                found |= stuck ^ good[fault[1]]
            push(fault[1])
        else:
            place, index, pin = fault[0]
            if place != "gate":
                net = self.po[index] if place == "po" else self.flops[index][0]
                return good[net] ^ stuck
            pin_fault = (index, pin)
            queued.add(index)
            queue.append(index)
        while queue:
            index = heapq.heappop(queue)
            kind, out, inputs = self.gates[index]
            values = [faulty.get(n, good[n]) for n in inputs]
            if pin_fault and pin_fault[0] == index:
                values[pin_fault[1]] = stuck
            new = evaluate(kind, values, mask)
            if new != good[out]:
                faulty[out] = new
                if out in self.observable:
                    found |= new ^ good[out]
                push(out)
        return found

    def solve(self, fault, folder):
        """Return an input assignment that detects the fault, or None if there is none."""
        stuck, (place, index, pin) = fault[-1], (fault[0] if fault[0] != "stem" else ("stem", 0, 0))
        if place == "stem":
            site = fault[1]
        elif place == "gate":
            site = self.gates[index][2][pin]
        else:
            site = self.po[index] if place == "po" else self.flops[index][0]
        # Gates the fault can reach
        touched, reach = set(), []
        if place == "stem":
            touched.add(site)
        for number, (_, out, inputs) in enumerate(self.gates):
            if (place == "gate" and number == index) or any(n in touched for n in inputs):
                if out != site or place != "stem":
                    touched.add(out)
                    reach.append(number)
        targets = [n for n in touched if n in self.observable]
        if place in ("po", "d"):
            targets = []
        cone, stack = set(), targets + [site]
        driver = {gate[1]: number for number, gate in enumerate(self.gates)}
        while stack:
            net = stack.pop()
            if net in cone or isinstance(net, str):
                continue
            cone.add(net)
            if net in driver:
                stack.extend(self.gates[driver[net]][2])
        numbers, clauses = {}, []

        def var(key):
            if key == "0" or key == "1":
                if "one" not in numbers:
                    numbers["one"] = len(numbers) + 1
                    clauses.append([numbers["one"]])
                return numbers["one"] if key == "1" else -numbers["one"]
            return numbers.setdefault(key, len(numbers) + 1)
        for net in cone:
            if net in driver:
                kind, out, inputs = self.gates[driver[net]]
                clauses += gate_clauses(kind, var(out), [var(n) for n in inputs])
        clauses.append([var(site) if not stuck else -var(site)])
        if place not in ("po", "d"):
            constant = var("1") if stuck else var("0")
            if place == "stem":
                clauses.append([var(("f", site))] if stuck else [-var(("f", site))])
            for number in reach:
                kind, out, inputs = self.gates[number]
                if out not in cone:
                    continue
                pins = [var(("f", n)) if n in touched else var(n) for n in inputs]
                if place == "gate" and number == index:
                    pins[pin] = constant
                clauses += gate_clauses(kind, var(("f", out)), pins)
            differ = []
            for net in targets:
                d = var(("d", net))
                a, b = var(net), var(("f", net))
                clauses += [[-d, a, b], [-d, -a, -b]]
                differ.append(d)
            if not differ:
                return None
            clauses.append(differ)
        cnf = folder / "fault.cnf"
        cnf.write_text(f"p cnf {len(numbers)} {len(clauses)}\n" +
                       "".join(" ".join(map(str, c)) + " 0\n" for c in clauses))
        text = subprocess.run(["yices-sat", "-m", str(cnf)], text=True, capture_output=True).stdout.split()
        if text[:1] == ["unsat"]:
            return None
        if text[:1] != ["sat"]:
            sys.exit(f"yices-sat gave no answer for {fault}")
        true = {int(x) for x in text[1:]}
        return {net: int(numbers[net] in true) for net in self.sources if net in numbers}

    # ---- Verilog of the scan netlist, with an optional built-in fault ----
    def verilog(self, module, fault=None):
        def name(net):
            return f"1'b{net}" if isinstance(net, str) else f"n{net}"

        def seen(sink, net):
            if fault:
                if fault[0] == "stem" and fault[1] == net or fault[0] == sink:
                    return f"1'b{fault[-1]}"
            return name(net)
        ports = []
        for kind, group in (("input", INPUTS), ("output", OUTPUTS)):
            ports += [f"    {kind} wire [{self.width[p] - 1}:0] {p}" for p in group]
        text = [f"module {module} (", "    input wire aclk, aresetn, scan_en, scan_in, output wire scan_out,",
                ",\n".join(ports), ");"]
        text += [f"    wire n{gate[1]};" for gate in self.gates]
        bit = 0
        for port in INPUTS:
            for index in range(self.width[port]):
                text.append(f"    wire n{self.pi[bit]} = {port}[{index}];")
                bit += 1
        for d, q in self.flops:
            text.append(f"    reg \\{self.flop_name[q]} ; wire n{q} = \\{self.flop_name[q]} ;")
        for index, (kind, out, inputs) in enumerate(self.gates):
            pins = dict(zip("ABS", (seen(("gate", index, p), n) for p, n in enumerate(inputs))))
            text.append(f"    assign n{out} = {VERILOG[kind].format(**pins)};")
        bit = 0
        for port in OUTPUTS:
            for index in range(self.width[port]):
                text.append(f"    assign {port}[{index}] = {seen(('po', bit, 0), self.po[bit])};")
                bit += 1
        previous = "scan_in"
        text.append("    always @(posedge aclk or negedge aresetn)\n        if (!aresetn) begin")
        text += [f"            \\{self.flop_name[q]} <= 1'b0;" for _, q in self.flops]
        text.append("        end else begin")
        for index, (d, q) in enumerate(self.flops):
            text.append(f"            \\{self.flop_name[q]} <= scan_en ? {previous} : {seen(('d', index, 0), d)};")
            previous = seen(None, q)
        text += ["        end", f"    assign scan_out = {previous};", "endmodule", ""]
        return "\n".join(text)

    width = {}


def run(command, cwd=ROOT):
    done = subprocess.run(command, cwd=cwd, text=True, encoding="utf-8", errors="replace",
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    return done.returncode, done.stdout


def yosys(script, folder, name):
    path = folder / f"{name}.ys"
    path.write_text(script, encoding="utf-8")
    code, text = run(["yosys", "-q", "-l", str(folder / f"{name}.log"), "-s", str(path)])
    if code:
        sys.exit(f"{name} failed:\n{text}")


def replay(folder, tag, text, patterns):
    source, program = folder / f"{tag}.v", folder / f"{tag}.vvp"
    source.write_text(text, encoding="utf-8")
    code, out = run(["iverilog", "-g2012", "-s", "scan_tb", "-o", str(program), str(source), str(HERE / "scan_tb.sv")])
    if code:
        sys.exit(out)
    code, out = run(["vvp", "-n", str(program), f"+PATTERNS={patterns.as_posix()}"])
    line = [x for x in out.splitlines() if x.startswith("REPLAY_")]
    if len(line) != 1:
        sys.exit(f"{tag}: no replay result\n{out}")
    return line[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--sample", type=int, default=60, help="faults to rebuild and replay in Icarus Verilog")
    args = parser.parse_args()
    for tool in ("yosys", "yices-sat", "iverilog", "vvp"):
        if not shutil.which(tool):
            parser.error(f"{tool} is not on PATH")
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    dice = random.Random(args.seed)

    yosys(f"read_verilog -sv {' '.join(RTL)}\nsynth -flatten -nofsm -top {TOP}\n"
          "dfflegalize -cell $_DFF_PN0_ 01\nabc -g AND,NAND,OR,NOR,XOR,XNOR,MUX\nopt_clean -purge\n"
          f"write_json {(out / 'gates.json').as_posix()}\n", out, "synthesis")
    raw = json.loads((out / "gates.json").read_text(encoding="utf-8"))["modules"][TOP]["ports"]
    Netlist.width = {name: len(port["bits"]) for name, port in raw.items()}
    net = Netlist(out / "gates.json")
    print(f"SCAN {len(net.gates)} gates, {len(net.flops)} flip-flops, one chain", flush=True)

    # Scan netlist against the RTL, with scan off
    scan = net.verilog(f"{TOP}_scan")
    (out / "scan_netlist.v").write_text(scan, encoding="utf-8")
    # Both sides use the RTL register names, so every register and every output is compared one to one.
    yosys(f"read_verilog -sv {' '.join(RTL)}\nprep -flatten -top {TOP}\nasync2sync\nsplitnets\nopt_clean\n"
          f"rename {TOP} gold\ndesign -stash g\n"
          f"read_verilog {(out / 'scan_netlist.v').as_posix()}\nproc\ncd {TOP}_scan\n"
          "delete -port w:scan_en w:scan_in w:scan_out\nconnect -set scan_en 1'0\nconnect -set scan_in 1'0\n"
          f"rename -hide w:n*\ncd ..\nprep -top {TOP}_scan\nasync2sync\nopt_clean\n"
          f"rename {TOP}_scan gate\ndesign -stash h\n"
          "design -copy-from g gold\ndesign -copy-from h gate\nequiv_make gold gate equal\n"
          "hierarchy -top equal\nequiv_simple\nequiv_status -assert\n", out, "equivalence")
    pairs = re.search(r"Of those cells (\d+) are proven and 0 are unproven",
                      (out / "equivalence.log").read_text(encoding="utf-8"))
    registers = {q for _, q in net.flops}
    if not pairs or int(pairs[1]) < len(registers) + sum(bit not in registers for bit in net.po):
        sys.exit("The equivalence check compared too few points; see equivalence.log")
    print(f"EQUIVALENCE PASS all {pairs[1]} registers and outputs match the RTL when scan_en is 0", flush=True)

    # Test generation
    classes = net.faults()
    total = sum(classes.values())
    left, kept, useless = dict(classes), [], 0
    mask = (1 << BATCH) - 1
    while useless < 4:
        value = {n: dice.getrandbits(BATCH) for n in net.sources}
        value.update({"0": 0, "1": mask})
        good, first = net.simulate(dict(value), mask), {}
        for fault in list(left):
            hit = net.detects(fault, good, mask)
            if hit:
                first.setdefault(hit & -hit, []).append(fault)
                del left[fault]
        useless = 0 if first else useless + 1
        for bit in first:
            kept.append({n: int(bool(value[n] & bit)) for n in net.sources})
    random_found = total - sum(left.values())
    untestable = []
    while left:
        fault = next(iter(left))
        solution = net.solve(fault, out)
        if solution is None:
            untestable.append(fault)
            del left[fault]
            continue
        pattern = {n: solution.get(n, dice.getrandbits(1)) for n in net.sources}
        good = net.simulate({**pattern, "0": 0, "1": 1}, 1)
        if not net.detects(fault, good, 1):
            sys.exit(f"The solver and the fault simulator disagree on {fault}")
        kept.append(pattern)
        for other in list(left):
            if net.detects(other, good, 1):
                del left[other]

    # Keep a small set of patterns that still covers every testable fault
    mask = (1 << len(kept)) - 1
    value = {n: sum(p[n] << i for i, p in enumerate(kept)) for n in net.sources}
    value.update({"0": 0, "1": mask})
    good = net.simulate(value, mask)
    testable = [f for f in classes if f not in set(untestable)]
    hits = {f: net.detects(f, good, mask) for f in testable}
    if not all(hits.values()):
        sys.exit("A fault lost its pattern")
    chosen, open_faults = [], set(testable)
    while open_faults:
        rarest = min(open_faults, key=lambda f: (bin(hits[f]).count("1"), str(f)))
        options = [i for i in range(len(kept)) if hits[rarest] >> i & 1]
        best = max(options, key=lambda i: sum(hits[f] >> i & 1 for f in open_faults))
        chosen.append(best)
        open_faults = {f for f in open_faults if not hits[f] >> best & 1}

    def word(bits):
        return "".join(str(b) for b in reversed(bits))
    lines = []
    for i in chosen:
        one = {n: good[n] >> i & 1 for n in good}
        lines.append("_".join([word([one[n] for n in net.pi]), word([one[q] for _, q in net.flops]),
                               word([one[n] for n in net.po]), word([one[d] for d, _ in net.flops])]))
    patterns = out / "patterns.txt"
    patterns.write_text("\n".join(lines) + "\n", encoding="utf-8")

    lost = sum(classes[f] for f in untestable)
    cycles = (len(chosen) + 1) * len(net.flops) + len(chosen)
    print(f"FAULTS {total} stuck-at pin faults, {len(classes)} after merging equivalent ones")
    print(f"ATPG {total - lost} detected ({100 * random_found / total:.1f} % by random patterns), "
          f"{lost} proven untestable, 0 undecided")
    print(f"COVERAGE {100 * (total - lost) / total:.2f} % fault coverage, 100.00 % of the testable faults")
    print(f"PATTERNS {len(chosen)} patterns, {cycles} clock cycles", flush=True)

    # Independent check on the good and on broken netlists
    result = replay(out, "good", scan, patterns)
    print(f"GOOD {result}")
    ok = result.startswith("REPLAY_PASS")
    sample = dice.sample(sorted(testable, key=str), min(args.sample, len(testable)))
    caught = sum(replay(out, "bad", net.verilog(f"{TOP}_scan", f), patterns).startswith("REPLAY_FAIL") for f in sample)
    print(f"BAD {caught} of {len(sample)} netlists with a testable fault fail the replay")
    quiet = sum(replay(out, "bad", net.verilog(f"{TOP}_scan", f), patterns).startswith("REPLAY_PASS") for f in untestable)
    print(f"QUIET {quiet} of {len(untestable)} netlists with an untestable fault pass, as they must")
    ok &= caught == len(sample) and quiet == len(untestable)
    (out / "untestable.txt").write_text("\n".join(map(str, untestable)) + "\n", encoding="utf-8")
    print("DFT_PASS" if ok else "DFT_FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
