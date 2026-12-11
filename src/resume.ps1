# herdr-claude-resume: run from your PowerShell profile.
#
# When herdr brings a terminal back after a reboot, crash or core restart, the
# terminal starts a new shell. If a Claude session was running in that terminal and
# you did not quit it, this resumes it: claude --resume <id>, in its folder.
# Outside herdr, or in any shell other than the terminal's own, it does nothing.
#
# Settings (environment variables):
#   HERDR_CLAUDE_RESUME=off                 turn it off
#   HERDR_CLAUDE_RESUME_KEEP_BYPASS=1       keep --dangerously-skip-permissions and
#                                           --permission-mode bypassPermissions on resume
#   HERDR_CLAUDE_RESUME_STAGGER_MS=1500     time between two resumed sessions
#   HERDR_CLAUDE_RESUME_DEBUG=1             log to %LOCALAPPDATA%\herdr-claude-resume\debug.log
#
# No shortcut on inherited variables (CLAUDECODE and the like): herdr-core passes the
# environment it was started with to every terminal, so such a variable can reach the
# terminals' own shells too. The check that counts is in Get-HcrResumePlan: this
# shell must be the program herdr started for the terminal.

# Script scope only: the profile's own setting (such as Stop) must not turn hc's
# stderr into an error here.
$ErrorActionPreference = 'SilentlyContinue'

# Once per shell: running the profile again (. $PROFILE) must not start Claude.
if ($env:HC_TERMINAL_ID -and $env:HERDR_CLAUDE_RESUME -ne 'off' -and -not $global:HerdrClaudeResumeRan) {
    $global:HerdrClaudeResumeRan = $true
    # Fast path, since this runs in every new shell: one hc call, and nothing else is
    # loaded unless the terminal has a saved session.
    $hcrHc = $env:HERDR_CLAUDE_RESUME_HC
    if (-not $hcrHc -and $env:LOCALAPPDATA) {
        $hcrHc = Join-Path $env:LOCALAPPDATA 'Programs\herdr-core\hc.exe'
        if (-not (Test-Path -LiteralPath $hcrHc)) { $hcrHc = $null }
    }
    if (-not $hcrHc) { $hcrHc = 'hc.exe' }
    $hcrRaw = $null
    try { $hcrRaw = @(& $hcrHc get $env:HC_TERMINAL_ID --json 2>$null) -join "`n" } catch { $hcrRaw = $null }

    if ($hcrRaw -and $hcrRaw.Contains('"claude-resume.session"')) {
        $hcrPlan = $null
        try {
            . (Join-Path $PSScriptRoot 'common.ps1')
            $hcrStagger = 1500
            if ($env:HERDR_CLAUDE_RESUME_STAGGER_MS) { [void][int]::TryParse($env:HERDR_CLAUDE_RESUME_STAGGER_MS, [ref]$hcrStagger) }
            $hcrPlan = Get-HcrResumePlan -StaggerMs $hcrStagger -KeepBypass:($env:HERDR_CLAUDE_RESUME_KEEP_BYPASS -eq '1')
        } catch {
            Write-Host "herdr-claude-resume: $($_.Exception.Message)" -ForegroundColor DarkYellow
        }
        if ($hcrPlan) {
            Set-Location -LiteralPath $hcrPlan.Cwd
            $hcrArgs = @($hcrPlan.Arguments)
            # A plain statement, so Claude gets the console.
            & $hcrPlan.ClaudePath @hcrArgs
            try { [void](Complete-HcrResume -Plan $hcrPlan) } catch { }
        }
    }
}
