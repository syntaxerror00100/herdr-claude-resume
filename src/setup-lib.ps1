# herdr-claude-resume: helpers for install.ps1 and uninstall.ps1.
# Windows PowerShell 5.1 and PowerShell 7. ASCII only.

$script:HcrBlockStart = '# >>> herdr-claude-resume >>>'
$script:HcrBlockEnd = '# <<< herdr-claude-resume <<<'
$script:HcrHookPattern = 'herdr-claude-resume[\\/]+hook\.ps1'

function Invoke-HcrInWindowsPowerShell {
    # Runs a script again in Windows PowerShell 5.1, with the same parameters, and
    # returns its exit code. PowerShell 7 reads settings.json a little differently
    # (it turns date-like text into dates and drops // comments), and every Windows
    # has Windows PowerShell.
    param([Parameter(Mandatory = $true)][string]$ScriptPath, [System.Collections.IDictionary]$Parameters)
    $quote = { param($s) "'" + ([string]$s -replace "'", "''") + "'" }
    $parts = @('& ' + (& $quote $ScriptPath))
    if ($Parameters) {
        foreach ($name in $Parameters.Keys) {
            $value = $Parameters[$name]
            if ($value -is [System.Management.Automation.SwitchParameter]) {
                if ($value.IsPresent) { $parts += "-$name" }
            } elseif ($value -is [array]) {
                $parts += ("-$name " + ((@($value) | ForEach-Object { & $quote $_ }) -join ','))
            } else {
                $parts += ("-$name " + (& $quote $value))
            }
        }
    }
    $command = ($parts -join ' ') + '; exit $LASTEXITCODE'
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($command))
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -EncodedCommand $encoded
    return $LASTEXITCODE
}

# ---------------------------------------------------------------- settings.json

function Format-HcrJson {
    # Indents compact JSON by two spaces. Also undoes the <-style escapes that
    # Windows PowerShell writes for < > & and ', so other settings read as before.
    param([Parameter(Mandatory = $true)][string]$Json)
    $unescape = @{ '003c' = '<'; '003e' = '>'; '0026' = '&'; '0027' = "'" }
    $sb = New-Object System.Text.StringBuilder
    $depth = 0
    $inString = $false
    $n = $Json.Length
    $i = 0
    while ($i -lt $n) {
        $c = $Json[$i]
        if ($inString) {
            if ($c -eq [char]'\' -and ($i + 1) -lt $n) {
                if ($Json[$i + 1] -ceq [char]'u' -and ($i + 5) -lt $n) {
                    $hex = $Json.Substring($i + 2, 4).ToLowerInvariant()
                    if ($unescape.ContainsKey($hex)) {
                        [void]$sb.Append($unescape[$hex])
                        $i += 6
                        continue
                    }
                }
                [void]$sb.Append($c).Append($Json[$i + 1])
                $i += 2
                continue
            }
            if ($c -eq [char]'"') { $inString = $false }
            [void]$sb.Append($c)
            $i++
            continue
        }
        if ($c -eq [char]'"') {
            $inString = $true
            [void]$sb.Append($c)
        } elseif ($c -eq [char]'{' -or $c -eq [char]'[') {
            $close = [char]']'
            if ($c -eq [char]'{') { $close = [char]'}' }
            $j = $i + 1
            while ($j -lt $n -and [char]::IsWhiteSpace($Json[$j])) { $j++ }
            if ($j -lt $n -and $Json[$j] -eq $close) {
                [void]$sb.Append($c).Append($close)
                $i = $j + 1
                continue
            }
            $depth++
            [void]$sb.Append($c).Append("`n").Append('  ' * $depth)
        } elseif ($c -eq [char]'}' -or $c -eq [char]']') {
            $depth--
            [void]$sb.Append("`n").Append('  ' * $depth).Append($c)
        } elseif ($c -eq [char]',') {
            [void]$sb.Append(',').Append("`n").Append('  ' * $depth)
        } elseif ($c -eq [char]':') {
            [void]$sb.Append(': ')
        } elseif (-not [char]::IsWhiteSpace($c)) {
            [void]$sb.Append($c)
        }
        $i++
    }
    return $sb.ToString()
}

function Read-HcrSettings {
    # Claude Code's settings.json as an object. Throws if the file is not valid JSON,
    # so nothing is changed.
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return [pscustomobject]@{} }
    $text = [System.IO.File]::ReadAllText($Path)
    if (-not $text.Trim()) { return [pscustomobject]@{} }
    $settings = ConvertFrom-Json -InputObject $text
    if ($settings -isnot [System.Management.Automation.PSCustomObject]) { throw "$Path does not hold a JSON object." }
    return $settings
}

function Write-HcrSettings {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)]$Settings)
    $json = Format-HcrJson (ConvertTo-Json -InputObject $Settings -Depth 100 -Compress)
    [void](ConvertFrom-Json -InputObject $json)   # must still parse
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $json + "`n", (New-Object System.Text.UTF8Encoding($false)))
}

function Backup-HcrFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $backup = '{0}.herdr-claude-resume-{1}.bak' -f $Path, (Get-Date -Format 'yyyyMMdd-HHmmss')
    Copy-Item -LiteralPath $Path -Destination $backup -Force
    return $backup
}

function Set-HcrProperty {
    param($Object, [string]$Name, $Value)
    if ($Object.PSObject.Properties[$Name]) { $Object.$Name = $Value }
    else { $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
}

function Get-HcrHookCommand {
    # Forward slashes: the command runs in Git Bash or in PowerShell, whichever
    # Claude Code uses on this machine, and both read them.
    param([Parameter(Mandatory = $true)][string]$InstallDir)
    $script = (Join-Path $InstallDir 'hook.ps1') -replace '\\', '/'
    return ('powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f $script)
}

function Remove-HcrHookEntries {
    # One hook event's matcher groups, without this tool's hook commands. Groups
    # left empty are dropped. Returns an array (use the result directly, not in @()).
    param($Groups)
    $out = @()
    foreach ($group in @($Groups)) {
        if ($null -eq $group) { continue }
        if (-not $group.PSObject.Properties['hooks']) { $out += $group; continue }
        $kept = @(@($group.hooks) | Where-Object {
                -not ($_ -and $_.PSObject.Properties['command'] -and ([string]$_.command) -match $script:HcrHookPattern)
            })
        if ($kept.Count -eq 0) { continue }
        $group.hooks = $kept
        $out += $group
    }
    return , $out
}

function Add-HcrHooks {
    # Adds (or replaces) this tool's three hooks. Other hooks stay as they are.
    param([Parameter(Mandatory = $true)]$Settings, [Parameter(Mandatory = $true)][string]$HookCommand)
    if (-not $Settings.PSObject.Properties['hooks'] -or $null -eq $Settings.hooks) {
        Set-HcrProperty $Settings 'hooks' ([pscustomobject]@{})
    }
    $hooks = $Settings.hooks
    $specs = @(
        @{ Event = 'SessionStart'; Matcher = ''; Async = $true; Timeout = 30 },
        @{ Event = 'UserPromptSubmit'; Matcher = ''; Async = $true; Timeout = 30 },
        # Sync, so the record is gone before Claude exits. SessionEnd hooks get 1.5 s
        # unless they set a timeout.
        @{ Event = 'SessionEnd'; Matcher = 'prompt_input_exit|logout'; Async = $false; Timeout = 15 }
    )
    foreach ($spec in $specs) {
        $groups = @()
        if ($hooks.PSObject.Properties[$spec.Event]) { $groups = Remove-HcrHookEntries $hooks.($spec.Event) }
        $entry = [ordered]@{ type = 'command'; command = $HookCommand; timeout = $spec.Timeout }
        if ($spec.Async) { $entry['async'] = $true }
        $group = [ordered]@{}
        if ($spec.Matcher) { $group['matcher'] = $spec.Matcher }
        $group['hooks'] = @([pscustomobject]$entry)
        $groups = @($groups) + @([pscustomobject]$group)
        Set-HcrProperty $hooks $spec.Event $groups
    }
}

function Remove-HcrHooks {
    # Removes this tool's hooks. Returns $true if anything changed.
    param([Parameter(Mandatory = $true)]$Settings)
    if (-not $Settings.PSObject.Properties['hooks'] -or $null -eq $Settings.hooks) { return $false }
    $hooks = $Settings.hooks
    $changed = $false
    foreach ($prop in @($hooks.PSObject.Properties)) {
        $before = ConvertTo-Json -InputObject $prop.Value -Depth 100 -Compress
        $groups = Remove-HcrHookEntries $prop.Value
        if ($groups.Count -eq 0) {
            if (@($prop.Value).Count -gt 0) {
                $hooks.PSObject.Properties.Remove($prop.Name)
                $changed = $true
            }
            continue
        }
        if ((ConvertTo-Json -InputObject $groups -Depth 100 -Compress) -ne $before) {
            $hooks.($prop.Name) = $groups
            $changed = $true
        }
    }
    if ($changed -and @($hooks.PSObject.Properties).Count -eq 0) { $Settings.PSObject.Properties.Remove('hooks') }
    return $changed
}

function Test-HcrHooksInstalled {
    param([Parameter(Mandatory = $true)]$Settings)
    if (-not $Settings.PSObject.Properties['hooks'] -or $null -eq $Settings.hooks) { return $false }
    $json = ConvertTo-Json -InputObject $Settings.hooks -Depth 100 -Compress
    return ($json -match $script:HcrHookPattern)
}

# ---------------------------------------------------------------- PowerShell profile

function Get-HcrProfilePaths {
    # The console profile of Windows PowerShell (the shell the herdr app starts), and
    # of PowerShell 7 when it is installed. Both live in the Documents folder (which
    # OneDrive may move); this is how PowerShell itself finds them.
    $docs = [Environment]::GetFolderPath([Environment+SpecialFolder]::MyDocuments)
    if (-not $docs) { return @() }
    $paths = @(Join-Path $docs 'WindowsPowerShell\Microsoft.PowerShell_profile.ps1')
    if (Get-Command -Name 'pwsh.exe' -CommandType Application -ErrorAction SilentlyContinue) {
        $paths += (Join-Path $docs 'PowerShell\Microsoft.PowerShell_profile.ps1')
    }
    return $paths
}

function Get-HcrPathExpression {
    # A PowerShell expression for a path, in ASCII only. Windows PowerShell reads a
    # profile without a BOM in the system code page, so a path written out with other
    # characters (C:\Users\Jose with an accent) would not match the real folder.
    param([Parameter(Mandatory = $true)][string]$Path)
    $ascii = '^[\x20-\x7E]*$'
    $userHome = ''
    if ($env:USERPROFILE) { $userHome = $env:USERPROFILE.TrimEnd('\') }
    if ($userHome -and $Path.StartsWith($userHome + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
        $rest = $Path.Substring($userHome.Length + 1)
        if ($rest -match $ascii) { return ("(Join-Path `$env:USERPROFILE '{0}')" -f ($rest -replace "'", "''")) }
    }
    if ($Path -match $ascii) { return ("'{0}'" -f ($Path -replace "'", "''")) }
    $base64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($Path))
    return ("([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('{0}')))" -f $base64)
}

function Get-HcrProfileBlock {
    param([Parameter(Mandatory = $true)][string]$ResumeScript)
    $expr = Get-HcrPathExpression $ResumeScript
    return (@(
            $script:HcrBlockStart,
            '# Resumes Claude Code sessions when herdr brings a terminal back. Keep it at the end.',
            "if (Test-Path -LiteralPath $expr) { & $expr }",
            $script:HcrBlockEnd
        ) -join "`r`n")
}

function Test-HcrBlockMarkers {
    # True when every start line of the block has its end line, so removing the
    # block cannot take the user's own lines with it.
    param([string]$Text)
    if (-not $Text) { return $true }
    $open = $false
    foreach ($line in ($Text -split "`r?`n")) {
        $trimmed = $line.Trim()
        if ($trimmed -eq $script:HcrBlockStart) {
            if ($open) { return $false }
            $open = $true
        } elseif ($trimmed -eq $script:HcrBlockEnd) {
            if (-not $open) { return $false }
            $open = $false
        }
    }
    return (-not $open)
}

function Assert-HcrProfileReadable {
    # Throws if the profile cannot be changed safely. Call it before changing anything.
    param([Parameter(Mandatory = $true)][string]$ProfilePath)
    if (-not (Test-Path -LiteralPath $ProfilePath)) { return }
    $file = Read-HcrTextFile $ProfilePath
    if (-not (Test-HcrBlockMarkers $file.Text)) {
        throw "$ProfilePath has a herdr-claude-resume start line without its end line (or the reverse). Fix or remove those lines by hand."
    }
}

function Read-HcrTextFile {
    # Text and encoding of a file, so it can be written back the same way.
    param([Parameter(Mandatory = $true)][string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $encoding = New-Object System.Text.UTF8Encoding($true)
        $text = $encoding.GetString($bytes, 3, $bytes.Length - 3)
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $encoding = New-Object System.Text.UnicodeEncoding($false, $true)
        $text = $encoding.GetString($bytes, 2, $bytes.Length - 2)
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        $encoding = New-Object System.Text.UnicodeEncoding($true, $true)
        $text = $encoding.GetString($bytes, 2, $bytes.Length - 2)
    } else {
        # No BOM: keep every byte as it is (ISO-8859-1 maps bytes to chars one to one).
        $encoding = [System.Text.Encoding]::GetEncoding(28591)
        $text = $encoding.GetString($bytes)
    }
    return [pscustomobject]@{ Text = $text; Encoding = $encoding }
}

function Remove-HcrBlockText {
    param([string]$Text)
    if (-not $Text) { return '' }
    $pattern = '(?ms)^[ \t]*' + [regex]::Escape($script:HcrBlockStart) + '.*?' + [regex]::Escape($script:HcrBlockEnd) + '[ \t]*(\r?\n)?'
    return [regex]::Replace($Text, $pattern, '')
}

function Set-HcrProfileBlock {
    # Adds the block at the end of the profile, replacing an older copy.
    param([Parameter(Mandatory = $true)][string]$ProfilePath, [Parameter(Mandatory = $true)][string]$Block)
    if (Test-Path -LiteralPath $ProfilePath) {
        $file = Read-HcrTextFile $ProfilePath
    } else {
        $dir = Split-Path -Parent $ProfilePath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        # With a BOM, so that both PowerShell versions read what you add later.
        $file = [pscustomobject]@{ Text = ''; Encoding = (New-Object System.Text.UTF8Encoding($true)) }
    }
    if (-not (Test-HcrBlockMarkers $file.Text)) { throw "$ProfilePath has an unpaired herdr-claude-resume start or end line." }
    $text = Remove-HcrBlockText $file.Text
    if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { $text += "`r`n" }
    $text += $Block + "`r`n"
    [System.IO.File]::WriteAllText($ProfilePath, $text, $file.Encoding)
}

function Remove-HcrProfileBlock {
    # Returns $true if the profile had the block. With -Backup, copies the file first.
    param([Parameter(Mandatory = $true)][string]$ProfilePath, [switch]$Backup)
    if (-not (Test-Path -LiteralPath $ProfilePath)) { return $false }
    $file = Read-HcrTextFile $ProfilePath
    if (-not (Test-HcrBlockMarkers $file.Text)) { throw "$ProfilePath has an unpaired herdr-claude-resume start or end line." }
    $text = Remove-HcrBlockText $file.Text
    if ($text -eq $file.Text) { return $false }
    if ($Backup) { [void](Backup-HcrFile -Path $ProfilePath) }
    [System.IO.File]::WriteAllText($ProfilePath, $text, $file.Encoding)
    return $true
}

function Get-HcrConfigDir {
    # Claude Code's config folder as a full path: -ClaudeConfigDir, else
    # CLAUDE_CONFIG_DIR, else %USERPROFILE%\.claude. A relative path or ~ would
    # end up in the hook command and break it.
    param([string]$ClaudeConfigDir)
    $dir = $ClaudeConfigDir
    if (-not $dir) { $dir = $env:CLAUDE_CONFIG_DIR }
    if (-not $dir) { return (Join-Path $HOME '.claude') }
    if ($dir -eq '~') { $dir = $HOME }
    elseif ($dir.StartsWith('~\') -or $dir.StartsWith('~/')) { $dir = Join-Path $HOME $dir.Substring(2) }
    # Combine keeps $dir as it is when it is already a full path.
    $full = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine((Get-Location).ProviderPath, $dir))
    if ($full.Length -gt 3) { $full = $full.TrimEnd([char[]]@('\', '/')) }
    return $full
}
