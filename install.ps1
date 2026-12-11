<#
.SYNOPSIS
  Installs herdr-claude-resume for the current user. Run it again to update.
.DESCRIPTION
  1. Copies the scripts to <Claude config>\hooks\herdr-claude-resume
     (by default %USERPROFILE%\.claude\hooks\herdr-claude-resume).
  2. Adds three hooks to Claude Code's user settings.json, after making a backup.
     Your other settings and hooks stay as they are.
  3. Adds a short block to the end of your PowerShell profile (Windows PowerShell,
     and PowerShell 7 if it is installed), after making a backup.
  It checks all of these files before it changes any of them.
  uninstall.ps1 removes all of it.
.PARAMETER ClaudeConfigDir
  Claude Code's config folder. Default: CLAUDE_CONFIG_DIR, else %USERPROFILE%\.claude.
.PARAMETER ProfilePath
  Profile file(s) to change, instead of the current-user profiles found automatically.
.PARAMETER NoProfile
  Do not change any PowerShell profile.
#>
[CmdletBinding()]
param(
    [string]$ClaudeConfigDir,
    [string[]]$ProfilePath,
    [switch]$NoProfile
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'src\setup-lib.ps1')

if ($env:OS -ne 'Windows_NT') { Write-Host 'herdr-claude-resume is for Windows.'; exit 1 }
if ($PSVersionTable.PSEdition -eq 'Core') {
    exit (Invoke-HcrInWindowsPowerShell -ScriptPath $PSCommandPath -Parameters $PSBoundParameters)
}

$configDir = Get-HcrConfigDir $ClaudeConfigDir
$installDir = Join-Path $configDir 'hooks\herdr-claude-resume'
$settingsPath = Join-Path $configDir 'settings.json'

Write-Host 'Installing herdr-claude-resume' -ForegroundColor Cyan

$hcFound = (Get-Command -Name 'hc.exe' -ErrorAction SilentlyContinue) -or
    ($env:LOCALAPPDATA -and (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Programs\herdr-core\hc.exe')))
if (-not $hcFound) { Write-Host '  warning: hc.exe (herdr-core) was not found. Install the herdr app, or resume will not work.' -ForegroundColor Yellow }
if (-not (Get-Command -Name 'claude' -ErrorAction SilentlyContinue)) {
    Write-Host '  warning: claude is not on PATH, so sessions cannot be resumed.' -ForegroundColor Yellow
}

# Check every file before changing any, so a problem leaves nothing half done.
try {
    $settings = Read-HcrSettings -Path $settingsPath
} catch {
    Write-Host "  Could not read $settingsPath as JSON, so nothing was changed." -ForegroundColor Red
    Write-Host "  $($_.Exception.Message)"
    exit 1
}
$profiles = @()
if (-not $NoProfile) {
    if ($ProfilePath) {
        foreach ($path in $ProfilePath) { $profiles += [System.IO.Path]::GetFullPath([System.IO.Path]::Combine((Get-Location).ProviderPath, $path)) }
    } else {
        $profiles = @(Get-HcrProfilePaths)
    }
    foreach ($path in $profiles) {
        try {
            Assert-HcrProfileReadable -ProfilePath $path
        } catch {
            Write-Host "  $($_.Exception.Message)" -ForegroundColor Red
            Write-Host '  Nothing was changed.' -ForegroundColor Red
            exit 1
        }
    }
}

# 1. Scripts
if (-not (Test-Path -LiteralPath $installDir)) { New-Item -ItemType Directory -Path $installDir -Force | Out-Null }
foreach ($name in @('common.ps1', 'hook.ps1', 'resume.ps1', 'status.ps1', 'setup-lib.ps1')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "src\$name") -Destination $installDir -Force
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'uninstall.ps1') -Destination $installDir -Force
Get-ChildItem -LiteralPath $installDir -Filter '*.ps1' | Unblock-File
Write-Host "  scripts:  $installDir"

# 2. Claude Code hooks
$backup = Backup-HcrFile -Path $settingsPath
Add-HcrHooks -Settings $settings -HookCommand (Get-HcrHookCommand -InstallDir $installDir)
Write-HcrSettings -Path $settingsPath -Settings $settings
Write-Host "  hooks:    $settingsPath (SessionStart, UserPromptSubmit, SessionEnd)"
if ($backup) { Write-Host "            backup: $backup" }

# 3. PowerShell profile(s)
if (-not $NoProfile) {
    $block = Get-HcrProfileBlock -ResumeScript (Join-Path $installDir 'resume.ps1')
    foreach ($path in $profiles) {
        $profileBackup = Backup-HcrFile -Path $path
        Set-HcrProfileBlock -ProfilePath $path -Block $block
        Write-Host "  profile:  $path"
        if ($profileBackup) { Write-Host "            backup: $profileBackup" }
    }
    $policy = [string](Get-ExecutionPolicy)
    if ($policy -eq 'Restricted' -or $policy -eq 'AllSigned') {
        Write-Host "  warning: the PowerShell execution policy is $policy, so profiles do not run." -ForegroundColor Yellow
        Write-Host '           To let them run: Set-ExecutionPolicy -Scope CurrentUser RemoteSigned' -ForegroundColor Yellow
    }
}

Write-Host ''
Write-Host 'Done.' -ForegroundColor Green
Write-Host 'Claude sessions that are already running do not have the hooks yet. Restart them'
Write-Host 'once: /exit, then claude --continue in the same terminal.'
Write-Host "See what would be resumed: & '$(Join-Path $installDir 'status.ps1')'"
