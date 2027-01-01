<#
.SYNOPSIS
    Isolated Windows PowerShell setup and sealing helper for the Forma 1.0.0 demo.voting server profile.

.DESCRIPTION
    Prepares a private, owner-only dedicated server profile copy outside protected user profile paths,
    optionally grants voting.admin to a specified lowercase player UUID in operator/access.json and
    re-seals server.toml atomically, validates with `forma server validate --json`, and performs
    ownership-verified cleanup.
#>
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("setup", "grant-admin", "revoke-admin", "seal", "cleanup")]
    [string]$Action,

    [Parameter(Mandatory = $true)]
    [string]$ProfileDir,

    [Parameter(Mandatory = $false)]
    [string]$Cli = "forma.exe",

    [Parameter(Mandatory = $false)]
    [string]$AdminPlayerId = "",

    [Parameter(Mandatory = $false)]
    [switch]$RemoveProfileDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RootDir = Split-Path -Parent $ScriptDir
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$UuidRegex = "^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$"
$OwnerMarker = ".forma-voting-profile-owner.json"

function Resolve-SourceProfile {
    $bundled = Join-Path $RootDir "voting"
    if (Test-Path -LiteralPath (Join-Path $bundled "server.toml")) {
        return (Resolve-Path -LiteralPath $bundled).Path
    }
    $repoSrc = Join-Path (Join-Path $RootDir "fixtures") "voting"
    if (Test-Path -LiteralPath (Join-Path $repoSrc "server.toml")) {
        return (Resolve-Path -LiteralPath $repoSrc).Path
    }
    throw "Could not locate voting profile source under '$RootDir'."
}

function Normalize-Path([string]$P) {
    $full = [System.IO.Path]::GetFullPath($P)
    $root = [System.IO.Path]::GetPathRoot($full)
    if ($full.Length -gt $root.Length) { return $full.TrimEnd('\', '/') }
    return $full
}

function Test-Within([string]$Child, [string]$Parent) {
    if ([string]::IsNullOrWhiteSpace($Parent)) { return $false }
    $c = (Normalize-Path $Child).ToLowerInvariant()
    $p = (Normalize-Path $Parent).ToLowerInvariant()
    if ($c -eq $p) { return $true }
    $prefix = $p.TrimEnd('\', '/')
    return $c.StartsWith($prefix + "\") -or $c.StartsWith($prefix + "/")
}

function Assert-SafeProfileDir([string]$Target, [string]$Source) {
    $norm = Normalize-Path $Target
    $root = [System.IO.Path]::GetPathRoot($norm)
    if ($norm.TrimEnd('\', '/').ToLowerInvariant() -eq $root.TrimEnd('\', '/').ToLowerInvariant()) {
        throw "Refusing filesystem root as -ProfileDir: $norm"
    }
    foreach ($prot in @($env:APPDATA, $env:LOCALAPPDATA)) {
        if (-not [string]::IsNullOrWhiteSpace($prot) -and (Test-Within $norm $prot)) {
            throw "Refusing protected user profile path as -ProfileDir: $norm"
        }
    }
    if ((Test-Within $norm $Source) -or (Test-Within $Source $norm)) {
        throw "Refusing to mutate pristine voting source directory: $norm"
    }
    if ([System.IO.Path]::GetFileName($norm) -cne "voting") {
        throw "Refusing -ProfileDir '$norm': leaf directory must be named 'voting' to match server.toml profile = 'voting' (for example C:\FormaTests\voting)."
    }
}

function Write-Utf8Lf([string]$PathValue, [string]$Content) {
    $lf = $Content.Replace("`r`n", "`n").Replace("`r", "`n")
    [System.IO.File]::WriteAllText($PathValue, $lf, $Utf8NoBom)
}

function Get-Sha256([string]$PathValue) {
    return (Get-FileHash -Algorithm SHA256 -LiteralPath $PathValue).Hash.ToLowerInvariant()
}

function Set-PrivateAcl([string]$DirPath) {
    $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    & icacls $DirPath /inheritance:r /grant:r "*${sid}:(OI)(CI)F" /T /Q | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to apply owner-only ACLs to '$DirPath' (icacls exit $LASTEXITCODE)"
    }
}

function Invoke-ServerValidate([string]$DirPath) {
    Push-Location -LiteralPath $DirPath
    try {
        $raw = & $Cli --offline server validate --json
        $code = $LASTEXITCODE
        $parsed = $null
        try { $parsed = ($raw -join "`n") | ConvertFrom-Json } catch { $parsed = $null }
        if ($code -ne 0 -or $null -eq $parsed -or -not $parsed.ok -or -not $parsed.valid) {
            throw "forma server validate failed (exit $code): $($raw -join ' ')"
        }
    } finally { Pop-Location }
}

function Seal-ServerToml([string]$DirPath) {
    $lockPath = Join-Path (Join-Path $DirPath "experience") "forma.lock"
    $opDir = Join-Path $DirPath "operator"
    $tomlPath = Join-Path $DirPath "server.toml"
    $text = Get-Content -LiteralPath $tomlPath -Raw

    $lockSha = Get-Sha256 $lockPath
    $netSha = Get-Sha256 (Join-Path $opDir "network.json")
    $secSha = Get-Sha256 (Join-Path $opDir "security.json")
    $accSha = Get-Sha256 (Join-Path $opDir "access.json")

    $text = [regex]::Replace($text, 'lockSha256 = "[a-f0-9]{64}"', "lockSha256 = `"$lockSha`"", 1)
    $text = [regex]::Replace($text, 'network = "[a-f0-9]{64}"', "network = `"$netSha`"", 1)
    $text = [regex]::Replace($text, 'security = "[a-f0-9]{64}"', "security = `"$secSha`"", 1)
    $text = [regex]::Replace($text, 'access = "[a-f0-9]{64}"', "access = `"$accSha`"", 1)

    $opNorm = Normalize-Path $opDir
    $extraEntries = @{}
    Get-ChildItem -LiteralPath $opDir -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($opNorm.Length + 1).Replace('\', '/')
        if ($rel -ne "network.json" -and $rel -ne "security.json" -and $rel -ne "access.json") {
            $extraEntries[$rel] = Get-Sha256 $_.FullName
        }
    }
    $lines = ($extraEntries.Keys | Sort-Object | ForEach-Object { "`"$_`" = `"$($extraEntries[$_])`"" }) -join "`n"
    $text = [regex]::Replace($text, '(?s)\[operator\.files\].*?\[logging\]', "[operator.files]`n$lines`n`n[logging]", 1)
    Write-Utf8Lf $tomlPath $text
}

$Source = Resolve-SourceProfile
Assert-SafeProfileDir $ProfileDir $Source
$FullProfile = Normalize-Path $ProfileDir

switch ($Action) {
    "setup" {
        if (Test-Path -LiteralPath $FullProfile) {
            if (-not (Test-Path -LiteralPath (Join-Path $FullProfile $OwnerMarker))) {
                throw "Refusing to overwrite non-owned existing directory: $FullProfile"
            }
        } else {
            [System.IO.Directory]::CreateDirectory($FullProfile) | Out-Null
            Write-Utf8Lf (Join-Path $FullProfile $OwnerMarker) "{`"schema`":1,`"tool`":`"forma-voting-test-1.0.0`"}`n"
        }
        Copy-Item -LiteralPath (Join-Path $Source "server.toml") -Destination (Join-Path $FullProfile "server.toml") -Force
        foreach ($sub in @("operator", "experience")) {
            $dst = Join-Path $FullProfile $sub
            if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
            Copy-Item -LiteralPath (Join-Path $Source $sub) -Destination $dst -Recurse -Force
        }
        $expDir = Join-Path $FullProfile "experience"
        if (-not (Test-Path -LiteralPath (Join-Path $expDir "forma.lock"))) {
            Push-Location -LiteralPath $expDir
            try {
                & $Cli --offline install
                if ($LASTEXITCODE -ne 0) { throw "forma install failed" }
                & $Cli --offline install --frozen
                if ($LASTEXITCODE -ne 0) { throw "forma install --frozen failed" }
            } finally { Pop-Location }
        }
        $dotForma = Join-Path $expDir ".forma"
        if (Test-Path -LiteralPath $dotForma) { Remove-Item -LiteralPath $dotForma -Recurse -Force }
        Seal-ServerToml $FullProfile
        Set-PrivateAcl $FullProfile
        Invoke-ServerValidate $FullProfile
        Write-Host "Private voting server profile ready at $FullProfile" -ForegroundColor Green
    }

    "grant-admin" {
        if ($AdminPlayerId -cnotmatch $UuidRegex) {
            throw "AdminPlayerId must be a lowercase 8-4-4-4-12 UUID: '$AdminPlayerId'"
        }
        $accPath = Join-Path (Join-Path $FullProfile "operator") "access.json"
        $json = "{`n  `"version`": 1,`n  `"everyone`": {`n    `"allow`": [`n      `"voting.vote`"`n    ],`n    `"deny`": [],`n    `"roles`": []`n  },`n  `"players`": {`n    `"$AdminPlayerId`": {`n      `"allow`": [`n        `"voting.admin`"`n      ],`n      `"deny`": [],`n      `"roles`": []`n    }`n  }`n}`n"
        Write-Utf8Lf $accPath $json
        Seal-ServerToml $FullProfile
        Set-PrivateAcl $FullProfile
        Invoke-ServerValidate $FullProfile
        Write-Host "Granted voting.admin to $AdminPlayerId and re-sealed server.toml." -ForegroundColor Green
    }

    "revoke-admin" {
        $accPath = Join-Path (Join-Path $FullProfile "operator") "access.json"
        $json = "{`n  `"version`": 1,`n  `"everyone`": {`n    `"allow`": [`n      `"voting.vote`"`n    ],`n    `"deny`": [],`n    `"roles`": []`n  },`n  `"players`": {}`n}`n"
        Write-Utf8Lf $accPath $json
        Seal-ServerToml $FullProfile
        Set-PrivateAcl $FullProfile
        Write-Host "Revoked admin overrides in access.json and re-sealed server.toml." -ForegroundColor Yellow
    }

    "seal" {
        Seal-ServerToml $FullProfile
        Write-Host "Re-sealed $FullProfile\server.toml." -ForegroundColor Green
    }

    "cleanup" {
        if (-not (Test-Path -LiteralPath $FullProfile)) {
            exit 0
        }
        if ($RemoveProfileDir) {
            if (-not (Test-Path -LiteralPath (Join-Path $FullProfile $OwnerMarker))) {
                throw "Refusing to remove non-owned directory '$FullProfile' (missing $OwnerMarker)."
            }
            Remove-Item -LiteralPath $FullProfile -Recurse -Force
            Write-Host "Removed owned voting profile directory: $FullProfile" -ForegroundColor Green
        }
    }
}
exit 0
