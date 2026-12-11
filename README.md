# herdr-claude-resume

Bring your Claude Code sessions back after a reboot, a crash or a core restart, in the
[Herdr](https://github.com/herdrdev/herdr-app) desktop app on **Windows**.

Without it, every pane that was running Claude comes back as a bare PowerShell prompt
in the right folder, and you have to find each session again. With it, each pane runs
`claude --resume <its session>` by itself, with the flags it was started with.

> **A stopgap.** herdr-core 0.1.23 restores any program that reports its own resume
> command (the program resume protocol, OSC 7577). Claude Code does not report it yet
> ([anthropics/claude-code#112408](https://github.com/anthropics/claude-code/issues/112408)).
> When it does, this tool notices, steps aside so that no pane is resumed twice, and
> tells you that you can uninstall it.
> Background: [herdrdev/herdr-app#974](https://github.com/herdrdev/herdr-app/issues/974).

Unofficial. Not affiliated with Anthropic or with Herdr.

## Requirements

- Windows 10 or 11, with the Herdr desktop app. Its terminals are *kept* by default,
  so herdr-core brings them back after a reboot or crash.
- Claude Code on `PATH`.
- PowerShell as the terminal shell. The app starts Windows PowerShell 5.1; a
  PowerShell 7 profile is set up too when `pwsh` is installed.
- An execution policy that lets your profile run (`RemoteSigned` or looser). The
  installer warns you if it does not.

Tested with herdr-core 0.1.23, Claude Code 2.1.345 and Windows PowerShell 5.1 on
Windows 11.

## Install

```powershell
git clone https://github.com/syntaxerror00100/herdr-claude-resume.git
cd herdr-claude-resume
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

The installer:

1. Copies the scripts to `%USERPROFILE%\.claude\hooks\herdr-claude-resume`.
2. Adds three hooks (`SessionStart`, `UserPromptSubmit`, `SessionEnd`) to Claude
   Code's `settings.json`. It makes a backup first, stops without changing anything
   if the file is not valid JSON, and leaves your other settings and hooks alone.
3. Adds this block to the end of your PowerShell profile (also backed up):

   ```powershell
   # >>> herdr-claude-resume >>>
   # Resumes Claude Code sessions when herdr brings a terminal back. Keep it at the end.
   if (Test-Path -LiteralPath (Join-Path $env:USERPROFILE '.claude\hooks\herdr-claude-resume\resume.ps1')) { & (Join-Path $env:USERPROFILE '.claude\hooks\herdr-claude-resume\resume.ps1') }
   # <<< herdr-claude-resume <<<
   ```

Run it again to update. Claude sessions already running when you install do not have
the hooks yet: restart them once (`/exit`, then `claude --continue` in the same pane).

## How it works

```
 Claude Code hook                      herdr terminal t7                 after a reboot
 ----------------                      -----------------                 --------------
 SessionStart / UserPromptSubmit  -->  labels:                           herdr-core brings t7 back
   "this terminal runs session X"        claude-resume.session = X       as a new PowerShell
                                         claude-resume.cwd     = folder        |
 SessionEnd, reason /exit or      -->    claude-resume.args    = flags         v
   /logout: remove the labels                                            your profile runs resume.ps1:
                                                                         labels found -> cd folder;
                                                                         claude --resume X <flags>
```

- **The record lives on the terminal**, as herdr labels. Close a pane and herdr-core
  deletes its labels with it: nothing is left behind.
- **Only a quit you chose ends the record.** `/exit` and `/logout` end Claude with
  reason `prompt_input_exit` or `logout` (Ctrl+D and Ctrl+C twice report
  `prompt_input_exit` too, as measured in claude-code#112408). A reboot, a crash, a
  closed window or a killed process ends it with `other`, so the record stays. Orca
  uses the same rule.
- **Claude runs inside the restored shell**, so when you quit it the pane is a normal
  PowerShell prompt in the session's folder, as before the restart.

### Checks

| Case | What happens |
| --- | --- |
| A shell started inside a pane (nested PowerShell, Claude's own tools) | Nothing. Only the shell herdr started for the terminal (its PID is the terminal's PID) resumes. |
| A Claude started inside the pane's Claude (by a tool or script) | Not recorded. Between the hook and the pane's Claude there may only be shells. |
| `claude -p` one-shots and subagents | Not recorded. |
| A new conversation (`/clear`, fresh start) | Nothing to resume until its first prompt, so the old record is removed. |
| The same session saved on two panes | Only one resumes it: the pane already running it, else the pane that took the session last. The other stays a shell and says where the session went. |
| You quit right after a prompt | The hooks that save run in the background. If one finishes after your `/exit`, it sees the quit and undoes its save. |
| Reloading the profile (`. $PROFILE`) | Does not start Claude again: the check runs once per shell. |
| The session's folder is gone | Not resumed. The pane says so. |
| The resume fails (`No conversation found`) | The record is dropped and the pane shows the command to try by hand. It is not retried, so a broken session cannot loop. |
| Many panes after a reboot | Started 1.5 s apart, so sessions do not race for the same login token. Each pane says which session it is about to resume while it waits for its turn. |
| Launch flags | `--model`, `--permission-mode`, `--effort`, `--agent`, `--add-dir`, `--settings`, `--mcp-config`, `--plugin-dir`, `--verbose`, `--ide`, `--chrome` and a few more are repeated. Reading stops at the first word it does not know (a prompt, a new flag). |
| `--dangerously-skip-permissions`, `--permission-mode bypassPermissions` | **Dropped** on resume, since nobody is watching when it starts. Set `HERDR_CLAUDE_RESUME_KEEP_BYPASS=1` to keep them. A settings file that turns bypass mode on (your own, or one given with `--settings`) still applies. |
| Claude Code reports OSC 7577 itself (or a plugin such as Comeback makes it) | herdr-core then restores those panes on its own, so this tool steps aside: the hook removes its record once it sees Claude's report, and a shell that herdr-core starts with its own resume command (`hc __resume`) does nothing. From then on, the first new shell of the day says the tool can be removed, and so does `status.ps1`. |
| Saved values that were changed | The record is plain herdr labels, so anything that runs `hc` can change it (it could also type into any herdr terminal with `hc send`, so this gives it nothing new). The resume checks them again: a session id that is not an id drops the record, and only flags that pass the same allowlist are repeated. |

## See what will come back

```powershell
& "$HOME\.claude\hooks\herdr-claude-resume\status.ps1"
```

```
Terminal Where          State   Session                              Folder                  Flags
-------- -----          -----   -------                              ------                  -----
t1z      api / 1        running 3f0c1a52-...                         C:\src\api              --model opus
t20      web / 2        saved   9b77e2d1-...                         C:\src\web
```

To leave one pane as a plain shell next time: `status.ps1 -Forget t20`.

## Settings

Environment variables, set for your user or in your profile above the block:

| Variable | Effect |
| --- | --- |
| `HERDR_CLAUDE_RESUME=off` | Turn it off: nothing is saved or resumed. A session you quit is still removed, so it does not come back once you turn it on again. |
| `HERDR_CLAUDE_RESUME_KEEP_BYPASS=1` | Keep permission-bypass flags on resume. |
| `HERDR_CLAUDE_RESUME_STAGGER_MS=1500` | Time between two resumed sessions. `0` starts them all at once. |
| `HERDR_CLAUDE_RESUME_DEBUG=1` | Log hook and resume decisions to `%LOCALAPPDATA%\herdr-claude-resume\debug.log`. |

## Uninstall

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\.claude\hooks\herdr-claude-resume\uninstall.ps1"
```

It removes the hooks (after a backup), the profile block, the saved records on live
terminals and the scripts. `uninstall.ps1` in the repository does the same.

## Limitations

- **PowerShell shells only.** A terminal shell set to `cmd`, Git Bash or nushell in
  herdr-core's `config.toml` does not load the profile, so it does not resume.
- **A Claude that crashes on its own** (not with the machine) leaves its record, like a
  reboot does. If you keep using that pane as a shell, the session comes back after
  the next restart. `status.ps1 -Forget <terminal>` clears it.
- **Mode changes inside a session** (Shift+Tab to plan or auto mode) are not restored:
  the session starts in the mode its launch flags give it.
- **Folder trust:** a session in a folder Claude has not been told to trust stops at the
  trust prompt when it comes back. Keep sessions in project folders you have trusted.
- **Remote machines** (`hc --on`) are not covered.
- **Seeing Claude's own report** means reading herdr-core's state file
  (`%LOCALAPPDATA%\herdr-core\default\terminals.json`, read only), because `hc` does
  not show it. If a later herdr-core changes that file, the notice does not appear;
  the step-aside when herdr-core restores a pane still works.
- Tested by restarting herdr-core (`hc server stop` / `start`) with real Claude Code
  sessions. Results from real reboots are welcome in the issues.

## Development

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1
pwsh -NoProfile -File .\tests\run-tests.ps1
```

The tests use a fake `hc` and a fake `claude`, so they need neither herdr nor Claude.
Keep every `.ps1` file ASCII-only: Windows PowerShell reads a script without a BOM in
the system code page.

To try it against a real herdr-core without touching your own terminals, use a
separate core: `HC_SESSION=test` with its own `XDG_STATE_HOME` and `XDG_CONFIG_HOME`.

## Credits

The design follows what others worked out in
[herdr-app#974](https://github.com/herdrdev/herdr-app/issues/974), in particular the
Windows hook-and-profile approach and the `SessionEnd` reason rule, and how the
[Herdr TUI](https://github.com/herdrdev/herdr), [Orca](https://github.com/stablyai/orca),
[herdr-wake](https://github.com/Heretikio/herdr-wake) and
[Comeback](https://github.com/subils/Comeback) handle resume.

## License

MIT
