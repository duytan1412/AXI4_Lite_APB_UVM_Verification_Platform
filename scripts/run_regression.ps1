param(
    [ValidateSet('vcs','xcelium','questa','verilator','lint')]
    [string]$Simulator = 'lint',
    [string]$Test = 'bridge_smoke_test',
    [ValidateSet('none','read-data','response','apb-stability','b-stability','r-stability',
        'early-response','reset-control','early-commit','duplicate-commit')]
    [string]$Fault = 'none',
    [int]$Seed = 1,
    [string]$Output = '',
    [string]$BuildDirectory = '',
    [string]$Verilator = 'verilator',
    [string]$UvmRoot = '',
    [string]$Solver = 'z3',
    [string]$Python = 'python',
    [int]$CompileTimeout = 300,
    [int]$BuildTimeout = 1800,
    [int]$RunTimeout = 120,
    [int]$OverallTimeout = 2400,
    [switch]$ReuseBuild
)

$ErrorActionPreference = 'Stop'
$RepoRoot = Split-Path -Parent $PSScriptRoot
Set-Location $RepoRoot

function Assert-NativeExit([string]$Phase) {
    if ($LASTEXITCODE -ne 0) { throw "$Phase failed with exit $LASTEXITCODE" }
}

function Assert-UvmResult([string]$LogPath) {
    $text = Get-Content -LiteralPath $LogPath -Raw
    if ([regex]::Matches($text, '(?m)^(?:#\s*)?UVM_RESULT_PASS ').Count -ne 1 -or
        $text -match 'UVM_CHECK_FAILED|UVM_TIMEOUT') {
        throw "UVM completion marker missing or failure detected: $LogPath"
    }
}

switch ($Simulator) {
    'verilator' {
        if (-not $Output -or -not $UvmRoot) {
            throw 'Verilator requires -Output outside the repo and -UvmRoot containing src/uvm_pkg.sv.'
        }
        $arguments = @("$PSScriptRoot/run_uvm.py", '--verilator', $Verilator,
            '--uvm-root', $UvmRoot, '--solver', $Solver, '--output', $Output,
            '--test', $Test, '--seed', $Seed, '--fault', $Fault,
            '--compile-timeout', $CompileTimeout, '--build-timeout', $BuildTimeout,
            '--run-timeout', $RunTimeout, '--overall-timeout', $OverallTimeout)
        if ($BuildDirectory) { $arguments += @('--build-dir', $BuildDirectory) }
        if ($ReuseBuild) { $arguments += '--reuse-build' }
        & $Python @arguments
        Assert-NativeExit 'Verilator UVM regression'
    }
    'vcs' {
        vcs -full64 -sverilog -ntb_opts uvm -f filelist.f -l "sim_results/$Test.vcs_compile.log"
        Assert-NativeExit 'VCS compile'
        ./simv +UVM_TESTNAME=$Test +FAULT=$Fault -l "sim_results/$Test.vcs_run.log"
        Assert-NativeExit 'VCS run'
        Assert-UvmResult "sim_results/$Test.vcs_run.log"
    }
    'xcelium' {
        xrun -sv -uvm -f filelist.f +UVM_TESTNAME=$Test +FAULT=$Fault -l "sim_results/$Test.xrun.log"
        Assert-NativeExit 'Xcelium run'
        Assert-UvmResult "sim_results/$Test.xrun.log"
    }
    'questa' {
        vlog -sv -f filelist.f
        Assert-NativeExit 'Questa compile'
        vsim -c tb_top +UVM_TESTNAME=$Test +FAULT=$Fault -l "sim_results/$Test.questa_run.log" -do "run -all; quit -f"
        Assert-NativeExit 'Questa run'
        Assert-UvmResult "sim_results/$Test.questa_run.log"
    }
    'lint' {
        if (-not (Get-Command verilator -ErrorAction SilentlyContinue)) {
            throw 'verilator not found. Supply an existing tool; the verilator backend requires compatible UVM support.'
        }
        verilator --lint-only -sv -Wno-fatal --top-module axi_lite_to_apb_bridge rtl/axi_lite_to_apb_bridge.sv
        Assert-NativeExit 'Bridge lint'
        verilator --lint-only -sv -Wno-fatal --top-module apb_gpio rtl/apb_gpio.sv
        Assert-NativeExit 'GPIO lint'
    }
}


