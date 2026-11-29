# ============================================================================
# install.ps1 - iwr-style installer/linker for the PowerShell completer.
# Usage (remote):  $env:COMPLETER_RAW_BASE='https://raw.githubusercontent.com/HKDevLoops/completer/main'
#                  iwr "$env:COMPLETER_RAW_BASE/install.ps1" | iex
#                  (irm ... | iex is equivalent on Windows PowerShell 5.1)
# Usage (local):   . .\install.ps1                       (guarded source block)
#                  . .\install.ps1 -LinkMode Symlink     (symlink instead of copy)
#                  . .\install.ps1 -NoLink               (install file only, no profile edit)
# Detects OS + main profile, asks permission, backs up old completer.ps1,
# writes the new one into a sibling completer\ folder beside the profile, and
# adds ONE guarded dot-source block to the main profile.
#
# SECURITY (PowerShell equivalent of curl's --proto restriction): piping an
# unknown remote response straight into iex executes arbitrary code with YOUR
# privileges. Hardening in this script:
#   - COMPLETER_RAW_BASE must be an https:// URL; cleartext is refused.
#   - A remote completer.ps1 is downloaded to a private temp file FIRST and is
#     only copied into place after the optional SHA-256 check passes; it is
#     never written into the working folder or the profile unverified.
#   - Set $env:COMPLETER_SHA256 to the expected SHA-256 of completer.ps1
#     (any letter case) so the payload is verified before it is written to
#     disk and later dot-sourced from your profile. Unset it to skip the check.
#   - Symlink/reparse-point destinations (target file, profile) are refused,
#     so a pre-planted link cannot redirect writes.
#   - Prefer `irm -Uri <trusted-https-url>` to fetch and inspect the payload
#     first; use only trusted HTTPS URLs.
# Files written by this installer get a restrictive ACL on Windows where the
# native APIs allow.
# Native PowerShell APIs only: Invoke-WebRequest, Get-FileHash, Copy-Item,
# Add-Content, Get-Date, Test-Path, Read-Host, Get-Content, New-Item,
# Get-Acl, Set-Acl, Get-Item.
# ============================================================================
[CmdletBinding()]
param(
    [ValidateSet('Source', 'Symlink')]
    [string]$LinkMode = 'Source',
    [switch]$NoLink
)

$ErrorActionPreference = 'Stop'

# Raw base used to fetch completer.ps1 when not running from a local folder.
$RawBase = $env:COMPLETER_RAW_BASE
if (-not $RawBase) { $RawBase = 'https://raw.githubusercontent.com/HKDevLoops/completer/main' }
if ($RawBase -notmatch '^https://') {
    throw "COMPLETER_RAW_BASE must start with https:// (got '$RawBase'). Refusing a cleartext fetch."
}

$InstallRoot = $PSScriptRoot
if (-not $InstallRoot -and $MyInvocation.MyCommand.Path) {
    $InstallRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
}
if (-not $InstallRoot) { $InstallRoot = (Get-Location).Path }

function Get-MainProfile {
    $candidates = @(
        $PROFILE.CurrentUserCurrentHost,
        $PROFILE.CurrentUserAllHosts,
        (Join-Path $HOME 'OneDrive\Documents\PowerShell\Microsoft.PowerShell_profile.ps1'),
        (Join-Path $HOME 'Documents\PowerShell\Microsoft.PowerShell_profile.ps1'),
        (Join-Path $HOME 'Documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1')
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return $PROFILE.CurrentUserCurrentHost
}

function Backup-InstallFile {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        Copy-Item -LiteralPath $Path -Destination "$Path.bak.$stamp" -Force
        Write-Host "  backup -> $Path.bak.$stamp" -ForegroundColor DarkGray
    }
}

# Refuse to write through a symlink/junction planted at a destination path.
function Test-ReparsePoint {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $false }
    try {
        $item = Get-Item -LiteralPath $Path -Force
        if ($item.PSObject.Properties['LinkType'] -and $item.LinkType) { return $true }
        return (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
    } catch {
        return $true
    }
}

function Set-CompleterRestrictiveAcl {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return }
    # Native Windows ACLs only; silently skip on other platforms.
    if ($env:OS -ne 'Windows_NT' -and [System.Environment]::OSVersion.Platform -ne [System.PlatformID]::Win32NT) { return }
    try {
        $acl = Get-Acl -LiteralPath $Path
        # Drop inherited rules, then remove explicit ones before granting a
        # minimal set: current user, SYSTEM and Administrators only.
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($rule in @($acl.Access)) { $acl.RemoveAccessRule($rule) | Out-Null }
        $sids = @(
            [System.Security.Principal.WindowsIdentity]::GetCurrent().User,
            (New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')),    # SYSTEM
            (New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')) # Administrators
        )
        foreach ($sid in $sids) {
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', 'None', 'None', 'Allow')
            $acl.AddAccessRule($rule)
        }
        Set-Acl -LiteralPath $Path -AclObject $acl
        Write-Host "  restricted ACL -> $Path" -ForegroundColor DarkGray
    } catch {
        # Never break the simple install UX if ACL APIs are restricted.
        Write-Warning "Could not restrict ACL on '$Path': $_"
    }
}

$os = if ($env:OS) { $env:OS } else { [System.Environment]::OSVersion.Platform }
$main = Get-MainProfile
# Sibling `completer\` folder beside the main profile holds the function file,
# the persistent alias store and generated completions.
$compDir   = Join-Path (Split-Path -Parent $main) 'completer'
$target    = Join-Path $compDir 'completer.ps1'
$aliasFile = Join-Path $compDir 'alias.ps1'
$markerStart = '# >>> completer:install >>>'
$markerEnd   = '# <<< completer:install <<<'

Write-Host 'completer installer' -ForegroundColor Cyan
Write-Host "  OS            : $os"
Write-Host "  PowerShell    : $($PSVersionTable.PSVersion)"
Write-Host "  Main config   : $main"
Write-Host "  Function file : $target"
Write-Host "  Link mode     : $LinkMode$(if ($NoLink) { ' (profile not touched: -NoLink)' })"

$answer = $env:COMPLETER_YES
if (-not $answer) { $answer = Read-Host 'Add the completer function here and link it? [y/N]' }
if ($answer -notmatch '^(y|yes|1)$') { Write-Host 'Aborted.' -ForegroundColor Yellow; return }

# Obtain the function file: local folder first, staged iwr download second.
$localSource = Join-Path $InstallRoot 'completer.ps1'
$stage = $null
$source = $null
if (Test-Path -LiteralPath $localSource) {
    $source = $localSource
} else {
    $url = "$RawBase/completer.ps1"
    Write-Host "  Fetching $url ..." -ForegroundColor DarkGray
    # Stage into a private temp file; only a verified payload is ever placed.
    $stage = Join-Path ([System.IO.Path]::GetTempPath()) ("completer-" + [guid]::NewGuid().ToString('N') + '.ps1')
    try {
        Invoke-WebRequest -Uri $url -OutFile $stage -UseBasicParsing
        $source = $stage
    } catch {
        if ($stage -and (Test-Path -LiteralPath $stage)) { Remove-Item -LiteralPath $stage -Force -ErrorAction SilentlyContinue }
        throw "Download failed from '$url': $_"
    }
}
if (-not $source -or -not (Test-Path -LiteralPath $source)) {
    throw "Cannot locate completer.ps1 (looked in '$InstallRoot' and '$RawBase')."
}

try {
    # Optional integrity gate: verify the payload BEFORE it is written to its
    # final location and later dot-sourced from the profile. Get-FileHash
    # returns uppercase hex, so compare case-insensitively.
    $expectedHash = $env:COMPLETER_SHA256
    if ($expectedHash) {
        $actualHash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
        if ($actualHash -cne $expectedHash.Trim().ToUpperInvariant()) {
            throw "SHA256 mismatch for completer.ps1: expected '$($expectedHash.Trim())', got '$actualHash'. Set the correct `$env:COMPLETER_SHA256 or unset it to skip verification."
        }
        Write-Host "  SHA256 verified: $actualHash" -ForegroundColor Green
    }

    # Refuse symlinked destinations before writing anything.
    if ((Test-ReparsePoint -Path $target)) {
        throw "Refusing to install: '$target' is a symlink/reparse point. Remove it and re-run."
    }
    if (-not $NoLink -and (Test-ReparsePoint -Path $main)) {
        throw "Refusing to edit profile: '$main' is a symlink/reparse point. Remove it and re-run."
    }

    # Create the sibling folder, private completions store and seed alias file
    # before writing anything into them.
    if (-not (Test-Path -LiteralPath $compDir)) {
        New-Item -ItemType Directory -Path $compDir -Force | Out-Null
    }
    New-Item -ItemType Directory -Path (Join-Path $compDir 'completions') -Force | Out-Null
    $seedAlias = Join-Path $InstallRoot 'alias.ps1'
    if (-not (Test-Path -LiteralPath $aliasFile) -and (Test-Path -LiteralPath $seedAlias)) {
        Copy-Item -LiteralPath $seedAlias -Destination $aliasFile -Force
    }
    Set-CompleterRestrictiveAcl -Path $compDir

    # Back up + place the function file (copy, or symlink in -LinkMode Symlink).
    Backup-InstallFile -Path $target
    if ($LinkMode -eq 'Symlink' -and $stage -eq $null) {
        try {
            New-Item -ItemType SymbolicLink -Path $target -Target $source -Force | Out-Null
            Write-Host "  symlinked -> $target => $source" -ForegroundColor Green
        } catch {
            Write-Warning "Symlink creation failed ($_); falling back to copy."
            Copy-Item -LiteralPath $source -Destination $target -Force
        }
    } else {
        Copy-Item -LiteralPath $source -Destination $target -Force
    }
    Set-CompleterRestrictiveAcl -Path $target
    Write-Host "  wrote -> $target" -ForegroundColor Green
} finally {
    if ($stage -and (Test-Path -LiteralPath $stage)) {
        Remove-Item -LiteralPath $stage -Force -ErrorAction SilentlyContinue
    }
}

if ($NoLink) {
    Write-Host 'Done (-NoLink): completer.ps1 installed; no profile block added.' -ForegroundColor Cyan
    return
}

# Ensure the main profile exists before appending.
$mainDir = Split-Path -Parent $main
if ($mainDir -and -not (Test-Path -LiteralPath $mainDir)) {
    New-Item -ItemType Directory -Path $mainDir -Force | Out-Null
}
if (-not (Test-Path -LiteralPath $main)) {
    New-Item -ItemType File -Path $main -Force | Out-Null
}

# Add ONE guarded source block: set the root, load functions and the
# persistent alias store so `completer alias add` survives a restart.
$content = Get-Content -LiteralPath $main -Raw
if (-not $content) { $content = '' }
if ($content -notmatch [regex]::Escape($markerStart) -or
    $content -notmatch [regex]::Escape($markerEnd)) {
    Backup-InstallFile -Path $main
    $qTarget = $target -replace "'", "''"
    $qAlias  = $aliasFile -replace "'", "''"
    $qDir    = $compDir -replace "'", "''"
    $block = (@(
        '',
        $markerStart,
        "# Generated by completer installer. Edit with 'completer alias ...'.",
        "`$env:COMPLETER_ROOT = '$qDir'",
        ". '$qTarget'",
        ". '$qAlias'",
        $markerEnd,
        ''
    ) -join [Environment]::NewLine)
    Add-Content -LiteralPath $main -Value $block -Encoding UTF8
    Write-Host '  linked from main profile (functions + aliases).' -ForegroundColor Green
}
else {
    Write-Host '  already linked (marker present); nothing to do.' -ForegroundColor Green
}
Write-Host "Done. Restart the shell and run 'completer pwsh'." -ForegroundColor Cyan
