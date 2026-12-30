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
    [switch]$NonInteractive,

    [Parameter(Mandatory = $false)]
    [switch]$RemoveWorkDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
$ShopTestPs1 = Join-Path $ScriptDir "shop-test.ps1"

function Normalize-FullPath([string]$PathValue) {
    $full = [System.IO.Path]::GetFullPath($PathValue)
    $root = [System.IO.Path]::GetPathRoot($full)
    if ($full.Length -gt $root.Length) {
        return $full.TrimEnd('\', '/')
    }
    return $full
}

function Test-PathIsWithin([string]$Child, [string]$Parent) {
    if ([string]::IsNullOrWhiteSpace($Parent)) {
        return $false
    }
    $c = (Normalize-FullPath $Child).ToLowerInvariant()
    $p = (Normalize-FullPath $Parent).ToLowerInvariant()
    if ($c -eq $p) {
        return $true
    }
    $pPrefix = $p.TrimEnd('\', '/')
    return $c.StartsWith($pPrefix + "\") -or $c.StartsWith($pPrefix + "/")
}

function Get-SafeDefaultWorkDir {
    $homeDir = if (-not [string]::IsNullOrWhiteSpace($HOME)) { $HOME } else { $env:USERPROFILE }
    $protected = New-Object System.Collections.Generic.List[string]
    foreach ($p in @($env:APPDATA, $env:LOCALAPPDATA)) {
        if (-not [string]::IsNullOrWhiteSpace($p)) { $protected.Add($p) }
    }
    if (-not [string]::IsNullOrWhiteSpace($homeDir)) {
        $protected.Add((Join-Path $homeDir ".forma"))
        $protected.Add((Join-Path (Join-Path $homeDir "AppData") "Local"))
        $protected.Add((Join-Path (Join-Path $homeDir "AppData") "Roaming"))
    }

    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($env:FORMA_SHOP_TEST_ROOT)) {
        $candidates.Add($env:FORMA_SHOP_TEST_ROOT)
    }
    if (-not [string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
        $candidates.Add((Join-Path $env:RUNNER_TEMP "forma-shop-test"))
    }
    if (-not [string]::IsNullOrWhiteSpace($homeDir)) {
        $candidates.Add((Join-Path $homeDir "FormaShopTest"))
    }
    if (-not [string]::IsNullOrWhiteSpace($env:PUBLIC)) {
        $candidates.Add((Join-Path $env:PUBLIC "FormaShopTest"))
    }

    foreach ($base in $candidates) {
        $norm = Normalize-FullPath $base
        $isProtected = $false
        foreach ($prot in $protected) {
            if (Test-PathIsWithin $norm $prot) {
                $isProtected = $true
                break
            }
        }
        if ($isProtected -or (Test-PathIsWithin $norm $RootDir) -or (Test-PathIsWithin $RootDir $norm)) {
            continue
        }
        try {
            New-Item -ItemType Directory -Path $norm -Force | Out-Null
            return (Join-Path $norm ("session-" + [guid]::NewGuid().ToString("N")))
        } catch {
            continue
        }
    }
    throw "Could not select a safe default workspace outside AppData/LocalAppData. Pass -WorkDir explicitly."
}

$RunOwnerId = [guid]::NewGuid().ToString("N")
if ([string]::IsNullOrWhiteSpace($WorkDir)) {
    $WorkDir = Get-SafeDefaultWorkDir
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

Write-Host "=== Forma Framework 1.0.0 - Two-Resource Shop Windows Test Driver ===" -ForegroundColor Green
Write-Host "Isolated WorkDir:     $WorkDir"
Write-Host "Isolated OperatorDir: $OperatorDir"
Write-Host "Owner ID:             $RunOwnerId"
Write-Host "CLI:                  $Cli"
Write-Host "Note: Normal player permissions and bundled pristine files are never modified."

$syncParams = @{}
if ($WatchLive) {
    $syncParams["SkipCliSync"] = $true
}

& $ShopTestPs1 -Action setup -WorkDir $WorkDir -OperatorDir $OperatorDir -Cli $Cli -OwnerId $RunOwnerId

Pause-Step "Step 1: Launch Forma against '$WorkDir\experience' (operator root '$OperatorDir'). Run /hello (expect 'Greeted' + log 'Welcome to Forma!') and /quote cap (expect permission_denied)."

& $ShopTestPs1 -Action grant-permission -WorkDir $WorkDir -OperatorDir $OperatorDir
Pause-Step "Step 2: Run /quote cap (expect 'Quote: cap costs 10', 1 display, 1 expiration 'Quote expired: cap') AND /quote boots (expect 'Quote: boots costs 25', 1 display, 1 expiration 'Quote expired: boots')."

& $ShopTestPs1 -Action price-12 -WorkDir $WorkDir -Cli $Cli @syncParams
Pause-Step "Step 3: After reload, run /quote cap (expect 'Quote: cap costs 12', 1 display, 1 expiration) and /quote boots (still 'Quote: boots costs 25')."

& $ShopTestPs1 -Action startup-failure -WorkDir $WorkDir -Cli $Cli @syncParams
Pause-Step "Step 4: Reload demo.catalog. Expect failure 'Intentional catalog startup failure'; live reload retains the prior working generation (price 12)."

& $ShopTestPs1 -Action price-14 -WorkDir $WorkDir -Cli $Cli @syncParams
Pause-Step "Step 5: Reload demo.catalog and run /quote cap (expect 'Quote: cap costs 14', 1 display, 1 expiration)."

& $ShopTestPs1 -Action rapid-edits -WorkDir $WorkDir -Cli $Cli -DelayMs 25 @syncParams
Pause-Step "Step 6: After rapid edits (15 -> 16) settle, run /quote cap ONCE and wait 2s. Assert 1 command, 1 response ('Quote: cap costs 16'), 1 display, 1 expiration, and NO price-15 log."

& $ShopTestPs1 -Action remove-dependency -WorkDir $WorkDir -Cli $Cli -Mode edge
Pause-Step "Step 7: Reload/relaunch and run /quote cap (expect failure code 'dependency_failed', 0 expirations)."

& $ShopTestPs1 -Action reset -WorkDir $WorkDir -Cli $Cli
& $ShopTestPs1 -Action revoke-permission -WorkDir $WorkDir -OperatorDir $OperatorDir
Pause-Step "Step 8: Reload/relaunch and run /quote cap (expect failure code 'permission_denied', message 'Access denied: missing demo.shop.view')."

& $ShopTestPs1 -Action grant-permission -WorkDir $WorkDir -OperatorDir $OperatorDir
Pause-Step "Step 9: Restart resources, run /quote cap (expect 'Quote: cap costs 10'). Then run /quote cap and stop within 500ms (expect 0 post-stop expirations and 0 orphans)."

if ($RemoveWorkDir) {
    & $ShopTestPs1 -Action cleanup -WorkDir $WorkDir -OperatorDir $OperatorDir -Cli $Cli -RemoveWorkDir -OwnerId $RunOwnerId
} else {
    & $ShopTestPs1 -Action cleanup -WorkDir $WorkDir -OperatorDir $OperatorDir -Cli $Cli
}
Write-Host ""
Write-Host "Cleanup complete: baseline restored (cap=10, boots=25) and isolated test permissions removed." -ForegroundColor Green
