<#
.SYNOPSIS
  Removes herdr-claude-resume: its hooks, its profile block, its saved sessions
  and its scripts. Works from the repository and from the installed copy.
.PARAMETER ClaudeConfigDir
  Claude Code's config folder. Default: CLAUDE_CONFIG_DIR, else %USERPROFILE%\.claude.
.PARAMETER ProfilePath
  Profile file(s) to clean, instead of the current-user profiles found automatically.
#>
[CmdletBinding()]
param(
    [string]$ClaudeConfigDir,
    [string[]]$ProfilePath
)
$ErrorActionPreference = 'Stop'
$lib = Join-Path $PSScriptRoot 'src'
if (-not (Test-Path -LiteralPath (Join-Path $lib 'setup-lib.ps1'))) { $lib = $PSScriptRoot }
. (Join-Path $lib 'setup-lib.ps1')
. (Join-Path $lib 'common.ps1')

if ($PSVersionTable.PSEdition -eq 'Core') {
    exit (Invoke-HcrInWindowsPowerShell -ScriptPath $PSCommandPath -Parameters $PSBoundParameters)
}

$configDir = Get-HcrConfigDir $ClaudeConfigDir
$installDir = Join-Path $configDir 'hooks\herdr-claude-resume'
$settingsPath = Join-Path $configDir 'settings.json'
$keepScripts = $false

Write-Host 'Removing herdr-claude-resume' -ForegroundColor Cyan

# 1. Claude Code hooks
if (Test-Path -LiteralPath $settingsPath) {
    try {
        $settings = Read-HcrSettings -Path $settingsPath
        if (Remove-HcrHooks -Settings $settings) {
            $backup = Backup-HcrFile -Path $settingsPath
            Write-HcrSettings -Path $settingsPath -Settings $settings
            Write-Host "  hooks removed from $settingsPath"
            Write-Host "            backup: $backup"
        } else {
            Write-Host "  no hooks to remove in $settingsPath"
        }
    } catch {
        # Without the scripts, the hooks left in settings.json would fail at every
        # session start, prompt and quit. Keep the scripts until the hooks are gone.
        $keepScripts = $true
        Write-Host "  Could not read $settingsPath as JSON. Remove the herdr-claude-resume hooks by hand, then run this again." -ForegroundColor Yellow
    }
}

# 2. PowerShell profile(s)
if (-not $ProfilePath) { $ProfilePath = @(Get-HcrProfilePaths) }
foreach ($path in $ProfilePath) {
    try {
        if (Remove-HcrProfileBlock -ProfilePath $path -Backup) { Write-Host "  profile block removed from $path (backup next to it)" }
    } catch {
        Write-Host "  $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# 3. Saved sessions on live herdr terminals
$json = Invoke-HcrHc -Arguments @('ls', '--json')
if ($json) {
    foreach ($entry in @((ConvertFrom-Json -InputObject $json).terminals)) {
        $address = [string]$entry.address
        $terminal = Get-HcrTerminal -Address $address
        $has = $false
        foreach ($key in $script:HcrAllKeys) { if (Get-HcrLabel $terminal $key) { $has = $true } }
        if ($has -and (Clear-HcrLabels -Address $address)) { Write-Host "  saved session removed from terminal $address" }
    }
}

# 4. Files
if ($env:LOCALAPPDATA) {
    $state = Join-Path $env:LOCALAPPDATA 'herdr-claude-resume'
    if (Test-Path -LiteralPath $state) { Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue }
}
if ($keepScripts) {
    Write-Host "  scripts kept: $installDir" -ForegroundColor Yellow
} elseif (Test-Path -LiteralPath $installDir) {
    try {
        Remove-Item -LiteralPath $installDir -Recurse -Force
        Write-Host "  scripts removed: $installDir"
    } catch {
        Write-Host "  Could not delete $installDir ($($_.Exception.Message)). Delete it by hand." -ForegroundColor Yellow
    }
}
Write-Host 'Done.' -ForegroundColor Green
