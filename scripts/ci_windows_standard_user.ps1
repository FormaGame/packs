<#
.SYNOPSIS
    Runs Forma Framework 1.0.0 Windows verification steps as a genuinely non-elevated standard user.

.DESCRIPTION
    Invoked by GitHub Actions under a temporary standard local Windows user (Built-in Users only)
    so `forma.exe --offline server validate --json` executes with its full elevation and private-ACL
    security checks intact.
#>
param(
    [Parameter(Mandatory = $true)][string]$Python,
    [Parameter(Mandatory = $true)][string]$Cli,
    [Parameter(Mandatory = $true)][string]$Sdk,
    [Parameter(Mandatory = $true)][string]$WorkRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ($env:OS -eq "Windows_NT") {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "ci_windows_standard_user.ps1 must run as a non-elevated standard Windows user"
    }
    Write-Host ("Running as standard Windows user: {0} (SID={1})" -f $identity.Name, $identity.User.Value)
}

$tmpDir = Join-Path $WorkRoot "tmp"
$dataDir = Join-Path $WorkRoot "forma-data"
$votingSmokeParent = Join-Path $WorkRoot "voting-setup-smoke"
$votingSmokeProfile = Join-Path $votingSmokeParent "voting"

New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
New-Item -ItemType Directory -Path $votingSmokeParent -Force | Out-Null

$oldTemp = $env:TEMP
$oldTmp = $env:TMP
$oldData = $env:FORMA_DATA_DIR
$oldCli = $env:FORMA_CLI
$oldNoBytecode = $env:PYTHONDONTWRITEBYTECODE

try {
    $env:TEMP = $tmpDir
    $env:TMP = $tmpDir
    $env:FORMA_DATA_DIR = $dataDir
    $env:FORMA_CLI = $Cli
    $env:PYTHONDONTWRITEBYTECODE = "1"

    Write-Host "=== [Standard User] shop_scenarios.py verify-all ==="
    & $Python scripts/shop_scenarios.py verify-all --cli $Cli --sdk $Sdk
    if ($LASTEXITCODE -ne 0) { throw "shop_scenarios.py verify-all failed (exit $LASTEXITCODE)" }

    Write-Host "=== [Standard User] voting_fixture.py verify-all ==="
    & $Python scripts/voting_fixture.py verify-all --cli $Cli --sdk $Sdk
    if ($LASTEXITCODE -ne 0) { throw "voting_fixture.py verify-all failed (exit $LASTEXITCODE)" }

    Write-Host "=== [Standard User] python unittest suite ==="
    & $Python -m unittest discover -s tests -v
    if ($LASTEXITCODE -ne 0) { throw "unittest discover failed (exit $LASTEXITCODE)" }

    Write-Host "=== [Standard User] voting-server-setup.ps1 smoke (setup/grant-admin/revoke-admin/cleanup) ==="
    $setupScript = (Resolve-Path "scripts/voting-server-setup.ps1").Path
    & $setupScript -Action setup -ProfileDir $votingSmokeProfile -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 setup failed (exit $LASTEXITCODE)" }

    & $setupScript -Action grant-admin -ProfileDir $votingSmokeProfile -AdminPlayerId "00000000-0000-4000-8000-000000000001" -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 grant-admin failed (exit $LASTEXITCODE)" }

    & $setupScript -Action revoke-admin -ProfileDir $votingSmokeProfile -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 revoke-admin failed (exit $LASTEXITCODE)" }

    & $setupScript -Action cleanup -ProfileDir $votingSmokeProfile -RemoveProfileDir
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 cleanup failed (exit $LASTEXITCODE)" }
    if (Test-Path -LiteralPath $votingSmokeProfile) {
        throw "voting-server-setup.ps1 cleanup did not remove owned profile: $votingSmokeProfile"
    }

    Write-Host "Non-elevated Windows verification completed successfully."
} finally {
    $env:TEMP = $oldTemp
    $env:TMP = $oldTmp
    $env:FORMA_DATA_DIR = $oldData
    $env:FORMA_CLI = $oldCli
    $env:PYTHONDONTWRITEBYTECODE = $oldNoBytecode
    foreach ($dir in @($votingSmokeProfile, $votingSmokeParent, $tmpDir, $dataDir)) {
        if (Test-Path -LiteralPath $dir) {
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
exit 0
