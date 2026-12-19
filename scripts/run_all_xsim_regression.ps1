# ==============================================================================
# File Name   : run_all_xsim_regression.ps1
# Project     : CCSDS-SAT-TTC-IP
# Description : Vivado xsim regression runner across Stage 2..12 + NEG (and
#               optional Phases 1..8). Inspects xsim stdout for Fatal:/ERROR:/
#               [FAIL] because Vivado xsim.bat exits 0 even on SV $fatal().
# Usage       :
#   .\scripts\run_all_xsim_regression.ps1
#   .\scripts\run_all_xsim_regression.ps1 -StopOnFail
#   .\scripts\run_all_xsim_regression.ps1 -Stages @("2","3","4","5","6","7","8","NEG","10","11","12")
# ==============================================================================
param(
    [string[]]$Stages = @("2", "3", "4", "5", "6", "7", "8", "NEG", "10", "11", "12"),
    [switch]$IncludePhases,
    [switch]$StopOnFail
)

$ErrorActionPreference = "Continue"
if (-not (Test-Path "sim_waves")) { New-Item -ItemType Directory -Path "sim_waves" | Out-Null }

$results = @()
$anyFail = $false

function Eval-SimLog {
    param([string]$LogPath, [int]$ExitCode)
    if ($ExitCode -ne 0) {
        return @{ Passed = $false; Reason = "exit $ExitCode" }
    }
    $lines = Get-Content -Path $LogPath -ErrorAction SilentlyContinue
    $bad = $lines | Where-Object { $_ -match '(?i)(^Fatal:|^ERROR:|\[FAIL\]|\[NEG-AUDIT\] FAIL|Assertion .* failed|FATAL_ERROR)' } | Select-Object -First 1
    if ($bad) {
        $trim = $bad.Trim()
        if ($trim.Length -gt 70) { $trim = $trim.Substring(0, 70) + "..." }
        return @{ Passed = $false; Reason = $trim }
    }
    return @{ Passed = $true; Reason = "OK" }
}

function Run-Stage {
    param([string]$StageName)
    $logFile = "sim_waves\regress_stage_$StageName.log"
    Write-Host ""
    Write-Host "======================================================================" -ForegroundColor Cyan
    Write-Host "[REGRESSION] Running Stage $StageName via scripts/run_eda_sim.bat..." -ForegroundColor Cyan
    Write-Host "======================================================================" -ForegroundColor Cyan
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    & cmd /c "scripts\run_eda_sim.bat xsim $StageName 2>&1" | Tee-Object -FilePath $logFile
    $code = $LASTEXITCODE
    $sw.Stop()
    $elapsed = "{0:N1}s" -f $sw.Elapsed.TotalSeconds
    $eval = Eval-SimLog -LogPath $logFile -ExitCode $code
    if (-not $eval.Passed) {
        Write-Host "[FAIL] Stage $StageName ($elapsed): $($eval.Reason)" -ForegroundColor Red
        return [PSCustomObject]@{ Test = "Stage $StageName"; Status = "FAIL"; Time = $elapsed; Detail = $eval.Reason }
    } else {
        Write-Host "[PASS] Stage $StageName ($elapsed)" -ForegroundColor Green
        return [PSCustomObject]@{ Test = "Stage $StageName"; Status = "PASS"; Time = $elapsed; Detail = "OK" }
    }
}

if ($IncludePhases) {
    $phaseTests = @(
        @{ Name = "Phase1_RS";    Top = "tb_rs255_223_interleaved";       Files = "rtl/ccsds_pkg.sv rtl/ccsds_gf256_math.sv rtl/ccsds_dl_rs255_223_enc.sv rtl/ccsds_dl_rs255_223_dec.sv tb/tb_rs255_223_interleaved.sv" },
        @{ Name = "Phase2_Conv";  Top = "tb_conv_viterbi_punctured";      Files = "rtl/ccsds_pkg.sv rtl/ccsds_conv_viterbi_codec.sv tb/tb_conv_viterbi_punctured.sv" },
        @{ Name = "Phase3_SDLS";  Top = "tb_sdls_standards_compliance";   Files = "rtl/ccsds_pkg.sv rtl/ccsds_sdls_engine.sv tb/tb_sdls_standards_compliance.sv" },
        @{ Name = "Phase4_FOP1";  Top = "tb_fop1_sent_queue_retransmit";  Files = "rtl/ccsds_pkg.sv rtl/ccsds_fop1_engine.sv tb/tb_fop1_sent_queue_retransmit.sv" },
        @{ Name = "Phase5_PHY";   Top = "tb_phy_pcm_pm_agc";              Files = "rtl/ccsds_pkg.sv rtl/ccsds_phy_modem.sv tb/tb_phy_pcm_pm_agc.sv" },
        @{ Name = "Phase6_ULDPC"; Top = "tb_ul_short_ldpc_512_128";       Files = "rtl/ccsds_pkg.sv rtl/ccsds_ul_short_ldpc_enc.sv rtl/ccsds_ul_short_ldpc_dec.sv tb/tb_ul_short_ldpc_512_128.sv" },
        @{ Name = "Phase7_DLDPC"; Top = "tb_dl_turbo_ar4ja_ldpc";         Files = "rtl/ccsds_pkg.sv rtl/ccsds_dl_ar4ja_ldpc.sv rtl/ccsds_dl_turbo_codec.sv rtl/ccsds_dl_turbo_ldpc_enc.sv tb/tb_dl_turbo_ar4ja_ldpc.sv" },
        @{ Name = "Phase8_Prox1"; Top = "tb_prox1_hailing_copp";          Files = "rtl/ccsds_pkg.sv rtl/ccsds_prox1_plcw_ctrl.sv rtl/ccsds_prox1_session_copp.sv tb/tb_prox1_hailing_copp.sv" }
    )
    foreach ($pt in $phaseTests) {
        $logFile = "sim_waves\regress_$($pt.Name).log"
        Write-Host ""
        Write-Host "======================================================================" -ForegroundColor Cyan
        Write-Host "[REGRESSION] Running $($pt.Name) ($($pt.Top))..." -ForegroundColor Cyan
        Write-Host "======================================================================" -ForegroundColor Cyan
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        & cmd /c "xvlog.bat --sv $($pt.Files) && xelab.bat $($pt.Top) -s $($pt.Top)_sim && xsim.bat $($pt.Top)_sim -runall 2>&1" | Tee-Object -FilePath $logFile
        $code = $LASTEXITCODE
        $sw.Stop()
        $elapsed = "{0:N1}s" -f $sw.Elapsed.TotalSeconds
        $eval = Eval-SimLog -LogPath $logFile -ExitCode $code
        if (-not $eval.Passed) {
            $anyFail = $true
            $results += [PSCustomObject]@{ Test = $pt.Name; Status = "FAIL"; Time = $elapsed; Detail = $eval.Reason }
            if ($StopOnFail) { break }
        } else {
            $results += [PSCustomObject]@{ Test = $pt.Name; Status = "PASS"; Time = $elapsed; Detail = "OK" }
        }
    }
}

foreach ($st in $Stages) {
    if ($anyFail -and $StopOnFail) { break }
    $res = Run-Stage -StageName $st
    $results += $res
    if ($res.Status -ne "PASS") {
        $anyFail = $true
        if ($StopOnFail) { break }
    }
}

Write-Host ""
if ($anyFail) {
    Write-Host "======================================================================" -ForegroundColor Red
    Write-Host "[REGRESSION SUMMARY] ONE OR MORE STAGES FAILED!" -ForegroundColor Red
    Write-Host "======================================================================" -ForegroundColor Red
    $results | Format-Table -AutoSize
    exit 1
} else {
    Write-Host "======================================================================" -ForegroundColor Green
    Write-Host "[REGRESSION SUMMARY] ALL REQUESTED STAGES PASSED!" -ForegroundColor Green
    Write-Host "======================================================================" -ForegroundColor Green
    $results | Format-Table -AutoSize
    exit 0
}
