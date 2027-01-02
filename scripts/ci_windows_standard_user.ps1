<#
.SYNOPSIS
    Runs Forma Framework 1.0.0 Windows verification steps as a genuinely non-elevated standard user.

.DESCRIPTION
    Invoked by GitHub Actions under a temporary standard local Windows user (Built-in Users only)
    so `forma.exe --offline server validate --json` executes with its full elevation and private-ACL
    security checks intact. Exercises both Python and PowerShell profile creation, ACL application,
    reapplication, atomic replacement, sealing, admin grant/revoke, negative invalid-profile rejection,
    paths with spaces, and cleanup.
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
$votingSpaceParent = Join-Path $WorkRoot "voting space profile test"
$votingSpaceProfile = Join-Path $votingSpaceParent "voting"
$votingUnicodeParent = Join-Path $WorkRoot ("voting caf" + [char]0x00E9 + " space test")
$votingUnicodeProfile = Join-Path $votingUnicodeParent "voting"
$votingPs51Parent = Join-Path $WorkRoot ("voting ps51 " + [char]0x00E9 + " test")
$votingPs51Profile = Join-Path $votingPs51Parent "voting"
$votingBadParent = Join-Path $WorkRoot "voting-negative-check"
$votingBadProfile = Join-Path $votingBadParent "voting"

New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
New-Item -ItemType Directory -Path $votingSmokeParent -Force | Out-Null
New-Item -ItemType Directory -Path $votingSpaceParent -Force | Out-Null
New-Item -ItemType Directory -Path $votingUnicodeParent -Force | Out-Null
New-Item -ItemType Directory -Path $votingPs51Parent -Force | Out-Null
New-Item -ItemType Directory -Path $votingBadParent -Force | Out-Null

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

    Write-Host "=== [Standard User] recipes.py verify-all ==="
    & $Python scripts/recipes.py verify-all --cli $Cli --sdk $Sdk
    if ($LASTEXITCODE -ne 0) { throw "recipes.py verify-all failed (exit $LASTEXITCODE)" }

    Write-Host "=== [Standard User] python unittest suite ==="
    & $Python -m unittest discover -s tests -v
    if ($LASTEXITCODE -ne 0) { throw "unittest discover failed (exit $LASTEXITCODE)" }

    Write-Host "=== [Standard User] voting-server-setup.ps1 ACL & lifecycle regression suite ==="
    $setupScript = (Resolve-Path "scripts/voting-server-setup.ps1").Path

    # 1. Fresh profile creation + idempotent repeated setup + private ACL application + server validate
    & $setupScript -Action setup -ProfileDir $votingSmokeProfile -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 setup failed (exit $LASTEXITCODE)" }
    & $setupScript -Action setup -ProfileDir $votingSmokeProfile -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 idempotent repeated setup failed (exit $LASTEXITCODE)" }

    # 2. Reading server.toml and nested operator configuration after ACLs are applied
    $serverTomlPath = Join-Path $votingSmokeProfile "server.toml"
    $serverTomlText = Get-Content -LiteralPath $serverTomlPath -Raw
    if (-not $serverTomlText.StartsWith("schema = 1")) {
        throw "Could not read expected server.toml content after setup"
    }
    $nestedServerCfg = Join-Path $votingSmokeProfile "operator\config\demo.voting\server.json"
    $nestedObj = (Get-Content -LiteralPath $nestedServerCfg -Raw) | ConvertFrom-Json
    if ($nestedObj.version -ne 1) {
        throw "Could not read expected nested operator/config/demo.voting/server.json after setup"
    }
    $netCfgPath = Join-Path $votingSmokeProfile "operator\network.json"
    $netObj = (Get-Content -LiteralPath $netCfgPath -Raw) | ConvertFrom-Json
    if ($netObj.schema -ne 1) {
        throw "Could not read expected operator/network.json after setup"
    }

    # 3. Reapplying private permissions + atomic server.toml replacement + sealing
    $tmpReplace = Join-Path $votingSmokeProfile (".atomic-" + [guid]::NewGuid().ToString("N"))
    [System.IO.File]::WriteAllText($tmpReplace, $serverTomlText.Replace("`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmpReplace -Destination $serverTomlPath -Force
    & $setupScript -Action seal -ProfileDir $votingSmokeProfile -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 seal failed after atomic replace (exit $LASTEXITCODE)" }

    # Reapply seal a second time to verify idempotency
    & $setupScript -Action seal -ProfileDir $votingSmokeProfile -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 idempotent re-seal failed (exit $LASTEXITCODE)" }

    # 4. Granting and revoking voting administrator permissions
    & $setupScript -Action grant-admin -ProfileDir $votingSmokeProfile -AdminPlayerId "00000000-0000-4000-8000-000000000001" -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 grant-admin failed (exit $LASTEXITCODE)" }

    & $setupScript -Action revoke-admin -ProfileDir $votingSmokeProfile -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 revoke-admin failed (exit $LASTEXITCODE)" }

    # 5. Copying an existing profile into paths containing spaces and Unicode, re-applying ACLs via seal, and validating
    Copy-Item -LiteralPath $votingSmokeProfile -Destination $votingSpaceProfile -Recurse -Force
    & $setupScript -Action seal -ProfileDir $votingSpaceProfile -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 seal failed on copied profile with spaces (exit $LASTEXITCODE)" }

    & $setupScript -Action setup -ProfileDir $votingUnicodeProfile -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 setup failed on Unicode + spaced path (exit $LASTEXITCODE)" }
    & $setupScript -Action seal -ProfileDir $votingUnicodeProfile -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 seal failed on Unicode + spaced path (exit $LASTEXITCODE)" }

    # 5b. Exercise Windows PowerShell 5.1 compatibility (.NET Framework SetAccessControl fallback)
    $winPs51 = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    if (Test-Path -LiteralPath $winPs51) {
        Write-Host "=== [Standard User] Windows PowerShell 5.1 setup/seal/cleanup smoke ==="
        & $winPs51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $setupScript -Action setup -ProfileDir $votingPs51Profile -Cli $Cli
        if ($LASTEXITCODE -ne 0) { throw "Windows PowerShell 5.1 setup failed (exit $LASTEXITCODE)" }
        & $winPs51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $setupScript -Action seal -ProfileDir $votingPs51Profile -Cli $Cli
        if ($LASTEXITCODE -ne 0) { throw "Windows PowerShell 5.1 seal failed (exit $LASTEXITCODE)" }
        & $winPs51 -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $setupScript -Action cleanup -ProfileDir $votingPs51Profile -RemoveProfileDir
        if ($LASTEXITCODE -ne 0) { throw "Windows PowerShell 5.1 cleanup failed (exit $LASTEXITCODE)" }
        if (Test-Path -LiteralPath $votingPs51Profile) {
            throw "Windows PowerShell 5.1 cleanup did not remove owned profile: $votingPs51Profile"
        }
    }

    # 6. Negative test: tampered operator/network.json must fail for digest conflict, NOT Access Denied
    Copy-Item -LiteralPath $votingSmokeProfile -Destination $votingBadProfile -Recurse -Force
    & $setupScript -Action seal -ProfileDir $votingBadProfile -Cli $Cli
    if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 seal failed on negative baseline copy (exit $LASTEXITCODE)" }
    $badNetPath = Join-Path $votingBadProfile "operator\network.json"
    [System.IO.File]::WriteAllText($badNetPath, "{`"schema`":1,`"routes`":{}}`n", (New-Object System.Text.UTF8Encoding($false)))
    Push-Location -LiteralPath $votingBadProfile
    try {
        $rawBad = (& $Cli --offline server validate --json) -join "`n"
        $badExit = $LASTEXITCODE
        if ($badExit -eq 0) {
            throw "Expected tampered operator/network.json to fail server validate, but it succeeded: $rawBad"
        }
        $badJson = $rawBad | ConvertFrom-Json
        if ($badJson.ok -ne $false -or $badJson.code -ne "invalid_profile") {
            throw "Unexpected negative validation response: $rawBad"
        }
        $badErr = [string]$badJson.error
        if ($badErr -match "Access is denied" -or $badErr -match "os error 5" -or $badErr -match "without elevation") {
            throw "Negative validation failed for an unrelated ACL/elevation error instead of digest mismatch: $rawBad"
        }
        if ($badErr -notmatch "network\.json" -or $badErr -notmatch "digest") {
            throw "Negative validation did not report expected operator/network.json digest conflict: $rawBad"
        }
        Write-Host "Verified negative tampered profile rejected for exact digest reason."
    } finally { Pop-Location }

    # 7. Cleanup owned profiles (regular, spaces-in-path, Unicode+spaces, and negative copy)
    foreach ($p in @($votingSmokeProfile, $votingSpaceProfile, $votingUnicodeProfile, $votingBadProfile)) {
        & $setupScript -Action cleanup -ProfileDir $p -RemoveProfileDir
        if ($LASTEXITCODE -ne 0) { throw "voting-server-setup.ps1 cleanup failed for $p (exit $LASTEXITCODE)" }
        if (Test-Path -LiteralPath $p) {
            throw "voting-server-setup.ps1 cleanup did not remove owned profile: $p"
        }
    }

    Write-Host "Non-elevated Windows verification completed successfully."
} finally {
    $env:TEMP = $oldTemp
    $env:TMP = $oldTmp
    $env:FORMA_DATA_DIR = $oldData
    $env:FORMA_CLI = $oldCli
    $env:PYTHONDONTWRITEBYTECODE = $oldNoBytecode
    foreach ($dir in @(
        $votingSmokeProfile, $votingSmokeParent,
        $votingSpaceProfile, $votingSpaceParent,
        $votingUnicodeProfile, $votingUnicodeParent,
        $votingPs51Profile, $votingPs51Parent,
        $votingBadProfile, $votingBadParent,
        $tmpDir, $dataDir
    )) {
        if (Test-Path -LiteralPath $dir) {
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
exit 0
