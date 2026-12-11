# herdr-claude-resume: shared logic for the hook, the profile script and the status script.
#
# Works in Windows PowerShell 5.1 and PowerShell 7.
# Keep this file ASCII-only: Windows PowerShell reads a script without a BOM in the
# system code page.

# The record lives on the herdr terminal itself, as labels. herdr-core deletes a
# terminal's labels with the terminal, so a closed pane leaves nothing behind.
$script:HcrSessionKey = 'claude-resume.session'   # Claude session id
$script:HcrCwdKey = 'claude-resume.cwd'           # folder the session belongs to
$script:HcrArgsKey = 'claude-resume.args'         # launch flags to repeat (base64 of a JSON array)
$script:HcrAtKey = 'claude-resume.at'             # when this terminal took the session (Unix ms)
$script:HcrPendingKey = 'claude-resume.pending'   # set while a resume is starting (loop guard)
$script:HcrEndedKey = 'claude-resume.ended'       # <Claude PID>:<session id> the user quit here
$script:HcrAllKeys = @($script:HcrSessionKey, $script:HcrCwdKey, $script:HcrArgsKey, $script:HcrAtKey,
    $script:HcrPendingKey, $script:HcrEndedKey)

# Launch flags. Anything not listed stops the reading: it may be a prompt, or a flag
# whose value this script cannot tell apart from the next word.
$script:HcrPlainFlags = @('--chrome', '--no-chrome', '--ide', '--verbose', '--strict-mcp-config',
    '--dangerously-skip-permissions', '--allow-dangerously-skip-permissions')
$script:HcrValueFlags = @('--model', '--permission-mode', '--agent', '--effort', '--setting-sources', '--fallback-model')
$script:HcrPathFlags = @('--settings', '--plugin-dir', '--mcp-config', '--add-dir')
# Of those, these take several values. A further value must be an existing folder
# (--add-dir) or file (--mcp-config); any other word is a prompt.
$script:HcrMultiPathFlags = @{ '--add-dir' = 'Container'; '--mcp-config' = 'Leaf' }
$script:HcrIgnoredFlags = @('-c', '--continue', '--fork-session')
# These pick or name a session, or debug one run: read past them and their value.
$script:HcrSkipValueFlags = @('-r', '--resume', '--session-id', '-n', '--name', '-w', '--worktree', '-d', '--debug')
$script:HcrPrintFlags = @('-p', '--print')

# What a Claude session id may look like. Checked when saving and again when resuming:
# the id goes on Claude's command line.
$script:HcrSessionPattern = '^[A-Za-z0-9-]{8,80}$'

# Programs Claude Code may put between itself and a hook it runs.
$script:HcrShellNames = @('bash.exe', 'sh.exe', 'dash.exe', 'cmd.exe', 'powershell.exe', 'pwsh.exe')

function Write-HcrNote {
    param([string]$Message)
    Write-Host "herdr-claude-resume: $Message" -ForegroundColor DarkCyan
}

function Write-HcrLog {
    # Appends one line to the debug log when HERDR_CLAUDE_RESUME_DEBUG is 1.
    param([string]$Message)
    if ($env:HERDR_CLAUDE_RESUME_DEBUG -ne '1' -or -not $env:LOCALAPPDATA) { return }
    try {
        $dir = Join-Path $env:LOCALAPPDATA 'herdr-claude-resume'
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $PID, $Message
        Add-Content -LiteralPath (Join-Path $dir 'debug.log') -Value $line -Encoding UTF8
    } catch { }
}

function Get-HcrNow {
    return [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
}

function Get-HcrHcPath {
    # The herdr app installs hc here. Checking it first is much faster than a PATH
    # search (Get-Command), which matters in a profile.
    if ($env:HERDR_CLAUDE_RESUME_HC) { return $env:HERDR_CLAUDE_RESUME_HC }
    if ($env:LOCALAPPDATA) {
        $default = Join-Path $env:LOCALAPPDATA 'Programs\herdr-core\hc.exe'
        if (Test-Path -LiteralPath $default) { return $default }
    }
    $cmd = Get-Command -Name 'hc.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return $null
}

function Invoke-HcrHc {
    # Runs hc and returns its output as one string, or $null when hc is missing or fails.
    param([Parameter(Mandatory = $true)][string[]]$Arguments)
    $hc = Get-HcrHcPath
    if (-not $hc) { return $null }
    $ErrorActionPreference = 'SilentlyContinue'
    # hc prints UTF-8; read it as UTF-8 so folder names outside ASCII survive.
    $savedEncoding = $null
    try {
        $savedEncoding = [Console]::OutputEncoding
        [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    } catch { $savedEncoding = $null }
    try {
        $global:LASTEXITCODE = 0
        $out = & $hc @Arguments 2>$null
        $code = $LASTEXITCODE
    } finally {
        if ($savedEncoding) { try { [Console]::OutputEncoding = $savedEncoding } catch { } }
    }
    if ($code -ne 0) { return $null }
    return (@($out) -join "`n")
}

function Get-HcrTerminal {
    param([Parameter(Mandatory = $true)][string]$Address)
    $json = Invoke-HcrHc -Arguments @('get', $Address, '--json')
    if (-not $json) { return $null }
    try { return (ConvertFrom-Json -InputObject $json) } catch { return $null }
}

function Get-HcrCoreStateDir {
    # herdr-core's own state folder, found the way herdr-core finds it:
    # XDG_STATE_HOME (else %LOCALAPPDATA%), then herdr-core\<HC_SESSION, else default>.
    $base = $env:XDG_STATE_HOME
    if (-not $base) { $base = $env:LOCALAPPDATA }
    if (-not $base) { return $null }
    $session = $env:HC_SESSION
    if (-not $session) { $session = 'default' }
    return (Join-Path (Join-Path $base 'herdr-core') $session)
}

function Test-HcrNativeReport {
    # True when herdr-core holds an OSC 7577 report for this session in this terminal:
    # Claude Code (or a plugin) has told herdr itself how to bring the session back.
    # hc does not show these reports, so this reads herdr-core's state file. It only
    # reads, never shows the file's contents, and counts anything unexpected as no.
    param([string]$TerminalId, [string]$SessionId, [string]$StateDir = (Get-HcrCoreStateDir))
    if (-not $StateDir -or -not $TerminalId -or -not $SessionId) { return $false }
    try {
        $text = [System.IO.File]::ReadAllText((Join-Path $StateDir 'terminals.json'))
        # Quick test before parsing: a report has an "ancestors" list, and names the session.
        if (-not $text.Contains('"ancestors"') -or -not $text.Contains($SessionId)) { return $false }
        $state = ConvertFrom-Json -InputObject $text
        $terminals = $state.terminals
        if ($terminals -isnot [array]) { $terminals = @($terminals.PSObject.Properties | ForEach-Object { $_.Value }) }
        foreach ($t in $terminals) {
            if (-not $t -or [string]$t.address -ne $TerminalId) { continue }
            if (-not $t.resume -or -not $t.resume.words) { return $false }
            foreach ($word in $t.resume.words.PSObject.Properties) {
                $record = $word.Value.record
                if ($record -and (@($record.argv) -contains $SessionId)) { return $true }
            }
            return $false
        }
    } catch { }
    return $false
}

function Get-HcrNativeSeenPath {
    # Exists once a Claude Code that reports OSC 7577 has been seen.
    if (-not $env:LOCALAPPDATA) { return $null }
    return (Join-Path $env:LOCALAPPDATA 'herdr-claude-resume\native-seen')
}

function Set-HcrNativeSeen {
    param([string]$Detail)
    $path = Get-HcrNativeSeenPath
    if (-not $path -or (Test-Path -LiteralPath $path)) { return }
    try {
        $dir = Split-Path -Parent $path
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        [System.IO.File]::WriteAllText($path, ('{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $Detail))
    } catch { }
}

function Get-HcrLabel {
    param($Terminal, [string]$Key)
    if (-not $Terminal -or -not $Terminal.labels) { return $null }
    $prop = $Terminal.labels.PSObject.Properties[$Key]
    if ($prop -and $prop.Value) { return [string]$prop.Value }
    return $null
}

function Set-HcrLabels {
    # Sets labels on a terminal in one call. An empty value removes that label.
    param(
        [Parameter(Mandatory = $true)][string]$Address,
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Labels
    )
    $pairs = @()
    foreach ($key in $Labels.Keys) {
        $value = $Labels[$key]
        if ($null -eq $value) { $value = '' }
        $pairs += ('{0}={1}' -f $key, $value)
    }
    if ($pairs.Count -eq 0) { return $true }
    $out = Invoke-HcrHc -Arguments (@('label', $Address) + $pairs + @('--json'))
    return ($null -ne $out)
}

function Clear-HcrLabels {
    # Removes the record.
    param([Parameter(Mandatory = $true)][string]$Address)
    $labels = [ordered]@{}
    foreach ($key in $script:HcrAllKeys) { $labels[$key] = '' }
    return (Set-HcrLabels -Address $Address -Labels $labels)
}

function ConvertTo-HcrNumber {
    param([string]$Value)
    $number = [int64]0
    if ($Value) { [void][int64]::TryParse($Value, [ref]$number) }
    return $number
}

function ConvertTo-HcrArgsLabel {
    # Base64 of a JSON array: Windows PowerShell 5.1 drops the double quotes inside
    # arguments it passes to programs, so JSON cannot go to hc as it is.
    param([string[]]$Words)
    if (-not $Words -or $Words.Count -eq 0) { return '' }
    $json = ConvertTo-Json -InputObject @($Words) -Compress
    return [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($json))
}

function ConvertFrom-HcrArgsLabel {
    param([string]$Value)
    if (-not $Value) { return @() }
    try {
        $json = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Value))
        $items = ConvertFrom-Json -InputObject $json
        $words = @()
        foreach ($item in $items) { $words += [string]$item }
        return $words
    } catch { return @() }
}

function Get-HcrNormalizedPath {
    # Full path without a trailing backslash (except a drive root). A quoted argument
    # that ends in a backslash breaks Windows command-line parsing.
    param([string]$Path)
    if (-not $Path) { return $null }
    $full = $Path
    try { $full = [System.IO.Path]::GetFullPath($Path) } catch { }
    if ($full.Length -gt 3) { $full = $full.TrimEnd([char[]]@('\', '/')) }
    return $full
}

function Test-HcrSafeValue {
    # A flag value is carried only if it passes through a Windows command line intact
    # and cannot be read as a flag of its own.
    param([string]$Value)
    if (-not $Value) { return $false }
    if ($Value.Contains('"')) { return $false }
    if ($Value.StartsWith('-')) { return $false }
    if ($Value.TrimStart().StartsWith('{')) { return $false }   # inline JSON settings
    # Windows PowerShell quotes a value with spaces; a backslash before that closing
    # quote would escape it.
    if ($Value.EndsWith('\') -and $Value -match '\s') { return $false }
    return $true
}

function Get-HcrLaunchInfo {
    # Reads the Claude command line that herdr reports for the terminal's foreground
    # program, and returns the launch flags worth repeating when it is resumed.
    param([string[]]$Argv)
    $info = [pscustomobject]@{ IsClaude = $false; Print = $false; Flags = @() }
    if (-not $Argv -or $Argv.Count -eq 0) { return $info }

    $start = -1
    for ($i = 0; $i -lt $Argv.Count; $i++) {
        $word = [string]$Argv[$i]
        if ($word -match '(^|[\\/])claude(\.exe|\.cmd|\.bat|\.ps1)?$' -or $word -match '[\\/]claude-code[\\/]cli\.m?js$') {
            $start = $i
            break
        }
    }
    if ($start -lt 0) { return $info }
    $info.IsClaude = $true

    for ($i = $start + 1; $i -lt $Argv.Count; $i++) {
        if ($script:HcrPrintFlags -ccontains [string]$Argv[$i]) { $info.Print = $true; return $info }
    }

    $flags = New-Object 'System.Collections.Generic.List[string]'
    $mode = ''
    $flag = ''
    $moreType = ''
    for ($i = $start + 1; $i -lt $Argv.Count; $i++) {
        $word = [string]$Argv[$i]
        if ($mode -eq 'value' -or $mode -eq 'path') {
            $value = $word
            if ($mode -eq 'path') { $value = Get-HcrNormalizedPath $word }
            if (Test-HcrSafeValue $value) { $flags.Add($flag); $flags.Add($value) }
            $mode = ''
            if ($script:HcrMultiPathFlags.ContainsKey($flag)) {
                $mode = 'more'
                $moreType = $script:HcrMultiPathFlags[$flag]
            }
            continue
        }
        if ($mode -eq 'more') {
            if (-not $word.StartsWith('-')) {
                if ((Test-HcrSafeValue $word) -and (Test-Path -LiteralPath $word -PathType $moreType)) {
                    $flags.Add((Get-HcrNormalizedPath $word))
                    continue
                }
                break
            }
            $mode = ''
        }
        if ($mode -eq 'skip') {
            $mode = ''
            if (-not $word.StartsWith('-')) { continue }
        }

        $name = $word
        $inline = $false
        if ($word -match '^(--[A-Za-z0-9-]+)=') { $name = $Matches[1]; $inline = $true }

        if (-not $inline -and $script:HcrPlainFlags -ccontains $name) { $flags.Add($word); continue }
        if ($script:HcrValueFlags -ccontains $name -or $script:HcrPathFlags -ccontains $name) {
            if ($inline) {
                if (Test-HcrSafeValue $word.Substring($name.Length + 1)) { $flags.Add($word) }
                continue
            }
            $flag = $word
            if ($script:HcrPathFlags -ccontains $name) { $mode = 'path' } else { $mode = 'value' }
            continue
        }
        if ($script:HcrIgnoredFlags -ccontains $name) { continue }
        if ($script:HcrSkipValueFlags -ccontains $name) {
            if (-not $inline) { $mode = 'skip' }
            continue
        }
        break
    }
    $info.Flags = $flags.ToArray()
    return $info
}

function Select-HcrResumeFlags {
    # Drops permission-bypass flags unless the user asked to keep them: a resumed
    # session starts with nobody watching.
    param([string[]]$Flags, [switch]$KeepBypass)
    if (-not $Flags) { return @() }
    if ($KeepBypass) { return $Flags }
    $out = New-Object 'System.Collections.Generic.List[string]'
    for ($i = 0; $i -lt $Flags.Count; $i++) {
        $word = $Flags[$i]
        if ($word -ceq '--dangerously-skip-permissions' -or $word -ceq '--allow-dangerously-skip-permissions') { continue }
        if ($word -ceq '--permission-mode=bypassPermissions') { continue }
        if ($word -ceq '--permission-mode' -and ($i + 1) -lt $Flags.Count -and $Flags[$i + 1] -ceq 'bypassPermissions') {
            $i++
            continue
        }
        $out.Add($word)
    }
    return $out.ToArray()
}

function Get-HcrAncestors {
    # Parent, grandparent, ... of a process, each as Pid and Name. One query for all
    # processes is much faster in Windows PowerShell than one query per process.
    param([int]$ProcessId = $PID)
    $procs = @{}
    try {
        foreach ($p in (Get-CimInstance -ClassName Win32_Process -Property ProcessId, ParentProcessId, Name -ErrorAction Stop)) {
            $procs[[int]$p.ProcessId] = $p
        }
    } catch { return @() }
    $result = @()
    $seen = @{ $ProcessId = $true }
    $current = $ProcessId
    for ($i = 0; $i -lt 16; $i++) {
        if (-not $procs.ContainsKey($current)) { break }
        $parent = [int]$procs[$current].ParentProcessId
        if ($parent -le 0 -or $seen.ContainsKey($parent) -or -not $procs.ContainsKey($parent)) { break }
        $seen[$parent] = $true
        $result += [pscustomobject]@{ Pid = $parent; Name = [string]$procs[$parent].Name }
        $current = $parent
    }
    return $result
}

function Test-HcrOwnClaude {
    # True when the hook was started by the terminal's foreground Claude with only
    # shells in between. Any other program in between (such as a second claude.exe)
    # means a Claude started inside the terminal's Claude: not this terminal's session.
    param([object[]]$Ancestors, [int]$ForegroundPid)
    foreach ($ancestor in @($Ancestors)) {
        if ([int]$ancestor.Pid -eq $ForegroundPid) { return $true }
        if ($script:HcrShellNames -notcontains ([string]$ancestor.Name).ToLowerInvariant()) { return $false }
    }
    return $false
}

function Invoke-HcrHook {
    # Handles one Claude Code hook event for the terminal it runs in.
    # Returns a word that says what it did, for tests and the debug log.
    param(
        [Parameter(Mandatory = $true)]$Payload,
        [Parameter(Mandatory = $true)][string]$TerminalId,
        [object[]]$Ancestors,
        [string]$ProjectDir = $env:CLAUDE_PROJECT_DIR
    )
    $hookEvent = [string]$Payload.hook_event_name
    if ($Payload.PSObject.Properties['agent_id'] -and $Payload.agent_id) { return 'subagent' }
    $sessionId = [string]$Payload.session_id
    if ($sessionId -notmatch $script:HcrSessionPattern) { return 'no-session' }

    $terminal = Get-HcrTerminal -Address $TerminalId
    if (-not $terminal) { return 'no-terminal' }
    $saved = Get-HcrLabel $terminal $script:HcrSessionKey
    $foreground = $terminal.foreground
    $foregroundPid = ''
    if ($foreground -and $foreground.pid) { $foregroundPid = [string]$foreground.pid }

    # Marks the Claude process and session the user quit. A hook of that Claude that
    # runs late (they are async) must not save the session again. A later Claude has
    # another PID, and a Claude started inside this one has another session id.
    $endedMark = ''
    if ($foregroundPid) { $endedMark = '{0}:{1}' -f $foregroundPid, $sessionId }

    if ($hookEvent -eq 'SessionEnd') {
        # Only a quit the user chose ends the record. A shutdown, a closed window or
        # a killed process ends with reason "other", and the record stays.
        $reason = [string]$Payload.reason
        if ($reason -ne 'prompt_input_exit' -and $reason -ne 'logout') { return 'kept' }
        $labels = [ordered]@{}
        if ($saved -eq $sessionId) { foreach ($key in $script:HcrAllKeys) { $labels[$key] = '' } }
        # Claude ends after prompt_input_exit. It may go on after logout, so no mark.
        if ($reason -eq 'prompt_input_exit' -and $endedMark) { $labels[$script:HcrEndedKey] = $endedMark }
        if ($labels.Count -eq 0) { return 'not-saved' }
        if (-not (Set-HcrLabels -Address $TerminalId -Labels $labels)) { return 'failed' }
        if ($saved -eq $sessionId) { return 'cleared' }
        return 'marked'
    }
    if ($hookEvent -ne 'SessionStart' -and $hookEvent -ne 'UserPromptSubmit') { return 'ignored' }

    # A SessionStart for the saved session proves a resume started: clear the
    # pending mark before anything else can fail.
    $pending = Get-HcrLabel $terminal $script:HcrPendingKey
    if ($hookEvent -eq 'SessionStart' -and $pending -and $saved -eq $sessionId) {
        $clear = @{}
        $clear[$script:HcrPendingKey] = ''
        if (Set-HcrLabels -Address $TerminalId -Labels $clear) { $pending = $null }
    }

    if (-not $foregroundPid) { return 'no-foreground' }
    if ((Get-HcrLabel $terminal $script:HcrEndedKey) -eq $endedMark) { return 'ended' }
    $launch = Get-HcrLaunchInfo -Argv @($foreground.argv)
    if ($launch.Print) { return 'print-mode' }

    # Claude Code (or a plugin) reports OSC 7577, so herdr-core brings this session
    # back by itself. Step aside, so that it is not resumed twice, and note that this
    # tool is no longer needed. Only this session's own record is removed: a Claude
    # started inside another one has a session of its own.
    if (Test-HcrNativeReport -TerminalId $TerminalId -SessionId $sessionId) {
        Set-HcrNativeSeen -Detail ('terminal {0}, session {1}' -f $TerminalId, $sessionId)
        if ($saved -eq $sessionId) { [void](Clear-HcrLabels -Address $TerminalId) }
        return 'native'
    }

    $isNew = $false
    if ($hookEvent -eq 'SessionStart') {
        $transcript = [string]$Payload.transcript_path
        $isNew = (-not $transcript) -or -not (Test-Path -LiteralPath $transcript)
        # A new conversation has nothing to resume until its first prompt.
        if ($isNew -and -not $saved) { return 'new-session' }
    }

    $cwd = $ProjectDir
    if (-not $cwd) { $cwd = [string]$Payload.cwd }
    $cwd = Get-HcrNormalizedPath $cwd
    $argsLabel = ConvertTo-HcrArgsLabel $launch.Flags

    if (-not $isNew) {
        $same = ($saved -eq $sessionId) -and
            ((Get-HcrLabel $terminal $script:HcrCwdKey) -eq $cwd) -and
            ([string](Get-HcrLabel $terminal $script:HcrArgsKey) -eq $argsLabel) -and
            -not $pending
        if ($same) { return 'unchanged' }
    }

    # Write only for the Claude that is this terminal's own foreground program, not a
    # Claude started inside it (by a tool, a script, or another agent).
    if (-not $Ancestors) { $Ancestors = @(Get-HcrAncestors -ProcessId $PID) }
    if (-not (Test-HcrOwnClaude -Ancestors $Ancestors -ForegroundPid ([int]$foregroundPid))) { return 'not-foreground' }

    if ($isNew) {
        if (Clear-HcrLabels -Address $TerminalId) { return 'new-session' }
        return 'failed'
    }
    $labels = [ordered]@{}
    $labels[$script:HcrSessionKey] = $sessionId
    $labels[$script:HcrCwdKey] = $cwd
    $labels[$script:HcrArgsKey] = $argsLabel
    $labels[$script:HcrAtKey] = [string](Get-HcrNow)
    $labels[$script:HcrPendingKey] = ''
    # Not the ended mark: this write must never remove it (see the check below).
    if (-not (Set-HcrLabels -Address $TerminalId -Labels $labels)) { return 'failed' }

    # This hook may have started before the user quit. If the quit's SessionEnd ran
    # in the meantime, it left its mark: undo the write.
    $after = Get-HcrTerminal -Address $TerminalId
    if ($after -and (Get-HcrLabel $after $script:HcrEndedKey) -eq $endedMark) {
        $undo = [ordered]@{}
        foreach ($key in $script:HcrAllKeys) { if ($key -ne $script:HcrEndedKey) { $undo[$key] = '' } }
        [void](Set-HcrLabels -Address $TerminalId -Labels $undo)
        return 'ended'
    }
    return 'recorded'
}

function Get-HcrSessionOwner {
    # Several live terminals can hold the same session (for example after
    # `claude --resume` in a second pane). Only one may resume it: the one already
    # running Claude, else the one that took the session last, else the oldest.
    param([Parameter(Mandatory = $true)][string]$SessionId, [Parameter(Mandatory = $true)]$Self)
    $json = Invoke-HcrHc -Arguments @('ls', '--label', ('{0}={1}' -f $script:HcrSessionKey, $SessionId), '--json')
    if (-not $json) { return [string]$Self.address }
    $list = @()
    try { $list = @((ConvertFrom-Json -InputObject $json).terminals) } catch { $list = @() }
    $candidates = @($Self)
    foreach ($entry in $list) {
        if (-not $entry -or [string]$entry.address -eq [string]$Self.address) { continue }
        if ($entry.PSObject.Properties['state'] -and [string]$entry.state -ne 'live') { continue }
        $other = Get-HcrTerminal -Address ([string]$entry.address)
        if (-not $other) { continue }
        if ($other.foreground -and ([string]$other.foreground.name) -match '^claude') { return [string]$other.address }
        $candidates += $other
    }
    $best = $candidates | Sort-Object -Property @(
        @{ Expression = { ConvertTo-HcrNumber (Get-HcrLabel $_ $script:HcrAtKey) }; Descending = $true },
        @{ Expression = { ConvertTo-HcrNumber ([string]$_.created_ms) }; Descending = $false },
        @{ Expression = { [string]$_.address }; Descending = $false }
    ) | Select-Object -First 1
    return [string]$best.address
}

function Wait-HcrStagger {
    # After a reboot every recovered shell starts at once. Claude sessions that start
    # together race for the same login token, so start them some time apart.
    param([int]$Milliseconds = 1500)
    if ($Milliseconds -le 0 -or -not $env:LOCALAPPDATA) { return }
    $dir = Join-Path $env:LOCALAPPDATA 'herdr-claude-resume'
    $file = Join-Path $dir 'last-start'
    $mutex = $null
    $owned = $false
    try {
        $mutex = New-Object System.Threading.Mutex($false, 'Local\herdr-claude-resume')
        try { $owned = $mutex.WaitOne(60000) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $last = [int64]0
        if (Test-Path -LiteralPath $file) {
            $text = [System.IO.File]::ReadAllText($file)
            if ($text) { [void][int64]::TryParse($text.Trim(), [ref]$last) }
        }
        $now = Get-HcrNow
        $wait = $last + $Milliseconds - $now
        if ($wait -gt 0 -and $wait -le $Milliseconds) {
            Start-Sleep -Milliseconds $wait
            $now = Get-HcrNow
        }
        [System.IO.File]::WriteAllText($file, [string]$now)
    } catch {
    } finally {
        if ($owned) { try { $mutex.ReleaseMutex() } catch { } }
        if ($mutex) { $mutex.Dispose() }
    }
}

function Get-HcrResumePlan {
    # Decides whether this shell should resume a Claude session, and prepares it.
    # Returns $null, or the plan: Claude's path, its arguments and the folder.
    # It does not start Claude: the caller must, as a plain statement, so that
    # PowerShell gives Claude the console instead of capturing its output.
    param(
        [string]$TerminalId = $env:HC_TERMINAL_ID,
        [int]$ShellPid = $PID,
        [string]$ClaudePath,
        [switch]$KeepBypass,
        [int]$StaggerMs = 1500
    )
    if (-not $TerminalId) { return $null }
    $terminal = Get-HcrTerminal -Address $TerminalId
    if (-not $terminal) { return $null }
    # Only the shell herdr started for this terminal: a shell started inside it is not
    # a recovered terminal.
    if ([int]$terminal.pid -ne $ShellPid) { return $null }
    $sessionId = Get-HcrLabel $terminal $script:HcrSessionKey
    if (-not $sessionId) { return $null }
    # Labels can be changed by anything that runs hc, so check them again here: the
    # id and the flags go on Claude's command line.
    if ($sessionId -notmatch $script:HcrSessionPattern) {
        Write-HcrNote 'the saved Claude session id is not valid, so nothing is resumed.'
        [void](Clear-HcrLabels -Address $TerminalId)
        return $null
    }
    $cwd = Get-HcrLabel $terminal $script:HcrCwdKey
    $savedFlags = @(ConvertFrom-HcrArgsLabel (Get-HcrLabel $terminal $script:HcrArgsKey))
    $check = Get-HcrLaunchInfo -Argv (@('claude') + $savedFlags)
    $flags = @()
    if (-not $check.Print) { $flags = @($check.Flags) }
    if (($flags -join "`n") -cne ($savedFlags -join "`n")) {
        Write-HcrNote ('these saved flags are not repeated: {0}' -f (@($savedFlags | Where-Object { $flags -cnotcontains $_ }) -join ' '))
    }
    $manual = "claude --resume $sessionId"
    if ($cwd) { $manual = "cd '$cwd'; $manual" }

    if (Get-HcrLabel $terminal $script:HcrPendingKey) {
        # The last resume never reached Claude's SessionStart. Do not try again, so
        # that a Claude that cannot start does not start over and over.
        Write-HcrNote "the last resume of Claude session $sessionId did not start, so it is not tried again."
        Write-HcrNote "To try it yourself: $manual"
        [void](Clear-HcrLabels -Address $TerminalId)
        return $null
    }

    $owner = Get-HcrSessionOwner -SessionId $sessionId -Self $terminal
    if ($owner -ne $TerminalId) {
        Write-HcrNote "Claude session $sessionId comes back in terminal $owner, so this one stays a shell."
        [void](Clear-HcrLabels -Address $TerminalId)
        return $null
    }

    if (-not $cwd -or -not (Test-Path -LiteralPath $cwd -PathType Container)) {
        Write-HcrNote "the folder of Claude session $sessionId is gone ($cwd), so it is not resumed."
        [void](Clear-HcrLabels -Address $TerminalId)
        return $null
    }

    if (-not $ClaudePath) {
        $cmd = Get-Command -Name 'claude' -CommandType Application, ExternalScript -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) { $ClaudePath = $cmd.Source }
    }
    if (-not $ClaudePath) {
        Write-HcrNote "claude is not on PATH, so session $sessionId was not resumed. To resume it: $manual"
        return $null
    }

    $resumeArgs = @('--resume', $sessionId) + @(Select-HcrResumeFlags -Flags $flags -KeepBypass:$KeepBypass)
    # Say it before waiting for our turn: until Claude starts, keys typed here go to it.
    Write-HcrNote ('resuming Claude session {0}: claude {1}' -f $sessionId, ($resumeArgs -join ' '))
    Wait-HcrStagger -Milliseconds $StaggerMs
    $startedAt = Get-HcrNow
    $mark = @{}
    $mark[$script:HcrPendingKey] = [string]$startedAt
    [void](Set-HcrLabels -Address $TerminalId -Labels $mark)
    Write-HcrLog "resume $TerminalId $sessionId in $cwd"
    return [pscustomobject]@{
        TerminalId = $TerminalId
        SessionId = $sessionId
        Cwd = $cwd
        ClaudePath = $ClaudePath
        Arguments = $resumeArgs
        Manual = $manual
        StartedAt = $startedAt
    }
}

function Complete-HcrResume {
    # After Claude exits: if its SessionStart hook never ran, the resume failed
    # (for example "No conversation found"). Drop the record and say how to retry.
    # A Claude that ran for a while did start, even if its hook could not report it.
    param([Parameter(Mandatory = $true)]$Plan, [int]$StartedWithinMs = 15000)
    $terminal = Get-HcrTerminal -Address $Plan.TerminalId
    if (-not $terminal) { return 'no-terminal' }
    if (-not (Get-HcrLabel $terminal $script:HcrPendingKey)) { return 'ok' }
    if ($Plan.StartedAt -and ((Get-HcrNow) - [int64]$Plan.StartedAt) -gt $StartedWithinMs) {
        $clear = @{}
        $clear[$script:HcrPendingKey] = ''
        [void](Set-HcrLabels -Address $Plan.TerminalId -Labels $clear)
        return 'ok'
    }
    Write-HcrNote "Claude did not resume session $($Plan.SessionId). To try it yourself: $($Plan.Manual)"
    [void](Clear-HcrLabels -Address $Plan.TerminalId)
    return 'did-not-start'
}
