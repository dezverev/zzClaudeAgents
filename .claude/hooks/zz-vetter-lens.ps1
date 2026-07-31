# Three-lens completeness for zz-vetter dispatches (PowerShell port).
#
# Behaviour mirrors zz-vetter-lens.sh exactly; see that file for the rationale.
# Wired from .claude/settings.json three ways on Windows installs:
#
#   zz-vetter-lens.ps1 gate    <- PreToolUse, matcher "Agent|Task"
#   zz-vetter-lens.ps1 reset   <- UserPromptSubmit
#   zz-vetter-lens.ps1 stop    <- Stop

param([string]$Mode = 'gate')

$ErrorActionPreference = 'Stop'

$raw = [Console]::In.ReadToEnd()
if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
try { $body = $raw | ConvertFrom-Json } catch { exit 0 }

$lenses  = @('research-grounding', 'feasibility-live-tree', 'consistency-severity')
$session = if ($body.session_id) { [string]$body.session_id } else { 'default' }
$stateDir  = Join-Path ([System.IO.Path]::GetTempPath()) "claude-zz-vetter/$session"
$lensFile  = Join-Path $stateDir 'turn-lenses'
$nudgeFile = Join-Path $stateDir 'turn-nudged'

function Write-Deny([string]$Reason) {
  @{ hookSpecificOutput = @{
      hookEventName            = 'PreToolUse'
      permissionDecision       = 'deny'
      permissionDecisionReason = $Reason
  } } | ConvertTo-Json -Depth 6 -Compress
  exit 0
}
function Get-RanLenses {
  if (-not (Test-Path -LiteralPath $lensFile -PathType Leaf)) { return @() }
  return @(Get-Content -LiteralPath $lensFile | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
}

switch ($Mode) {

  'reset' {
    Remove-Item -LiteralPath $lensFile, $nudgeFile -Force -ErrorAction SilentlyContinue
    exit 0
  }

  'gate' {
    if ($body.tool_input.subagent_type -ne 'zz-vetter') { exit 0 }
    $prompt = [string]$body.tool_input.prompt

    # Only explicit `Lens:` lines count. Lens names mentioned in prose must not
    # be read as a selection.
    $found = @()
    foreach ($line in ($prompt -split "`r?`n")) {
      if ($line -match '^[ \t]*[Ll]ens:[ \t]*(.*)$') {
        $found += $Matches[1].Trim().Trim('`').TrimEnd('.').ToLower()
      }
    }

    if ($found.Count -eq 0) {
      Write-Deny @'
zz-vetter dispatch rejected: no lens named. Every vetter runs exactly one lens, and the value of the set is three independent reports on the same artifact — so name it on its own line:

  Lens: research-grounding      — are the claims grounded in real evidence?
  Lens: feasibility-live-tree   — does it actually work against the current tree?
  Lens: consistency-severity    — is it internally consistent, and is severity honest?

Launch all three in parallel in a single message, each with the same artifact paths, the specific claim to verify, relevant symbols and search terms, and known concerns.
'@
    }
    if ($found.Count -gt 1) {
      Write-Deny "zz-vetter dispatch rejected: $($found.Count) ``Lens:`` lines in one prompt. One vetter runs one lens — a single agent covering several lenses is exactly the merged perspective the three-way split exists to prevent. Split this into separate dispatches, one lens each, launched in parallel."
    }

    $lens = $found[0]
    if ($lenses -notcontains $lens) {
      Write-Deny "zz-vetter dispatch rejected: ``$lens`` is not a lens. Use exactly one of: research-grounding, feasibility-live-tree, consistency-severity."
    }

    New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
    $ran = Get-RanLenses
    if ($ran -contains $lens) {
      $remaining = @($lenses | Where-Object { $ran -notcontains $_ })
      if ($remaining.Count -gt 0) {
        Write-Deny "zz-vetter dispatch rejected: the ``$lens`` lens already ran this turn. Duplicating a lens buys no independence — it re-asks the same question. Dispatch the lens(es) still missing instead: $($remaining -join ' ')"
      }
      Write-Deny "zz-vetter dispatch rejected: the ``$lens`` lens already ran this turn, and all three lenses are complete. Read the three reports and act on their blockers rather than re-running one."
    }
    Add-Content -LiteralPath $lensFile -Value $lens
    exit 0
  }

  'stop' {
    if (-not (Test-Path -LiteralPath $lensFile -PathType Leaf)) { exit 0 }
    # Set while the model is already continuing because of a stop hook.
    if ($body.stop_hook_active -eq $true) { exit 0 }

    $ran     = Get-RanLenses
    $missing = @($lenses | Where-Object { $ran -notcontains $_ })
    if ($ran.Count -eq 0) { exit 0 }
    if ($missing.Count -eq 0) { exit 0 }

    # One nudge per distinct incomplete set.
    $signature = ($missing -join '')
    if (Test-Path -LiteralPath $nudgeFile -PathType Leaf) {
      if ((Get-Content -LiteralPath $nudgeFile) -contains $signature) { exit 0 }
    }
    New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
    Add-Content -LiteralPath $nudgeFile -Value $signature

    @{
      decision = 'block'
      reason   = @"
Incomplete vetting: you ran $($ran -join ' ') but not $($missing -join ' ').

The three lenses are deliberately blind to each other, and the signal is in comparing independent reports — a repeated concern across two lenses is higher-confidence than any single verdict, and one lens alone cannot tell you which kind of finding you are looking at. Launch the missing lens(es) now, in parallel in a single message, with the same artifact paths, the specific claim to verify, relevant symbols and search terms, and known concerns.

If you deliberately want a single-lens check here, say so plainly and stop again — this will not ask twice.
"@
    } | ConvertTo-Json -Depth 6 -Compress
    exit 0
  }
}

exit 0
