<#
.SYNOPSIS
  crun installer for Windows

.DESCRIPTION
  One-command install:
    irm https://raw.githubusercontent.com/BingMoeNone/crun/main/scripts/install.ps1 | iex

  Or download and run manually:
    .\install.ps1

.PARAMETERS
  -y, --yes             skip confirmation prompts
  --version <version>   version tag to install (default: latest)

.ENVIRONMENT VARIABLES
  CRUN_REPO         - GitHub repo (default: BingMoeNone/crun)
  CRUN_VERSION      - version tag or "latest" (default: latest)
  CRUN_INSTALL_DIR  - install directory (default: $env:LOCALAPPDATA\Programs\crun)
  DEBUG             - $true for verbose output
#>

# Parse arguments manually (no param block) so GNU-style options work when
# the script is downloaded and run directly; `irm ... | iex` has no args.
$YesMode = $false
$VersionArg = ""

$i = 0
while ($i -lt $args.Count) {
  $arg = [string]$args[$i]
  switch -Regex ($arg) {
    '^(-h|--help)$' {
      Write-Host @"
Usage: .\install.ps1 [options]

Options:
  -y, --yes             skip confirmation prompts
  --version <version>   version tag to install (default: latest)

Environment variables:
  CRUN_REPO          GitHub repo (default: BingMoeNone/crun)
  CRUN_VERSION       version tag or 'latest' (default: latest)
  CRUN_INSTALL_DIR   install path (default: `$env:LOCALAPPDATA\Programs\crun)
  `$env:DEBUG=`$true  enable verbose output

Examples:
  .\install.ps1 --version 0.7.11
  .\install.ps1 --version=v0.7.11 -y
  `$env:CRUN_VERSION='v0.7.11'; irm ... | iex
"@
      exit 0
    }
    '^(-y|--yes)$' {
      $YesMode = $true
    }
    '^--version=(.+)$' {
      $VersionArg = $Matches[1]
    }
    '^--version$' {
      if ($i + 1 -ge $args.Count) {
        Write-Host "  ERROR: --version requires a value (e.g. --version 0.7.11)" -ForegroundColor Red
        throw "Installation failed"
      }
      $i++
      $VersionArg = [string]$args[$i]
    }
    default {
      Write-Host "  ERROR: unknown option: $arg (use --help for usage)" -ForegroundColor Red
      throw "Installation failed"
    }
  }
  $i++
}

function Main {
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# ── Helpers ───────────────────────────────────────────────────────────────
$esc = [char]27
[string]$GREEN  = "$esc[0;32m"
[string]$YELLOW = "$esc[1;33m"
[string]$CYAN   = "$esc[0;36m"
[string]$NC     = "$esc[0m"

$DebugMode = [bool]($env:DEBUG -eq "1" -or $env:DEBUG -eq "true")

function info($msg)  { Write-Host "  ${CYAN}->${NC} $msg" }
function ok($msg)    { Write-Host "  ${GREEN}+${NC} $msg" }
function warn($msg)  { Write-Host "  ${YELLOW}!${NC} $msg" }
function err($msg)   { Write-Host "  ERROR: $msg" -ForegroundColor Red; throw "Installation failed" }
function debug($msg) { if ($DebugMode) { Write-Host "  [DEBUG] $msg" -ForegroundColor DarkGray } }

# Interactive confirm
function Confirm-User($prompt) {
  try {
    $choice = Read-Host "$prompt [Y/n]"
    return ($choice -ne 'n' -and $choice -ne 'no')
  } catch {
    Write-Host "  (non-interactive, skipping)"
    return $false
  }
}

# Fetch latest release tag from GitHub API
function Fetch-LatestTag($repo) {
  try {
    $url = "https://api.github.com/repos/$repo/releases/latest"
    $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 10
    $json = $resp.Content | ConvertFrom-Json
    return $json.tag_name
  } catch {
    debug "Failed to fetch latest tag: $_"
    return ""
  }
}

# Strip leading 'v' from version string
function Strip-V($ver) {
  if ($ver -and $ver.StartsWith('v')) { return $ver.Substring(1) }
  return $ver
}

# Compare two version strings (semver). Returns $true if $a > $b.
function Ver-GT($a, $b) {
  $ap = [int[]]($a -split '\.')
  $bp = [int[]]($b -split '\.')
  $max = [Math]::Max($ap.Length, $bp.Length)
  for ($i = 0; $i -lt $max; $i++) {
    $av = if ($i -lt $ap.Length) { $ap[$i] } else { 0 }
    $bv = if ($i -lt $bp.Length) { $bp[$i] } else { 0 }
    if ($av -gt $bv) { return $true }
    if ($av -lt $bv) { return $false }
  }
  return $false
}

# ── Platform check ─────────────────────────────────────────────────────────
if ($env:OS -ne "Windows_NT") {
  err "crun installer: Windows only"
}

$arch = if ([Environment]::Is64BitOperatingSystem) { "amd64" } else { err "64-bit Windows required" }

# ── Banner ─────────────────────────────────────────────────────────────────
[string]$Repo    = if ($env:CRUN_REPO)    { $env:CRUN_REPO }    else { "BingMoeNone/crun" }
[string]$Version = if ($VersionArg) { $VersionArg } elseif ($env:CRUN_VERSION) { $env:CRUN_VERSION } else { "latest" }
if ($Version -ne "latest" -and -not $Version.StartsWith("v")) {
  $Version = "v$Version"
}

Write-Host ""
Write-Host "  crun installer · $Version · $arch"
if ($DebugMode) { warn "DEBUG mode enabled" }
Write-Host ""

# ── Determine install dir ──────────────────────────────────────────────────
if ($env:CRUN_INSTALL_DIR) {
  [string]$InstallDir = $env:CRUN_INSTALL_DIR
} else {
  $InstallDir = Join-Path $env:LOCALAPPDATA "Programs\crun"
}

# ── Check existing installation ────────────────────────────────────────────
[string]$existingVersion = ""
[string]$existingVerNum = ""
$isUpgrade = $false
$cmd = Get-Command crun.exe -ErrorAction SilentlyContinue
$existingPath = if ($cmd) { $cmd.Source } else { $null }
if ($existingPath) {
  try {
    $existingVersion = (& $existingPath --version 2>$null) -join ''
    if ($existingVersion -match '(\d+\.\d+\.\d+)') {
      $existingVerNum = $Matches[1]
      $isUpgrade = $true
    }
  } catch { }
}

# Determine target version for comparison
[string]$targetVerNum = ""
if ($Version -ne "latest") {
  $targetVerNum = Strip-V $Version
} else {
  info "Checking latest version..."
  $latestTag = Fetch-LatestTag $Repo
  if ($latestTag) {
    $targetVerNum = Strip-V $latestTag
    debug "latest tag = $latestTag, targetVerNum = $targetVerNum"
  }
}

# ── Upgrade prompt ─────────────────────────────────────────────────────────
if ($isUpgrade) {
  if ($targetVerNum -and $existingVerNum) {
    if ($existingVerNum -eq $targetVerNum) {
      ok "Already up to date (v$existingVerNum)"
      if (-not $YesMode) {
        if (-not (Confirm-User "Reinstall anyway?")) {
          Write-Host ""
          info "Cancelled, nothing changed."
          return
        }
      }
      Write-Host ""
    } elseif (Ver-GT $targetVerNum $existingVerNum) {
      info "New version available: v$existingVerNum -> v$targetVerNum"
      if (-not $YesMode) {
        if (-not (Confirm-User "Upgrade now?")) {
          Write-Host ""
          info "Cancelled, current version kept (v$existingVerNum)"
          return
        }
      }
      Write-Host ""
    } else {
      warn "Installed version (v$existingVerNum) is newer than latest release (v$targetVerNum)"
      info "You are using a pre-release or local build"
      if (-not $YesMode) {
        if (-not (Confirm-User "Overwrite with release v$targetVerNum?")) {
          Write-Host ""
          info "Cancelled, current version kept (v$existingVerNum)"
          return
        }
      }
      Write-Host ""
    }
  } else {
    info "Installed: $($existingVersion -replace '\s+', ' ')"
    if (-not $YesMode) {
      if (-not (Confirm-User "Overwrite existing installation?")) {
        Write-Host ""
        info "Cancelled, nothing changed."
        return
      }
    }
    Write-Host ""
  }
}

# ── Download ───────────────────────────────────────────────────────────────
[string]$Asset = "crun-windows-$arch.exe"

if ($Version -eq "latest") {
  [string]$BaseUrl = "https://github.com/$Repo/releases/latest/download"
} else {
  [string]$BaseUrl = "https://github.com/$Repo/releases/download/$Version"
}

[string]$BinaryUrl    = "$BaseUrl/$Asset"
[string]$ChecksumUrl  = "$BaseUrl/$Asset.sha256"

debug "REPO     = $Repo"
debug "VERSION  = $Version"
debug "arch     = $arch"
debug "asset    = $Asset"
debug "binary   = $BinaryUrl"
debug "checksum = $ChecksumUrl"

$TempDir = New-TemporaryFile | ForEach-Object { Remove-Item $_; New-Item $_ -ItemType Directory -Force }
debug "temp_dir = $TempDir"

# Ensure temp directory is always cleaned up on any exit
try {

$dlPath = Join-Path $TempDir $Asset

info "Downloading $Asset ..."
Write-Host "  URL: $BinaryUrl"

try {
  Invoke-WebRequest -Uri $BinaryUrl -OutFile $dlPath -UseBasicParsing
} catch {
  $statusCode = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
  if ($statusCode -eq 404) {
    err @"
No Windows binary for $Version
  URL: $BinaryUrl
  This version may not have a Windows build yet.
  Visit https://github.com/$Repo/releases to check available assets.
"@
  } else {
    err @"
Download failed ($($_.Exception.Message))
  URL: $BinaryUrl
  Visit https://github.com/$Repo/releases to confirm release status
"@
  }
}
ok "Download complete ($([math]::Round((Get-Item $dlPath).Length / 1MB, 1)) MB)"

info "Downloading checksum ..."
Write-Host "  URL: $ChecksumUrl"
$csPath = Join-Path $TempDir "$Asset.sha256"
try {
  Invoke-WebRequest -Uri $ChecksumUrl -OutFile $csPath -UseBasicParsing
} catch {
  warn "Could not download checksum ($($_.Exception.Message)), skipping verification"
  $csPath = $null
}

# ── Verify checksum ────────────────────────────────────────────────────────
if ($csPath -and (Test-Path $csPath)) {
  info "Verifying SHA256 ..."
  $expected = (Get-Content $csPath -Raw).Trim() -split '\s+' | Select-Object -First 1
  $actual = (Get-FileHash -Algorithm SHA256 $dlPath).Hash
  if ($expected -eq $actual) {
    ok "Checksum verified"
  } else {
    err "SHA256 checksum mismatch, file may be corrupted"
  }
}

# ── Install (atomic) ───────────────────────────────────────────────────────
New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null

# Write to temp file on same filesystem, then Move-Item for atomic replacement
[string]$targetBin = Join-Path $InstallDir "crun.exe"
[string]$tempBin  = Join-Path $InstallDir ".crun.new.$pid"
Copy-Item $dlPath $tempBin -Force
Move-Item $tempBin $targetBin -Force
ok "Installed to $targetBin"

# ── Post-install verification ──────────────────────────────────────────────
try {
  $installedVersion = (& $targetBin --version 2>$null) -join ''
} catch {
  err "Install verification failed: $targetBin --version produced no output"
}

if (-not $installedVersion) {
  err "Install verification failed: binary is not executable"
}

# Extract new version number
[string]$newVerNum = ""
if ($installedVersion -match '(\d+\.\d+\.\d+)') {
  $newVerNum = $Matches[1]
}

if ($isUpgrade) {
  Write-Host ""
  if ($newVerNum -and $existingVerNum) {
    if ($newVerNum -eq $existingVerNum) {
      ok "Reinstalled: v$newVerNum"
    } else {
      ok "Upgrade complete: v$existingVerNum -> v$newVerNum"
    }
  } else {
    ok "Install complete: $installedVersion"
  }
} else {
  Write-Host ""
  & $targetBin --version 2>$null
}

# ── Post-install ───────────────────────────────────────────────────────────
Write-Host ""

# Config preservation — installer only touches the binary
$configDir = Join-Path $env:LOCALAPPDATA "crun"
if ($isUpgrade) {
  if (Test-Path $configDir) {
    ok "User data preserved: $configDir"
    Write-Host "  (preferences, history, presets, custom flags unchanged)"
  }
} else {
  if (Test-Path $configDir) {
    info "Existing user config found: $configDir"
    Write-Host "  Installer will not overwrite any config files."
  }
}

# Check claude command
if (-not (Get-Command claude -ErrorAction SilentlyContinue)) {
  warn "'claude' command not found in PATH. Please install Claude Code CLI first"
  Write-Host "  https://docs.anthropic.com/en/docs/claude-code/overview"
  Write-Host ""
}

# Check PATH
if ($env:Path -like "*$InstallDir*") {
  ok "crun is ready, type 'crun' to start"
  Write-Host ""
  return
}

warn "$InstallDir is not in PATH"

if (Confirm-User "Add $InstallDir to user PATH?") {
  Write-Host ""
  $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
  if ($userPath -like "*$InstallDir*") {
    ok "PATH already contains $InstallDir, skipping"
  } else {
    [Environment]::SetEnvironmentVariable("Path", "$userPath;$InstallDir", "User")
    ok "Added $InstallDir to user PATH"
  }
  $env:Path += ";$InstallDir"
  ok "Effective in current session"
  Write-Host ""
  Write-Host "  Type 'crun' to start."
} else {
  Write-Host ""
  Write-Host "  To add later, run the following in PowerShell:"
  Write-Host "    [Environment]::SetEnvironmentVariable('Path', `$env:Path + ';$InstallDir', 'User')"
  Write-Host ""
}

Write-Host ""

} finally {
  # Cleanup — guaranteed to run on any exit path (success, error, Ctrl+C)
  Remove-Item $TempDir -Recurse -Force -ErrorAction SilentlyContinue
}
}
Main
