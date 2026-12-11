# A stand-in for claude, for tests. Writes its arguments and folder to
# HCR_FAKE_CLAUDE_LOG. With HCR_FAKE_CLAUDE_STARTS=1 it acts like a Claude whose
# SessionStart hook ran: it clears the terminal's pending label.
Set-Content -LiteralPath $env:HCR_FAKE_CLAUDE_LOG -Value (@((Get-Location).Path) + $args) -Encoding UTF8
if ($env:HCR_FAKE_CLAUDE_STARTS -eq '1') {
    & $env:HERDR_CLAUDE_RESUME_HC label $env:HC_TERMINAL_ID 'claude-resume.pending=' | Out-Null
}
