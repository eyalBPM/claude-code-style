# claude-code-style

A Hebrew-first style layer for the **Claude Code panel in VS Code** on Windows: right-to-left prose, a readable font, and (for the classic look) a warm "parchment" reading theme. A PowerShell script injects it into the extension's own stylesheets and takes it out again.

This is an unofficial tweak. It edits files inside the installed Claude Code extension and is not supported by Anthropic.

## What it changes

| Layer | File | What it does |
|---|---|---|
| Direction | `bpm-rtl.css` | Prose is **always** RTL and right-aligned, whatever its first character. A Hebrew line that starts with a file name or a command does not flip to LTR. Code blocks, inline code, tool output and the thinking block stay LTR. |
| Font | `bpm-font.css` | Tahoma for prose, Cascadia Mono for code, 15px. |
| Theme | `bpm-theme.css` | Parchment palette for the classic look only. |
| New-look tweaks | `bpm-newlook.css` | Fades the prompt box placeholder and the prompt Claude suggests in it, so an empty box does not look typed into. Puts Claude's final answer of each turn in a parchment frame, so it stands out from the tool-call rows. |

Claude Code ships two looks, switched by the setting `claudeCode.newLook`, and the webview loads exactly one stylesheet:

| Look | Stylesheet | What gets injected |
|---|---|---|
| Classic | `webview/index.css` | RTL + font + theme |
| New | `webview/newLook.css` | RTL + font + new-look tweaks (colors come from your VS Code theme) |

Both are injected, so switching the look in Settings never leaves the panel unstyled.

## How it works

The Claude Code panel is a webview, and no extension API can restyle another extension's webview. `inject-bpm-style.ps1` therefore appends the CSS to the end of the stylesheets on disk, under

```
%USERPROFILE%\.vscode\extensions\anthropic.claude-code-<version>\webview\
```

- The block sits between `BPM CLAUDE STYLE :: START` / `END` markers.
- A byte-exact copy of the original file is kept next to it as `*.bpm-pristine.bak`. Every injection rebuilds the target from that copy, so injections never stack.
- The START marker carries a hash of the source CSS. A run with nothing new is a no-op.
- Versions that VS Code lists as obsolete are skipped. If Claude Code updates its own stylesheet in place, the backup is refreshed from the new file.
- Every Claude Code update installs a new versioned folder with clean stylesheets, so the script has to run again after each update (see [Keep it applied](#keep-it-applied-after-claude-code-updates)).

## Install

Requirements: Windows, VS Code (stable, local, not Insiders or a remote host) with the Claude Code extension, and Windows PowerShell 5.1 or PowerShell 7.

```powershell
git clone https://github.com/eyalBPM/claude-code-style.git
cd claude-code-style
.\inject-bpm-style.ps1
```

Then run **Developer: Reload Window** in VS Code.

If script execution is blocked, run it as `powershell -NoProfile -ExecutionPolicy Bypass -File .\inject-bpm-style.ps1`.

## Undo

```powershell
.\inject-bpm-style.ps1 -Revert   # restore each stylesheet from its backup, delete the backup
.\inject-bpm-style.ps1 -Clean    # strip the block by its markers, for when a backup was lost
```

Both act on active versions only: a version VS Code has marked obsolete is skipped until VS Code deletes its folder. If Claude Code was updated since the last run, run the script once without flags before `-Revert`, so the backup holds the current original. Reload the window afterwards. Reinstalling the extension also brings back clean files.

## Keep it applied after Claude Code updates

Run the script again after an update, or register a scheduled task that runs it at logon and every 4 hours:

```powershell
$script  = (Resolve-Path .\inject-bpm-style.ps1).Path
$action  = New-ScheduledTaskAction -Execute 'powershell.exe' `
           -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`" -Quiet"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$trigger.Repetition = (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours 4)).Repetition
Register-ScheduledTask -TaskName 'claude-code-style' -Action $action -Trigger $trigger
```

If registration fails with "Access is denied", run it from an elevated PowerShell. A console window may flash briefly on each run.

`-Quiet` writes to `inject-bpm-style.log` only. The log is never trimmed and is safe to delete. Exit codes: `0` applied or already current, `1` nothing to do (for example, no Claude Code installation found) or an unexpected error (see the log), `2` the VS Code extensions folder or a source stylesheet is missing.

## Customize

Edit the CSS files and run the script again; the change in the source hash makes it re-inject. Some notes:

- Font family and size are the variables at the top of `bpm-font.css`.
- Colors are the `--bpm-*` variables at the top of `bpm-theme.css` (classic look only).
- Claude Code's CSS class names are hashed (`userMessage_07S1Yg`), so the rules match prefixes such as `[class*="userMessage_"]`. Hashes have stayed stable across many releases, but a Claude Code update can still rename a component and break a rule.
- Keep `inject-bpm-style.ps1` saved as UTF-8 **with BOM**. Windows PowerShell 5.1 misreads a BOM-less file that contains non-ASCII characters.

## What it does not style

The plan preview that opens in a separate editor tab is a different webview, whose HTML and `<style>` are embedded in the extension's JavaScript. It is left alone on purpose: see [plan-preview-styling.md](plan-preview-styling.md) (Hebrew).

## Test bench

`test/index.html` is a static page for trying the stylesheets of the classic look in a browser (it does not load the new-look sheets). It expects a copy of Claude Code's original `index.css` at `reference/index.css.pristine.css`, which is not part of this repo. Copy `index.css` (or `index.css.bpm-pristine.bak`) from your extension folder there to use it.

## Compatibility

Developed and used with Claude Code 2.1.347 in VS Code 1.150 on Windows 11.
