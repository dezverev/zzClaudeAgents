# Remove the zz-* subagent set from a target repository (PowerShell port).
#
#   .\uninstall.ps1 [-Target <path>] [-DryRun] [-Force]
#
# Behaviour mirrors uninstall.sh exactly; see that file for the rationale. A
# file whose hash no longer matches the manifest is kept and reported, not
# deleted, unless -Force is given. Needs nothing from the source repo.

[CmdletBinding()]
param(
  [Parameter(Position = 0)] [string] $Target = (Get-Location).Path,
  [switch] $DryRun,
  [switch] $Force
)

$ErrorActionPreference = 'Stop'

$ZzPattern   = '/\.claude/hooks/zz-'
$MarkStart   = '<!-- zz-claude-subagents:start -->'
$MarkEnd     = '<!-- zz-claude-subagents:end -->'
$ManifestRel = '.claude/zz-agents-manifest.json'

function Say  ([string]$m) { Write-Host $m }
function Step ([string]$m) { Write-Host "  $m" }
function Die  ([string]$m) { Write-Host "error: $m" -ForegroundColor Red; exit 1 }

if (-not (Test-Path -LiteralPath $Target -PathType Container)) { Die "target directory does not exist: $Target" }
$Target = (Resolve-Path -LiteralPath $Target).Path
$manifestPath = Join-Path $Target $ManifestRel

if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
  Die @"
no zz-agents manifest at $manifestPath — the set does not appear to be installed here.
If you installed it by hand, remove .claude/agents/zz-*.md and .claude/hooks/zz-* yourself,
strip the zz hook entries from .claude/settings.json, and delete the
zz-claude-subagents block from CLAUDE.md.
"@
}

$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json

Say "Removing the zz-* subagent set"
Say "  from: $Target"
Say "  installed: $($manifest.installedAt) (source $($manifest.sourceCommit))"
if ($DryRun) { Say "  (dry run — nothing will be deleted)" }
Say ""

# ---------------------------------------------------------------- files ------
Say "Files:"
$kept = 0; $removed = 0; $missing = 0; $self = @()
foreach ($prop in $manifest.files.PSObject.Properties) {
  $rel = $prop.Name
  $want = [string]$prop.Value
  # Defer our own removal: if any file is kept, the user needs this script to
  # still be here to re-run with -Force.
  if ($rel -like '.claude/zz-uninstall.*') { $self += $rel; continue }
  $path = Join-Path $Target $rel
  if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Step "gone       $rel"; $missing++; continue }
  $have = (Get-FileHash -LiteralPath $path).Hash.ToLower()
  if ($have -ne $want -and -not $Force) {
    Step "KEPT       $rel  (modified since install — use -Force to delete)"
    $kept++
    continue
  }
  if ($have -ne $want) { Step "remove     $rel  (modified; -Force)" } else { Step "remove     $rel" }
  $removed++
  if (-not $DryRun) { Remove-Item -LiteralPath $path -Force }
}

# ------------------------------------------------------------- settings ------
Say ""
Say "Unwiring .claude/settings.json:"
$settingsPath = Join-Path $Target '.claude/settings.json'
if (Test-Path -LiteralPath $settingsPath -PathType Leaf) {
  $settings = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
  $before = 0; $after = 0
  if ($settings.PSObject.Properties['hooks']) {
    $before = @($settings.hooks.PSObject.Properties | ForEach-Object { @($_.Value) } |
                ForEach-Object { @($_.hooks) }).Count
    $keptEvents = [ordered]@{}
    foreach ($ev in $settings.hooks.PSObject.Properties) {
      $groups = @()
      foreach ($g in @($ev.Value)) {
        $entries = @(@($g.hooks) | Where-Object { [string]$_.command -notmatch $ZzPattern })
        if ($entries.Count -gt 0) { $g.hooks = [object[]]$entries; $groups += $g }
      }
      if ($groups.Count -gt 0) { $keptEvents[$ev.Name] = [object[]]$groups }
    }
    if ($keptEvents.Count -eq 0) { $settings.PSObject.Properties.Remove('hooks') }
    else { $settings.hooks = [PSCustomObject]$keptEvents }
    if ($settings.PSObject.Properties['hooks']) {
      $after = @($settings.hooks.PSObject.Properties | ForEach-Object { @($_.Value) } |
                 ForEach-Object { @($_.hooks) }).Count
    }
  }
  Step "$($before - $after) zz hook entries removed, $after of your own kept"
  $isEmpty = @($settings.PSObject.Properties).Count -eq 0
  if (-not $DryRun) {
    if ($isEmpty) { Remove-Item -LiteralPath $settingsPath -Force; Step "settings.json held nothing else — removed" }
    else { ($settings | ConvertTo-Json -Depth 20) + "`n" | Set-Content -LiteralPath $settingsPath -NoNewline -Encoding UTF8 }
  } elseif ($isEmpty) { Step "settings.json holds nothing else — would be removed" }
} else {
  Step "no settings.json present"
}

# ------------------------------------------------------------- CLAUDE.md -----
Say ""
Say "Parent contract in CLAUDE.md:"
$claudeMd = Join-Path $Target 'CLAUDE.md'
if (Test-Path -LiteralPath $claudeMd -PathType Leaf) {
  $lines = @(Get-Content -LiteralPath $claudeMd)
  if ($lines -match [regex]::Escape($MarkStart)) {
    Step "removing the zz-claude-subagents block"
    if (-not $DryRun) {
      $out = @(); $skip = $false
      foreach ($line in $lines) {
        if ($line -match [regex]::Escape($MarkStart)) { $skip = $true; continue }
        if ($skip) { if ($line -match [regex]::Escape($MarkEnd)) { $skip = $false }; continue }
        $out += $line
      }
      while ($out.Count -gt 0 -and [string]::IsNullOrWhiteSpace($out[-1])) { $out = $out[0..($out.Count - 2)] }
      if ($out.Count -gt 0) {
        ($out -join "`n") + "`n" | Set-Content -LiteralPath $claudeMd -NoNewline -Encoding UTF8
        Step "kept the rest of your CLAUDE.md"
      } else {
        Remove-Item -LiteralPath $claudeMd -Force
        Step "CLAUDE.md held nothing else — removed"
      }
    }
  } else { Step "no zz-claude-subagents block found — left alone" }
} else { Step "no CLAUDE.md present" }

# -------------------------------------------------------------- manifest -----
if (-not $DryRun) {
  if ($kept -gt 0) {
    Say ""
    Say "Manifest and uninstaller kept: $kept modified file(s) were not removed."
    Say "Re-run with -Force to finish, or delete them yourself."
  } else {
    # Everything else is gone, so remove ourselves last.
    foreach ($sf in $self) {
      $sp = Join-Path $Target $sf
      if (Test-Path -LiteralPath $sp -PathType Leaf) { Remove-Item -LiteralPath $sp -Force }
    }
    Remove-Item -LiteralPath $manifestPath -Force
    foreach ($d in @('.claude/hooks/tests', '.claude/hooks', '.claude/agents', '.claude')) {
      $p = Join-Path $Target $d
      if (Test-Path -LiteralPath $p -PathType Container) {
        if (@(Get-ChildItem -LiteralPath $p -Force).Count -eq 0) { Remove-Item -LiteralPath $p -Force }
      }
    }
  }
}

Say ""
if ($DryRun) {
  Say "Dry run complete. Nothing was deleted."
} else {
  Say "Removed $removed file(s); kept $kept; $missing already gone."
  if ($kept -gt 0) { Say "Re-run with -Force to delete the kept file(s) and the manifest." }
}
exit 0
