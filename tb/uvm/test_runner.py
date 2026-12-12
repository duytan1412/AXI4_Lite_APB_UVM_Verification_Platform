import importlib.util
import json
import os
from pathlib import Path
import sys
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "scripts/run_uvm.py"
RUNNER = None
if HELPER.exists():
    SPEC = importlib.util.spec_from_file_location("run_uvm", HELPER)
    RUNNER = importlib.util.module_from_spec(SPEC)
    SPEC.loader.exec_module(RUNNER)


class UvmRunnerTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(RUNNER, "maintained Verilator helper missing")
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.output = Path(self.directory.name) / "child.log"
        self.marker = ("UVM_RESULT_PASS test=bridge_smoke_test seed=17 fault=none "
                       "planned=2 sent=2 checked=2 apb=2 reads=1 expected_slverr=0 "
                       "waited=0 wait_cycles=0 outstanding=0\n")

    def passed(self, text, exit_code=0, test="bridge_smoke_test", seed=17):
        return RUNNER.simulation_passed(exit_code, text, test, seed, "none")

    def test_complete_result_matches_test_seed_and_counts(self):
        self.assertTrue(self.passed(self.marker))
        for invalid in (self.marker.replace("seed=17", "seed=1"),
                        self.marker.replace("planned=2", "planned=0"),
                        self.marker.replace("sent=2", "sent=1"),
                        self.marker.replace("apb=2", "apb=3"),
                        self.marker.replace("outstanding=0", "outstanding=1"),
                        self.marker.replace("fault=none", "fault=read-data")):
            self.assertFalse(self.passed(invalid))
        self.assertFalse(self.passed(self.marker, test="bridge_error_test"))

    def test_missing_duplicate_and_failure_are_rejected(self):
        for invalid in ("", self.marker * 2, self.marker + "UVM_CHECK_FAILED\n",
                        self.marker + "UVM_ERROR @ 100 [DATA] mismatch\n",
                        self.marker + "UVM_FATAL @ 100 [CORRELATION] mismatch\n"):
            self.assertFalse(self.passed(invalid))
        self.assertFalse(self.passed(self.marker, exit_code=1))
        self.assertTrue(self.passed("UVM_ERROR : 0\nUVM_FATAL : 0\n" + self.marker))
        self.assertTrue(self.passed("# " + self.marker))

    def test_error_and_wait_require_exercised_contract(self):
        error_marker = self.marker.replace("bridge_smoke_test", "bridge_error_test")
        for counter in ("planned", "sent", "checked", "apb"):
            error_marker = error_marker.replace(f"{counter}=2", f"{counter}=14")
        self.assertFalse(self.passed(error_marker, test="bridge_error_test"))
        error_marker = error_marker.replace("expected_slverr=0", "expected_slverr=6")
        self.assertTrue(self.passed(error_marker, test="bridge_error_test"))
        wait_marker = error_marker.replace("bridge_error_test", "bridge_wait_state_test")
        for counter in ("planned", "sent", "checked", "apb"):
            wait_marker = wait_marker.replace(f"{counter}=14", f"{counter}=32")
        wait_marker = wait_marker.replace("expected_slverr=6", "expected_slverr=0")
        self.assertFalse(self.passed(wait_marker, test="bridge_wait_state_test"))
        wait_marker = wait_marker.replace("waited=0 wait_cycles=0", "waited=32 wait_cycles=96")
        self.assertTrue(self.passed(wait_marker, test="bridge_wait_state_test"))

    def test_fault_requires_functional_checker_not_tool_failure(self):
        data = "UVM_ERROR @ 100 [DATA] mismatch\nUVM_CHECK_FAILED\n"
        response = "UVM_ERROR @ 100 [RESPONSE] mismatch\nUVM_CHECK_FAILED\n"
        self.assertTrue(RUNNER.mutation_detected(1, data, "read-data"))
        self.assertTrue(RUNNER.mutation_detected(1, response, "response"))
        for invalid in ("TIMEOUT", "compiler error", "UVM_FATAL [RANDOMIZE] solver failed", response):
            self.assertFalse(RUNNER.mutation_detected(1, invalid, "read-data"))
        self.assertFalse(RUNNER.mutation_detected(0, data, "read-data"))
        self.assertFalse(RUNNER.mutation_detected(1, data + self.marker, "read-data"))

    def test_native_exit_missing_tool_and_timeout(self):
        environment = os.environ.copy()
        stage, text = RUNNER.run_command([sys.executable, "-c", "print('compiled'); exit(3)"],
                                         self.output, environment, ROOT, 5)
        self.assertEqual(stage["exit"], 3)
        self.assertIn("compiled", text)
        stage, text = RUNNER.run_command([str(self.output.parent / "missing")],
                                         self.output, environment, ROOT, 5)
        self.assertEqual(stage["exit"], 127)
        stage, text = RUNNER.run_command([sys.executable, "-c", "import time; time.sleep(5)"],
                                         self.output, environment, ROOT, 0.05)
        self.assertEqual(stage["exit"], 124)
        self.assertIn("TIMEOUT", text)

    def test_build_reuse_requires_exact_contract_and_binary(self):
        contract = {"source": {"rtl.sv": "abc"}, "uvm": "version1", "tool": "5.052"}
        binary = self.output.parent / "Vtb_top"
        manifest = binary.parent / "build.json"
        self.assertFalse(RUNNER.reusable_build(binary, manifest, contract))
        binary.write_text("binary", encoding="utf-8")
        RUNNER.write_json(manifest, {"contract": contract, "binarySha256": RUNNER.digest(binary)})
        self.assertTrue(RUNNER.reusable_build(binary, manifest, contract))
        self.assertFalse(RUNNER.reusable_build(binary, manifest, {**contract, "uvm": "version2"}))
        binary.write_text("modified", encoding="utf-8")
        self.assertFalse(RUNNER.reusable_build(binary, manifest, contract))

    def test_reset_ledger_is_not_sent_equals_completed(self):
        marker = ("UVM_RESULT_PASS test=bridge_reset_test seed=1 fault=none "
                  "planned=63 sent=63 checked=54 apb=56 accepted=60 aborted=6 pre_abort=4 post_abort=2 "
                  "resets=9 reads=36 expected_slverr=0 waited=54 wait_cycles=162 outstanding=0\n")
        self.assertTrue(RUNNER.simulation_passed(0, marker, "bridge_reset_test", 1, "none"))
        for invalid in (marker.replace("accepted=60", "accepted=61"),
                        marker.replace("aborted=6", "aborted=5"),
                        marker.replace("apb=56", "apb=54"),
                        marker.replace("resets=9", "resets=18")):
            self.assertFalse(RUNNER.simulation_passed(0, invalid, "bridge_reset_test", 1, "none"))

    def test_assertion_fault_requires_its_own_runtime_checker(self):
        text = "Assertion failed: ASSERT_B_STABILITY\n"
        self.assertTrue(RUNNER.mutation_detected(1, text, "b-stability"))
        for code, invalid in ((0, text), (124, text), (1, "compiler error"),
                              (1, "Assertion failed: ASSERT_R_STABILITY"),
                              (1, text + self.marker)):
            self.assertFalse(RUNNER.mutation_detected(code, invalid, "b-stability"))

    def test_native_coverage_keeps_misses_and_excludes_other_types(self):
        hit = "C '\x01t\x02covergroup\x01page\x02v_covergroup/probe\x01bin\x02known_hit\x01h\x02probe.cp.known_hit' 1\n"
        miss = hit.replace("known_hit", "known_miss").replace("' 1", "' 0")
        diagnostic = "C '\x01t\x02line\x01h\x02rtl.line' 9\n"
        bins = RUNNER.native_coverage(hit + miss + diagnostic)
        self.assertEqual(bins, {"probe.cp.known_hit": 1, "probe.cp.known_miss": 0})

    def make_tool(self, name, body):
        directory = self.output.parent
        script = directory / (name + ".py")
        script.write_text("#!/usr/bin/env python3\nimport sys\n" + body, encoding="utf-8")
        if os.name == "nt":
            wrapper = directory / (name + ".cmd")
            wrapper.write_text(f'@"{sys.executable}" "{script}" %*\n', encoding="utf-8")
            return wrapper
        script.chmod(0o700)
        return script

    def test_failed_compile_or_build_never_reaches_run(self):
        uvm = self.output.parent / "uvm/src"
        uvm.mkdir(parents=True)
        (uvm / "uvm_pkg.sv").write_text("package uvm_pkg; endpackage\n", encoding="utf-8")
        for fail_phase in ("compile", "build"):
            verilator = self.make_tool("verilator", "if '--version' in sys.argv:\n"
                "    print('Verilator fixture'); sys.exit(0)\n" +
                ("print('compile stopped'); sys.exit(3)\n" if fail_phase == "compile" else "sys.exit(0)\n"))
            solver = self.make_tool("z3", "print('Z3 fixture')\n")
            self.make_tool("make", "print('build stopped'); sys.exit(5)\n")
            if os.name != "nt":
                (self.output.parent / "make.py").rename(self.output.parent / "make")
            run_output = self.output.parent / fail_phase
            child = subprocess.run([sys.executable, "-B", str(HELPER), "--verilator", str(verilator),
                "--solver", str(solver), "--uvm-root", str(uvm.parent), "--output", str(run_output)],
                capture_output=True, text=True, timeout=15)
            self.assertEqual(child.returncode, 1)
            result = json.loads((run_output / "result.json").read_text(encoding="utf-8"))
            self.assertEqual(result["status"], "FAIL")
            self.assertEqual(result["steps"][-1]["phase"], fail_phase)
            self.assertNotEqual(result["steps"][-1]["exit"], 0)
            self.assertNotIn("run", [step["phase"] for step in result["steps"]])


if __name__ == "__main__":
    unittest.main()
