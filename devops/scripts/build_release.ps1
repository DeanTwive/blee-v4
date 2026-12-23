<#
.SYNOPSIS
    Builds standardized release artifacts for Blee after running quality gates.
.PARAMETER Target
    Build target: apk, appbundle, or web.
.PARAMETER DartDefineFile
    Optional path to a JSON file passed via --dart-define-from-file (e.g. dart_defines.prod.json).
.PARAMETER SkipChecks
    Skip pre-build quality gates (format, analyze, tests).
.PARAMETER SkipFormat
    Explicitly skip Dart format verification during pre-release checks.
.EXAMPLE
    .\devops\scripts\build_release.ps1 -Target apk
    .\devops\scripts\build_release.ps1 -Target appbundle -DartDefineFile dart_defines.prod.json
#>
param(
    [ValidateSet("apk", "appbundle", "web")]
    [string]$Target = "apk",
    [string]$DartDefineFile = "",
    [switch]$SkipChecks,
    [switch]$SkipFormat
)

$ErrorActionPreference = "Stop"

if (-not [string]::IsNullOrWhiteSpace($DartDefineFile) -and -not (Test-Path -LiteralPath $DartDefineFile)) {
    Write-Host "ERROR: DartDefineFile not found: $DartDefineFile" -ForegroundColor Red
    exit 1
}

if (-not $SkipChecks) {
    Write-Host "==> Running pre-release checks..." -ForegroundColor Cyan
    $checkArgs = @()
    if ($SkipFormat) {
        $checkArgs += "-SkipFormat"
    }
    & "$PSScriptRoot\check.ps1" @checkArgs
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

$buildArgs = @("build", $Target, "--release")
if (-not [string]::IsNullOrWhiteSpace($DartDefineFile)) {
    $buildArgs += "--dart-define-from-file=$DartDefineFile"
}

Write-Host "`n==> Building release target: $Target" -ForegroundColor Cyan
& flutter @buildArgs

if ($LASTEXITCODE -ne 0) {
    Write-Host "Build failed with exit code $LASTEXITCODE" -ForegroundColor Red
    exit $LASTEXITCODE
}

switch ($Target) {
    "apk" {
        Write-Host "Artifact: build\app\outputs\flutter-apk\app-release.apk" -ForegroundColor Green
    }
    "appbundle" {
        Write-Host "Artifact: build\app\outputs\bundle\release\app-release.aab" -ForegroundColor Green
    }
    "web" {
        Write-Host "Artifact: build\web\" -ForegroundColor Green
    }
}
