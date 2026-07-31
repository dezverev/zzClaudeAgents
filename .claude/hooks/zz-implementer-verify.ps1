# Handoff verification for zz-implementer returns (PowerShell port).
#
# Behaviour mirrors zz-implementer-verify.sh exactly; see that file for the
# rationale. Wired from .claude/settings.json as a PostToolUse hook with matcher
# "Agent|Task" on Windows installs.

$ErrorActionPreference = 'Stop'

$raw = [Console]::In.ReadToEnd()
if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
try { $body = $raw | ConvertFrom-Json } catch { exit 0 }

if ($body.tool_input.subagent_type -ne 'zz-implementer') { exit 0 }

$session  = if ($body.session_id) { [string]$body.session_id } else { 'default' }
$stateDir = Join-Path ([System.IO.Path]::GetTempPath()) "claude-zz-implementer/$session"
$active   = Join-Path $stateDir 'active'
if (-not (Test-Path -LiteralPath $active -PathType Leaf)) { exit 0 }

$snapshot = @{}
foreach ($line in Get-Content -LiteralPath $active) {
  if ($line -match '^([A-Z]+)=(.*)$') { $snapshot[$Matches[1]] = $Matches[2] }
}
Remove-Item -LiteralPath $active -Force -ErrorAction SilentlyContinue

$run    = [string]$snapshot['RUN']
$doc    = [string]$snapshot['DOC']
$ledger = [string]$snapshot['LEDGER']
$cwd    = [string]$snapshot['CWD']
if ([string]::IsNullOrWhiteSpace($run) -or [string]::IsNullOrWhiteSpace($doc)) { exit 0 }
if ([string]::IsNullOrWhiteSpace($cwd)) { $cwd = (Get-Location).Path }

function Get-FileHashOrDash([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '-' }
  return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

# --- the child's report -------------------------------------------------------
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

$state = 'await-status'; $status = ''; $conf = -1; $cur = ''; $reason = 0; $clar = 0
$reportErr = ''
foreach ($lineRaw in ($report -split "`r?`n")) {
  if ($reportErr -ne '') { break }
  $t = $lineRaw.Trim()
  $h = ''
  if ($t -match '^##[ \t]+(.+?)[ \t]*#*$') { $h = ($Matches[1] -replace '[ \t]+', ' ').Trim().ToLower() }

  switch ($state) {
    'await-status' {
      if ($t -eq '') { break }
      if ($h -ne 'status') { $reportErr = 'status-heading-missing|The report must begin with a `## Status` heading.'; break }
      $state = 'await-status-value'
    }
    'await-status-value' {
      if ($t -eq '') { break }
      if ($t -notin @('completed', 'needs-decomposition', 'blocked')) {
        $reportErr = "status-value-invalid|``## Status`` must be followed by exactly one of: completed, needs-decomposition, blocked (got ""$t"")."; break
      }
      $status = $t; $state = 'await-confidence'
    }
    'await-confidence' {
      if ($t -eq '') { break }
      if ($h -ne 'confidence') { $reportErr = "confidence-not-after-status|``## Confidence`` must immediately follow the Status value (found ""$t"")."; break }
      $state = 'await-confidence-value'
    }
    'await-confidence-value' {
      if ($t -eq '') { break }
      if ($t -notmatch '^(0|[1-9][0-9]?|100)%$') {
        $reportErr = "confidence-value-format|``## Confidence`` must be one integer percentage from 0% through 100% (got ""$t"")."; break
      }
      $conf = [int]($t -replace '%$', ''); $state = 'body'
    }
    'body' {
      if ($h -ne '') { $cur = $h; break }
      if ($t -eq '') { break }
      if ($cur -eq 'low-confidence reason') { $reason++ }
      if ($cur -eq 'clarifications needed') { $clar++ }
    }
  }
}
if ($reportErr -eq '') {
  if ($status -eq '') { $reportErr = 'status-heading-missing|The report must begin with a `## Status` heading.' }
  elseif ($conf -lt 0) { $reportErr = 'confidence-heading-missing|The report must contain a `## Confidence` heading with an integer percentage.' }
  elseif ($conf -lt 80 -and $status -eq 'completed') { $reportErr = 'completed-below-threshold|Status `completed` is not permitted below 80% confidence.' }
  elseif ($conf -lt 80 -and $reason -eq 0) { $reportErr = 'low-confidence-reason-missing|Confidence below 80% requires a non-empty `## Low-confidence reason` section.' }
  elseif ($conf -lt 80 -and $clar -eq 0) { $reportErr = 'clarifications-missing|Confidence below 80% requires a non-empty `## Clarifications needed` section.' }
}

$reportOk    = ($reportErr -eq '')
$pieceStatus = if ($reportOk) { $status } else { 'missing or invalid' }
$reportConf  = if ($reportOk) { $conf } else { $null }
$reportErrText = if ($reportErr -ne '') { '[' + ($reportErr -split '\|', 2)[0] + '] ' + ($reportErr -split '\|', 2)[1] } else { '' }

# --- ledger confidence markers ------------------------------------------------
$absLedger  = Join-Path $cwd $ledger
$ledgerMin  = $null
$ledgerCount = 0
$ledgerErr  = ''
if (-not (Test-Path -LiteralPath $absLedger -PathType Leaf)) {
  $ledgerErr = "Ledger not found at $ledger."
} else {
  $prefix = "<!-- zz-confidence:${run}:"
  $suffix = '% -->'
  $phases = New-Object System.Collections.Generic.List[string]
  $scores = New-Object System.Collections.Generic.List[int]
  foreach ($lineRaw in (Get-Content -LiteralPath $absLedger)) {
    # Select on the marker prefix for THIS run, not on the run ID anywhere in
    # the line — prose naming the run must not break parsing, while a marker
    # malformed after the prefix still fails closed below.
    $line = $lineRaw.Trim()
    if (-not $line.StartsWith($prefix)) { continue }
    if (-not $line.EndsWith($suffix))   { $ledgerErr = "Malformed checkpoint marker (must end with ``% -->``): $line"; break }
    $mid = $line.Substring($prefix.Length, $line.Length - $prefix.Length - $suffix.Length)
    $p = $mid.IndexOf(':')
    if ($p -lt 0) { $ledgerErr = "Malformed checkpoint marker (expected <phase>:<score>): $line"; break }
    $phase = $mid.Substring(0, $p); $score = $mid.Substring($p + 1)
    if ($score -notmatch '^(0|[1-9][0-9]?|100)$') { $ledgerErr = "Checkpoint score must be an integer 0-100: $line"; break }
    if ($phase -ne 'initial' -and $phase -ne 'final' -and $phase -notmatch '^milestone-[1-9][0-9]*$') {
      $ledgerErr = "Checkpoint phase must be initial, milestone-N, or final: $line"; break
    }
    $phases.Add($phase); $scores.Add([int]$score)
  }
  if ($ledgerErr -eq '') {
    $n = $phases.Count
    if ($n -eq 0) { $ledgerErr = "No ``<!-- zz-confidence:${run}:<phase>:<NN>% -->`` checkpoint markers were recorded for this run." }
    elseif ($n -lt 2) { $ledgerErr = "At least an ``initial`` and a ``final`` checkpoint marker are required (found $n)." }
    elseif ($phases[0] -ne 'initial') { $ledgerErr = "The first checkpoint marker for this run must be ``initial`` (found ``$($phases[0])``)." }
    elseif ($phases[$n - 1] -ne 'final') { $ledgerErr = "The last checkpoint marker for this run must be ``final`` (found ``$($phases[$n - 1])``)." }
    else {
      for ($i = 1; $i -lt $n - 1; $i++) {
        $want = "milestone-$i"
        if ($phases[$i] -ne $want) { $ledgerErr = "Checkpoint $($i + 1) must be ``$want`` (found ``$($phases[$i])``)."; break }
      }
    }
  }
  if ($ledgerErr -eq '') {
    $n = $scores.Count
    $min = ($scores | Measure-Object -Minimum).Minimum
    $firstLow = -1
    for ($i = 0; $i -lt $n; $i++) { if ($scores[$i] -lt 80) { $firstLow = $i; break } }
    if ($firstLow -ge 0 -and $firstLow -lt $n - 1) {
      if ($firstLow -ne $n - 2) {
        $ledgerErr = "Confidence dropped below 80% at checkpoint $($firstLow + 1) of $n; the run must stop and return at that point, so only a ``final`` marker may follow."
      } elseif ($scores[$n - 1] -gt $scores[$firstLow]) {
        $ledgerErr = "The ``final`` score ($($scores[$n - 1])%) is higher than the sub-threshold checkpoint that should have ended the run ($($scores[$firstLow])%)."
      }
    }
    if ($ledgerErr -eq '') { $ledgerMin = $min; $ledgerCount = $n }
  }
}

# --- state comparison ---------------------------------------------------------
$docUnchanged = $false
$hashAfter = Get-FileHashOrDash (Join-Path $cwd $doc)
if ($hashAfter -ne '-' -and $hashAfter -eq [string]$snapshot['DOCHASH']) { $docUnchanged = $true }

$ledgerUpdated = $false
$ledgerHashAfter = Get-FileHashOrDash $absLedger
if ($ledgerHashAfter -ne '-' -and $ledgerHashAfter -ne [string]$snapshot['LEDGERHASH']) { $ledgerUpdated = $true }

$confEvidence = ($reportOk -and $null -ne $ledgerMin -and $reportConf -eq $ledgerMin)
$confGate     = ($confEvidence -and $ledgerMin -ge 80)
$accepted     = ($reportOk -and $pieceStatus -eq 'completed' -and $confEvidence -and $confGate -and $docUnchanged -and $ledgerUpdated)

# --- verdict ------------------------------------------------------------------
$lineStatus = "- Piece status: $pieceStatus" + $(if ($reportErrText) { " — report contract violated: $reportErrText" } else { '' })
if ($confEvidence) {
  $gateText = if ($confGate) { 'threshold passed' } else { 'BELOW the 80% threshold' }
  $lineConf = "- Confidence evidence: report $reportConf%; $ledgerCount ledger checkpoint(s); ledger minimum $ledgerMin% — matched; $gateText"
} elseif ($ledgerErr -ne '') {
  $lineConf = "- Confidence evidence: NOT PROVEN — $ledgerErr"
} elseif ($null -ne $ledgerMin) {
  $lineConf = "- Confidence evidence: MISMATCH — report says $reportConf%, ledger minimum across $ledgerCount checkpoint(s) is $ledgerMin%. The reported figure must equal the minimum observed, not a later recovered score."
} else {
  $lineConf = '- Confidence evidence: NOT PROVEN — the report did not parse, so it cannot be reconciled with the ledger.'
}
$lineDoc = if ($docUnchanged) { "- Implementation document unchanged: $doc" } else { "- WARNING: the implementation document changed or became unreadable during the run: $doc. It is read-only for the child; review the diff before trusting this handoff." }
$lineLedger = if ($ledgerUpdated) { "- Ledger updated: $ledger" } else { "- WARNING: the ledger was not written: $ledger" }

$verdict = @"
## Handoff verification (zz-implementer, run $run)

$lineStatus
$lineConf
$lineDoc
$lineLedger
- handoffAccepted: $($accepted.ToString().ToLower())
"@

if ($accepted) {
  @{ hookSpecificOutput = @{
      hookEventName    = 'PostToolUse'
      additionalContext = "$verdict`n`nThe mechanical gate passed. It does not replace your checkpoint: read the report, ledger and diff, run the focused validation yourself, and review or vet before choosing the next piece."
  } } | ConvertTo-Json -Depth 6 -Compress
  exit 0
}

$next = switch ($pieceStatus) {
  'needs-decomposition' { 'Split the piece into smaller independently vettable outcomes and dispatch the first one. Never redispatch the unchanged assignment.' }
  'blocked'             { 'Do not accept or advance this piece. Resolve the stated clarifications, make the approved direction explicit, then dispatch a fresh implementer for the SAME bounded piece.' }
  default               { 'Treat this as a failed handoff (equivalent to blocked). Fix the cause named above — a report-contract violation needs an exact protocol correction on redispatch; a confidence, scope or ledger failure needs the underlying cause resolved first.' }
}

@{
  decision = 'block'
  reason   = "$verdict`n`nThis handoff is REJECTED — do not treat the piece as done and do not move to the next one. $next"
} | ConvertTo-Json -Depth 6 -Compress
exit 0
