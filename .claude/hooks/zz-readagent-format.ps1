# Request/report contract for zz-readagent (PowerShell port).
#
# Behaviour mirrors zz-readagent-format.sh exactly; see that file for the
# rationale. Wired from .claude/settings.json two ways on Windows installs:
#
#   zz-readagent-format.ps1 gate     <- PreToolUse, matcher "Agent|Task"
#   zz-readagent-format.ps1 verify   <- PostToolUse, matcher "Agent|Task"

param([string]$Mode = 'gate')

$ErrorActionPreference = 'Stop'

$raw = [Console]::In.ReadToEnd()
if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
try { $body = $raw | ConvertFrom-Json } catch { exit 0 }

if ($body.tool_input.subagent_type -ne 'zz-readagent') { exit 0 }
$prompt = [string]$body.tool_input.prompt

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
    # The question is what the scope check reads; everything else in the prompt
    # is context and is deliberately ignored.
    $questionLines = @()
    $inQuestion = $false
    foreach ($line in ($prompt -split "`r?`n")) {
      if ($line -match '^[ \t*`_>-]*[Qq]uestion:[ \t]*(.*)$') {
        $questionLines += $Matches[1].Trim().Trim('`')
        $inQuestion = $true
        continue
      }
      if ($inQuestion) {
        if ($line.Trim() -eq '') { $inQuestion = $false; continue }
        $questionLines += $line.Trim()
      }
    }
    $question = ($questionLines -join ' ').Trim()

    if ([string]::IsNullOrWhiteSpace($question)) {
      Write-Deny @'
zz-readagent dispatch rejected: no question asked. The scout answers one targeted factual question — name it on its own line:

  Question: <what to find, map, locate, or explain — a where/what/which question>

Then give it the scope you already know, as free text below:

  Paths: src/session.py, src/store/
  Symbols: refresh_token, SessionStore
  Search terms: expiry, ttl
  Line ranges: src/session.py:120-180

Everything except the question is optional — the scout will locate what you leave out, it just costs more reads.
'@
    }

    if (($question -replace '\s', '').Length -lt 12) {
      Write-Deny "zz-readagent dispatch rejected: the question is too short to scope a read (``$question``). Ask something a report can actually answer — what to find, where a behavior lives, which files to read first."
    }

    # Scope boundary — matched against the question only.
    $q = ' ' + (($question.ToLower() -replace '[^a-z0-9 ]+', ' ') -replace ' +', ' ').Trim() + ' '
    $verdict = ''
    if     ($q -match ' (is|are) (this|that|it|these|those|the) [a-z ]*(correct|right|safe|sound|ok|okay|valid|thread safe|secure) ') { $verdict = 'correctness' }
    elseif ($q -match ' (any|are there|find|look for|check for|hunt for|identify) [a-z ]*(bugs?|issues?|problems?|defects?|vulnerabilit|regressions?|races?|leaks?|smells?) ') { $verdict = 'bug-hunting' }
    # Review verbs only in request position. "audit" and "vet" are common nouns
    # in code ("audit log", "vet table"), so they count only at the start.
    elseif ($q -match '^ (please |can you |could you |would you |i want you to |i need you to )*(review|critique|assess|evaluate|audit|vet) ') { $verdict = 'review' }
    elseif ($q -match ' (review|critique|assess|evaluate) (this|that|these|those|the|my|our|it) ') { $verdict = 'review' }
    elseif ($q -match ' (should|shall) (i|we|it|this) ') { $verdict = 'recommendation' }
    elseif ($q -match ' (how (should|do) (i|we) )[a-z ]*(fix|refactor|redesign|restructure|rewrite|implement|migrate) ') { $verdict = 'edit-strategy' }
    elseif ($q -match ' (best way|better way|right way) to ') { $verdict = 'edit-strategy' }
    elseif ($q -match ' (why (is|does) (it|this|that) (broken|failing|crashing|wrong)) ') { $verdict = 'root-cause' }

    switch ($verdict) {
      { $_ -in @('correctness', 'review') } {
        Write-Deny @'
zz-readagent dispatch rejected: that asks for a verdict, not a fact. The scout reports what the code *is*, never whether it is right — an agent that reads to judge stops reading to inform, which is why the two roles are split.

For adversarial review, launch three `zz-vetter` agents in parallel, one per lens.

If what you actually need is the ground for that review, ask the scout for it instead — reframe as where/what/which:
  Question: where is <behavior> implemented, and what does it do?
  Question: which files does <flow> touch, and in what order?
'@
      }
      'bug-hunting' {
        Write-Deny @'
zz-readagent dispatch rejected: bug-hunting is not read planning. The scout will not look for defects — it reports structure and locations, and a scout told to find problems will report speculation as findings.

Use `zz-debugger` when something is broken and the cause is unclear, or three `zz-vetter` lenses for adversarial review. To ground either of them first, ask the scout where the relevant code lives and which files to read.
'@
      }
      { $_ -in @('recommendation', 'edit-strategy') } {
        Write-Deny @'
zz-readagent dispatch rejected: that asks the scout to choose an approach. Options and tradeoffs are `zz-brainstormer`; turning a chosen approach into a design is `zz-designplanner`.

The scout can tell you what the current code does and where — ask it that, then decide yourself:
  Question: how is <behavior> currently implemented, and where?
'@
      }
      'root-cause' {
        Write-Deny @'
zz-readagent dispatch rejected: that asks why something is broken, which is diagnosis, not inspection. Use `zz-debugger` — it can run the reproduction and reason from evidence.

The scout can map the territory first if that would help: ask where the failing path is implemented and which files it touches.
'@
      }
    }
    exit 0
  }

  'verify' {
    # Only reports for a well-formed dispatch are checked.
    $hasQuestion = $false
    foreach ($line in ($prompt -split "`r?`n")) {
      if ($line -match '^[ \t*`_>-]*[Qq]uestion:') { $hasQuestion = $true; break }
    }
    if (-not $hasQuestion) { exit 0 }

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

    # First heading must be `## Answer`.
    $firstHeading = ''
    foreach ($line in ($report -split "`r?`n")) {
      $t = $line.Trim()
      if ($t -match '^##[ \t]+(.+?)[ \t]*#*$') {
        $firstHeading = (($Matches[1] -replace '[ \t]+', ' ').Trim()).ToLower()
        break
      }
    }

    if ($firstHeading -ne 'answer') {
      $found = if ($firstHeading) { "``## $firstHeading``" } else { 'no heading at all' }
      Write-Block @"
The scout report does not lead with its answer. Its first heading must be ``## Answer`` (found: $found).

The shape exists so you can act on the first paragraph and read the rest only if you need it. Do not treat this report as a grounded answer — redispatch and require the documented shape: ``## Answer``, then ``## Subsystem map``, ``## Focused read list``, ``## Anchors``.
"@
    }

    # At least one concrete path:line or path:start-end citation.
    $citations = ([regex]'[A-Za-z0-9_./-]+\.[A-Za-z0-9]+:[0-9]+(-[0-9]+)?').Matches($report).Count
    if ($citations -lt 1) {
      Write-Block @'
The scout report cites nothing. Not one `path:line` or `path:start-end` appears in it.

An uncited scout report is the exact failure this role exists to prevent: it reads as grounded, and it is not — you cannot tell which claims came from a file and which from the model's prior. Do not read against these anchors and do not treat the map as verified.

Redispatch and require citations: every claim tied to a repository-relative `path:line`, and a `## Focused read list` whose entries carry real line ranges.
'@
    }
    exit 0
  }
}

exit 0
