import importlib.util
import os
from pathlib import Path
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("run_portable", ROOT / "scripts/run_portable.py")
RUNNER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RUNNER)


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.output = Path(self.directory.name) / "result.txt"

    def test_success_captures_output(self):
        result, text = RUNNER.run_command([sys.executable, "-c", "print('real child')"], self.output, os.environ.copy())
        self.assertEqual(result["exit"], 0)
        self.assertIn("real child", text)
        self.assertEqual(self.output.read_text(encoding="utf-8"), text)

    def test_nonzero_exit_is_not_pass(self):
        result, text = RUNNER.run_command([sys.executable, "-c", "import sys; print('broken'); sys.exit(3)"], self.output, os.environ.copy())
        self.assertEqual(result["exit"], 3)
        self.assertIn("broken", text)

    def test_timeout_is_not_pass(self):
        result, text = RUNNER.run_command([sys.executable, "-c", "import time; time.sleep(10)"], self.output, os.environ.copy(), timeout=0.1)
        self.assertEqual(result["exit"], 124)
        self.assertIn("TIMEOUT", text)

    def test_missing_executable_is_not_pass(self):
        result, text = RUNNER.run_command([str(Path(self.directory.name) / "missing-executable")], self.output, os.environ.copy())
        self.assertEqual(result["exit"], 127)
        self.assertIn("EXECUTION_ERROR", text)

    def test_source_manifest_covers_executed_rtl(self):
        hashes = RUNNER.source_hashes()
        self.assertIn("rtl/axi_gpio_control.sv", hashes)
        self.assertTrue(all(len(value) == 64 for value in hashes.values()))

    def test_simulation_rejects_missing_or_duplicate_markers(self):
        self.assertFalse(RUNNER.simulation_passed(0, "DEMO_PASS outputs=00000102\n"))
        self.assertFalse(RUNNER.simulation_passed(0, "PORTABLE_PASS one\nPORTABLE_PASS two\nDEMO_PASS outputs=00000102\n"))

    def test_simulation_rejects_failure_even_with_pass_marker(self):
        output = "PORTABLE_PASS case=demo\nDEMO_PASS outputs=00000102\n"
        self.assertTrue(RUNNER.simulation_passed(0, output))
        self.assertFalse(RUNNER.simulation_passed(1, output))
        self.assertFalse(RUNNER.simulation_passed(0, output + "CHECK_FAILED mismatch\n"))

    def test_mutation_requires_specific_checker_failure(self):
        output = "FATAL: CHECK_FAILED Read data addr=000\n"
        self.assertTrue(RUNNER.mutation_detected(1, output, "Read data"))
        self.assertFalse(RUNNER.mutation_detected(0, output, "Read data"))
        self.assertFalse(RUNNER.mutation_detected(1, "TIMEOUT missing handshake", "Read data"))
        self.assertFalse(RUNNER.mutation_detected(1, output + "PORTABLE_PASS case=demo\n", "Read data"))


if __name__ == "__main__":
    unittest.main()
