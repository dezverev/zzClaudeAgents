# Single-selected-solution contract for zz-designplanner (PowerShell port).
#
# Behaviour mirrors zz-designplanner-solution.sh exactly; see that file for the
# rationale. Wired from .claude/settings.json two ways on Windows installs:
#
#   zz-designplanner-solution.ps1 gate     <- PreToolUse, matcher "Agent|Task"
#   zz-designplanner-solution.ps1 verify   <- PostToolUse, matcher "Agent|Task"

param([string]$Mode = 'gate')

$ErrorActionPreference = 'Stop'

$raw = [Console]::In.ReadToEnd()
if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
try { $body = $raw | ConvertFrom-Json } catch { exit 0 }

if ($body.tool_input.subagent_type -ne 'zz-designplanner') { exit 0 }
$prompt = [string]$body.tool_input.prompt

function Get-SelectedTitles([string]$Text) {
  $titles = @()
  foreach ($line in ($Text -split "`r?`n")) {
    if ($line -match '^[ \t*`_>#-]*[Ss]elected [Ss]olution:?\**:?[ \t]*(.*)$') {
      $v = $Matches[1].Trim().Trim('*', '`', '_', ' ').TrimEnd('.', ' ')
      if ($v -ne '') { $titles += $v }
    }
  }
  return @($titles)
}

function Get-Normalized([string]$Value) {
  $v = $Value.ToLower() -replace '[`"''*_]', ''
  $v = ($v -replace '\s+', ' ').Trim()
  return ($v -replace '\.+$', '')
}

function Write-Deny([string]$Reason) {
  @{ hookSpecificOutput = @{
      hookEventName            = 'PreToolUse'
      permissionDecision       = 'deny'
      permissionDecisionReason = $Reason
  } } | ConvertTo-Json -Depth 6 -Compress
  exit 0
}
function Write-Block([string]$Reason) {
  @{ decision = 'block'; reason = $Reason } | ConvertTo-Json -Depth 6 -Compress
  exit 0
}

switch ($Mode) {

  'gate' {
    # @(...) at the call site: a single-element array unrolls to a bare
    # string on return, and indexing that yields its first character.
    $titles = @(Get-SelectedTitles $prompt)

    if ($titles.Count -eq 0) {
      Write-Deny @'
zz-designplanner dispatch rejected: no selected solution named. The planner turns exactly ONE already-chosen approach into a staged design — it will not choose for you, and asking it to is how a comparison quietly becomes a decision nobody made. Name the choice on its own line:

  Selected solution: <exact title of the one approach to design>

If the choice is not made yet, that is a different call: run `zz-brainstormer` for materially distinct options and tradeoffs, then you or the user pick one. Rejected alternatives can still be included as context below that line — just do not ask the planner to weigh them.
'@
    }

    if ($titles.Count -gt 1) {
      $list = ($titles | ForEach-Object { "  - $_" }) -join "`n"
      Write-Deny @"
zz-designplanner dispatch rejected: $($titles.Count) solutions named, but the planner designs exactly one:

$list

Select one yourself (or ask the user) and dispatch with that single ``Selected solution:`` line. If you want the tradeoffs compared first, that is ``zz-brainstormer``, not the planner.
"@
    }

    if ($titles[0].Length -lt 8) {
      Write-Deny "zz-designplanner dispatch rejected: the selected solution title ``$($titles[0])`` is too short to identify an approach. Give the solution's full title — the planner must echo it back, and the parent must be able to tell which approach the returned design belongs to."
    }
    exit 0
  }

  'verify' {
    $expectedList = @(Get-SelectedTitles $prompt)
    if ($expectedList.Count -eq 0) { exit 0 }   # gate did not run or was bypassed
    $expected = $expectedList[0]

    function Get-ReportText($Response) {
      if ($null -eq $Response) { return '' }
      if ($Response -is [string]) { return $Response }
      if ($Response -is [array]) { return (($Response | ForEach-Object { $_.text }) -join "`n") }
      if ($Response.content -is [string]) { return $Response.content }
      if ($Response.content -is [array]) { return (($Response.content | ForEach-Object { $_.text }) -join "`n") }
      if ($Response.output) { return [string]$Response.output }
      if ($Response.text)   { return [string]$Response.text }
      return ''
    }
    $report = Get-ReportText $body.tool_response
    if ([string]::IsNullOrWhiteSpace($report)) { exit 0 }

    # A planner that legitimately refused (its documented blocked shape) is not
    # a drifted plan — leave it for the parent to read.
    foreach ($line in ($report -split "`r?`n")) {
      if ($line -match '^[ \t]*##[ \t]+[Bb]locked[ \t]*$') { exit 0 }
    }

    $actualList = @(Get-SelectedTitles $report)
    if ($actualList.Count -eq 0) {
      Write-Block @"
The returned design does not state which solution it designs. Its ``## Summary`` must carry ``**Selected solution:** <exact title>``, echoing the dispatched title verbatim:

  dispatched: $expected

Without that line you cannot tell whether this plan belongs to the approach you selected. Do not implement against it — redispatch the planner with the same single ``Selected solution:`` line and require the echo.
"@
    }

    $actual = $actualList[0]
    if ((Get-Normalized $actual) -ne (Get-Normalized $expected)) {
      Write-Block @"
The returned design names a different solution than the one dispatched:

  dispatched: $expected
  returned:   $actual

The planner does not get to reselect the approach — that decision is yours or the user's. Either it drifted to a different solution, or the titles disagree in a way that will mislead every later reader of this design. Do not implement against it: read the plan, decide which title is correct, and redispatch with one unambiguous ``Selected solution:`` line. If you genuinely want the other approach, that is a new selection to make deliberately, not a side effect of a planning call.
"@
    }
    exit 0
  }
}

exit 0
