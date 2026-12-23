<#
.SYNOPSIS
    Runs the local Blee DevOps quality gate (pub get, format check, static analysis, unit/widget tests).
.PARAMETER SkipFormat
    Skip the Dart formatting check.
.PARAMETER SkipTests
    Skip running Flutter tests.
.PARAMETER Coverage
    Collect test coverage into coverage/lcov.info (aligned with CI).
.EXAMPLE
    .\devops\scripts\check.ps1
    .\devops\scripts\check.ps1 -Coverage
    .\devops\scripts\check.ps1 -SkipFormat
#>
param(
    [switch]$SkipFormat,
    [switch]$SkipTests,
    [switch]$Coverage
)

$ErrorActionPreference = "Stop"

function Invoke-Step {
    param([string]$Label, [scriptblock]$Command)
    Write-Host "`n==> $Label" -ForegroundColor Cyan
    & $Command
    if ($LASTEXITCODE -ne 0) {
        Write-Host "FAILED: $Label (exit code $LASTEXITCODE)" -ForegroundColor Red
        exit $LASTEXITCODE
    }
    Write-Host "PASSED: $Label" -ForegroundColor Green
}

Invoke-Step "Install Flutter packages" { flutter pub get }

if (-not $SkipFormat) {
    Invoke-Step "Check Dart formatting (lib, test)" { dart format --output=none --set-exit-if-changed lib test }
}

Invoke-Step "Run Flutter static analyzer" { flutter analyze }

if (-not $SkipTests) {
    if ($Coverage) {
        Invoke-Step "Run Flutter tests with coverage" { flutter test --coverage }
        Write-Host "Coverage report: coverage\lcov.info" -ForegroundColor DarkCyan
    } else {
        Invoke-Step "Run Flutter tests" { flutter test }
    }
}

Write-Host "`nAll quality gates passed!" -ForegroundColor Green
