# herdr-claude-resume: Claude Code hook for SessionStart, UserPromptSubmit and SessionEnd.
#
# Saves which Claude session runs in this herdr terminal, as labels on the terminal,
# and removes them when you quit Claude on purpose (/exit, /logout).
# It prints nothing and always exits 0: it never blocks or changes Claude.

$ErrorActionPreference = 'SilentlyContinue'
try {
    if ($env:HC_TERMINAL_ID) {
        . (Join-Path $PSScriptRoot 'common.ps1')
        # Read the hook input as UTF-8 whatever the console code page is.
        $reader = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), (New-Object System.Text.UTF8Encoding($false)))
        $payload = ConvertFrom-Json -InputObject $reader.ReadToEnd()
        # When turned off, still remove the record of a session you quit, so it does
        # not come back once you turn it on again.
        if ($env:HERDR_CLAUDE_RESUME -ne 'off' -or [string]$payload.hook_event_name -eq 'SessionEnd') {
            $result = Invoke-HcrHook -Payload $payload -TerminalId $env:HC_TERMINAL_ID
            Write-HcrLog ('hook {0} {1} {2} {3}: {4}' -f $env:HC_TERMINAL_ID, $payload.hook_event_name, $payload.source, $payload.session_id, $result)
        }
    }
} catch {
    try { Write-HcrLog "hook error: $($_.Exception.Message)" } catch { }
}
exit 0
