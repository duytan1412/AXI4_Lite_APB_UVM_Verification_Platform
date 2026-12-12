import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
FIXTURE = r"""
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import sys

root = Path(os.environ['SOURCE_ROOT'])
sys.path.insert(0, str(root / 'scripts'))
from run_uvm import ASSERTION_FAULTS, FUNCTIONAL_FAULTS, digest
arguments = sys.argv[1:]
def option(name):
    return arguments[arguments.index(name) + 1]
output, build = Path(option('--output')), Path(option('--build-dir'))
test, seed, fault = option('--test'), int(option('--seed')), option('--fault')
output.mkdir(parents=True, exist_ok=True)
build.mkdir(parents=True, exist_ok=True)
binary, manifest = build / 'Vtb_top', build / 'build.json'
source = {name: digest(root / name) for name in
          (root / 'filelist.f').read_text().splitlines() +
          ['filelist.f', 'scripts/run_uvm.py', 'scripts/run_regression.ps1'] if name.strip()}
command = ['verilator-fixture', '--Mdir', str(build)]
contract = {'source': source, 'uvm': {}, 'tool': {}, 'solver': {}, 'command': command}
def step(phase, exit_code, text='fixture', command=None):
    log = output / (phase + '.log')
    log.write_text(text, encoding='utf-8')
    return {'phase': phase, 'exit': exit_code, 'log': str(log),
            'command': command or ['fixture'], 'cwd': str(root)}
if not manifest.exists():
    binary.write_bytes(b'synthetic fixture binary, not simulation proof')
    saved = {'contract': contract, 'binarySha256': digest(binary),
             'steps': [step('compile', 0, command=command), step('build', 0)]}
    manifest.write_text(json.dumps(saved), encoding='utf-8')
report = {'kind': 'uvm-functional-simulation', 'generatedAt': datetime.now(timezone.utc).isoformat(),
          'test': test, 'seed': seed, 'fault': fault, 'status': 'FAIL', 'sourceSha256': source,
          'uvm': {}, 'compiler': {}, 'solver': {}, 'binarySha256': digest(binary),
          'build': {'reused': True, 'manifest': str(manifest), 'manifestSha256': digest(manifest),
                    'contractSha256': hashlib.sha256(json.dumps(contract, sort_keys=True).encode()).hexdigest(),
                    'command': command}, 'steps': []}
mode = os.environ['FIXTURE_MODE'] if fault == 'read-data' else 'valid'
if fault == 'none':
    report['status'] = 'PASS'
else:
    text = ('Assertion failed: ' + ASSERTION_FAULTS[fault] if fault in ASSERTION_FAULTS else
            'UVM_ERROR @ 100 [' + FUNCTIONAL_FAULTS[fault] + '] mismatch\nUVM_CHECK_FAILED\n')
    runtime_exit = 134 if fault in ASSERTION_FAULTS else 1
    invocation = [str(binary), '+UVM_TESTNAME=' + test, '+verilator+seed+' + str(seed),
                  '+SEED=' + str(seed), '+FAULT=' + fault,
                  '+verilator+coverage+file+' + str(output / 'coverage.dat')]
    report['negativeControlCaught'] = True
    if mode == 'wrong-checker':
        text = 'UVM_ERROR @ 100 [RESPONSE] mismatch\nUVM_CHECK_FAILED\n'
    if mode in ('pass', 'timeout', 'tool-error'):
        text += {'pass': '\nUVM_RESULT_PASS test=bridge_smoke_test\n',
                 'timeout': '\nTIMEOUT\n', 'tool-error': '\nEXECUTION_ERROR: fixture\n'}[mode]
    report['steps'] = [step('run', runtime_exit, text, invocation)]
    if mode in ('false-flag', 'integer-flag'):
        report['negativeControlCaught'] = False if mode == 'false-flag' else 1
    if mode == 'stale':
        report['generatedAt'] = '1970-01-01T00:00:00+00:00'
    if mode == 'identity':
        report['seed'] = 73
    if mode == 'binary-mismatch':
        binary.write_bytes(b'changed')
    if mode == 'source-mismatch':
        report['sourceSha256'] = {}
    if mode in ('compile-failure', 'build-failure'):
        report['steps'] = [step('compile', 1 if mode == 'compile-failure' else 0)]
        if mode == 'build-failure':
            report['steps'].append(step('build', 1, 'build failure; no checker ran'))
    if mode == 'cold':
        report['build']['reused'] = False
        report['steps'] = [step('compile', 0, command=command), step('build', 0)] + report['steps']
    if mode == 'invalid-build-proof':
        saved = json.loads(manifest.read_text())
        saved['steps'][0]['exit'] = 1
        manifest.write_text(json.dumps(saved), encoding='utf-8')
        report['build']['manifestSha256'] = digest(manifest)
if mode != 'missing-result':
    (output / 'result.json').write_text('{' if mode == 'malformed' else json.dumps(report), encoding='utf-8')
sys.exit(0 if fault == 'none' else 1)
"""


class ReplayRecipeTests(unittest.TestCase):
    def setUp(self):
        self.bash = os.environ.get('REPLAY_TEST_BASH') if os.name == 'nt' else shutil.which('bash')
        self.assertTrue(self.bash and Path(self.bash).is_file(), 'Set REPLAY_TEST_BASH to existing Git Bash on Windows')
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.work = Path(self.directory.name)
        self.fixture = self.work / 'runner_fixture.py'
        self.fixture.write_text(FIXTURE, encoding='utf-8')
        tools = self.work / 'tools'
        tools.mkdir()
        python = tools / 'python'
        python.write_text('#!/usr/bin/env bash\nif [ "$1" = -B ] && [ "$2" = scripts/run_uvm.py ]; then\n'
                          '  shift 2; exec "$REAL_PYTHON" -B "$RUNNER_FIXTURE" "$@"\n'
                          'fi\nexec "$REAL_PYTHON" "$@"\n', encoding='utf-8')
        python.chmod(0o700)
        merge = tools / 'coverage'
        merge.write_text('#!/usr/bin/env bash\nprintf merged > "$MERGE_SENTINEL"\n', encoding='utf-8')
        merge.chmod(0o700)
        text = (ROOT / 'docs/gpio_control_demo.md').read_text(encoding='utf-8')
        fence = chr(96) * 3
        self.recipe = text.split('### Replay the exact bounded matrix', 1)[1].split(fence + 'bash', 1)[1].split(fence, 1)[0]
        self.recipe = self.recipe.replace('/path/to/owned/new-runs', (self.work / 'runs').as_posix())
        self.recipe = self.recipe.replace('/path/to/owned/new-build', (self.work / 'build').as_posix())
        self.recipe = self.recipe.replace('/path/to/verilator_coverage', merge.as_posix())
        self.environment = {**os.environ, 'REAL_PYTHON': Path(sys.executable).as_posix(),
                            'RUNNER_FIXTURE': self.fixture.as_posix(), 'SOURCE_ROOT': ROOT.as_posix(),
                            'MERGE_SENTINEL': (self.work / 'merged').as_posix(),
                            'PATH': tools.as_posix() + os.pathsep + os.environ['PATH']}

    def replay(self, mode):
        return subprocess.run([self.bash, '-c', self.recipe], cwd=ROOT,
                              env={**self.environment, 'FIXTURE_MODE': mode},
                              capture_output=True, text=True, timeout=90)

    def assert_rejected(self, mode):
        result = self.replay(mode)
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.work / 'runs/positive/recovery').exists(), result.stdout + result.stderr)
        self.assertFalse((self.work / 'merged').exists())

    def test_build_failure_exit_one_cannot_reach_recovery_or_merge(self):
        self.assert_rejected('build-failure')

    def test_valid_reused_functional_and_assertion_faults_reach_merge(self):
        result = self.replay('valid')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.work / 'merged').exists())

    def test_valid_cold_fault_reaches_merge(self):
        result = self.replay('cold')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_invalid_receipts_fail_closed(self):
        for mode in ('compile-failure', 'wrong-checker', 'false-flag', 'integer-flag', 'pass',
                     'timeout', 'tool-error', 'missing-result', 'malformed', 'stale', 'identity',
                     'binary-mismatch', 'source-mismatch', 'invalid-build-proof'):
            with self.subTest(mode=mode):
                self.setUp()
                self.assert_rejected(mode)

    def test_existing_output_is_rejected(self):
        (self.work / 'runs/negative/read-data').mkdir(parents=True)
        self.assert_rejected('valid')


if __name__ == '__main__':
    unittest.main()

