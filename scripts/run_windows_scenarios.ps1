param(
    [Parameter(Mandatory = $false)]
    [string]$Cli = "forma.exe",

    [Parameter(Mandatory = $true)]
    [string]$OperatorDir,

    [Parameter(Mandatory = $false)]
    [string]$ExperienceDir = "",

    [Parameter(Mandatory = $false)]
    [switch]$NonInteractive
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
$ScenarioPy = Join-Path $ScriptDir "shop_scenarios.py"

if ([string]::IsNullOrWhiteSpace($ExperienceDir)) {
    $ExperienceDir = Join-Path $RootDir "experience"
}

function Pause-Step([string]$Prompt) {
    Write-Host ""
    Write-Host ">>> $Prompt" -ForegroundColor Cyan
    if (-not $NonInteractive) {
        Read-Host "Press Enter after observing the expected result in Forma" | Out-Null
    }
}

Write-Host "=== 05 · First two-resource shop fixture (Windows driver) ===" -ForegroundColor Green
Write-Host "Experience: $ExperienceDir"
Write-Host "Operator dir: $OperatorDir"
Write-Host "CLI: $Cli"

Push-Location $ExperienceDir
try {
    & $Cli --offline install --frozen
    if ($LASTEXITCODE -ne 0) { throw "forma install --frozen failed" }
    & $Cli --offline tree
    if ($LASTEXITCODE -ne 0) { throw "forma tree failed" }
    & $Cli --offline check --json
    if ($LASTEXITCODE -ne 0) { throw "forma check --json failed" }
} finally {
    Pop-Location
}

Pause-Step "Step 1: Launch Forma against '$ExperienceDir'. Run /hello (expect 'Greeted' + log 'Welcome to Forma!') and /quote cap (expect permission_denied)."

py -3 $ScenarioPy grant-permission --operator-dir $OperatorDir
Pause-Step "Step 2: Run /quote cap (expect 'Quote: cap costs 10', log 'Quote displayed: cap costs 10', and 1 expiration 'Quote expired: cap')."

py -3 $ScenarioPy price-12 --experience $ExperienceDir --cli $Cli
Pause-Step "Step 3: After reload, run /quote cap (expect 'Quote: cap costs 12', 1 display log, 1 expiration log)."

py -3 $ScenarioPy startup-failure --experience $ExperienceDir --cli $Cli
Pause-Step "Step 4: Reload demo.catalog. Expect failure 'Intentional catalog startup failure'; live reload keeps price 12 active."

py -3 $ScenarioPy price-14 --experience $ExperienceDir --cli $Cli
Pause-Step "Step 5: Reload demo.catalog and run /quote cap (expect 'Quote: cap costs 14', 1 display log, 1 expiration log)."

py -3 $ScenarioPy rapid-edits --experience $ExperienceDir --cli $Cli --delay-ms 25
Pause-Step "Step 6: After rapid edits (15 -> 16) settle, run /quote cap ONCE and wait 2s. Assert 1 command, 1 response ('Quote: cap costs 16'), 1 display log, 1 expiration log, and NO price 15 log."

py -3 $ScenarioPy remove-dependency --experience $ExperienceDir --cli $Cli --mode edge
Pause-Step "Step 7: Reload/relaunch and run /quote cap (expect failure code 'dependency_failed', 0 expirations)."

py -3 $ScenarioPy reset --experience $ExperienceDir --cli $Cli
py -3 $ScenarioPy remove-permission --operator-dir $OperatorDir
Pause-Step "Step 8: Reload/relaunch and run /quote cap (expect failure code 'permission_denied', message 'Access denied: missing demo.shop.view')."

py -3 $ScenarioPy grant-permission --operator-dir $OperatorDir
Pause-Step "Step 9a: Restart resources, run /quote cap (expect 'Quote: cap costs 10', 1 display, 1 expiration). Then run /quote cap and stop within 500ms (expect 0 post-stop expirations)."

py -3 $ScenarioPy teardown --experience $ExperienceDir --operator-dir $OperatorDir --cli $Cli
Write-Host ""
Write-Host "Teardown complete: baseline restored (cap=10) and test-only permissions.json removed." -ForegroundColor Green
