<#
.SYNOPSIS
  Shows which Claude session each live herdr terminal would resume.
.EXAMPLE
  status.ps1
.EXAMPLE
  status.ps1 -Forget t7     # t7 comes back as a plain shell next time
#>
param([string]$Forget)

. (Join-Path $PSScriptRoot 'common.ps1')

if (-not (Get-HcrHcPath)) { Write-Host 'hc (herdr-core) was not found on PATH.'; exit 1 }

if ($Forget) {
    if (Clear-HcrLabels -Address $Forget) { Write-Host "Terminal $Forget will come back as a plain shell." }
    else { Write-Host "Could not change terminal $Forget." ; exit 1 }
    exit 0
}

$json = Invoke-HcrHc -Arguments @('ls', '--json')
if (-not $json) { Write-Host 'Could not list herdr terminals. Is herdr running?'; exit 1 }
$rows = @()
foreach ($entry in @((ConvertFrom-Json -InputObject $json).terminals)) {
    $terminal = Get-HcrTerminal -Address ([string]$entry.address)
    $session = Get-HcrLabel $terminal $script:HcrSessionKey
    if (-not $session) { continue }
    $state = 'saved'
    if (Get-HcrLabel $terminal $script:HcrPendingKey) { $state = 'starting' }
    elseif ($terminal.foreground -and ([string]$terminal.foreground.name) -match '^claude') { $state = 'running' }
    $rows += [pscustomobject]@{
        Terminal = [string]$entry.address
        Where = [string]$entry.where
        State = $state
        Session = $session
        Folder = Get-HcrLabel $terminal $script:HcrCwdKey
        Flags = (@(ConvertFrom-HcrArgsLabel (Get-HcrLabel $terminal $script:HcrArgsKey)) -join ' ')
    }
}
if ($rows.Count -eq 0) {
    Write-Host 'No herdr terminal has a saved Claude session.'
} else {
    $rows | Format-Table -AutoSize -Wrap
    Write-Host 'These come back with claude --resume after a reboot, crash or core restart.'
    Write-Host 'To leave one as a plain shell: status.ps1 -Forget <terminal>'
}
