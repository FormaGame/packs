<#
.SYNOPSIS
    Isolated Windows PowerShell automation for the Forma Framework 1.0.0 shop test fixture.

.DESCRIPTION
    Manages an isolated working copy of the three-resource shop experience (demo.hello,
    demo.catalog, demo.shop) and an isolated external test-only operator permissions directory.
    - Never requires manual JSON editing.
    - Never modifies normal player permissions or default user AppData/LocalAppData roots.
    - Never mutates the bundled pristine experience or repository default fixtures.
    - Never recursively deletes arbitrary existing user directories or unrelated files.
    - Never bundles production credentials or grants unrequested resource capabilities.
#>
param(
    [Parameter(Mandatory = $false)]
    [ValidateSet(
        "",
        "setup",
        "grant-permission",
        "revoke-permission",
        "price-12",
        "startup-failure",
        "price-14",
        "rapid-edits",
        "remove-dependency",
        "reset",
        "cleanup",
        "verify-offline"
    )]
    [string]$Action = "",

    [Parameter(Mandatory = $false)]
    [string]$WorkDir = "",

    [Parameter(Mandatory = $false)]
    [string]$OperatorDir = "",

    [Parameter(Mandatory = $false)]
    [string]$Cli = "",

    [Parameter(Mandatory = $false)]
    [ValidateSet("edge", "absent")]
    [string]$Mode = "edge",

    [Parameter(Mandatory = $false)]
    [int]$DelayMs = 25,

    [Parameter(Mandatory = $false)]
    [switch]$ExplicitDeny,

    [Parameter(Mandatory = $false)]
    [switch]$SkipCliSync,

    [Parameter(Mandatory = $false)]
    [switch]$RemoveWorkDir,

    [Parameter(Mandatory = $false)]
    [string]$OwnerId = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$PermissionName = "demo.shop.view"
$PermissionRegex = "^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)*$"
$OwnerMarkerFile = ".forma-shop-test-owner.json"
$OwnerToolName = "forma-shop-test-1.0.0"
$ManagedTopEntries = @("experience", "operator", "forma-data", $OwnerMarkerFile)

function Resolve-SourceExperience {
    $bundled = Join-Path $RootDir "experience"
    if (Test-Path -LiteralPath (Join-Path $bundled "experience.toml")) {
        return (Resolve-Path -LiteralPath $bundled).Path
    }
    $repoFixture = Join-Path (Join-Path $RootDir "fixtures") "shop"
    if (Test-Path -LiteralPath (Join-Path $repoFixture "experience.toml")) {
        return (Resolve-Path -LiteralPath $repoFixture).Path
    }
    throw "Could not locate pristine shop experience under '$RootDir'."
}

function Normalize-FullPath([string]$PathValue) {
    $full = [System.IO.Path]::GetFullPath($PathValue)
    $root = [System.IO.Path]::GetPathRoot($full)
    if ($full.Length -gt $root.Length) {
        return $full.TrimEnd('\', '/')
    }
    return $full
}

function Test-IsFilesystemRoot([string]$PathValue) {
    $full = [System.IO.Path]::GetFullPath($PathValue)
    $root = [System.IO.Path]::GetPathRoot($full)
    return $full.TrimEnd('\', '/').ToLowerInvariant() -eq $root.TrimEnd('\', '/').ToLowerInvariant()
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

function Get-ProtectedProfileRoots {
    $roots = New-Object System.Collections.Generic.List[string]
    foreach ($candidate in @($env:APPDATA, $env:LOCALAPPDATA)) {
        if (-not [string]::IsNullOrWhiteSpace($candidate)) {
            $roots.Add($candidate)
        }
    }
    $homeDir = if (-not [string]::IsNullOrWhiteSpace($HOME)) { $HOME } else { $env:USERPROFILE }
    if (-not [string]::IsNullOrWhiteSpace($homeDir)) {
        $roots.Add((Join-Path $homeDir ".forma"))
        $roots.Add((Join-Path (Join-Path $homeDir "AppData") "Local"))
        $roots.Add((Join-Path (Join-Path $homeDir "AppData") "Roaming"))
    }
    return $roots.ToArray()
}

function Test-IsProtectedProfilePath([string]$PathValue) {
    $full = Normalize-FullPath $PathValue
    foreach ($protected in @(Get-ProtectedProfileRoots)) {
        if (-not ($protected -is [string])) {
            throw "Get-ProtectedProfileRoots must yield individual strings, got $($protected.GetType().FullName)."
        }
        if (Test-PathIsWithin $full $protected) {
            return $true
        }
    }
    return $false
}

function Test-IsReparsePoint([string]$PathValue) {
    if (-not (Test-Path -LiteralPath $PathValue)) {
        return $false
    }
    $item = Get-Item -LiteralPath $PathValue -Force
    return (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

function Test-DirectoryWritable([string]$DirPath) {
    try {
        if (-not (Test-Path -LiteralPath $DirPath)) {
            [System.IO.Directory]::CreateDirectory($DirPath) | Out-Null
            $created = $true
        } else {
            $created = $false
        }
        $probe = Join-Path $DirPath (".forma-write-probe-" + [guid]::NewGuid().ToString("N"))
        [System.IO.File]::WriteAllBytes($probe, [byte[]]@(0x6F, 0x6B))
        Remove-Item -LiteralPath $probe -Force
        if ($created) {
            $entries = @(Get-ChildItem -LiteralPath $DirPath -Force -ErrorAction SilentlyContinue)
            if ($entries.Count -eq 0) {
                Remove-Item -LiteralPath $DirPath -Force -ErrorAction SilentlyContinue
            }
        }
        return $true
    } catch {
        return $false
    }
}

function Assert-SafeWorkDir([string]$TargetWorkDir, [string]$PristineSource) {
    if ([string]::IsNullOrWhiteSpace($TargetWorkDir)) {
        throw "Provide -WorkDir pointing to an isolated test directory outside protected user profile paths."
    }
    $full = Normalize-FullPath $TargetWorkDir
    if (Test-IsFilesystemRoot $full) {
        throw "Refusing to use filesystem root as -WorkDir: $full"
    }
    if (Test-IsProtectedProfilePath $full) {
        throw "Refusing to use protected user/player profile path as -WorkDir '$full'. Use an isolated directory outside AppData/LocalAppData."
    }
    if (Test-PathIsWithin $full $PristineSource) {
        throw "Refusing to use pristine source directory as -WorkDir: $full"
    }
    if (Test-PathIsWithin $PristineSource $full) {
        throw "Refusing to use ancestor of pristine source directory as -WorkDir: $full"
    }
    $repoDefaults = Join-Path (Join-Path $RootDir "fixtures") "shop"
    if ((Test-Path -LiteralPath $repoDefaults) -and ((Test-PathIsWithin $full $repoDefaults) -or (Test-PathIsWithin $repoDefaults $full))) {
        throw "Refusing to mutate repository default fixtures: $full"
    }
    if ((Test-Path -LiteralPath (Join-Path $full "experience.toml")) -or (Test-Path -LiteralPath (Join-Path $full "package.toml"))) {
        throw "Refusing to use a project or package directory as -WorkDir: $full"
    }
    if (Test-IsReparsePoint $full) {
        throw "Refusing to use symbolic link or junction as -WorkDir: $full"
    }
}

function Assert-SafeOperatorDir([string]$TargetOpDir, [string]$ExperienceDir) {
    if ([string]::IsNullOrWhiteSpace($TargetOpDir)) {
        throw "Provide -OperatorDir (or -WorkDir) for isolated test-only operator permissions."
    }
    $full = Normalize-FullPath $TargetOpDir
    if (Test-IsFilesystemRoot $full) {
        throw "Refusing to use filesystem root as -OperatorDir: $full"
    }
    if (Test-IsProtectedProfilePath $full) {
        throw "Refusing to modify normal user/player profile path '$full'. Use an isolated test directory outside AppData/LocalAppData."
    }
    if (-not [string]::IsNullOrWhiteSpace($ExperienceDir) -and (Test-PathIsWithin $full $ExperienceDir)) {
        throw "Operator permissions directory '$full' must stay outside the experience directory '$ExperienceDir'."
    }
    if ((Test-Path -LiteralPath (Join-Path $full "experience.toml")) -or (Test-Path -LiteralPath (Join-Path $full "package.toml"))) {
        throw "Refusing to write permissions.json inside a project or package directory: $full"
    }
    if (Test-IsReparsePoint $full) {
        throw "Refusing to use symbolic link or junction as -OperatorDir: $full"
    }
}

function Get-SafeDefaultWorkRoot([string]$PristineSource) {
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($env:FORMA_SHOP_TEST_ROOT)) {
        $candidates.Add($env:FORMA_SHOP_TEST_ROOT)
    }
    if (-not [string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
        $candidates.Add((Join-Path $env:RUNNER_TEMP "forma-shop-test"))
    }
    $homeDir = if (-not [string]::IsNullOrWhiteSpace($HOME)) { $HOME } else { $env:USERPROFILE }
    if (-not [string]::IsNullOrWhiteSpace($homeDir)) {
        $candidates.Add((Join-Path $homeDir "FormaShopTest"))
    }
    if (-not [string]::IsNullOrWhiteSpace($env:PUBLIC)) {
        $candidates.Add((Join-Path $env:PUBLIC "FormaShopTest"))
    }
    $bundleParent = Split-Path -Parent $RootDir
    if (-not [string]::IsNullOrWhiteSpace($bundleParent)) {
        $candidates.Add((Join-Path $bundleParent "forma-shop-test-work"))
    }

    foreach ($raw in $candidates) {
        try {
            $norm = Normalize-FullPath $raw
            Assert-SafeWorkDir $norm $PristineSource
            Assert-SafeOperatorDir (Join-Path $norm "operator") (Join-Path $norm "experience")
            if (Test-DirectoryWritable $norm) {
                return $norm
            }
        } catch {
            continue
        }
    }
    throw "Could not find a safe writable default test directory outside AppData/LocalAppData. Pass -WorkDir explicitly."
}

function Write-Utf8Lf([string]$PathValue, [string]$Content) {
    $parent = Split-Path -Parent $PathValue
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        [System.IO.Directory]::CreateDirectory($parent) | Out-Null
    }
    $lf = $Content.Replace("`r`n", "`n").Replace("`r", "`n")
    [System.IO.File]::WriteAllText($PathValue, $lf, $Utf8NoBom)
}

function Read-OwnerMarker([string]$DirPath) {
    $markerPath = Join-Path $DirPath $OwnerMarkerFile
    if (-not (Test-Path -LiteralPath $markerPath)) {
        return $null
    }
    try {
        $doc = Get-Content -LiteralPath $markerPath -Raw | ConvertFrom-Json
        if ($doc.schema -ne 1 -or $doc.tool -ne $OwnerToolName) {
            return $null
        }
        if ([string]::IsNullOrWhiteSpace($doc.ownerId) -or [string]::IsNullOrWhiteSpace($doc.workspace)) {
            return $null
        }
        $expectedNorm = Normalize-FullPath $DirPath
        $recordedNorm = Normalize-FullPath $doc.workspace
        if ($expectedNorm.ToLowerInvariant() -ne $recordedNorm.ToLowerInvariant()) {
            return $null
        }
        return $doc
    } catch {
        return $null
    }
}

function Write-OwnerMarker([string]$DirPath, [string]$RunOwnerId, [string]$CreatedBy) {
    $norm = Normalize-FullPath $DirPath
    $escapedPath = $norm.Replace('\', '\\').Replace('"', '\"')
    $json = "{`n  `"schema`": 1,`n  `"tool`": `"$OwnerToolName`",`n  `"ownerId`": `"$RunOwnerId`",`n  `"workspace`": `"$escapedPath`",`n  `"createdByAction`": `"$CreatedBy`"`n}`n"
    Write-Utf8Lf (Join-Path $norm $OwnerMarkerFile) $json
}

function Remove-OwnedWorkspace([string]$DirPath, [string]$PristineSource, [string]$ExpectedOwnerId = "") {
    $norm = Normalize-FullPath $DirPath
    Assert-SafeWorkDir $norm $PristineSource
    if (-not (Test-Path -LiteralPath $norm)) {
        return $false
    }
    $marker = Read-OwnerMarker $norm
    if ($null -eq $marker) {
        throw "Refusing to remove directory '$norm': missing or invalid ownership marker '$OwnerMarkerFile'. Unrelated user files are preserved."
    }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedOwnerId) -and $marker.ownerId -ne $ExpectedOwnerId) {
        throw "Refusing to remove workspace '$norm': owned by '$($marker.ownerId)', not current execution '$ExpectedOwnerId'."
    }

    # Remove only managed children first; preserve directory if any unrelated file was added.
    $entries = @(Get-ChildItem -LiteralPath $norm -Force)
    $unrelated = @($entries | Where-Object { $ManagedTopEntries -notcontains $_.Name })
    foreach ($managed in @("experience", "operator", "forma-data", $OwnerMarkerFile)) {
        $child = Join-Path $norm $managed
        if (Test-Path -LiteralPath $child) {
            Remove-Item -LiteralPath $child -Recurse -Force
        }
    }
    if ($unrelated.Count -gt 0) {
        Write-Warning "Preserved $($unrelated.Count) unrelated item(s) inside '$norm'; removed only managed test artifacts."
        return $false
    }
    $remaining = @(Get-ChildItem -LiteralPath $norm -Force -ErrorAction SilentlyContinue)
    if ($remaining.Count -eq 0) {
        Remove-Item -LiteralPath $norm -Force
        return $true
    }
    return $false
}

function Write-PermissionsAtomic {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TargetOpDir,

        [AllowEmptyCollection()]
        [AllowNull()]
        [string[]]$AllowList = @(),

        [AllowEmptyCollection()]
        [AllowNull()]
        [string[]]$DenyList = @()
    )

    if ($null -eq $AllowList -or $null -eq $DenyList) {
        throw "AllowList and DenyList must be string arrays, not null."
    }

    $allowSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    $denySet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)

    foreach ($entry in $AllowList) {
        if ($null -eq $entry -or $entry -cnotmatch $PermissionRegex) {
            throw "Invalid permission name '$entry'."
        }
        if (-not $allowSet.Add($entry)) {
            throw "Duplicate entries are forbidden in permissions.json: '$entry'."
        }
    }
    foreach ($entry in $DenyList) {
        if ($null -eq $entry -or $entry -cnotmatch $PermissionRegex) {
            throw "Invalid permission name '$entry'."
        }
        if (-not $denySet.Add($entry)) {
            throw "Duplicate entries are forbidden in permissions.json: '$entry'."
        }
    }

    if (-not (Test-Path -LiteralPath $TargetOpDir)) {
        [System.IO.Directory]::CreateDirectory($TargetOpDir) | Out-Null
    }

    if ($AllowList.Count -eq 0) {
        $allowJson = "[]"
    } else {
        $allowQuoted = New-Object System.Collections.Generic.List[string]
        foreach ($entry in $AllowList) {
            $allowQuoted.Add("`"$entry`"")
        }
        $allowJson = "[" + ($allowQuoted -join ", ") + "]"
    }

    if ($DenyList.Count -eq 0) {
        $denyJson = "[]"
    } else {
        $denyQuoted = New-Object System.Collections.Generic.List[string]
        foreach ($entry in $DenyList) {
            $denyQuoted.Add("`"$entry`"")
        }
        $denyJson = "[" + ($denyQuoted -join ", ") + "]"
    }

    $json = "{`n  `"version`": 1,`n  `"allow`": $allowJson,`n  `"deny`": $denyJson`n}`n"

    $dest = Join-Path $TargetOpDir "permissions.json"
    $tmp = Join-Path $TargetOpDir (".permissions.json.tmp." + $PID)
    Write-Utf8Lf $tmp $json
    Move-Item -LiteralPath $tmp -Destination $dest -Force
    return $dest
}

function Get-FileSha256([string]$PathValue) {
    return (Get-FileHash -Algorithm SHA256 -LiteralPath $PathValue).Hash.ToLowerInvariant()
}

function Resolve-TrustedFormaCli([string]$CliArg) {
    $candidate = ""
    if (-not [string]::IsNullOrWhiteSpace($CliArg)) {
        $trimmed = $CliArg.Trim()
        if ($trimmed -notmatch '[\\/]' -and $trimmed -notmatch '^[A-Za-z]:') {
            $colocated = Join-Path $RootDir $trimmed
            if (Test-Path -LiteralPath $colocated -PathType Leaf) {
                $candidate = (Resolve-Path -LiteralPath $colocated).Path
            } else {
                throw "Refusing bare CLI name '$trimmed' from global PATH (09C P1). Pass an explicit Framework 1.0.0 executable path via -Cli or set FORMA_CLI."
            }
        } else {
            if (-not (Test-Path -LiteralPath $trimmed -PathType Leaf)) {
                throw "Trusted Forma CLI executable not found: $trimmed"
            }
            $candidate = (Resolve-Path -LiteralPath $trimmed).Path
        }
    } elseif (-not [string]::IsNullOrWhiteSpace($env:FORMA_CLI)) {
        $envTrim = $env:FORMA_CLI.Trim()
        if ($envTrim -notmatch '[\\/]' -and $envTrim -notmatch '^[A-Za-z]:') {
            throw "Refusing bare FORMA_CLI value '$envTrim'; set FORMA_CLI to an explicit executable path."
        }
        if (-not (Test-Path -LiteralPath $envTrim -PathType Leaf)) {
            throw "FORMA_CLI executable not found: $envTrim"
        }
        $candidate = (Resolve-Path -LiteralPath $envTrim).Path
    } else {
        foreach ($rel in @("forma.exe", "forma", ".cli\target\release\forma.exe", ".cli\target\debug\forma.exe")) {
            $probe = Join-Path $RootDir $rel
            if (Test-Path -LiteralPath $probe -PathType Leaf) {
                $candidate = (Resolve-Path -LiteralPath $probe).Path
                break
            }
        }
        if ([string]::IsNullOrWhiteSpace($candidate)) {
            throw "No explicit trusted Forma 1.0.0 CLI executable found (global PATH lookup is disabled). Pass -Cli <full-path-to-forma.exe> or set FORMA_CLI."
        }
    }
    $verOut = (& $candidate --version 2>&1) -join " "
    if ($LASTEXITCODE -ne 0 -or $verOut.Trim() -notmatch '^forma\s+1\.0\.0(\s|$)') {
        throw "Refusing incompatible Forma CLI '$candidate': expected 'forma 1.0.0', got '$($verOut.Trim())'."
    }
    return $candidate
}

$script:ResolvedCli = $null
function Get-TrustedFormaCli {
    if ([string]::IsNullOrWhiteSpace($script:ResolvedCli)) {
        $script:ResolvedCli = Resolve-TrustedFormaCli $Cli
    }
    return $script:ResolvedCli
}

function Invoke-FormaCli([string]$WorkingDir, [string]$DataDir, [string[]]$Arguments) {
    $trustedCli = Get-TrustedFormaCli
    $prevData = $env:FORMA_DATA_DIR
    try {
        if (-not [string]::IsNullOrWhiteSpace($DataDir)) {
            if (-not (Test-Path -LiteralPath $DataDir)) {
                [System.IO.Directory]::CreateDirectory($DataDir) | Out-Null
            }
            $env:FORMA_DATA_DIR = Normalize-FullPath $DataDir
        }
        Push-Location -LiteralPath $WorkingDir
        try {
            $output = & $trustedCli --offline @Arguments 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "forma --offline $($Arguments -join ' ') failed with exit code ${LASTEXITCODE}:`n$($output -join "`n")"
            }
            return ($output -join "`n")
        } finally {
            Pop-Location
        }
    } finally {
        if ($null -eq $prevData) {
            Remove-Item Env:FORMA_DATA_DIR -ErrorAction SilentlyContinue
        } else {
            $env:FORMA_DATA_DIR = $prevData
        }
    }
}

function Get-CatalogLua([int]$CapPrice, [int]$BootsPrice = 25) {
    return @"
-- Local test fixture quote provider (WP-01 standalone/first Shipping scope).
local prices = {
    cap = $CapPrice,
    boots = $BootsPrice
}

local registered = Forma.Exports.Register("quote", function(consumer, sku)
    if consumer ~= "demo.shop" then
        return {
            success = false,
            code = "permission_denied",
            message = "Unknown consumer"
        }
    end
    if type(sku) ~= "string" or sku == "" then
        return {
            success = false,
            code = "invalid_arguments",
            message = "Expected item SKU"
        }
    end
    local price = prices[sku]
    if price == nil then
        return {
            success = false,
            code = "not_found",
            message = "Unknown product: " .. sku
        }
    end
    return {
        success = true,
        code = "ok",
        message = "",
        data = {
            sku = sku,
            price = price
        }
    }
end)
assert(registered.success, registered.message)

assert(Forma.Resources.OnStart(function()
    Forma.Log.Info("Catalog started: cap=" .. tostring(prices.cap))
end).success)

assert(Forma.Resources.OnStop(function()
    Forma.Exports.Unregister("quote")
    Forma.Log.Info("Catalog stopped")
end).success)
"@ + "`n"
}

function Get-CatalogStartupFailureLua {
    return @"
-- Intentional startup failure fixture (applied only in an isolated working copy).
Forma.Log.Error("Triggering intentional catalog startup failure")
error("Intentional catalog startup failure")
"@ + "`n"
}

function Get-ShopManifest([bool]$IncludeCatalogDep) {
    $depLine = if ($IncludeCatalogDep) { "`"demo.catalog`" = `"^1.0.0`"`n" } else { "" }
    return @"
schema = 1

[package]
id = "demo.shop"
name = "Demo Shop"
type = "resource"
version = "1.0.0"
runtime = "^1.0.0"
capabilities = [
    "commands",
    "events.emit",
    "events.subscribe",
    "exports.call",
    "log",
    "permissions.check",
    "resources",
    "timers",
]

[scripts]
client = ["client/main.lua"]

[dependencies]
"@ + "`n" + $depLine
}

function Get-ExperienceManifest([bool]$DirectCatalog, [bool]$IncludeCatalogSource) {
    $deps = New-Object System.Collections.Generic.List[string]
    $deps.Add('"demo.hello" = "^1.0.0"')
    if ($DirectCatalog) {
        $deps.Add('"demo.catalog" = "^1.0.0"')
    }
    $deps.Add('"demo.shop" = "^1.0.0"')

    $sources = New-Object System.Collections.Generic.List[string]
    $sources.Add('"demo.hello" = "packages/hello"')
    if ($IncludeCatalogSource) {
        $sources.Add('"demo.catalog" = "packages/catalog"')
    }
    $sources.Add('"demo.shop" = "packages/shop"')

    return "schema = 1`n`n[dependencies]`n" + ($deps -join "`n") + "`n`n[sources]`n" + ($sources -join "`n") + "`n"
}

function Sync-IsolatedExperience([string]$ExpDir, [string]$DataDir, [bool]$GraphChanged) {
    if ($SkipCliSync) {
        return $null
    }
    $lockPath = Join-Path $ExpDir "forma.lock"
    if (-not (Test-Path -LiteralPath $lockPath)) {
        Invoke-FormaCli $ExpDir $DataDir @("install") | Out-Null
    } elseif ($GraphChanged) {
        Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
        $resDir = Join-Path $ExpDir "resources"
        if (Test-Path -LiteralPath $resDir) {
            Remove-Item -LiteralPath $resDir -Recurse -Force
        }
        Invoke-FormaCli $ExpDir $DataDir @("install") | Out-Null
    } else {
        Invoke-FormaCli $ExpDir $DataDir @("dev", "--once", "--watch-only") | Out-Null
    }
    Invoke-FormaCli $ExpDir $DataDir @("install", "--frozen") | Out-Null
    $checkJson = Invoke-FormaCli $ExpDir $DataDir @("check", "--json")
    $checkObj = $checkJson | ConvertFrom-Json
    if (-not $checkObj.ok) {
        throw "forma check --json failed: $checkJson"
    }
    $tree = Invoke-FormaCli $ExpDir $DataDir @("tree")
    return @{
        lockSha256 = (Get-FileSha256 $lockPath)
        tree       = ($tree.Trim() -split "`r?`n")
    }
}

if ($MyInvocation.InvocationName -eq ".") {
    return
}
if ([string]::IsNullOrWhiteSpace($Action)) {
    throw "Missing required parameter -Action."
}

$PristineSource = Resolve-SourceExperience

if ($Action -eq "verify-offline") {
    $runId = [guid]::NewGuid().ToString("N")
    $ownedWork = ""
    $createdWorkspace = $false

    if ([string]::IsNullOrWhiteSpace($WorkDir)) {
        $safeRoot = Get-SafeDefaultWorkRoot $PristineSource
        $ownedWork = Join-Path $safeRoot ("verify-" + $runId)
    } else {
        $requested = Normalize-FullPath $WorkDir
        Assert-SafeWorkDir $requested $PristineSource
        Assert-SafeOperatorDir (Join-Path $requested "operator") (Join-Path $requested "experience")
        if (Test-Path -LiteralPath $requested) {
            # Preserve any existing directory and unrelated files by running inside a unique owned child.
            $ownedWork = Join-Path $requested ("verify-" + $runId)
        } else {
            $ownedWork = $requested
        }
    }

    Assert-SafeWorkDir $ownedWork $PristineSource
    Assert-SafeOperatorDir (Join-Path $ownedWork "operator") (Join-Path $ownedWork "experience")

    try {
        $self = $MyInvocation.MyCommand.Path
        & $self -Action setup -WorkDir $ownedWork -Cli $Cli -OwnerId $runId
        $createdWorkspace = (Test-Path -LiteralPath (Join-Path $ownedWork $OwnerMarkerFile))

        $baselineLock = Get-FileSha256 (Join-Path (Join-Path $ownedWork "experience") "forma.lock")

        & $self -Action grant-permission -WorkDir $ownedWork
        $permPath = Join-Path (Join-Path $ownedWork "operator") "permissions.json"
        $permDoc = Get-Content -LiteralPath $permPath -Raw | ConvertFrom-Json
        if ($permDoc.version -ne 1 -or @($permDoc.allow).Count -ne 1 -or $permDoc.allow[0] -ne $PermissionName -or @($permDoc.deny).Count -ne 0) {
            throw "Unexpected permissions.json after grant-permission"
        }

        & $self -Action price-12 -WorkDir $ownedWork -Cli $Cli
        $catLua = Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $ownedWork "experience") "resources") "demo.catalog") "client") "main.lua"
        $catText = Get-Content -LiteralPath $catLua -Raw
        if ($catText -notmatch "cap = 12," -or $catText -notmatch "boots = 25") {
            throw "price-12 did not preserve expected catalog prices"
        }

        & $self -Action startup-failure -WorkDir $ownedWork -Cli $Cli
        if ((Get-Content -LiteralPath $catLua -Raw) -notmatch "Intentional catalog startup failure") {
            throw "startup-failure was not installed"
        }

        & $self -Action price-14 -WorkDir $ownedWork -Cli $Cli
        $catText14 = Get-Content -LiteralPath $catLua -Raw
        if ($catText14 -notmatch "cap = 14," -or $catText14 -notmatch "boots = 25") {
            throw "price-14 did not preserve expected catalog prices"
        }

        & $self -Action rapid-edits -WorkDir $ownedWork -Cli $Cli -DelayMs $DelayMs
        $catText16 = Get-Content -LiteralPath $catLua -Raw
        if ($catText16 -notmatch "cap = 16," -or $catText16 -match "cap = 15,") {
            throw "rapid-edits did not settle on cap = 16"
        }

        & $self -Action remove-dependency -WorkDir $ownedWork -Cli $Cli -Mode edge
        & $self -Action remove-dependency -WorkDir $ownedWork -Cli $Cli -Mode absent
        & $self -Action revoke-permission -WorkDir $ownedWork
        $revokedNormal = Get-Content -LiteralPath $permPath -Raw | ConvertFrom-Json
        if ($revokedNormal.version -ne 1 -or @($revokedNormal.allow).Count -ne 0 -or @($revokedNormal.deny).Count -ne 0) {
            throw "Unexpected permissions.json after normal revoke-permission"
        }
        & $self -Action revoke-permission -WorkDir $ownedWork -ExplicitDeny
        $revokedDoc = Get-Content -LiteralPath $permPath -Raw | ConvertFrom-Json
        if ($revokedDoc.version -ne 1 -or @($revokedDoc.allow).Count -ne 0 -or @($revokedDoc.deny).Count -ne 1 -or $revokedDoc.deny[0] -ne $PermissionName) {
            throw "Unexpected permissions.json after revoke-permission -ExplicitDeny"
        }

        & $self -Action reset -WorkDir $ownedWork -Cli $Cli
        $restoredLock = Get-FileSha256 (Join-Path (Join-Path $ownedWork "experience") "forma.lock")
        if ($restoredLock -ne $baselineLock) {
            throw "Reset lock mismatch: expected $baselineLock, got $restoredLock"
        }

        & $self -Action cleanup -WorkDir $ownedWork -Cli $Cli -RemoveWorkDir -OwnerId $runId
        if (Test-Path -LiteralPath $ownedWork) {
            throw "Owned verification directory still exists after cleanup -RemoveWorkDir: $ownedWork"
        }
        $createdWorkspace = $false
        Write-Host "PowerShell offline verification passed (all isolated scenarios and owned cleanup verified)." -ForegroundColor Green
    } finally {
        if ($createdWorkspace -and -not [string]::IsNullOrWhiteSpace($ownedWork) -and (Test-Path -LiteralPath $ownedWork)) {
            try {
                Remove-OwnedWorkspace $ownedWork $PristineSource $runId | Out-Null
            } catch {
                Write-Warning "Safe cleanup skipped for '$ownedWork': $($_.Exception.Message)"
            }
        }
    }
    exit 0
}

if ([string]::IsNullOrWhiteSpace($WorkDir) -and $Action -eq "setup") {
    $safeRoot = Get-SafeDefaultWorkRoot $PristineSource
    $WorkDir = Join-Path $safeRoot ("session-" + [guid]::NewGuid().ToString("N"))
}

Assert-SafeWorkDir $WorkDir $PristineSource
$FullWorkDir = Normalize-FullPath $WorkDir
$ExpDir = Join-Path $FullWorkDir "experience"
$DataDir = Join-Path $FullWorkDir "forma-data"
$EffectiveOpDir = if ([string]::IsNullOrWhiteSpace($OperatorDir)) {
    Join-Path $FullWorkDir "operator"
} else {
    Normalize-FullPath $OperatorDir
}

switch ($Action) {
    "setup" {
        Assert-SafeOperatorDir $EffectiveOpDir $ExpDir
        $effectiveOwnerId = if ([string]::IsNullOrWhiteSpace($OwnerId)) { [guid]::NewGuid().ToString("N") } else { $OwnerId }
        $createdFresh = $false

        if (Test-Path -LiteralPath $FullWorkDir) {
            $existingMarker = Read-OwnerMarker $FullWorkDir
            if ($null -eq $existingMarker) {
                throw "Refusing to reuse non-owned existing directory '$FullWorkDir'. Provide a new directory path or an existing forma-shop-test workspace."
            }
            if (-not [string]::IsNullOrWhiteSpace($OwnerId) -and $existingMarker.ownerId -ne $OwnerId) {
                throw "Workspace '$FullWorkDir' is owned by another run ('$($existingMarker.ownerId)')."
            }
            $effectiveOwnerId = $existingMarker.ownerId
        } else {
            [System.IO.Directory]::CreateDirectory($FullWorkDir) | Out-Null
            Write-OwnerMarker $FullWorkDir $effectiveOwnerId "setup"
            $createdFresh = $true
        }

        try {
            [System.IO.Directory]::CreateDirectory($EffectiveOpDir) | Out-Null
            [System.IO.Directory]::CreateDirectory($DataDir) | Out-Null
            if (Test-Path -LiteralPath $ExpDir) {
                Remove-Item -LiteralPath $ExpDir -Recurse -Force
            }
            Copy-Item -LiteralPath $PristineSource -Destination $ExpDir -Recurse -Force
            $dotForma = Join-Path $ExpDir ".forma"
            if (Test-Path -LiteralPath $dotForma) {
                Remove-Item -LiteralPath $dotForma -Recurse -Force
            }
            $lockPath = Join-Path $ExpDir "forma.lock"
            if (-not $SkipCliSync) {
                if (-not (Test-Path -LiteralPath $lockPath)) {
                    Invoke-FormaCli $ExpDir $DataDir @("install") | Out-Null
                }
                Invoke-FormaCli $ExpDir $DataDir @("install", "--frozen") | Out-Null
                $checkJson = Invoke-FormaCli $ExpDir $DataDir @("check", "--json")
                $checkObj = $checkJson | ConvertFrom-Json
                if (-not $checkObj.ok) {
                    throw "forma check --json failed during setup: $checkJson"
                }
                $tree = Invoke-FormaCli $ExpDir $DataDir @("tree")
                Write-Host "Isolated setup ready." -ForegroundColor Green
                Write-Host "  Workspace:      $FullWorkDir"
                Write-Host "  Experience:     $ExpDir"
                Write-Host "  Operator dir:   $EffectiveOpDir"
                Write-Host "  FORMA_DATA_DIR: $DataDir"
                Write-Host "  Owner ID:       $effectiveOwnerId"
                Write-Host "  Lock SHA-256:   $(Get-FileSha256 $lockPath)"
                Write-Host $tree
            } else {
                Write-Host "Isolated setup copied to $ExpDir (CLI sync skipped, Owner ID: $effectiveOwnerId)." -ForegroundColor Green
            }
        } catch {
            if ($createdFresh -and (Test-Path -LiteralPath $FullWorkDir)) {
                try {
                    Remove-OwnedWorkspace $FullWorkDir $PristineSource $effectiveOwnerId | Out-Null
                } catch {
                    Write-Warning "Cleanup after failed setup skipped: $($_.Exception.Message)"
                }
            }
            throw
        }
    }

    "grant-permission" {
        Assert-SafeOperatorDir $EffectiveOpDir $ExpDir
        [string[]]$allow = @($PermissionName)
        [string[]]$deny = @()
        $dest = Write-PermissionsAtomic -TargetOpDir $EffectiveOpDir -AllowList $allow -DenyList $deny
        Write-Host "Granted test-only permission '$PermissionName' at $dest (SHA-256 $(Get-FileSha256 $dest))." -ForegroundColor Green
    }

    "revoke-permission" {
        Assert-SafeOperatorDir $EffectiveOpDir $ExpDir
        [string[]]$allow = @()
        [string[]]$deny = @()
        if ($ExplicitDeny) {
            $deny = @($PermissionName)
        }
        $dest = Write-PermissionsAtomic -TargetOpDir $EffectiveOpDir -AllowList $allow -DenyList $deny
        Write-Host "Revoked test-only permission '$PermissionName' at $dest (SHA-256 $(Get-FileSha256 $dest))." -ForegroundColor Yellow
    }

    "price-12" {
        $catLua = Join-Path (Join-Path (Join-Path (Join-Path $ExpDir "packages") "catalog") "client") "main.lua"
        Write-Utf8Lf $catLua (Get-CatalogLua 12 25)
        $sync = Sync-IsolatedExperience $ExpDir $DataDir $false
        Write-Host "Applied price-12 (cap=12, boots=25). Expected: /quote cap -> 'Quote: cap costs 12', /quote boots -> 'Quote: boots costs 25'." -ForegroundColor Green
        if ($null -ne $sync) { Write-Host "  Lock SHA-256: $($sync.lockSha256)" }
    }

    "startup-failure" {
        $catLua = Join-Path (Join-Path (Join-Path (Join-Path $ExpDir "packages") "catalog") "client") "main.lua"
        Write-Utf8Lf $catLua (Get-CatalogStartupFailureLua)
        $sync = Sync-IsolatedExperience $ExpDir $DataDir $false
        Write-Host "Applied intentional startup-failure in isolated demo.catalog. Expected: live reload fails with 'Intentional catalog startup failure' and keeps price 12 active." -ForegroundColor Yellow
        if ($null -ne $sync) { Write-Host "  Lock SHA-256: $($sync.lockSha256)" }
    }

    "price-14" {
        $catLua = Join-Path (Join-Path (Join-Path (Join-Path $ExpDir "packages") "catalog") "client") "main.lua"
        Write-Utf8Lf $catLua (Get-CatalogLua 14 25)
        $sync = Sync-IsolatedExperience $ExpDir $DataDir $false
        Write-Host "Applied price-14 correction (cap=14, boots=25). Expected: /quote cap -> 'Quote: cap costs 14'." -ForegroundColor Green
        if ($null -ne $sync) { Write-Host "  Lock SHA-256: $($sync.lockSha256)" }
    }

    "rapid-edits" {
        $catLua = Join-Path (Join-Path (Join-Path (Join-Path $ExpDir "packages") "catalog") "client") "main.lua"
        Write-Utf8Lf $catLua (Get-CatalogLua 15 25)
        if ($DelayMs -gt 0) {
            Start-Sleep -Milliseconds $DelayMs
        }
        Write-Utf8Lf $catLua (Get-CatalogLua 16 25)
        $sync = Sync-IsolatedExperience $ExpDir $DataDir $false
        $installedCat = Join-Path (Join-Path (Join-Path (Join-Path $ExpDir "resources") "demo.catalog") "client") "main.lua"
        if (-not $SkipCliSync -and (Test-Path -LiteralPath $installedCat)) {
            $txt = Get-Content -LiteralPath $installedCat -Raw
            if ($txt -notmatch "cap = 16," -or $txt -match "cap = 15,") {
                throw "Installed demo.catalog did not settle on final rapid edit price 16."
            }
        }
        Write-Host "Applied rapid-edits (cap 15 -> 16 after ${DelayMs}ms). Expected: 1 command, 1 response ('Quote: cap costs 16'), 1 display, 1 expiration, 0 price-15 logs." -ForegroundColor Green
        if ($null -ne $sync) { Write-Host "  Lock SHA-256: $($sync.lockSha256)" }
    }

    "remove-dependency" {
        $shopToml = Join-Path (Join-Path (Join-Path $ExpDir "packages") "shop") "package.toml"
        $expToml = Join-Path $ExpDir "experience.toml"
        Write-Utf8Lf $shopToml (Get-ShopManifest $false)
        if ($Mode -eq "edge") {
            Write-Utf8Lf $expToml (Get-ExperienceManifest $true $true)
            $expectedCode = "dependency_failed"
        } else {
            Write-Utf8Lf $expToml (Get-ExperienceManifest $false $false)
            $expectedCode = "missing_resource"
        }
        $sync = Sync-IsolatedExperience $ExpDir $DataDir $true
        Write-Host "Applied remove-dependency (mode=$Mode). Expected: /quote cap fails with code '$expectedCode'." -ForegroundColor Yellow
        if ($null -ne $sync) { Write-Host "  Lock SHA-256: $($sync.lockSha256)" }
    }

    "reset" {
        $catLua = Join-Path (Join-Path (Join-Path (Join-Path $ExpDir "packages") "catalog") "client") "main.lua"
        $shopToml = Join-Path (Join-Path (Join-Path $ExpDir "packages") "shop") "package.toml"
        $expToml = Join-Path $ExpDir "experience.toml"
        Write-Utf8Lf $catLua (Get-CatalogLua 10 25)
        Write-Utf8Lf $shopToml (Get-ShopManifest $true)
        Write-Utf8Lf $expToml (Get-ExperienceManifest $false $true)
        $sync = Sync-IsolatedExperience $ExpDir $DataDir $true
        Write-Host "Reset isolated experience to baseline (cap=10, boots=25, direct demo.catalog edge restored)." -ForegroundColor Green
        if ($null -ne $sync) { Write-Host "  Lock SHA-256: $($sync.lockSha256)" }
    }

    "cleanup" {
        Assert-SafeOperatorDir $EffectiveOpDir $ExpDir
        $permPath = Join-Path $EffectiveOpDir "permissions.json"
        if (Test-Path -LiteralPath $permPath) {
            Remove-Item -LiteralPath $permPath -Force
            Write-Host "Removed isolated test-only permissions file: $permPath" -ForegroundColor Green
        }
        if ($RemoveWorkDir) {
            $removed = Remove-OwnedWorkspace $FullWorkDir $PristineSource $OwnerId
            if ($removed) {
                Write-Host "Removed owned isolated working directory: $FullWorkDir" -ForegroundColor Green
            }
        } elseif (Test-Path -LiteralPath $ExpDir) {
            $catLua = Join-Path (Join-Path (Join-Path (Join-Path $ExpDir "packages") "catalog") "client") "main.lua"
            $shopToml = Join-Path (Join-Path (Join-Path $ExpDir "packages") "shop") "package.toml"
            $expToml = Join-Path $ExpDir "experience.toml"
            Write-Utf8Lf $catLua (Get-CatalogLua 10 25)
            Write-Utf8Lf $shopToml (Get-ShopManifest $true)
            Write-Utf8Lf $expToml (Get-ExperienceManifest $false $true)
            Sync-IsolatedExperience $ExpDir $DataDir $true | Out-Null
            Write-Host "Restored baseline in $ExpDir and removed test-only permissions." -ForegroundColor Green
        }
    }
}
