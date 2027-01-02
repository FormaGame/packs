<#
.SYNOPSIS
    Regression test suite for scripts/shop-test.ps1 and scripts/run_windows_scenarios.ps1.

.DESCRIPTION
    Exercises all safety, isolation, ownership-validated cleanup, Unicode/space path,
    AppData/LocalAppData rejection, and permission grant/revocation behaviors on Windows.
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$Cli,

    [Parameter(Mandatory = $false)]
    [string]$ScriptPath = "",

    [Parameter(Mandatory = $false)]
    [string]$TestRoot = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = Split-Path -Parent $Here
if ([string]::IsNullOrWhiteSpace($ScriptPath)) {
    $ScriptPath = Join-Path (Join-Path $RepoRoot "scripts") "shop-test.ps1"
}
$ScriptPath = (Resolve-Path -LiteralPath $ScriptPath).Path
$Cli = (Resolve-Path -LiteralPath $Cli).Path

if ([string]::IsNullOrWhiteSpace($TestRoot)) {
    $base = if (-not [string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
        $env:RUNNER_TEMP
    } else {
        $homeDir = if (-not [string]::IsNullOrWhiteSpace($HOME)) { $HOME } else { $env:USERPROFILE }
        Join-Path $homeDir "FormaShopTest"
    }
    $TestRoot = Join-Path $base ("ps-regressions-" + [guid]::NewGuid().ToString("N"))
}

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) {
        throw "ASSERTION FAILED: $Message"
    }
}

function Assert-Fails([scriptblock]$Block, [string]$Description) {
    $failed = $false
    try {
        & $Block
    } catch {
        $failed = $true
    }
    if (-not $failed) {
        throw "EXPECTED FAILURE BUT SUCCEEDED: $Description"
    }
}

New-Item -ItemType Directory -Path $TestRoot -Force | Out-Null
Write-Host "Running PowerShell regression suite in: $TestRoot" -ForegroundColor Cyan

try {
    # -------------------------------------------------------------------------
    # 1. Default Windows temporary directory under AppData/LocalAppData
    # -------------------------------------------------------------------------
    $winTemp = [System.IO.Path]::GetTempPath().TrimEnd('\', '/')
    $tempSub = Join-Path $winTemp ("forma-should-reject-" + [guid]::NewGuid().ToString("N"))
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA) -and $tempSub.ToLowerInvariant().StartsWith($env:LOCALAPPDATA.TrimEnd('\', '/').ToLowerInvariant() + "\")) {
        Assert-Fails {
            & $ScriptPath -Action setup -WorkDir $tempSub -Cli $Cli
        } "setup must reject default Windows Temp path under LOCALAPPDATA ($tempSub)"
        Assert-True (-not (Test-Path -LiteralPath $tempSub)) "Rejected Temp path must never be created"
    }

    # Verify automatic default workspace (with RUNNER_TEMP unset so local Windows default is exercised)
    $prevRunnerTemp = $env:RUNNER_TEMP
    $prevCustomRoot = $env:FORMA_SHOP_TEST_ROOT
    try {
        Remove-Item Env:RUNNER_TEMP -ErrorAction SilentlyContinue
        Remove-Item Env:FORMA_SHOP_TEST_ROOT -ErrorAction SilentlyContinue
        & $ScriptPath -Action verify-offline -Cli $Cli
    } finally {
        if ($null -ne $prevRunnerTemp) { $env:RUNNER_TEMP = $prevRunnerTemp }
        if ($null -ne $prevCustomRoot) { $env:FORMA_SHOP_TEST_ROOT = $prevCustomRoot }
    }
    Write-Host "[PASS] 1. Default Windows Temp under AppData rejected; automatic local default succeeds" -ForegroundColor Green

    # -------------------------------------------------------------------------
    # 2. Explicit safe workspace
    # -------------------------------------------------------------------------
    $explicitSafe = Join-Path $TestRoot "explicit-safe-verify"
    & $ScriptPath -Action verify-offline -WorkDir $explicitSafe -Cli $Cli
    Assert-True (-not (Test-Path -LiteralPath $explicitSafe)) "Explicit fresh verify-offline workspace should be cleaned up on success"
    Write-Host "[PASS] 2. Explicit safe workspace verified and cleaned up" -ForegroundColor Green

    # -------------------------------------------------------------------------
    # 3. Existing directory containing unrelated files
    # -------------------------------------------------------------------------
    $existingDir = Join-Path $TestRoot "existing-unrelated"
    $nestedDir = Join-Path $existingDir "nested"
    New-Item -ItemType Directory -Path $nestedDir -Force | Out-Null
    $keepFile = Join-Path $existingDir "keep-me.txt"
    $nestedFile = Join-Path $nestedDir "notes.txt"
    [System.IO.File]::WriteAllText($keepFile, "precious-data")
    [System.IO.File]::WriteAllText($nestedFile, "nested-precious-data")

    # 3a. setup must refuse non-owned existing directory and preserve all files
    Assert-Fails {
        & $ScriptPath -Action setup -WorkDir $existingDir -Cli $Cli
    } "setup must reject non-owned existing directory"
    Assert-True (Test-Path -LiteralPath $keepFile) "keep-me.txt must survive rejected setup"
    Assert-True (Test-Path -LiteralPath $nestedFile) "nested/notes.txt must survive rejected setup"

    # 3b. cleanup -RemoveWorkDir must refuse non-owned existing directory
    Assert-Fails {
        & $ScriptPath -Action cleanup -WorkDir $existingDir -Cli $Cli -RemoveWorkDir
    } "cleanup -RemoveWorkDir must refuse non-owned existing directory"
    Assert-True (Test-Path -LiteralPath $keepFile) "keep-me.txt must survive rejected cleanup"

    # 3c. verify-offline targeting an existing directory runs in a unique owned child and preserves parent + files
    & $ScriptPath -Action verify-offline -WorkDir $existingDir -Cli $Cli
    Assert-True (Test-Path -LiteralPath $existingDir) "Pre-existing parent directory must not be deleted by verify-offline"
    Assert-True ((Get-Content -LiteralPath $keepFile -Raw) -eq "precious-data") "keep-me.txt content must remain unchanged"
    Assert-True ((Get-Content -LiteralPath $nestedFile -Raw) -eq "nested-precious-data") "nested/notes.txt content must remain unchanged"
    $leftoverVerify = @(Get-ChildItem -LiteralPath $existingDir -Filter "verify-*" -Force)
    Assert-True ($leftoverVerify.Count -eq 0) "verify-offline owned child directory must be cleaned up"

    # 3d. Unrelated file placed inside an owned workspace is preserved by cleanup -RemoveWorkDir
    $ownedWithExtra = Join-Path $TestRoot "owned-with-extra"
    $extraOwner = [guid]::NewGuid().ToString("N")
    & $ScriptPath -Action setup -WorkDir $ownedWithExtra -Cli $Cli -OwnerId $extraOwner
    $userDropped = Join-Path $ownedWithExtra "user-note.txt"
    [System.IO.File]::WriteAllText($userDropped, "keep-my-note")
    & $ScriptPath -Action cleanup -WorkDir $ownedWithExtra -Cli $Cli -RemoveWorkDir -OwnerId $extraOwner
    Assert-True (Test-Path -LiteralPath $userDropped) "Unrelated file dropped in owned workspace must be preserved"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $ownedWithExtra "experience"))) "Managed experience folder must be removed"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $ownedWithExtra "operator"))) "Managed operator folder must be removed"
    Write-Host "[PASS] 3. Existing directories and unrelated files preserved across setup/verify-offline/cleanup" -ForegroundColor Green

    # -------------------------------------------------------------------------
    # 4. Protected profile directory rejection & direct unit checks
    # -------------------------------------------------------------------------
    $homeDir = if (-not [string]::IsNullOrWhiteSpace($HOME)) { $HOME } else { $env:USERPROFILE }
    $protectedUnitResult = & {
        . $ScriptPath
        $roots = @(Get-ProtectedProfileRoots)
        if ($roots.Count -lt 3) {
            throw "Expected at least 3 protected profile roots, got $($roots.Count)"
        }
        foreach ($r in $roots) {
            if (-not ($r -is [string]) -or [string]::IsNullOrWhiteSpace($r)) {
                throw "Expected individual non-empty string in Get-ProtectedProfileRoots"
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
            if (-not (Test-IsProtectedProfilePath $env:LOCALAPPDATA)) {
                throw "LOCALAPPDATA itself must be rejected"
            }
            if (-not (Test-IsProtectedProfilePath (Join-Path $env:LOCALAPPDATA "Temp\child"))) {
                throw "Descendant of LOCALAPPDATA must be rejected"
            }
            $similarLocal = ($env:LOCALAPPDATA.TrimEnd('\', '/')) + "-unrelated"
            if (Test-IsProtectedProfilePath $similarLocal) {
                throw "Unrelated sibling with similar LOCALAPPDATA prefix must remain valid: $similarLocal"
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($env:APPDATA)) {
            if (-not (Test-IsProtectedProfilePath $env:APPDATA)) {
                throw "APPDATA itself must be rejected"
            }
            if (-not (Test-IsProtectedProfilePath (Join-Path $env:APPDATA "Forma\child"))) {
                throw "Descendant of APPDATA must be rejected"
            }
            $similarRoaming = ($env:APPDATA.TrimEnd('\', '/')) + "-unrelated"
            if (Test-IsProtectedProfilePath $similarRoaming) {
                throw "Unrelated sibling with similar APPDATA prefix must remain valid: $similarRoaming"
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($homeDir)) {
            $dotForma = Join-Path $homeDir ".forma"
            if (-not (Test-IsProtectedProfilePath $dotForma)) {
                throw "HOME/.forma itself must be rejected"
            }
            if (-not (Test-IsProtectedProfilePath (Join-Path $dotForma "nested\child"))) {
                throw "Descendant of HOME/.forma must be rejected"
            }
            $similarForma = Join-Path $homeDir ".forma-unrelated"
            if (Test-IsProtectedProfilePath $similarForma) {
                throw "Unrelated directory with similar .forma prefix must remain valid: $similarForma"
            }
        }
        return "PROTECTED_ROOTS_UNIT_OK"
    }
    Assert-True ($protectedUnitResult -eq "PROTECTED_ROOTS_UNIT_OK") "Protected roots unit check failed"

    $protectedRoots = @()
    $protectedDescendants = @()
    if (-not [string]::IsNullOrWhiteSpace($env:APPDATA)) {
        $protectedRoots += $env:APPDATA
        $protectedDescendants += (Join-Path $env:APPDATA ("forma-reject-" + [guid]::NewGuid().ToString("N")))
    }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $protectedRoots += $env:LOCALAPPDATA
        $protectedDescendants += (Join-Path $env:LOCALAPPDATA ("forma-reject-" + [guid]::NewGuid().ToString("N")))
    }
    if (-not [string]::IsNullOrWhiteSpace($homeDir)) {
        $dotFormaRoot = Join-Path $homeDir ".forma"
        $protectedRoots += $dotFormaRoot
        $protectedDescendants += (Join-Path $dotFormaRoot ("forma-reject-" + [guid]::NewGuid().ToString("N")))
    }
    Assert-True ($protectedDescendants.Count -gt 0) "Expected at least one protected profile root to test"

    # Protected roots themselves must be rejected without creating/modifying files
    foreach ($protRoot in $protectedRoots) {
        $existedBefore = Test-Path -LiteralPath $protRoot
        Assert-Fails {
            & $ScriptPath -Action setup -WorkDir $protRoot -Cli $Cli
        } "setup must reject protected root $protRoot"
        Assert-Fails {
            & $ScriptPath -Action grant-permission -WorkDir (Join-Path $TestRoot "safe-unused") -OperatorDir $protRoot
        } "grant-permission must reject protected root OperatorDir $protRoot"
        if (-not $existedBefore) {
            Assert-True (-not (Test-Path -LiteralPath $protRoot)) "Nonexistent protected root must not be created: $protRoot"
        } else {
            Assert-True (-not (Test-Path -LiteralPath (Join-Path $protRoot ".forma-shop-test-owner.json"))) "Protected root must not be modified with owner marker: $protRoot"
            Assert-True (-not (Test-Path -LiteralPath (Join-Path $protRoot "permissions.json"))) "Protected root must not be modified with permissions.json: $protRoot"
        }
    }

    # Descendants of protected roots must be rejected and never created
    foreach ($prot in $protectedDescendants) {
        Assert-Fails {
            & $ScriptPath -Action setup -WorkDir $prot -Cli $Cli
        } "setup must reject protected profile path $prot"
        Assert-Fails {
            & $ScriptPath -Action grant-permission -WorkDir (Join-Path $TestRoot "safe-unused") -OperatorDir $prot
        } "grant-permission must reject protected profile OperatorDir $prot"
        Assert-True (-not (Test-Path -LiteralPath $prot)) "Protected descendant must not be created: $prot"
    }

    # Unrelated directory with similar .forma prefix remains valid end-to-end
    $similarPrefixWork = Join-Path $TestRoot ".forma-unrelated-work"
    $similarOwner = [guid]::NewGuid().ToString("N")
    & $ScriptPath -Action setup -WorkDir $similarPrefixWork -Cli $Cli -OwnerId $similarOwner
    & $ScriptPath -Action cleanup -WorkDir $similarPrefixWork -Cli $Cli -RemoveWorkDir -OwnerId $similarOwner
    Assert-True (-not (Test-Path -LiteralPath $similarPrefixWork)) "Similar-prefix safe workspace must clean up cleanly"
    Write-Host "[PASS] 4. Protected profile roots, descendants, string types, and similar-prefix allowance verified" -ForegroundColor Green

    # -------------------------------------------------------------------------
    # 5. Failed setup cleanup
    # -------------------------------------------------------------------------
    $failedFresh = Join-Path $TestRoot "failed-fresh-setup"
    $missingCli = Join-Path $TestRoot "definitely-missing-forma.exe"
    Assert-Fails {
        & $ScriptPath -Action setup -WorkDir $failedFresh -Cli "forma.exe"
    } "setup must refuse bare forma.exe from global PATH (09C P1)"
    Assert-True (-not (Test-Path -LiteralPath $failedFresh)) "Refused bare CLI must not leave workspace behind"
    Assert-Fails {
        & $ScriptPath -Action setup -WorkDir $failedFresh -Cli $missingCli
    } "setup with missing CLI must fail"
    Assert-True (-not (Test-Path -LiteralPath $failedFresh)) "Failed fresh setup must clean up the workspace it created"

    Assert-Fails {
        & $ScriptPath -Action verify-offline -WorkDir $existingDir -Cli $missingCli
    } "verify-offline with missing CLI must fail"
    Assert-True (Test-Path -LiteralPath $keepFile) "Failed verify-offline must preserve pre-existing unrelated files"
    $leftoverAfterFail = @(Get-ChildItem -LiteralPath $existingDir -Filter "verify-*" -Force)
    Assert-True ($leftoverAfterFail.Count -eq 0) "Failed verify-offline must clean up its owned child directory"
    Write-Host "[PASS] 5. Failed setup and failed verify-offline cleanup verified" -ForegroundColor Green

    # -------------------------------------------------------------------------
    # 6. Successful setup cleanup + owner ID enforcement
    # -------------------------------------------------------------------------
    $ownedGood = Join-Path $TestRoot "owned-good"
    $goodOwner = [guid]::NewGuid().ToString("N")
    $wrongOwner = [guid]::NewGuid().ToString("N")
    & $ScriptPath -Action setup -WorkDir $ownedGood -Cli $Cli -OwnerId $goodOwner
    Assert-True (Test-Path -LiteralPath (Join-Path $ownedGood ".forma-shop-test-owner.json")) "Ownership marker must exist"
    Assert-Fails {
        & $ScriptPath -Action cleanup -WorkDir $ownedGood -Cli $Cli -RemoveWorkDir -OwnerId $wrongOwner
    } "cleanup -RemoveWorkDir must reject mismatched OwnerId"
    Assert-True (Test-Path -LiteralPath $ownedGood) "Workspace must survive mismatched OwnerId cleanup"
    & $ScriptPath -Action cleanup -WorkDir $ownedGood -Cli $Cli -RemoveWorkDir -OwnerId $goodOwner
    Assert-True (-not (Test-Path -LiteralPath $ownedGood)) "Matching OwnerId cleanup -RemoveWorkDir must remove owned workspace"
    Write-Host "[PASS] 6. Successful setup cleanup and ownership enforcement verified" -ForegroundColor Green

    # -------------------------------------------------------------------------
    # 7 & 8. Unicode and spaces + Permission grant and revocation
    # -------------------------------------------------------------------------
    $unicodeSuffix = "Shop $([char]0x03A9) Caf$([char]0x00E9) $([char]0x65E5)$([char]0x672C)$([char]0x8A9E)"
    $unicodeWork = Join-Path $TestRoot ("Forma " + $unicodeSuffix)
    $uniOwner = [guid]::NewGuid().ToString("N")
    & $ScriptPath -Action setup -WorkDir $unicodeWork -Cli $Cli -OwnerId $uniOwner

    & $ScriptPath -Action grant-permission -WorkDir $unicodeWork
    $permFile = Join-Path (Join-Path $unicodeWork "operator") "permissions.json"
    Assert-True (Test-Path -LiteralPath $permFile) "permissions.json must exist after grant-permission"
    $permBytes = [System.IO.File]::ReadAllBytes($permFile)
    Assert-True (-not ($permBytes.Length -ge 3 -and $permBytes[0] -eq 0xEF -and $permBytes[1] -eq 0xBB -and $permBytes[2] -eq 0xBF)) "permissions.json must be UTF-8 without BOM"
    $granted = Get-Content -LiteralPath $permFile -Raw | ConvertFrom-Json
    Assert-True ($granted.version -eq 1 -and @($granted.allow).Count -eq 1 -and $granted.allow[0] -eq "demo.shop.view" -and @($granted.deny).Count -eq 0) "Unexpected granted permissions.json"

    & $ScriptPath -Action price-12 -WorkDir $unicodeWork -Cli $Cli
    & $ScriptPath -Action revoke-permission -WorkDir $unicodeWork
    $revokedEmptyRaw = Get-Content -LiteralPath $permFile -Raw
    $revokedEmpty = $revokedEmptyRaw | ConvertFrom-Json
    Assert-True ($revokedEmpty.version -eq 1 -and @($revokedEmpty.allow).Count -eq 0 -and @($revokedEmpty.deny).Count -eq 0) "revoke-permission should write allow=[] and deny=[]"
    Assert-True ($revokedEmptyRaw -match '"allow": \[\]' -and $revokedEmptyRaw -match '"deny": \[\]') "revoke-permission JSON must contain literal empty arrays"

    & $ScriptPath -Action revoke-permission -WorkDir $unicodeWork -ExplicitDeny
    $revokedDeny = Get-Content -LiteralPath $permFile -Raw | ConvertFrom-Json
    Assert-True ($revokedDeny.version -eq 1 -and @($revokedDeny.allow).Count -eq 0 -and @($revokedDeny.deny).Count -eq 1 -and $revokedDeny.deny[0] -eq "demo.shop.view") "revoke-permission -ExplicitDeny should populate deny array"

    & $ScriptPath -Action cleanup -WorkDir $unicodeWork -Cli $Cli -RemoveWorkDir -OwnerId $uniOwner
    Assert-True (-not (Test-Path -LiteralPath $unicodeWork)) "Unicode/spaces workspace must clean up cleanly"

    # Also run full verify-offline in a Unicode + spaces path
    $unicodeVerify = Join-Path $TestRoot ("Verify " + $unicodeSuffix)
    & $ScriptPath -Action verify-offline -WorkDir $unicodeVerify -Cli $Cli
    Assert-True (-not (Test-Path -LiteralPath $unicodeVerify)) "Unicode/spaces verify-offline workspace must clean up cleanly"
    Write-Host "[PASS] 7 & 8. Unicode/spaces paths and permission grant/revocation verified" -ForegroundColor Green

    # -------------------------------------------------------------------------
    # 9. Strict permission validator tests (invalid names, case sensitivity, duplicates, null)
    # -------------------------------------------------------------------------
    $strictOpDir = Join-Path $TestRoot "strict-perm-validation"
    $strictResult = & {
        . $ScriptPath
        [string[]]$emptyArr = @()

        # Valid empty allow + deny
        $pEmpty = Write-PermissionsAtomic -TargetOpDir $strictOpDir -AllowList $emptyArr -DenyList $emptyArr
        $docEmpty = Get-Content -LiteralPath $pEmpty -Raw | ConvertFrom-Json
        if ($docEmpty.version -ne 1 -or @($docEmpty.allow).Count -ne 0 -or @($docEmpty.deny).Count -ne 0) {
            throw "Expected valid empty allow/deny permissions.json"
        }
        Remove-Item -LiteralPath $pEmpty -Force

        # Genuinely invalid permission names must be rejected (strictly case-sensitive, no wildcards/empty/leading-digit/spaces)
        $invalidNames = @("", "Demo.Shop.View", "DEMO.SHOP.VIEW", "demo.shop.*", "demo..shop", "1bad.perm", "demo.shop ", "demo-shop.view")
        foreach ($bad in $invalidNames) {
            $rejectedAllow = $false
            try {
                Write-PermissionsAtomic -TargetOpDir $strictOpDir -AllowList @($bad) -DenyList $emptyArr | Out-Null
            } catch {
                $rejectedAllow = $true
            }
            if (-not $rejectedAllow) {
                throw "Write-PermissionsAtomic unexpectedly accepted invalid allow permission '$bad'"
            }
            $rejectedDeny = $false
            try {
                Write-PermissionsAtomic -TargetOpDir $strictOpDir -AllowList $emptyArr -DenyList @($bad) | Out-Null
            } catch {
                $rejectedDeny = $true
            }
            if (-not $rejectedDeny) {
                throw "Write-PermissionsAtomic unexpectedly accepted invalid deny permission '$bad'"
            }
        }

        # Duplicate permission entries must be rejected in both allow and deny
        $dupRejectedAllow = $false
        try {
            Write-PermissionsAtomic -TargetOpDir $strictOpDir -AllowList @("demo.shop.view", "demo.shop.view") -DenyList $emptyArr | Out-Null
        } catch {
            $dupRejectedAllow = $true
        }
        if (-not $dupRejectedAllow) {
            throw "Write-PermissionsAtomic unexpectedly accepted duplicate allow entries"
        }

        $dupRejectedDeny = $false
        try {
            Write-PermissionsAtomic -TargetOpDir $strictOpDir -AllowList $emptyArr -DenyList @("demo.shop.view", "demo.shop.view") | Out-Null
        } catch {
            $dupRejectedDeny = $true
        }
        if (-not $dupRejectedDeny) {
            throw "Write-PermissionsAtomic unexpectedly accepted duplicate deny entries"
        }

        # Explicit $null list must be rejected (never coerced into an empty string)
        $nullRejected = $false
        try {
            Write-PermissionsAtomic -TargetOpDir $strictOpDir -AllowList $emptyArr -DenyList $null | Out-Null
        } catch {
            $nullRejected = $true
        }
        if (-not $nullRejected) {
            throw "Write-PermissionsAtomic unexpectedly accepted null DenyList"
        }

        if (Test-Path -LiteralPath (Join-Path $strictOpDir "permissions.json")) {
            throw "Rejected permission calls must never leave permissions.json on disk"
        }
        return "STRICT_PERM_OK"
    }
    Assert-True ($strictResult -eq "STRICT_PERM_OK") "Strict permission validation subtest did not succeed"
    Write-Host "[PASS] 9. Strict permission validation (invalid names, case sensitivity, duplicates, null) verified" -ForegroundColor Green

    # -------------------------------------------------------------------------
    # 10. End-to-end non-interactive run_windows_scenarios.ps1 driver check
    # -------------------------------------------------------------------------
    $driverScript = Join-Path (Split-Path -Parent $ScriptPath) "run_windows_scenarios.ps1"
    if (Test-Path -LiteralPath $driverScript) {
        $driverWork = Join-Path $TestRoot ("Driver " + $unicodeSuffix)
        & $driverScript -Cli $Cli -WorkDir $driverWork -NonInteractive -RemoveWorkDir
        Assert-True (-not (Test-Path -LiteralPath $driverWork)) "run_windows_scenarios.ps1 -RemoveWorkDir must clean up its owned workspace"
        Write-Host "[PASS] 10. run_windows_scenarios.ps1 non-interactive end-to-end driver verified" -ForegroundColor Green
    }

    Write-Host "All 10 PowerShell regression test groups PASSED." -ForegroundColor Green
} finally {
    if (Test-Path -LiteralPath $TestRoot) {
        Remove-Item -LiteralPath $TestRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
exit 0
