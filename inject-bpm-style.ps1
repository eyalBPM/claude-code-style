<#
.SYNOPSIS
    Injects the BPM style layer (bpm-rtl.css, bpm-font.css, bpm-theme.css, bpm-newlook.css) into the Claude Code
    webview stylesheets, and takes it back out again.

.DESCRIPTION
    The Claude Code panel in VS Code is a webview — a plain web app whose stylesheet
    sits on disk at
        %USERPROFILE%\.vscode\extensions\anthropic.claude-code-<version>\webview\index.css
    A webview is a sandbox: no extension can style another extension's webview
    through an API, so editing that file is the only way in. This script appends our
    block to the end of it, between markers, keeping a pristine copy alongside.

    Every Claude Code update installs a NEW versioned folder with a clean index.css
    and marks the old one obsolete, so the injection has to be re-applied after each
    update. That is what the logon scheduled task is for — the script is idempotent,
    so a run with nothing to do costs nothing.

    Since 2.1.34x the webview has two stylesheets and loads exactly one of them:
    newLook.css when the setting claudeCode.newLook is on, index.css otherwise. Both
    are injected, each with its own source list (see $TargetSpecs), so switching the
    look in Settings never leaves the panel unstyled.

.PARAMETER Revert
    Restore each target from its pristine backup and delete the backup. Leaves
    Claude Code exactly as it shipped.

.PARAMETER Clean
    Strip our block by its markers, without needing the backup. The fallback for the
    case where the .bak was lost; -Revert is the normal way back.

.PARAMETER Quiet
    Log to file only, no console output. Used by the scheduled task.

.EXAMPLE
    .\inject-bpm-style.ps1            # apply / re-apply
    .\inject-bpm-style.ps1 -Revert    # back to Claude Code's original style
    .\inject-bpm-style.ps1 -Clean     # strip our block when the backup is gone

.NOTES
    Version 1.6.0 — 2026-12-15
    Reload the VS Code window afterwards for the change to take effect.
#>

[CmdletBinding()]
param(
    [switch]$Revert,
    [switch]$Clean,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

$Root       = Split-Path -Parent $MyInvocation.MyCommand.Path
$RtlCss     = "$Root\bpm-rtl.css"
$FontCss    = "$Root\bpm-font.css"
$ThemeCss   = "$Root\bpm-theme.css"
$NewLookCss = "$Root\bpm-newlook.css"
# Which of our stylesheets goes into which of Claude Code's. The theme stays out of
# newLook.css on purpose: the new look derives ~100 --app-* variables on
# body[data-look=new] (dark/light branches by VS Code theme), which bpm-theme.css's
# html{} overrides cannot reach — half-applied it would be worse than none. Until a
# new-look theme exists, the new look runs on a stock VS Code theme plus our RTL
# and font, plus a few theme-relative tweaks of its own (bpm-newlook.css).
$TargetSpecs = @(
    @{ File = 'index.css';   Sources = @($RtlCss, $FontCss, $ThemeCss) },
    @{ File = 'newLook.css'; Sources = @($RtlCss, $FontCss, $NewLookCss) }
)
$LogFile    = "$Root\inject-bpm-style.log"
$BackupExt  = '.bpm-pristine.bak'
$MarkStart  = '/* ===== BPM CLAUDE STYLE :: START — do not edit here, edit D:\BPM\claude-code-style ===== */'
$MarkEnd    = '/* ===== BPM CLAUDE STYLE :: END ===== */'
$Version    = '1.6.0'
# Exactly what sits between Anthropic's last byte and our marker. Written on inject
# and removed on reconcile, so the round trip is byte-exact in both directions.
$Separator  = "`r`n`r`n"

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    Add-Content -LiteralPath $LogFile -Value $line -Encoding utf8
    if (-not $Quiet) {
        $color = switch ($Level) { 'ERROR' { 'Red' } 'WARN' { 'Yellow' } 'OK' { 'Green' } default { 'Gray' } }
        Write-Host $line -ForegroundColor $color
    }
}

# --- pre-flight -------------------------------------------------------------
# A scheduled task that silently does nothing is worse than one that fails loudly,
# so every missing input is named explicitly.
if (-not ($Revert -or $Clean)) {
    $missing = $TargetSpecs.Sources | Sort-Object -Unique | Where-Object { -not (Test-Path -LiteralPath $_) }
    if ($missing) {
        Write-Log "source stylesheet missing: $($missing -join ', ')" 'ERROR'
        exit 2
    }
}

# --- locate the targets -----------------------------------------------------
# Resolved by glob, never by pinned version: the folder is renamed on every update.
# VS Code keeps the previous version's folder around until it garbage-collects it and
# lists it in .obsolete; injecting there would be writing to a folder about to be
# deleted, so those are skipped.
$ExtRoot = Join-Path $env:USERPROFILE '.vscode\extensions'
if (-not (Test-Path -LiteralPath $ExtRoot)) {
    Write-Log "VS Code extensions folder not found: $ExtRoot" 'ERROR'
    exit 2
}

$obsolete = @{}
$obsoleteFile = Join-Path $ExtRoot '.obsolete'
if (Test-Path -LiteralPath $obsoleteFile) {
    try {
        $json = Get-Content -LiteralPath $obsoleteFile -Raw | ConvertFrom-Json
        foreach ($p in $json.PSObject.Properties) { if ($p.Value) { $obsolete[$p.Name] = $true } }
    } catch {
        Write-Log "could not parse .obsolete, treating every version as active: $($_.Exception.Message)" 'WARN'
    }
}

$targets = @()
foreach ($dir in Get-ChildItem -LiteralPath $ExtRoot -Directory -Filter 'anthropic.claude-code-*') {
    if ($obsolete.ContainsKey($dir.Name)) {
        Write-Log "skipping obsolete version: $($dir.Name)"
        continue
    }
    # A version that predates the new look simply has no newLook.css; that is not
    # an error, the target is just absent there.
    foreach ($t in $TargetSpecs) {
        $css = Join-Path $dir.FullName "webview\$($t.File)"
        if (Test-Path -LiteralPath $css) { $targets += @{ Path = $css; Sources = $t.Sources } }
    }
}

if (-not $targets) {
    Write-Log 'no active Claude Code installation found — nothing to do' 'WARN'
    exit 1
}

# --- helpers ----------------------------------------------------------------
function Get-SourceStamp {
    # Short hash of a target's source stylesheets. It rides along in the START marker
    # so a run can tell "already current" from "sources changed" without diffing the
    # whole file — the scheduled task repeats and must be a genuine no-op when nothing
    # moved. Per target, because the two targets carry different source lists.
    param([string[]]$Sources)
    $sha = [System.Security.Cryptography.SHA1]::Create()
    try {
        $all = [byte[]]@()
        foreach ($src in $Sources) { $all += [System.IO.File]::ReadAllBytes($src) }
        return [System.BitConverter]::ToString($sha.ComputeHash($all)).Replace('-', '').Substring(0, 10).ToLower()
    } finally { $sha.Dispose() }
}

function Get-Bom {
    param([string]$Path)
    $head = [byte[]]::new(3)
    $fs = [System.IO.File]::OpenRead($Path)
    try { $null = $fs.Read($head, 0, 3) } finally { $fs.Dispose() }
    if ($head[0] -eq 0xEF -and $head[1] -eq 0xBB -and $head[2] -eq 0xBF) { return $true }
    return $false
}

# --- work -------------------------------------------------------------------
$applied = 0
$skipped = 0
foreach ($entry in $targets) {
    $target  = $entry.Path
    $Sources = $entry.Sources
    $backup  = "$target$BackupExt"
    $label   = '{0}\{1}' -f (Split-Path (Split-Path (Split-Path $target -Parent) -Parent) -Leaf), (Split-Path $target -Leaf)
    $stamp   = if ($Revert -or $Clean) { '' } else { Get-SourceStamp -Sources $Sources }
    $stamped = "$MarkStart /* stamp:$stamp */"

    if ($Clean) {
        $text = [System.IO.File]::ReadAllText($target, [System.Text.Encoding]::UTF8)
        $i = $text.IndexOf($MarkStart)
        $j = $text.IndexOf($MarkEnd)
        if ($i -lt 0 -or $j -lt 0) { Write-Log "$label : no BPM block found, left untouched"; continue }
        $end = $j + $MarkEnd.Length
        # swallow the newline that precedes the block, so repeated apply/clean cycles
        # do not accumulate blank lines
        while ($i -gt 0 -and ($text[$i - 1] -eq "`n" -or $text[$i - 1] -eq "`r")) { $i-- }
        $stripped = $text.Substring(0, $i) + $text.Substring($end)
        [System.IO.File]::WriteAllText($target, $stripped, (New-Object System.Text.UTF8Encoding((Get-Bom $target))))
        Write-Log "$label : BPM block stripped" 'OK'
        $applied++
        continue
    }

    if ($Revert) {
        if (Test-Path -LiteralPath $backup) {
            Copy-Item -LiteralPath $backup -Destination $target -Force
            Remove-Item -LiteralPath $backup -Force
            Write-Log "$label : restored from pristine backup" 'OK'
            $applied++
        } else {
            Write-Log "$label : no backup found — run with -Clean to strip the block instead" 'WARN'
        }
        continue
    }

    # --- reconcile the baseline before anything else -------------------------
    # The backup must always hold ANTHROPIC's current stylesheet, never ours: we
    # rebuild the target from it on every run, so a stale baseline would silently
    # undo a Claude Code styling change and pin the panel to an old build forever.
    #
    # What must never happen is re-taking the baseline from a file we already
    # patched — that folds our block into the "pristine" copy and it compounds on
    # every run. So the live file is classified first:
    #   no marker      -> the file is Anthropic's, as shipped. Baseline = the file.
    #   marker present -> the file is ours. Anthropic's part is everything BEFORE
    #                     the marker, so the baseline is that prefix.
    # Either way the comparison is against real Anthropic bytes, and the backup
    # heals itself when Claude Code updates in place.
    $liveBytes = [System.IO.File]::ReadAllBytes($target)
    $live      = [System.Text.Encoding]::UTF8.GetString($liveBytes)
    $markerAt  = $live.IndexOf($MarkStart)

    if ($markerAt -ge 0) {
        # byte offset, not char offset: the file may hold multi-byte characters
        $prefixBytes = [System.Text.Encoding]::UTF8.GetByteCount($live.Substring(0, $markerAt))
        # Remove EXACTLY the separator we prepend to the block, never "all trailing
        # newlines": Anthropic's file ends with a newline of its own, and eating it
        # would make the backup differ from what they shipped and raise a phantom
        # "their stylesheet changed" on the very next run.
        $sepBytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($Separator)
        $cut = $prefixBytes
        if ($cut -ge $sepBytes.Length) {
            $matches = $true
            for ($k = 0; $k -lt $sepBytes.Length; $k++) {
                if ($liveBytes[$cut - $sepBytes.Length + $k] -ne $sepBytes[$k]) { $matches = $false; break }
            }
            if ($matches) { $cut -= $sepBytes.Length }
        }
        $baseline = [byte[]]::new($cut)
        [System.Array]::Copy($liveBytes, 0, $baseline, 0, $cut)
    } else {
        $baseline = $liveBytes
    }

    $baselineChanged = $false
    if (-not (Test-Path -LiteralPath $backup)) {
        [System.IO.File]::WriteAllBytes($backup, $baseline)
        $baselineChanged = $true
        Write-Log "$label : pristine backup created ($($baseline.Length) bytes)"
    } else {
        $known = [System.IO.File]::ReadAllBytes($backup)
        $same  = $known.Length -eq $baseline.Length
        if ($same) {
            for ($k = 0; $k -lt $known.Length; $k++) {
                if ($known[$k] -ne $baseline[$k]) { $same = $false; break }
            }
        }
        if (-not $same) {
            [System.IO.File]::WriteAllBytes($backup, $baseline)
            $baselineChanged = $true
            Write-Log "$label : Claude Code's own stylesheet changed — baseline refreshed ($($known.Length) -> $($baseline.Length) bytes)" 'WARN'
        }
    }

    # Already carrying exactly these sources, on top of an unchanged baseline?
    # Then this run has nothing to do.
    if (-not $baselineChanged -and $live.Contains($stamped)) {
        Write-Log "$label : already current (stamp:$stamp), skipped"
        $skipped++
        continue
    }

    # Always rebuild from the pristine copy, so runs never stack on each other and
    # editing the source CSS is picked up by simply running the script again.
    $pristine = [System.IO.File]::ReadAllBytes($backup)

    $block = New-Object System.Text.StringBuilder
    [void]$block.Append($Separator)
    [void]$block.AppendLine($stamped)
    [void]$block.AppendLine("/* injected $(Get-Date -Format 'yyyy-MM-dd HH:mm') by inject-bpm-style.ps1 v$Version */")
    foreach ($src in $Sources) {
        [void]$block.AppendLine()
        [void]$block.AppendLine([System.IO.File]::ReadAllText($src, [System.Text.Encoding]::UTF8))
    }
    [void]$block.AppendLine($MarkEnd)

    # Append as bytes onto the untouched original, so the pristine part of the file
    # is preserved byte for byte and its BOM (if any) is never disturbed.
    $blockBytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($block.ToString())
    $out = [byte[]]::new($pristine.Length + $blockBytes.Length)
    [System.Array]::Copy($pristine, 0, $out, 0, $pristine.Length)
    [System.Array]::Copy($blockBytes, 0, $out, $pristine.Length, $blockBytes.Length)
    [System.IO.File]::WriteAllBytes($target, $out)

    Write-Log ("{0} : injected {1:N0} bytes" -f $label, $blockBytes.Length) 'OK'
    $applied++
}

if ($applied -eq 0) {
    if ($skipped -gt 0) { exit 0 }   # everything already current — a healthy no-op
    Write-Log 'nothing changed' 'WARN'
    exit 1
}

Write-Log "done ($applied target(s)). Reload the VS Code window to see it."
exit 0
