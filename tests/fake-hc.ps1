# A stand-in for herdr-core's hc, for tests. It understands get, label and ls.
# Terminals live in the JSON file named by HCR_FAKE_HC_STATE:
#   { "terminals": [ { "address": "t1", "pid": 100, "created_ms": 1, "labels": {},
#                      "foreground": { "pid": 200, "name": "claude.exe", "argv": [...] } } ] }
# Each label call is appended to HCR_FAKE_HC_LOG when it is set.

$statePath = $env:HCR_FAKE_HC_STATE
$state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
$command = $args[0]

function Find-Terminal([string]$Address) {
    foreach ($t in @($state.terminals)) { if ($t.address -eq $Address) { return $t } }
    return $null
}

if ($command -eq 'get') {
    $t = Find-Terminal $args[1]
    if (-not $t) { '{"error":{"kind":"not_found"}}'; exit 1 }
    ConvertTo-Json -InputObject $t -Depth 20 -Compress
    exit 0
}

if ($command -eq 'label') {
    $t = Find-Terminal $args[1]
    if (-not $t) { exit 1 }
    if ($env:HCR_FAKE_HC_LOG) { Add-Content -LiteralPath $env:HCR_FAKE_HC_LOG -Value ($args -join ' ') }
    for ($i = 2; $i -lt $args.Count; $i++) {
        $pair = [string]$args[$i]
        if ($pair -eq '--json') { continue }
        $key, $value = $pair -split '=', 2
        if ($t.labels.PSObject.Properties[$key]) { $t.labels.PSObject.Properties.Remove($key) }
        if ($value) { $t.labels | Add-Member -NotePropertyName $key -NotePropertyValue $value }
    }
    # HCR_FAKE_HC_INJECT=key=value: another process writes this label right after
    # every label call (such as a SessionEnd hook racing a late SessionStart hook).
    if ($env:HCR_FAKE_HC_INJECT) {
        $key, $value = $env:HCR_FAKE_HC_INJECT -split '=', 2
        if ($t.labels.PSObject.Properties[$key]) { $t.labels.PSObject.Properties.Remove($key) }
        $t.labels | Add-Member -NotePropertyName $key -NotePropertyValue $value
    }
    ConvertTo-Json -InputObject $state -Depth 20 | Set-Content -LiteralPath $statePath -Encoding UTF8
    '{"ok":true}'
    exit 0
}

if ($command -eq 'ls') {
    $filters = @()
    for ($i = 1; $i -lt $args.Count; $i++) {
        if ($args[$i] -eq '--label') { $filters += [string]$args[$i + 1]; $i++ }
    }
    $list = @()
    foreach ($t in @($state.terminals)) {
        $match = $true
        foreach ($f in $filters) {
            $key, $value = $f -split '=', 2
            $prop = $t.labels.PSObject.Properties[$key]
            if (-not $prop -or [string]$prop.Value -ne $value) { $match = $false }
        }
        $termState = 'live'
        if ($t.PSObject.Properties['state'] -and $t.state) { $termState = [string]$t.state }
        if ($match) { $list += [pscustomobject]@{ address = $t.address; state = $termState } }
    }
    ConvertTo-Json -InputObject ([pscustomobject]@{ terminals = $list }) -Depth 5 -Compress
    exit 0
}

exit 2
