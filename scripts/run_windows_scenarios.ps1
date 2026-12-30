param(
    [Parameter(Mandatory = $false)]
    [string]$Cli = "forma.exe",

    [Parameter(Mandatory = $false)]
    [string]$WorkDir = "",

    [Parameter(Mandatory = $false)]
    [string]$OperatorDir = "",

    [Parameter(Mandatory = $false)]
    [switch]$WatchLive,

    [Parameter(Mandatory = $false)]
    [switch]$NonInteractive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ShopTestPs1 = Join-Path $ScriptDir "shop-test.ps1"

if ([string]::IsNullOrWhiteSpace($WorkDir)) {
    $WorkDir = Join-Path ([System.IO.Path]::GetTempPath()) "forma-shop-test-work"
}
if ([string]::IsNullOrWhiteSpace($OperatorDir)) {
    $OperatorDir = Join-Path $WorkDir "operator"
}

function Pause-Step([string]$Prompt) {
    Write-Host ""
    Write-Host ">>> $Prompt" -ForegroundColor Cyan
    if (-not $NonInteractive) {
        Read-Host "Press Enter after observing the expected result in Forma" | Out-Null
    }
}

Write-Host "=== Forma Framework 1.0.0 · Two-Resource Shop Windows Test Driver ===" -ForegroundColor Green
Write-Host "Isolated WorkDir:     $WorkDir"
Write-Host "Isolated OperatorDir: $OperatorDir"
Write-Host "CLI:                  $Cli"
Write-Host "Note: Normal player permissions and bundled pristine files are never modified."

$syncArgs = if ($WatchLive) { @("-SkipCliSync") } else { @() }

& $ShopTestPs1 -Action setup -WorkDir $WorkDir -OperatorDir $OperatorDir -Cli $Cli

Pause-Step "Step 1: Launch Forma against '$WorkDir\experience' (operator root '$OperatorDir'). Run /hello (expect 'Greeted' + log 'Welcome to Forma!') and /quote cap (expect permission_denied)."

& $ShopTestPs1 -Action grant-permission -WorkDir $WorkDir -OperatorDir $OperatorDir
Pause-Step "Step 2: Run /quote cap (expect 'Quote: cap costs 10', 1 display, 1 expiration 'Quote expired: cap') AND /quote boots (expect 'Quote: boots costs 25', 1 display, 1 expiration 'Quote expired: boots')."

& $ShopTestPs1 -Action price-12 -WorkDir $WorkDir -Cli $Cli @syncArgs
Pause-Step "Step 3: After reload, run /quote cap (expect 'Quote: cap costs 12', 1 display, 1 expiration) and /quote boots (still 'Quote: boots costs 25')."

& $ShopTestPs1 -Action startup-failure -WorkDir $WorkDir -Cli $Cli @syncArgs
Pause-Step "Step 4: Reload demo.catalog. Expect failure 'Intentional catalog startup failure'; live reload retains the prior working generation (price 12)."

& $ShopTestPs1 -Action price-14 -WorkDir $WorkDir -Cli $Cli @syncArgs
Pause-Step "Step 5: Reload demo.catalog and run /quote cap (expect 'Quote: cap costs 14', 1 display, 1 expiration)."

& $ShopTestPs1 -Action rapid-edits -WorkDir $WorkDir -Cli $Cli -DelayMs 25 @syncArgs
Pause-Step "Step 6: After rapid edits (15 -> 16) settle, run /quote cap ONCE and wait 2s. Assert 1 command, 1 response ('Quote: cap costs 16'), 1 display, 1 expiration, and NO price-15 log."

& $ShopTestPs1 -Action remove-dependency -WorkDir $WorkDir -Cli $Cli -Mode edge
Pause-Step "Step 7: Reload/relaunch and run /quote cap (expect failure code 'dependency_failed', 0 expirations)."

& $ShopTestPs1 -Action reset -WorkDir $WorkDir -Cli $Cli
& $ShopTestPs1 -Action revoke-permission -WorkDir $WorkDir -OperatorDir $OperatorDir
Pause-Step "Step 8: Reload/relaunch and run /quote cap (expect failure code 'permission_denied', message 'Access denied: missing demo.shop.view')."

& $ShopTestPs1 -Action grant-permission -WorkDir $WorkDir -OperatorDir $OperatorDir
Pause-Step "Step 9: Restart resources, run /quote cap (expect 'Quote: cap costs 10'). Then run /quote cap and stop within 500ms (expect 0 post-stop expirations and 0 orphans)."

& $ShopTestPs1 -Action cleanup -WorkDir $WorkDir -OperatorDir $OperatorDir -Cli $Cli
Write-Host ""
Write-Host "Cleanup complete: baseline restored (cap=10, boots=25) and isolated test permissions removed." -ForegroundColor Green
