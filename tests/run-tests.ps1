# Tests for herdr-claude-resume. No herdr or Claude needed: hc and claude are fakes.
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1
#      pwsh -NoProfile -File tests\run-tests.ps1

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'src\common.ps1')
. (Join-Path $root 'src\setup-lib.ps1')

$script:passed = 0
$script:failed = 0
$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('hcr-tests-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null

# Never reach a real herdr-core from the tests.
$savedEnv = @{}
foreach ($name in @('HERDR_CLAUDE_RESUME_HC', 'HC_TERMINAL_ID', 'CLAUDECODE', 'CLAUDE_CONFIG_DIR',
        'HERDR_CLAUDE_RESUME', 'HERDR_CLAUDE_RESUME_STAGGER_MS', 'HERDR_CLAUDE_RESUME_KEEP_BYPASS', 'PATH', 'HCR_FAKE_HC_INJECT',
        'LOCALAPPDATA', 'XDG_STATE_HOME', 'HC_SESSION')) {
    $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name)
}
# Nor read herdr-core's real state, nor write notes into the real %LOCALAPPDATA%.
$env:LOCALAPPDATA = Join-Path $tmp 'appdata'
$env:XDG_STATE_HOME = Join-Path $tmp 'state'
$env:HC_SESSION = 'test'
$env:HERDR_CLAUDE_RESUME_HC = Join-Path $PSScriptRoot 'fake-hc.ps1'
$env:HCR_FAKE_HC_STATE = Join-Path $tmp 'hc-state.json'
$env:HCR_FAKE_HC_LOG = Join-Path $tmp 'hc-label.log'
$env:HCR_FAKE_CLAUDE_LOG = Join-Path $tmp 'claude.log'

function Test-Case {
    param([string]$Name, [scriptblock]$Body)
    if ($env:HCR_TEST_VERBOSE) { Write-Host "  start $Name" }
    try {
        & $Body
        $script:passed++
        Write-Host "  ok    $Name" -ForegroundColor Green
    } catch {
        $script:failed++
        Write-Host "  FAIL  $Name" -ForegroundColor Red
        Write-Host "        $($_.Exception.Message)" -ForegroundColor Red
        Write-Host "        $($_.InvocationInfo.PositionMessage -replace "`n", "`n        ")" -ForegroundColor DarkGray
    }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$What = 'value')
    $e = ConvertTo-Json -InputObject $Expected -Compress -Depth 10
    $a = ConvertTo-Json -InputObject $Actual -Compress -Depth 10
    if ($e -cne $a) { throw "$What`: expected $e but got $a" }
}

function Assert-True {
    param($Condition, [string]$What)
    if (-not $Condition) { throw "expected: $What" }
}

$claudeExe = 'C:\Users\someone\.local\bin\claude.exe'
$projectDir = Join-Path $tmp 'project'
New-Item -ItemType Directory -Path $projectDir | Out-Null
$transcript = Join-Path $tmp 'session.jsonl'
Set-Content -LiteralPath $transcript -Value '{}'
$sid = '0a1b2c3d-1111-2222-3333-444455556666'
$sid2 = '9f8e7d6c-1111-2222-3333-444455556666'

function New-Terminal {
    param([string]$Address = 't1', [int]$ShellPid = 100, [int64]$Created = 1000, [string[]]$Argv = @($claudeExe), [int]$ForegroundPid = 200, [hashtable]$Labels = @{}, [string]$State = 'live')
    $fg = $null
    if ($Argv) {
        $fg = [pscustomobject]@{ pid = $ForegroundPid; name = [System.IO.Path]::GetFileName($Argv[0]); argv = $Argv }
    }
    return [pscustomobject]@{ address = $Address; pid = $ShellPid; created_ms = $Created; state = $State; foreground = $fg; labels = [pscustomobject]$Labels }
}

function Set-FakeTerminals {
    param([object[]]$Terminals)
    ConvertTo-Json -InputObject ([pscustomobject]@{ terminals = @($Terminals) }) -Depth 20 | Set-Content -LiteralPath $env:HCR_FAKE_HC_STATE -Encoding UTF8
    Set-Content -LiteralPath $env:HCR_FAKE_HC_LOG -Value $null
}

function Get-FakeLabels {
    param([string]$Address = 't1')
    $state = Get-Content -LiteralPath $env:HCR_FAKE_HC_STATE -Raw | ConvertFrom-Json
    foreach ($t in @($state.terminals)) { if ($t.address -eq $Address) { return $t.labels } }
    return $null
}

function Get-LabelWrites { return @(Get-Content -LiteralPath $env:HCR_FAKE_HC_LOG | Where-Object { $_ }).Count }

function New-Payload {
    param([string]$HookEvent, [string]$Session = $sid, [string]$Transcript = $transcript, [string]$Reason, [string]$AgentId)
    $p = [ordered]@{ hook_event_name = $HookEvent; session_id = $Session; transcript_path = $Transcript; cwd = $projectDir }
    if ($Reason) { $p.reason = $Reason }
    if ($AgentId) { $p.agent_id = $AgentId }
    return [pscustomobject]$p
}

function Get-SavedLabels {
    param([string]$Address = 't1')
    $l = Get-FakeLabels $Address
    return [pscustomobject]@{
        Session = Get-HcrLabel ([pscustomobject]@{ labels = $l }) $script:HcrSessionKey
        Cwd = Get-HcrLabel ([pscustomobject]@{ labels = $l }) $script:HcrCwdKey
        Flags = @(ConvertFrom-HcrArgsLabel (Get-HcrLabel ([pscustomobject]@{ labels = $l }) $script:HcrArgsKey))
        Pending = Get-HcrLabel ([pscustomobject]@{ labels = $l }) $script:HcrPendingKey
        Ended = Get-HcrLabel ([pscustomobject]@{ labels = $l }) $script:HcrEndedKey
    }
}

function Get-RecordedLabels {
    param([string]$Session = $sid, [string]$ArgsLabel = '', [string]$Pending = '', [string]$At = '', [string]$Ended = '')
    $h = @{}
    if ($Session) {
        $h[$script:HcrSessionKey] = $Session
        $h[$script:HcrCwdKey] = $projectDir
    }
    if ($ArgsLabel) { $h[$script:HcrArgsKey] = $ArgsLabel }
    if ($Pending) { $h[$script:HcrPendingKey] = $Pending }
    if ($At) { $h[$script:HcrAtKey] = $At }
    if ($Ended) { $h[$script:HcrEndedKey] = $Ended }
    return $h
}

try {
    Write-Host "PowerShell $($PSVersionTable.PSVersion)" -ForegroundColor Cyan

    Write-Host 'Launch flags' -ForegroundColor Cyan
    $dirA = Join-Path $tmp 'dir a'
    $dirB = Join-Path $tmp 'dirB'
    New-Item -ItemType Directory -Path $dirA, $dirB | Out-Null

    Test-Case 'plain claude has no flags' {
        $info = Get-HcrLaunchInfo -Argv @($claudeExe)
        Assert-True $info.IsClaude 'IsClaude'
        Assert-Equal @() @($info.Flags) 'flags'
    }
    Test-Case 'keeps model, mode and verbose; stops at the prompt' {
        $info = Get-HcrLaunchInfo -Argv @($claudeExe, '--model', 'opus', '--permission-mode', 'plan', '--verbose', 'fix the bug', '--ide')
        Assert-Equal @('--model', 'opus', '--permission-mode', 'plan', '--verbose') @($info.Flags) 'flags'
    }
    Test-Case 'reads --flag=value and ignores --continue' {
        $info = Get-HcrLaunchInfo -Argv @($claudeExe, '-c', '--model=sonnet')
        Assert-Equal @('--model=sonnet') @($info.Flags) 'flags'
    }
    Test-Case 'reads past --resume <id> and --resume without an id' {
        Assert-Equal @('--model', 'opus') @((Get-HcrLaunchInfo -Argv @($claudeExe, '--resume', $sid, '--model', 'opus')).Flags) 'with id'
        Assert-Equal @('--model', 'opus') @((Get-HcrLaunchInfo -Argv @($claudeExe, '--resume', '--model', 'opus')).Flags) 'without id'
        Assert-Equal @('--effort', 'high') @((Get-HcrLaunchInfo -Argv @($claudeExe, '-n', 'my session', '--effort', 'high')).Flags) 'name'
    }
    Test-Case 'print mode is recognised' {
        Assert-True (Get-HcrLaunchInfo -Argv @($claudeExe, '-p', 'hi')).Print '-p'
        Assert-True (Get-HcrLaunchInfo -Argv @($claudeExe, '--model', 'opus', '--print', 'hi')).Print '--print'
    }
    Test-Case 'several --add-dir paths, then more flags' {
        $info = Get-HcrLaunchInfo -Argv @($claudeExe, '--add-dir', ($dirA + '\'), $dirB, '--model', 'opus')
        Assert-Equal @('--add-dir', $dirA, $dirB, '--model', 'opus') @($info.Flags) 'flags'
    }
    Test-Case 'a word after --add-dir that is not a path ends the flags' {
        $info = Get-HcrLaunchInfo -Argv @($claudeExe, '--add-dir', $dirA, 'explain this repo')
        Assert-Equal @('--add-dir', $dirA) @($info.Flags) 'flags'
    }
    $fileA = Join-Path $tmp 'a.json'
    $fileB = Join-Path $tmp 'b.json'
    Set-Content -LiteralPath $fileA -Value '{}'
    Set-Content -LiteralPath $fileB -Value '{}'
    Test-Case '--settings and --plugin-dir take one path: an existing folder after it is a prompt' {
        Assert-Equal @('--settings', $fileA) @((Get-HcrLaunchInfo -Argv @($claudeExe, '--settings', $fileA, $dirB)).Flags) 'settings'
        Assert-Equal @('--plugin-dir', $dirA) @((Get-HcrLaunchInfo -Argv @($claudeExe, '--plugin-dir', $dirA, $dirB)).Flags) 'plugin-dir'
    }
    Test-Case '--add-dir takes more folders only, --mcp-config more files only' {
        Assert-Equal @('--add-dir', $dirA) @((Get-HcrLaunchInfo -Argv @($claudeExe, '--add-dir', $dirA, $fileA)).Flags) 'file after --add-dir'
        Assert-Equal @('--mcp-config', $fileA, $fileB, '--model', 'opus') @((Get-HcrLaunchInfo -Argv @($claudeExe, '--mcp-config', $fileA, $fileB, '--model', 'opus')).Flags) 'two configs'
        Assert-Equal @('--mcp-config', $fileA) @((Get-HcrLaunchInfo -Argv @($claudeExe, '--mcp-config', $fileA, $dirA)).Flags) 'folder after --mcp-config'
    }
    Test-Case 'an unknown flag stops the reading' {
        Assert-Equal @() @((Get-HcrLaunchInfo -Argv @($claudeExe, '--brand-new-flag', '--model', 'opus')).Flags) 'flags'
    }
    Test-Case 'inline JSON and quoted values are not carried' {
        Assert-Equal @('--model', 'opus') @((Get-HcrLaunchInfo -Argv @($claudeExe, '--settings', '{"a":1}', '--model', 'opus')).Flags) 'json'
        Assert-Equal @() @((Get-HcrLaunchInfo -Argv @($claudeExe, '--settings={"a":1}')).Flags) 'inline json'
    }
    Test-Case 'a value that looks like a flag, or would break its quotes, is not carried' {
        Assert-Equal @() @((Get-HcrLaunchInfo -Argv @($claudeExe, '--model', '--dangerously-skip-permissions')).Flags) 'dash value'
        Assert-Equal @() @((Get-HcrLaunchInfo -Argv @($claudeExe, '--agent', 'my agent\')).Flags) 'space and trailing backslash'
        Assert-Equal @('--add-dir', 'C:\') @((Get-HcrLaunchInfo -Argv @($claudeExe, '--add-dir', 'C:\')).Flags) 'drive root is fine'
    }
    Test-Case 'Claude run by node from npm' {
        $info = Get-HcrLaunchInfo -Argv @('C:\Program Files\nodejs\node.exe', 'C:\Users\x\AppData\Roaming\npm\node_modules\@anthropic-ai\claude-code\cli.js', '--model', 'opus')
        Assert-True $info.IsClaude 'IsClaude'
        Assert-Equal @('--model', 'opus') @($info.Flags) 'flags'
    }
    Test-Case 'a shell is not Claude' {
        Assert-True (-not (Get-HcrLaunchInfo -Argv @('C:\WINDOWS\System32\WindowsPowerShell\v1.0\powershell.exe', '-NoExit')).IsClaude) 'not claude'
    }
    Test-Case 'bypass flags are dropped unless kept' {
        $flags = @('--dangerously-skip-permissions', '--model', 'opus', '--permission-mode', 'bypassPermissions', '--permission-mode=bypassPermissions', '--allow-dangerously-skip-permissions', '--permission-mode', 'plan')
        Assert-Equal @('--model', 'opus', '--permission-mode', 'plan') @(Select-HcrResumeFlags -Flags $flags) 'dropped'
        Assert-Equal $flags @(Select-HcrResumeFlags -Flags $flags -KeepBypass) 'kept'
    }
    Test-Case 'flags survive the label encoding' {
        $words = @('--add-dir', ('C:\caf' + [char]0xE9 + ' folder'), '--model', 'opus')
        $label = ConvertTo-HcrArgsLabel $words
        Assert-True ($label -match '^[A-Za-z0-9+/=]+$') 'base64 only'
        Assert-Equal $words @(ConvertFrom-HcrArgsLabel $label) 'round trip'
        Assert-Equal '' (ConvertTo-HcrArgsLabel @()) 'empty'
        Assert-Equal @() @(ConvertFrom-HcrArgsLabel 'not base64!') 'garbage'
    }
    Test-Case 'paths lose a trailing backslash, drive roots keep it' {
        Assert-Equal 'C:\a\b' (Get-HcrNormalizedPath 'C:\a\b\') 'folder'
        Assert-Equal 'C:\a\b' (Get-HcrNormalizedPath 'C:/a/b') 'slashes'
        Assert-Equal 'C:\' (Get-HcrNormalizedPath 'C:\') 'root'
    }

    Write-Host 'Hook' -ForegroundColor Cyan
    function New-Ancestor([int]$ProcessId, [string]$Name) { [pscustomobject]@{ Pid = $ProcessId; Name = $Name } }
    # hook <- bash <- claude (200, the terminal's foreground) <- shell (100)
    $own = @((New-Ancestor 150 'bash.exe'), (New-Ancestor 200 'claude.exe'), (New-Ancestor 100 'powershell.exe'))
    # hook <- bash <- claude (301, started by a tool) <- cmd <- claude (200) <- shell (100)
    $nested = @((New-Ancestor 300 'bash.exe'), (New-Ancestor 301 'claude.exe'), (New-Ancestor 302 'cmd.exe'),
        (New-Ancestor 200 'claude.exe'), (New-Ancestor 100 'powershell.exe'))
    $opusLabel = ConvertTo-HcrArgsLabel @('--model', 'opus')

    Test-Case 'only shells may sit between the hook and the terminal''s Claude' {
        Assert-True (Test-HcrOwnClaude -Ancestors $own -ForegroundPid 200) 'own'
        Assert-True (-not (Test-HcrOwnClaude -Ancestors $nested -ForegroundPid 200)) 'nested claude.exe'
        Assert-True (Test-HcrOwnClaude -Ancestors @((New-Ancestor 150 'cmd.exe'), (New-Ancestor 200 'node.exe')) -ForegroundPid 200) 'npm claude'
        Assert-True (-not (Test-HcrOwnClaude -Ancestors @((New-Ancestor 150 'node.exe'), (New-Ancestor 200 'node.exe')) -ForegroundPid 200)) 'nested npm claude'
        Assert-True (-not (Test-HcrOwnClaude -Ancestors @((New-Ancestor 150 'bash.exe')) -ForegroundPid 200)) 'not an ancestor'
    }
    Test-Case 'this process has a parent chain' {
        $chain = @(Get-HcrAncestors -ProcessId $PID)
        Assert-True ($chain.Count -ge 1 -and $chain[0].Pid -gt 0 -and $chain[0].Name) 'parent found'
    }

    Test-Case 'SessionStart records the session, folder and flags' {
        Set-FakeTerminals @(New-Terminal -Argv @($claudeExe, '--model', 'opus'))
        Assert-Equal 'recorded' (Invoke-HcrHook -Payload (New-Payload 'SessionStart') -TerminalId 't1' -Ancestors $own -ProjectDir $projectDir) 'result'
        $saved = Get-SavedLabels
        Assert-Equal $sid $saved.Session 'session'
        Assert-Equal $projectDir $saved.Cwd 'cwd'
        Assert-Equal @('--model', 'opus') $saved.Flags 'flags'
    }
    Test-Case 'the same session again writes nothing' {
        Set-FakeTerminals @(New-Terminal -Argv @($claudeExe, '--model', 'opus') -Labels (Get-RecordedLabels -ArgsLabel $opusLabel))
        Assert-Equal 'unchanged' (Invoke-HcrHook -Payload (New-Payload 'UserPromptSubmit') -TerminalId 't1' -Ancestors $own -ProjectDir $projectDir) 'prompt'
        Assert-Equal 'unchanged' (Invoke-HcrHook -Payload (New-Payload 'SessionStart') -TerminalId 't1' -Ancestors $own -ProjectDir $projectDir) 'start'
        Assert-Equal 0 (Get-LabelWrites) 'label writes'
    }
    Test-Case 'falls back to the payload folder without CLAUDE_PROJECT_DIR' {
        Set-FakeTerminals @(New-Terminal)
        Assert-Equal 'recorded' (Invoke-HcrHook -Payload (New-Payload 'UserPromptSubmit') -TerminalId 't1' -Ancestors $own -ProjectDir '') 'result'
        Assert-Equal $projectDir (Get-SavedLabels).Cwd 'cwd'
    }
    Test-Case 'a Claude started inside the terminal changes nothing' {
        Set-FakeTerminals @(New-Terminal -Labels (Get-RecordedLabels))
        Assert-Equal 'not-foreground' (Invoke-HcrHook -Payload (New-Payload 'SessionStart' -Session $sid2) -TerminalId 't1' -Ancestors $nested -ProjectDir $projectDir) 'other session'
        Assert-Equal 'not-foreground' (Invoke-HcrHook -Payload (New-Payload 'SessionStart' -Session $sid2 -Transcript 'C:\nope.jsonl') -TerminalId 't1' -Ancestors $nested -ProjectDir $projectDir) 'new session'
        Assert-Equal $sid (Get-SavedLabels).Session 'session kept'
    }
    Test-Case 'a new conversation clears the record until its first prompt' {
        Set-FakeTerminals @(New-Terminal -Labels (Get-RecordedLabels))
        Assert-Equal 'new-session' (Invoke-HcrHook -Payload (New-Payload 'SessionStart' -Session $sid2 -Transcript (Join-Path $tmp 'missing.jsonl')) -TerminalId 't1' -Ancestors $own -ProjectDir $projectDir) 'start'
        Assert-Equal $null (Get-SavedLabels).Session 'cleared'
        Assert-Equal 'recorded' (Invoke-HcrHook -Payload (New-Payload 'UserPromptSubmit' -Session $sid2) -TerminalId 't1' -Ancestors $own -ProjectDir $projectDir) 'prompt'
        Assert-Equal $sid2 (Get-SavedLabels).Session 'new session saved'
    }
    Test-Case 'a new conversation with nothing saved writes nothing' {
        Set-FakeTerminals @(New-Terminal)
        Assert-Equal 'new-session' (Invoke-HcrHook -Payload (New-Payload 'SessionStart' -Transcript '') -TerminalId 't1' -Ancestors $own -ProjectDir $projectDir) 'result'
        Assert-Equal 0 (Get-LabelWrites) 'label writes'
    }
    Test-Case 'SessionEnd keeps the record unless the user quit' {
        Set-FakeTerminals @(New-Terminal -Labels (Get-RecordedLabels))
        Assert-Equal 'kept' (Invoke-HcrHook -Payload (New-Payload 'SessionEnd' -Reason 'other') -TerminalId 't1' -Ancestors $own) 'other'
        Assert-Equal 'kept' (Invoke-HcrHook -Payload (New-Payload 'SessionEnd' -Reason 'clear') -TerminalId 't1' -Ancestors $own) 'clear'
        # A Claude started inside this one quits: only its own mark, the record stays.
        Assert-Equal 'marked' (Invoke-HcrHook -Payload (New-Payload 'SessionEnd' -Session $sid2 -Reason 'prompt_input_exit') -TerminalId 't1' -Ancestors $own) 'other session'
        Assert-Equal $sid (Get-SavedLabels).Session 'still saved'
        Assert-Equal "200:$sid2" (Get-SavedLabels).Ended 'its mark'
        Assert-Equal 'cleared' (Invoke-HcrHook -Payload (New-Payload 'SessionEnd' -Reason 'prompt_input_exit') -TerminalId 't1' -Ancestors $own) 'quit'
        Assert-Equal $null (Get-SavedLabels).Session 'cleared'
        Assert-Equal "200:$sid" (Get-SavedLabels).Ended 'quit mark'
    }
    Test-Case 'logout clears the record without a quit mark' {
        Set-FakeTerminals @(New-Terminal -Labels (Get-RecordedLabels))
        Assert-Equal 'cleared' (Invoke-HcrHook -Payload (New-Payload 'SessionEnd' -Reason 'logout') -TerminalId 't1' -Ancestors $own) 'logout'
        Assert-Equal $null (Get-SavedLabels).Ended 'no mark'
    }
    Test-Case 'a late hook of a Claude the user quit saves nothing' {
        Set-FakeTerminals @(New-Terminal -Labels (Get-RecordedLabels -Session '' -Ended "200:$sid"))
        Assert-Equal 'ended' (Invoke-HcrHook -Payload (New-Payload 'UserPromptSubmit') -TerminalId 't1' -Ancestors $own -ProjectDir $projectDir) 'same Claude'
        Assert-Equal 0 (Get-LabelWrites) 'label writes'
        # A new Claude in the same pane (new PID) resuming that session is saved.
        Set-FakeTerminals @(New-Terminal -ForegroundPid 201 -Labels (Get-RecordedLabels -Session '' -Ended "200:$sid"))
        Assert-Equal 'recorded' (Invoke-HcrHook -Payload (New-Payload 'UserPromptSubmit') -TerminalId 't1' -Ancestors @((New-Ancestor 150 'bash.exe'), (New-Ancestor 201 'claude.exe')) -ProjectDir $projectDir) 'new Claude'
        # A nested Claude's quit mark does not stop the outer Claude.
        Set-FakeTerminals @(New-Terminal -Labels (Get-RecordedLabels -Session '' -Ended "200:$sid2"))
        Assert-Equal 'recorded' (Invoke-HcrHook -Payload (New-Payload 'UserPromptSubmit') -TerminalId 't1' -Ancestors $own -ProjectDir $projectDir) 'outer Claude'
    }
    Test-Case 'a save that races the quit is undone, and keeps the quit mark' {
        Set-FakeTerminals @(New-Terminal)
        $env:HCR_FAKE_HC_INJECT = "$($script:HcrEndedKey)=200:$sid"
        try {
            Assert-Equal 'ended' (Invoke-HcrHook -Payload (New-Payload 'UserPromptSubmit') -TerminalId 't1' -Ancestors $own -ProjectDir $projectDir) 'result'
        } finally { Remove-Item Env:HCR_FAKE_HC_INJECT }
        Assert-Equal $null (Get-SavedLabels).Session 'undone'
        Assert-Equal "200:$sid" (Get-SavedLabels).Ended 'mark kept'
    }
    Test-Case 'a recorded session gets a time stamp' {
        Set-FakeTerminals @(New-Terminal)
        [void](Invoke-HcrHook -Payload (New-Payload 'UserPromptSubmit') -TerminalId 't1' -Ancestors $own -ProjectDir $projectDir)
        $at = ConvertTo-HcrNumber (Get-HcrLabel ([pscustomobject]@{ labels = (Get-FakeLabels) }) $script:HcrAtKey)
        Assert-True ([Math]::Abs((Get-HcrNow) - $at) -lt 60000) "time stamp ($at)"
    }
    Test-Case 'subagents and print mode are skipped' {
        Set-FakeTerminals @(New-Terminal)
        Assert-Equal 'subagent' (Invoke-HcrHook -Payload (New-Payload 'SessionStart' -AgentId 'a1') -TerminalId 't1' -Ancestors $own) 'subagent'
        Set-FakeTerminals @(New-Terminal -Argv @($claudeExe, '-p', 'hi'))
        Assert-Equal 'print-mode' (Invoke-HcrHook -Payload (New-Payload 'SessionStart') -TerminalId 't1' -Ancestors $own) 'print'
        Assert-Equal 0 (Get-LabelWrites) 'label writes'
    }
    Test-Case 'a resumed session clears the pending mark' {
        Set-FakeTerminals @(New-Terminal -Labels (Get-RecordedLabels -Pending '123'))
        Assert-Equal 'unchanged' (Invoke-HcrHook -Payload (New-Payload 'SessionStart') -TerminalId 't1' -Ancestors $own -ProjectDir $projectDir) 'result'
        Assert-Equal 1 (Get-LabelWrites) 'one write: the pending mark'
        Assert-Equal $null (Get-SavedLabels).Pending 'pending'
        Assert-Equal $sid (Get-SavedLabels).Session 'session'
    }
    Test-Case 'the pending mark is cleared even when the process check cannot pass' {
        Set-FakeTerminals @(New-Terminal -Labels (Get-RecordedLabels -Pending '123'))
        Assert-Equal 'unchanged' (Invoke-HcrHook -Payload (New-Payload 'SessionStart') -TerminalId 't1' -Ancestors $nested -ProjectDir $projectDir) 'result'
        Assert-Equal $null (Get-SavedLabels).Pending 'pending'
        Assert-Equal $sid (Get-SavedLabels).Session 'session'
    }
    $coreState = Join-Path $env:XDG_STATE_HOME 'herdr-core\test'
    New-Item -ItemType Directory -Path $coreState -Force | Out-Null
    function Set-CoreState {
        # herdr-core's terminals.json, with an OSC 7577 report in terminal t1 when -Argv is given.
        param([string[]]$Argv, [string]$Address = 't1')
        $words = [ordered]@{}
        if ($Argv) {
            $words['200'] = [ordered]@{ time = 1; offset = 0; record = [ordered]@{
                    owner = @{ pid = 200; start = 1 }; ancestors = @(@{ pid = 100; start = 1 }); argv = $Argv
                    reported_cwd = 'C:/p'; owner_cwd = $null; gone_since = $null } }
        }
        $state = [ordered]@{ next_id = 2; terminals = [ordered]@{
                '1' = [ordered]@{ address = $Address; labels = @{}; resume = [ordered]@{ token = 'secret'; words = $words; launch = $null; rearmed = $false } } } }
        ConvertTo-Json -InputObject $state -Depth 10 | Set-Content -LiteralPath (Join-Path $coreState 'terminals.json') -Encoding UTF8
    }
    $nativeSeen = Join-Path $env:LOCALAPPDATA 'herdr-claude-resume\native-seen'

    Test-Case 'finds herdr-core''s own resume report for the session' {
        Assert-Equal (Join-Path $env:XDG_STATE_HOME 'herdr-core\test') (Get-HcrCoreStateDir) 'state folder'
        Set-CoreState -Argv @('claude', '--resume', $sid)
        Assert-True (Test-HcrNativeReport -TerminalId 't1' -SessionId $sid) 'reported'
        Assert-True (-not (Test-HcrNativeReport -TerminalId 't2' -SessionId $sid)) 'other terminal'
        Assert-True (-not (Test-HcrNativeReport -TerminalId 't1' -SessionId $sid2)) 'other session'
        Set-CoreState -Argv @('claude')
        Assert-True (-not (Test-HcrNativeReport -TerminalId 't1' -SessionId $sid)) 'a report without the session'
        Set-CoreState
        Assert-True (-not (Test-HcrNativeReport -TerminalId 't1' -SessionId $sid)) 'no report'
        Set-Content -LiteralPath (Join-Path $coreState 'terminals.json') -Value ('{"terminals": "ancestors ' + $sid)
        Assert-True (-not (Test-HcrNativeReport -TerminalId 't1' -SessionId $sid)) 'broken file'
        Remove-Item -LiteralPath (Join-Path $coreState 'terminals.json')
        Assert-True (-not (Test-HcrNativeReport -TerminalId 't1' -SessionId $sid)) 'no file'
    }
    Test-Case 'when Claude reports OSC 7577 itself, the hook steps aside and notes it' {
        Set-CoreState -Argv @('claude', '--resume', $sid)
        Set-FakeTerminals @(New-Terminal -Labels (Get-RecordedLabels))
        try {
            Assert-Equal 'native' (Invoke-HcrHook -Payload (New-Payload 'UserPromptSubmit') -TerminalId 't1' -Ancestors $own -ProjectDir $projectDir) 'result'
            Assert-Equal $null (Get-SavedLabels).Session 'own record removed'
            Assert-True (Test-Path -LiteralPath $nativeSeen) 'noted'
            # A Claude started inside the terminal's Claude reports for its own session.
            Set-CoreState -Argv @('claude', '--resume', $sid2)
            Set-FakeTerminals @(New-Terminal -Labels (Get-RecordedLabels))
            Assert-Equal 'native' (Invoke-HcrHook -Payload (New-Payload 'UserPromptSubmit' -Session $sid2) -TerminalId 't1' -Ancestors $nested -ProjectDir $projectDir) 'nested'
            Assert-Equal $sid (Get-SavedLabels).Session 'outer record kept'
        } finally {
            Remove-Item -LiteralPath (Join-Path $coreState 'terminals.json') -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $nativeSeen -ErrorAction SilentlyContinue
        }
    }
    Test-Case 'no terminal, no foreground program, bad input' {
        Set-FakeTerminals @(New-Terminal -Argv @())
        Assert-Equal 'no-terminal' (Invoke-HcrHook -Payload (New-Payload 'SessionStart') -TerminalId 't9' -Ancestors $own) 'terminal'
        Assert-Equal 'no-foreground' (Invoke-HcrHook -Payload (New-Payload 'SessionStart') -TerminalId 't1' -Ancestors $own) 'foreground'
        Assert-Equal 'no-session' (Invoke-HcrHook -Payload (New-Payload 'SessionStart' -Session '') -TerminalId 't1' -Ancestors $own) 'session'
    }

    Write-Host 'Resume' -ForegroundColor Cyan
    $fakeClaude = Join-Path $PSScriptRoot 'fake-claude.ps1'
    $bypassLabel = ConvertTo-HcrArgsLabel @('--dangerously-skip-permissions', '--model', 'opus')
    $shellOnly = @('C:\WINDOWS\System32\WindowsPowerShell\v1.0\powershell.exe', '-NoExit')

    Test-Case 'only the terminal''s own shell resumes, and only with a record' {
        Set-FakeTerminals @(New-Terminal -Argv $shellOnly -Labels (Get-RecordedLabels))
        Assert-Equal $null (Get-HcrResumePlan -TerminalId 't1' -ShellPid 999 -ClaudePath $fakeClaude -StaggerMs 0) 'nested shell'
        Set-FakeTerminals @(New-Terminal -Argv $shellOnly)
        Assert-Equal $null (Get-HcrResumePlan -TerminalId 't1' -ShellPid 100 -ClaudePath $fakeClaude -StaggerMs 0) 'no record'
    }
    Test-Case 'plans claude --resume with the saved flags and marks it pending' {
        Set-FakeTerminals @(New-Terminal -Argv $shellOnly -Labels (Get-RecordedLabels -ArgsLabel $bypassLabel))
        $plan = Get-HcrResumePlan -TerminalId 't1' -ShellPid 100 -ClaudePath $fakeClaude -StaggerMs 0 6>$null
        Assert-Equal @('--resume', $sid, '--model', 'opus') @($plan.Arguments) 'arguments'
        Assert-Equal $projectDir $plan.Cwd 'folder'
        Assert-True (Get-SavedLabels).Pending 'pending set'
    }
    Test-Case 'keeps bypass flags when asked' {
        Set-FakeTerminals @(New-Terminal -Argv $shellOnly -Labels (Get-RecordedLabels -ArgsLabel $bypassLabel))
        $plan = Get-HcrResumePlan -TerminalId 't1' -ShellPid 100 -ClaudePath $fakeClaude -StaggerMs 0 -KeepBypass 6>$null
        Assert-Equal @('--resume', $sid, '--dangerously-skip-permissions', '--model', 'opus') @($plan.Arguments) 'arguments'
    }
    Test-Case 'a saved session id that is not an id is never put on the command line' {
        Set-FakeTerminals @(New-Terminal -Argv $shellOnly -Labels (Get-RecordedLabels -Session 'abcdefgh" --dangerously-skip-permissions "x'))
        Assert-Equal $null (Get-HcrResumePlan -TerminalId 't1' -ShellPid 100 -ClaudePath $fakeClaude -StaggerMs 0 6>$null) 'plan'
        Assert-Equal $null (Get-SavedLabels).Session 'dropped'
    }
    Test-Case 'saved flags go through the allowlist again' {
        $forged = ConvertTo-HcrArgsLabel @('--model', 'opus', 'do something unattended', '--dangerously-skip-permissions')
        Set-FakeTerminals @(New-Terminal -Argv $shellOnly -Labels (Get-RecordedLabels -ArgsLabel $forged))
        $plan = Get-HcrResumePlan -TerminalId 't1' -ShellPid 100 -ClaudePath $fakeClaude -StaggerMs 0 -KeepBypass 6>$null
        Assert-Equal @('--resume', $sid, '--model', 'opus') @($plan.Arguments) 'prompt and later words left out'
        $forged = ConvertTo-HcrArgsLabel @('-p', 'hi')
        Set-FakeTerminals @(New-Terminal -Argv $shellOnly -Labels (Get-RecordedLabels -ArgsLabel $forged))
        $plan = Get-HcrResumePlan -TerminalId 't1' -ShellPid 100 -ClaudePath $fakeClaude -StaggerMs 0 6>$null
        Assert-Equal @('--resume', $sid) @($plan.Arguments) 'print mode left out'
    }
    Test-Case 'a resume that never started is not tried again' {
        Set-FakeTerminals @(New-Terminal -Argv $shellOnly -Labels (Get-RecordedLabels -Pending '123'))
        Assert-Equal $null (Get-HcrResumePlan -TerminalId 't1' -ShellPid 100 -ClaudePath $fakeClaude -StaggerMs 0 6>$null) 'plan'
        Assert-Equal $null (Get-SavedLabels).Session 'cleared'
    }
    Test-Case 'the same session in two terminals resumes only in the older one' {
        Set-FakeTerminals @(
            (New-Terminal -Address 't1' -ShellPid 100 -Created 2000 -Argv $shellOnly -Labels (Get-RecordedLabels)),
            (New-Terminal -Address 't2' -ShellPid 101 -Created 1000 -Argv $shellOnly -Labels (Get-RecordedLabels)))
        Assert-Equal $null (Get-HcrResumePlan -TerminalId 't1' -ShellPid 100 -ClaudePath $fakeClaude -StaggerMs 0 6>$null) 'younger'
        Assert-Equal $null (Get-SavedLabels 't1').Session 'younger cleared'
        $plan = Get-HcrResumePlan -TerminalId 't2' -ShellPid 101 -ClaudePath $fakeClaude -StaggerMs 0 6>$null
        Assert-True $plan 'older resumes'
    }
    Test-Case 'the terminal that took the session last wins over the older one' {
        Set-FakeTerminals @(
            (New-Terminal -Address 't1' -ShellPid 100 -Created 1000 -Argv $shellOnly -Labels (Get-RecordedLabels -At '5000')),
            (New-Terminal -Address 't2' -ShellPid 101 -Created 2000 -Argv $shellOnly -Labels (Get-RecordedLabels -At '9000')))
        Assert-Equal $null (Get-HcrResumePlan -TerminalId 't1' -ShellPid 100 -ClaudePath $fakeClaude -StaggerMs 0 6>$null) 'older record'
        Assert-True (Get-HcrResumePlan -TerminalId 't2' -ShellPid 101 -ClaudePath $fakeClaude -StaggerMs 0 6>$null) 'newer record resumes'
    }
    Test-Case 'a terminal that is not live does not take the session' {
        Set-FakeTerminals @(
            (New-Terminal -Address 't1' -ShellPid 100 -Created 2000 -Argv $shellOnly -Labels (Get-RecordedLabels)),
            (New-Terminal -Address 't2' -ShellPid 101 -Created 1000 -Argv $shellOnly -Labels (Get-RecordedLabels) -State 'parked'))
        Assert-True (Get-HcrResumePlan -TerminalId 't1' -ShellPid 100 -ClaudePath $fakeClaude -StaggerMs 0 6>$null) 'live one resumes'
    }
    Test-Case 'a session already running in another terminal is not resumed again' {
        Set-FakeTerminals @(
            (New-Terminal -Address 't1' -ShellPid 100 -Created 1000 -Argv $shellOnly -Labels (Get-RecordedLabels)),
            (New-Terminal -Address 't2' -ShellPid 101 -Created 2000 -Argv @($claudeExe, '--resume', $sid) -Labels (Get-RecordedLabels)))
        Assert-Equal $null (Get-HcrResumePlan -TerminalId 't1' -ShellPid 100 -ClaudePath $fakeClaude -StaggerMs 0 6>$null) 'plan'
    }
    Test-Case 'a session whose folder is gone is dropped' {
        $labels = Get-RecordedLabels
        $labels[$script:HcrCwdKey] = Join-Path $tmp 'deleted-folder'
        Set-FakeTerminals @(New-Terminal -Argv $shellOnly -Labels $labels)
        Assert-Equal $null (Get-HcrResumePlan -TerminalId 't1' -ShellPid 100 -ClaudePath $fakeClaude -StaggerMs 0 6>$null) 'plan'
        Assert-Equal $null (Get-SavedLabels).Session 'cleared'
    }
    Test-Case 'after Claude exits, a resume that never started is dropped' {
        Set-FakeTerminals @(New-Terminal -Argv $shellOnly -Labels (Get-RecordedLabels -Pending '123'))
        $plan = [pscustomobject]@{ TerminalId = 't1'; SessionId = $sid; Manual = 'x' }
        Assert-Equal 'did-not-start' (Complete-HcrResume -Plan $plan 6>$null) 'pending left'
        Assert-Equal $null (Get-SavedLabels).Session 'cleared'
        Set-FakeTerminals @(New-Terminal -Argv $shellOnly -Labels (Get-RecordedLabels))
        Assert-Equal 'ok' (Complete-HcrResume -Plan $plan) 'started'
        Assert-Equal $sid (Get-SavedLabels).Session 'kept'
    }
    Test-Case 'a Claude that ran for a while counts as started, even if its hook did not say so' {
        Set-FakeTerminals @(New-Terminal -Argv $shellOnly -Labels (Get-RecordedLabels -Pending '123'))
        $plan = [pscustomobject]@{ TerminalId = 't1'; SessionId = $sid; Manual = 'x'; StartedAt = (Get-HcrNow) - 60000 }
        Assert-Equal 'ok' (Complete-HcrResume -Plan $plan 6>$null) 'result'
        Assert-Equal $sid (Get-SavedLabels).Session 'kept'
        Assert-Equal $null (Get-SavedLabels).Pending 'pending cleared'
    }
    Test-Case 'stagger spaces two starts' {
        $saved = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = $tmp
        try {
            Wait-HcrStagger -Milliseconds 400
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            Wait-HcrStagger -Milliseconds 400
            Assert-True ($sw.ElapsedMilliseconds -ge 300) "waited ($($sw.ElapsedMilliseconds) ms)"
        } finally { $env:LOCALAPPDATA = $saved }
    }
    Test-Case 'resume.ps1 runs claude in the saved folder, as the profile would' {
        $bin = Join-Path $tmp 'bin'
        New-Item -ItemType Directory -Path $bin -Force | Out-Null
        Copy-Item -LiteralPath $fakeClaude -Destination (Join-Path $bin 'claude.ps1')
        Set-FakeTerminals @(New-Terminal -ShellPid $PID -Argv $shellOnly -Labels (Get-RecordedLabels -ArgsLabel $opusLabel))
        $here = Get-Location
        try {
            # Only the fake claude: a real one must never start from a test.
            $env:PATH = $bin + ';' + (Join-Path $env:SystemRoot 'System32')
            $env:HC_TERMINAL_ID = 't1'
            $env:HERDR_CLAUDE_RESUME_STAGGER_MS = '0'
            $env:HCR_FAKE_CLAUDE_STARTS = '1'
            # Inherited variables must not stop the terminal's own shell (see resume.ps1).
            $env:CLAUDECODE = '1'
            # A profile that stops on errors must not stop the resume.
            $ErrorActionPreference = 'Stop'
            $global:HerdrClaudeResumeRan = $false
            & (Join-Path $root 'src\resume.ps1') 6>$null
            # ReadAllLines, not Get-Content: its strings carry provider properties that
            # make ConvertTo-Json (in Assert-Equal) crawl in Windows PowerShell.
            $log = @([System.IO.File]::ReadAllLines($env:HCR_FAKE_CLAUDE_LOG))
            Assert-Equal $projectDir $log[0] 'folder'
            Assert-Equal @('--resume', $sid, '--model', 'opus') @($log[1..($log.Count - 1)]) 'arguments'
            Assert-Equal $sid (Get-SavedLabels).Session 'still saved'
            Assert-Equal $null (Get-SavedLabels).Pending 'pending cleared by SessionStart'

            Remove-Item -LiteralPath $env:HCR_FAKE_CLAUDE_LOG
            & (Join-Path $root 'src\resume.ps1') 6>$null
            Assert-True (-not (Test-Path -LiteralPath $env:HCR_FAKE_CLAUDE_LOG)) 'running the profile again does nothing'

            $global:HerdrClaudeResumeRan = $false
            Set-FakeTerminals @(New-Terminal -ShellPid ($PID + 1) -Argv $shellOnly -Labels (Get-RecordedLabels))
            & (Join-Path $root 'src\resume.ps1') 6>$null
            Assert-True (-not (Test-Path -LiteralPath $env:HCR_FAKE_CLAUDE_LOG)) 'a shell that is not the terminal''s own does nothing'

            $global:HerdrClaudeResumeRan = $false
            $env:HERDR_CLAUDE_RESUME = 'off'
            Set-FakeTerminals @(New-Terminal -ShellPid $PID -Argv $shellOnly -Labels (Get-RecordedLabels))
            & (Join-Path $root 'src\resume.ps1') 6>$null
            Assert-True (-not (Test-Path -LiteralPath $env:HCR_FAKE_CLAUDE_LOG)) 'HERDR_CLAUDE_RESUME=off does nothing'
        } finally {
            Remove-Variable -Name HerdrClaudeResumeRan -Scope Global -ErrorAction SilentlyContinue
            Remove-Item Env:HERDR_CLAUDE_RESUME -ErrorAction SilentlyContinue
            Set-Location $here
            Remove-Item Env:HCR_FAKE_CLAUDE_STARTS -ErrorAction SilentlyContinue
            $env:PATH = $savedEnv['PATH']
        }
    }

    Test-Case 'hook.ps1 prints nothing, and when off still removes a session you quit' {
        $shell = (Get-Process -Id $PID).Path
        $hook = Join-Path $root 'src\hook.ps1'
        $env:HC_TERMINAL_ID = 't1'
        $env:HERDR_CLAUDE_RESUME = 'off'
        try {
            Set-FakeTerminals @(New-Terminal -Labels (Get-RecordedLabels))
            $out = (New-Payload 'UserPromptSubmit' -Session $sid2 | ConvertTo-Json -Compress) | & $shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $hook
            Assert-Equal 0 $LASTEXITCODE 'exit code'
            Assert-Equal '' ((@($out) -join '').Trim()) 'stdout'
            Assert-Equal $sid (Get-SavedLabels).Session 'off: prompt saves nothing'
            $out = (New-Payload 'SessionEnd' -Reason 'prompt_input_exit' | ConvertTo-Json -Compress) | & $shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $hook
            Assert-Equal '' ((@($out) -join '').Trim()) 'stdout'
            Assert-Equal $null (Get-SavedLabels).Session 'off: quit still clears'
        } finally {
            Remove-Item Env:HERDR_CLAUDE_RESUME -ErrorAction SilentlyContinue
            Remove-Item Env:HC_TERMINAL_ID -ErrorAction SilentlyContinue
        }
    }

    Test-Case 'resume.ps1 steps aside while herdr restores a program, and says once a day that it can go' {
        $shell = (Get-Process -Id $PID).Path
        $resume = Join-Path $root 'src\resume.ps1'
        $bin = Join-Path $tmp 'bin'
        New-Item -ItemType Directory -Path $bin -Force | Out-Null
        Copy-Item -LiteralPath $fakeClaude -Destination (Join-Path $bin 'claude.ps1') -Force
        # The child shell makes itself the terminal's own program, then runs the profile script.
        $prep = '$s = Get-Content -Raw -LiteralPath $env:HCR_FAKE_HC_STATE | ConvertFrom-Json; $s.terminals[0].pid = $PID; ' +
            'ConvertTo-Json -InputObject $s -Depth 20 | Set-Content -LiteralPath $env:HCR_FAKE_HC_STATE -Encoding UTF8; ' +
            "& '$resume'"
        $runChild = {
            param([string]$Command)
            Remove-Item -LiteralPath $env:HCR_FAKE_CLAUDE_LOG -ErrorAction SilentlyContinue
            Set-FakeTerminals @(New-Terminal -Argv $shellOnly -Labels (Get-RecordedLabels))
            $out = & $shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command $Command
            return [pscustomobject]@{ Output = ((@($out) -join "`n")); Resumed = (Test-Path -LiteralPath $env:HCR_FAKE_CLAUDE_LOG) }
        }
        $env:PATH = $bin + ';' + (Join-Path $env:SystemRoot 'System32')
        $env:HC_TERMINAL_ID = 't1'
        $env:HERDR_CLAUDE_RESUME_STAGGER_MS = '0'
        $env:HCR_FAKE_CLAUDE_STARTS = '1'
        try {
            Assert-True (& $runChild $prep).Resumed 'a plain recovered shell resumes'
            # herdr's own restore: powershell -NoExit -Command "...; & 'hc.exe' __resume '<file>'"
            Assert-True (-not (& $runChild ($prep + "; # & 'hc.exe' __resume 'resume-4-x.json'")).Resumed) 'steps aside for herdr''s own restore'

            New-Item -ItemType Directory -Path (Split-Path -Parent $nativeSeen) -Force | Out-Null
            Set-Content -LiteralPath $nativeSeen -Value 'seen'
            $first = & $runChild $prep
            Assert-True ($first.Output -match 'no longer needed') "notice shown: $($first.Output)"
            Assert-True ($first.Output -match 'uninstall\.ps1') 'with the uninstall command'
            Assert-True ($first.Resumed) 'still resumes'
            Assert-True (-not ((& $runChild $prep).Output -match 'no longer needed')) 'once a day'
        } finally {
            Remove-Item -LiteralPath (Split-Path -Parent $nativeSeen) -Recurse -ErrorAction SilentlyContinue
            Remove-Item Env:HC_TERMINAL_ID, Env:HCR_FAKE_CLAUDE_STARTS -ErrorAction SilentlyContinue
            $env:PATH = $savedEnv['PATH']
        }
    }

    Write-Host 'Install helpers' -ForegroundColor Cyan
    $hookCommand = Get-HcrHookCommand -InstallDir 'C:\Users\some one\.claude\hooks\herdr-claude-resume'
    $existing = @'
{"model":"opus","permissions":{"allow":["Bash(git log:*)","Bash(a && b > c)"],"deny":[]},"env":{},
 "hooks":{"SessionStart":[{"matcher":"^(startup|resume)$","hooks":[{"type":"command","command":"powershell -File \"C:\\x\\herdr-agent-state.ps1\" session","timeout":10}]}]},
 "statusLine":{"type":"command","command":"echo '<hi>'"}}
'@

    Test-Case 'hook command uses forward slashes and quotes the path' {
        Assert-Equal 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "C:/Users/some one/.claude/hooks/herdr-claude-resume/hook.ps1"' $hookCommand 'command'
    }
    Test-Case 'formatted JSON parses back to the same data, without \u0026 escapes' {
        $obj = ConvertFrom-Json -InputObject $existing
        $text = Format-HcrJson (ConvertTo-Json -InputObject $obj -Depth 100 -Compress)
        Assert-Equal (ConvertTo-Json -InputObject $obj -Depth 100 -Compress) (ConvertTo-Json -InputObject (ConvertFrom-Json -InputObject $text) -Depth 100 -Compress) 'data'
        Assert-True ($text.Contains('Bash(a && b > c)')) 'ampersand and > kept as text'
        Assert-True ($text.Contains("echo '<hi>'")) 'quote and < kept as text'
        Assert-True ($text.Contains('"deny": []') -and $text.Contains('"env": {}')) 'empty containers'
    }
    Test-Case 'adding hooks keeps everything else and is idempotent' {
        $settings = ConvertFrom-Json -InputObject $existing
        Add-HcrHooks -Settings $settings -HookCommand $hookCommand
        $once = ConvertTo-Json -InputObject $settings -Depth 100 -Compress
        Add-HcrHooks -Settings $settings -HookCommand $hookCommand
        Assert-Equal $once (ConvertTo-Json -InputObject $settings -Depth 100 -Compress) 'second install'
        Assert-Equal 2 @($settings.hooks.SessionStart).Count 'SessionStart groups'
        Assert-True ($settings.hooks.SessionStart[0].hooks[0].command -match 'herdr-agent-state') 'other hook kept'
        Assert-Equal $true $settings.hooks.SessionStart[1].hooks[0].async 'async'
        Assert-Equal 'prompt_input_exit|logout' $settings.hooks.SessionEnd[0].matcher 'SessionEnd matcher'
        Assert-Equal 15 $settings.hooks.SessionEnd[0].hooks[0].timeout 'SessionEnd timeout'
        Assert-Equal 'opus' $settings.model 'model'
        Assert-True (Test-HcrHooksInstalled $settings) 'installed'
    }
    Test-Case 'removing hooks restores the original settings' {
        $settings = ConvertFrom-Json -InputObject $existing
        $original = ConvertTo-Json -InputObject $settings -Depth 100 -Compress
        Add-HcrHooks -Settings $settings -HookCommand $hookCommand
        Assert-True (Remove-HcrHooks -Settings $settings) 'changed'
        Assert-Equal $original (ConvertTo-Json -InputObject $settings -Depth 100 -Compress) 'settings'
        Assert-True (-not (Remove-HcrHooks -Settings $settings)) 'nothing left to remove'
    }
    Test-Case 'install and uninstall on a settings.json that has no hooks' {
        $path = Join-Path $tmp 'settings.json'
        Set-Content -LiteralPath $path -Value '{"model":"opus"}'
        $settings = Read-HcrSettings $path
        Add-HcrHooks -Settings $settings -HookCommand $hookCommand
        Write-HcrSettings -Path $path -Settings $settings
        $bytes = [System.IO.File]::ReadAllBytes($path)
        Assert-True ($bytes[0] -eq [byte][char]'{') 'no BOM'
        $settings = Read-HcrSettings $path
        Assert-True (Remove-HcrHooks -Settings $settings) 'removed'
        Assert-Equal '{"model":"opus"}' (ConvertTo-Json -InputObject $settings -Compress) 'back to the original'
        Assert-Equal '{}' (ConvertTo-Json -InputObject (Read-HcrSettings (Join-Path $tmp 'none.json')) -Compress) 'missing file'
    }
    Test-Case 'invalid settings.json is refused' {
        $path = Join-Path $tmp 'bad.json'
        Set-Content -LiteralPath $path -Value '{"model": '
        $threw = $false
        try { [void](Read-HcrSettings $path) } catch { $threw = $true }
        Assert-True $threw 'throws'
    }
    Test-Case 'profile block: added once, at the end, removed cleanly' {
        $path = Join-Path $tmp 'profiles\Microsoft.PowerShell_profile.ps1'
        $block = Get-HcrProfileBlock -ResumeScript "C:\Users\o'neil\.claude\hooks\herdr-claude-resume\resume.ps1"
        Assert-True ($block.Contains("'C:\Users\o''neil\.claude\hooks\herdr-claude-resume\resume.ps1'")) 'quote escaped'
        Set-HcrProfileBlock -ProfilePath $path -Block $block
        Set-HcrProfileBlock -ProfilePath $path -Block $block
        $text = [System.IO.File]::ReadAllText($path)
        Assert-Equal 1 ([regex]::Matches($text, [regex]::Escape($script:HcrBlockStart))).Count 'one block'
        Assert-True (Remove-HcrProfileBlock -ProfilePath $path) 'removed'
        Assert-Equal '' ([System.IO.File]::ReadAllText($path)) 'empty again'
    }
    Test-Case 'profile block keeps existing content and the file encoding' {
        $path = Join-Path $tmp 'utf16-profile.ps1'
        $content = "Set-Alias ll Get-ChildItem`r`n# caf" + [char]0xE9 + "`r`n"
        [System.IO.File]::WriteAllText($path, $content, (New-Object System.Text.UnicodeEncoding($false, $true)))
        Set-HcrProfileBlock -ProfilePath $path -Block (Get-HcrProfileBlock -ResumeScript 'C:\r.ps1')
        $bytes = [System.IO.File]::ReadAllBytes($path)
        Assert-True ($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) 'still UTF-16'
        $text = (Read-HcrTextFile $path).Text
        Assert-True ($text.StartsWith($content)) 'old content first'
        Assert-True ($text.TrimEnd().EndsWith($script:HcrBlockEnd)) 'block last'
        [void](Remove-HcrProfileBlock -ProfilePath $path)
        Assert-Equal $content (Read-HcrTextFile $path).Text 'restored'

        $path = Join-Path $tmp 'ansi-profile.ps1'
        $ansi = [byte[]](0x23, 0x20, 0x63, 0x61, 0x66, 0xE9, 0x0D, 0x0A)   # "# cafe" with an ANSI e-acute
        [System.IO.File]::WriteAllBytes($path, $ansi)
        Set-HcrProfileBlock -ProfilePath $path -Block (Get-HcrProfileBlock -ResumeScript 'C:\r.ps1')
        [void](Remove-HcrProfileBlock -ProfilePath $path)
        Assert-Equal ([Convert]::ToBase64String($ansi)) ([Convert]::ToBase64String([System.IO.File]::ReadAllBytes($path))) 'bytes unchanged'
    }
    Test-Case 'the profile block names its script in ASCII, whatever the user name' {
        $underHome = Join-Path $env:USERPROFILE '.claude\hooks\herdr-claude-resume\resume.ps1'
        $accented = 'C:\Users\Jos' + [char]0xE9 + [char]0x141 + '\.claude\hooks\herdr-claude-resume\resume.ps1'
        foreach ($path in @($underHome, $accented, "C:\it's\resume.ps1")) {
            $expr = Get-HcrPathExpression $path
            Assert-True ($expr -match '^[\x20-\x7E]*$') "ASCII: $expr"
            Assert-Equal $path (Invoke-Expression $expr) "evaluates to $path"
        }
        Assert-True ((Get-HcrPathExpression $underHome).StartsWith('(Join-Path $env:USERPROFILE')) 'readable under the user folder'
        Assert-True ((Get-HcrProfileBlock -ResumeScript $accented) -match '^[\x00-\x7F]*$') 'block is ASCII'
    }
    Test-Case 'a new profile is UTF-8 with a BOM' {
        $path = Join-Path $tmp 'new-profile\Microsoft.PowerShell_profile.ps1'
        Set-HcrProfileBlock -ProfilePath $path -Block (Get-HcrProfileBlock -ResumeScript 'C:\r.ps1')
        $bytes = [System.IO.File]::ReadAllBytes($path)
        Assert-True ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) 'BOM'
    }
    Test-Case 'a profile with a broken block is not changed' {
        $path = Join-Path $tmp 'broken-profile.ps1'
        $content = "$($script:HcrBlockStart)`r`nfunction Important { 'keep me' }`r`n"
        [System.IO.File]::WriteAllText($path, $content)
        foreach ($action in @(
                { Assert-HcrProfileReadable -ProfilePath $path },
                { Set-HcrProfileBlock -ProfilePath $path -Block (Get-HcrProfileBlock -ResumeScript 'C:\r.ps1') },
                { [void](Remove-HcrProfileBlock -ProfilePath $path) })) {
            $threw = $false
            try { & $action } catch { $threw = $true }
            Assert-True $threw "refused: $action"
        }
        Assert-Equal $content ([System.IO.File]::ReadAllText($path)) 'unchanged'
        Assert-True (Test-HcrBlockMarkers ("a`r`n" + (Get-HcrProfileBlock -ResumeScript 'C:\r.ps1') + "`r`nb")) 'a whole block is fine'
    }
    Test-Case 'uninstall can back up the profile it changes' {
        $dir = Join-Path $tmp 'backup-profile'
        $path = Join-Path $dir 'p.ps1'
        Set-HcrProfileBlock -ProfilePath $path -Block (Get-HcrProfileBlock -ResumeScript 'C:\r.ps1')
        Assert-True (Remove-HcrProfileBlock -ProfilePath $path -Backup) 'removed'
        Assert-Equal 1 @(Get-ChildItem -LiteralPath $dir -Filter '*.bak').Count 'one backup'
    }
    Test-Case 'profile paths are where PowerShell looks for them' {
        $paths = @(Get-HcrProfilePaths)
        Assert-True ($paths[0] -like '*\WindowsPowerShell\Microsoft.PowerShell_profile.ps1') "Windows PowerShell first: $($paths[0])"
        Assert-True ($paths -contains $PROFILE.CurrentUserCurrentHost) "includes this shell's profile ($($PROFILE.CurrentUserCurrentHost))"
    }
    Test-Case 'the Claude config folder is always a full path' {
        $env:CLAUDE_CONFIG_DIR = $null
        Assert-Equal (Join-Path $HOME '.claude') (Get-HcrConfigDir '') 'default'
        Assert-Equal (Join-Path $HOME 'claude-alt') (Get-HcrConfigDir '~\claude-alt') 'tilde'
        Assert-Equal 'D:\cfg' (Get-HcrConfigDir 'D:\cfg\') 'full path, trailing slash'
        Assert-Equal (Join-Path (Get-Location).ProviderPath 'rel\cfg') (Get-HcrConfigDir 'rel\cfg') 'relative'
        $env:CLAUDE_CONFIG_DIR = '~/from-env'
        Assert-Equal (Join-Path $HOME 'from-env') (Get-HcrConfigDir '') 'from CLAUDE_CONFIG_DIR'
        $env:CLAUDE_CONFIG_DIR = $null
    }

    Write-Host 'Files' -ForegroundColor Cyan
    Test-Case 'every script is ASCII (Windows PowerShell reads BOM-less scripts as ANSI)' {
        $files = @(Get-ChildItem -LiteralPath $root -Recurse -Filter '*.ps1' | Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' })
        Assert-True ($files.Count -ge 9) "found the scripts ($($files.Count))"
        foreach ($file in $files) {
            $bad = @([System.IO.File]::ReadAllBytes($file.FullName) | Where-Object { $_ -gt 127 })
            Assert-True ($bad.Count -eq 0) "$($file.Name) is ASCII"
        }
    }
    Test-Case 'every script parses' {
        foreach ($file in @(Get-ChildItem -LiteralPath $root -Recurse -Filter '*.ps1' | Where-Object { $_.FullName -notmatch '[\\/]\.git[\\/]' })) {
            $tokens = $null
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
            Assert-True (@($errors).Count -eq 0) "$($file.Name) parses: $(@($errors) -join '; ')"
        }
    }
} finally {
    foreach ($name in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $savedEnv[$name]) }
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($script:failed -gt 0) {
    Write-Host "$script:failed failed, $script:passed passed" -ForegroundColor Red
    exit 1
}
Write-Host "all $script:passed passed" -ForegroundColor Green
exit 0
