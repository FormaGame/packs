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
    [string]$Cli = "",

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
    $parent = Split-Path -Parent $PathValue
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        [System.IO.Directory]::CreateDirectory($parent) | Out-Null
    }
    $tmp = Join-Path $parent (".forma-tmp-" + [guid]::NewGuid().ToString("N"))
    try {
        [System.IO.File]::WriteAllText($tmp, $lf, $Utf8NoBom)
        Move-Item -LiteralPath $tmp -Destination $PathValue -Force
    } catch {
        if (Test-Path -LiteralPath $tmp) {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Get-Sha256([string]$PathValue) {
    $alg = [System.Security.Cryptography.SHA256]::Create()
    try {
        $stream = [System.IO.File]::OpenRead($PathValue)
        try {
            return ([System.BitConverter]::ToString($alg.ComputeHash($stream)).Replace("-", "")).ToLowerInvariant()
        } finally {
            $stream.Dispose()
        }
    } finally {
        $alg.Dispose()
    }
}

function Set-DirectoryPrivateAcl([System.IO.DirectoryInfo]$Directory, [System.Security.AccessControl.DirectorySecurity]$Acl) {
    $aclExtType = ("System.IO.FileSystemAclExtensions" -as [type])
    if ($null -ne $aclExtType) {
        [System.IO.FileSystemAclExtensions]::SetAccessControl(
            [System.IO.DirectoryInfo]$Directory,
            [System.Security.AccessControl.DirectorySecurity]$Acl
        )
    } else {
        $Directory.SetAccessControl($Acl)
    }
}

function Set-FilePrivateAcl([System.IO.FileInfo]$File, [System.Security.AccessControl.FileSecurity]$Acl) {
    $aclExtType = ("System.IO.FileSystemAclExtensions" -as [type])
    if ($null -ne $aclExtType) {
        [System.IO.FileSystemAclExtensions]::SetAccessControl(
            [System.IO.FileInfo]$File,
            [System.Security.AccessControl.FileSecurity]$Acl
        )
    } else {
        $File.SetAccessControl($Acl)
    }
}

function Set-PrivateAcl([string]$DirPath) {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $sid = $identity.User

    $dirRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $sid,
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        ([System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit),
        [System.Security.AccessControl.PropagationFlags]::None,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    $fileRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $sid,
        [System.Security.AccessControl.FileSystemRights]::FullControl,
        [System.Security.AccessControl.InheritanceFlags]::None,
        [System.Security.AccessControl.PropagationFlags]::None,
        [System.Security.AccessControl.AccessControlType]::Allow
    )

    # Apply protected operator-only DACLs top-down to directories first,
    # then explicit non-inheriting FullControl DACLs to regular files.
    # Uses typed .NET FileSystemAclExtensions (PowerShell 7+) or .NET Framework
    # instance SetAccessControl (Windows PowerShell 5.1) so only modified DACL
    # sections are persisted without requesting SeSecurityPrivilege.
    $dirs = @((Get-Item -LiteralPath $DirPath -Force)) + @(Get-ChildItem -LiteralPath $DirPath -Directory -Recurse -Force | Sort-Object { $_.FullName.Length })
    foreach ($d in $dirs) {
        $acl = New-Object System.Security.AccessControl.DirectorySecurity
        $acl.SetAccessRuleProtection($true, $false)
        $acl.AddAccessRule($dirRule)
        Set-DirectoryPrivateAcl -Directory ([System.IO.DirectoryInfo]$d) -Acl $acl
    }

    $files = @(Get-ChildItem -LiteralPath $DirPath -File -Recurse -Force)
    foreach ($f in $files) {
        if ($f.IsReadOnly) {
            $f.IsReadOnly = $false
        }
        $acl = New-Object System.Security.AccessControl.FileSecurity
        $acl.SetAccessRuleProtection($true, $false)
        $acl.AddAccessRule($fileRule)
        Set-FilePrivateAcl -File ([System.IO.FileInfo]$f) -Acl $acl
    }
}

function Get-PathAclDiagnostic([string]$PathValue, [System.Security.Principal.WindowsIdentity]$Identity) {
    $expectedSid = $Identity.User.Value
    $isDir = Test-Path -LiteralPath $PathValue -PathType Container
    $attrs = ""
    try { $attrs = [System.IO.File]::GetAttributes($PathValue).ToString() } catch { $attrs = "error: $($_.Exception.Message)" }

    $canRead = $false
    $readErr = $null
    try {
        if ($isDir) {
            [void](Get-ChildItem -LiteralPath $PathValue -Force -ErrorAction Stop)
        } else {
            $stream = [System.IO.File]::OpenRead($PathValue)
            try { [void]$stream.ReadByte() } finally { $stream.Dispose() }
        }
        $canRead = $true
    } catch {
        $readErr = $_.Exception.Message
    }

    $canInspectSd = $false
    $sdErr = $null
    $ownerSid = $null
    $protected = $null
    $aces = @()
    try {
        $acl = Get-Acl -LiteralPath $PathValue -ErrorAction Stop
        $canInspectSd = $true
        $ownerSid = $acl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
        $protected = $acl.AreAccessRulesProtected
        foreach ($r in @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))) {
            $aces += [ordered]@{
                type        = $r.AccessControlType.ToString()
                sid         = $r.IdentityReference.Value
                rights      = $r.FileSystemRights.ToString()
                inheritance = $r.InheritanceFlags.ToString()
                propagation = $r.PropagationFlags.ToString()
                isInherited = [bool]$r.IsInherited
            }
        }
    } catch {
        $sdErr = $_.Exception.Message
    }

    return [ordered]@{
        path                         = $PathValue
        isDir                        = $isDir
        currentProcessIdentity       = $Identity.Name
        currentOperatorSid           = $expectedSid
        ownerSid                     = $ownerSid
        ownerMatchesOperator         = ($ownerSid -eq $expectedSid)
        fileAttributes               = $attrs
        aclInheritanceProtected      = $protected
        aces                         = $aces
        canOpenForRead               = $canRead
        readError                    = $readErr
        canInspectSecurityDescriptor = $canInspectSd
        securityDescriptorError      = $sdErr
    }
}

function Assert-PrivateProfileAcl([string]$DirPath) {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $expectedSid = $identity.User.Value
    $targets = New-Object System.Collections.Generic.List[string]
    $targets.Add($DirPath)
    $targets.Add((Join-Path $DirPath "server.toml"))
    $targets.Add((Join-Path $DirPath "experience"))
    $lockPath = Join-Path (Join-Path $DirPath "experience") "forma.lock"
    if (Test-Path -LiteralPath $lockPath) { $targets.Add($lockPath) }
    $opDir = Join-Path $DirPath "operator"
    $targets.Add($opDir)
    if (Test-Path -LiteralPath $opDir) {
        foreach ($f in @(Get-ChildItem -LiteralPath $opDir -File -Recurse | Sort-Object FullName)) {
            $targets.Add($f.FullName)
        }
    }

    $failures = @()
    foreach ($t in $targets) {
        $diag = Get-PathAclDiagnostic -PathValue $t -Identity $identity
        $problems = @()
        if (-not $diag.canOpenForRead) { $problems += "cannot open for read: $($diag.readError)" }
        if (-not $diag.canInspectSecurityDescriptor) { $problems += "cannot inspect security descriptor: $($diag.securityDescriptorError)" }
        else {
            if (-not $diag.ownerMatchesOperator) { $problems += "owner SID $($diag.ownerSid) != operator SID $expectedSid" }
            if ($diag.aclInheritanceProtected -ne $true) { $problems += "DACL inheritance is not protected" }
            $aceList = @($diag.aces)
            if ($aceList.Count -eq 0) { $problems += "DACL has zero ACEs" }
            foreach ($a in $aceList) {
                if ($a.type -ne "Allow") { $problems += "unexpected ACE type $($a.type)" }
                if ($a.sid -ne $expectedSid) { $problems += "unexpected non-operator SID $($a.sid)" }
                if ($a.rights -notmatch "FullControl") { $problems += "ACE missing FullControl: $($a.rights)" }
                if ($diag.isDir) {
                    if ($a.inheritance -notmatch "ContainerInherit" -or $a.inheritance -notmatch "ObjectInherit") {
                        $problems += "directory ACE missing ContainerInherit/ObjectInherit: $($a.inheritance)"
                    }
                } else {
                    if ($a.inheritance -ne "None") {
                        $problems += "regular file ACE has directory inheritance flags: $($a.inheritance)"
                    }
                }
            }
        }
        if ($problems.Count -gt 0) {
            $failures += [ordered]@{
                path             = $t
                failingOperation = "Assert-PrivateProfileAcl"
                problems         = $problems
                diagnostics      = $diag
            }
        }
    }
    if ($failures.Count -gt 0) {
        $report = $failures | ConvertTo-Json -Depth 8
        throw "Windows profile ACL pre-check failed before forma server validate:`n$report"
    }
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

function Invoke-ServerValidate([string]$DirPath) {
    $trustedCli = Get-TrustedFormaCli
    Assert-PrivateProfileAcl $DirPath
    Push-Location -LiteralPath $DirPath
    try {
        $raw = & $trustedCli --offline server validate --json
        $code = $LASTEXITCODE
        $parsed = $null
        try { $parsed = ($raw -join "`n") | ConvertFrom-Json } catch { $parsed = $null }
        if ($code -ne 0 -or $null -eq $parsed -or -not $parsed.ok -or -not $parsed.valid) {
            $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
            $diagJson = @(
                (Get-PathAclDiagnostic -PathValue $DirPath -Identity $identity),
                (Get-PathAclDiagnostic -PathValue (Join-Path $DirPath "server.toml") -Identity $identity)
            ) | ConvertTo-Json -Depth 8
            throw "forma server validate failed (exit $code): $($raw -join ' ')`nACL diagnostics:`n$diagJson"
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
            $trustedCli = Get-TrustedFormaCli
            Push-Location -LiteralPath $expDir
            try {
                & $trustedCli --offline install
                if ($LASTEXITCODE -ne 0) { throw "forma install failed" }
                & $trustedCli --offline install --frozen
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
        Invoke-ServerValidate $FullProfile
        Write-Host "Revoked admin overrides in access.json and re-sealed server.toml." -ForegroundColor Yellow
    }

    "seal" {
        Seal-ServerToml $FullProfile
        Set-PrivateAcl $FullProfile
        Invoke-ServerValidate $FullProfile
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
