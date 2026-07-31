# Preflight gate for zz-implementer dispatches (PowerShell port).
#
# Behaviour mirrors zz-implementer-gate.sh exactly; see that file for the
# rationale. Wired from .claude/settings.json as a PreToolUse hook with matcher
# "Agent|Task" on Windows installs.

$ErrorActionPreference = 'Stop'

function Write-Deny([string]$Reason) {
  @{ hookSpecificOutput = @{
      hookEventName            = 'PreToolUse'
      permissionDecision       = 'deny'
      permissionDecisionReason = $Reason
  } } | ConvertTo-Json -Depth 6 -Compress
  exit 0
}

$raw = [Console]::In.ReadToEnd()
if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
try { $body = $raw | ConvertFrom-Json } catch { exit 0 }

if ($body.tool_input.subagent_type -ne 'zz-implementer') { exit 0 }

$prompt  = [string]$body.tool_input.prompt
$session = if ($body.session_id) { [string]$body.session_id } else { 'default' }
$cwd     = if ($body.cwd) { [string]$body.cwd } else { $env:CLAUDE_PROJECT_DIR }
if ([string]::IsNullOrWhiteSpace($cwd)) { $cwd = (Get-Location).Path }

$docRoot    = 'docs/artifacts/implementationdocs'
$ledgerRoot = "$docRoot/ledgers"

$stateDir = Join-Path ([System.IO.Path]::GetTempPath()) "claude-zz-implementer/$session"
New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
$active = Join-Path $stateDir 'active'
$lockTtlSeconds = 5400

function Get-FileHashOrDash([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '-' }
  return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

$contractTemplate = @'
Required zz-implementer prompt shape (each label at the start of its own line):

  Implementation document: docs/artifacts/implementationdocs/<file>.md
  Confidence run ID: <the ID given below>
  Assigned piece: <one coherent, independently vettable outcome>
  Acceptance criteria:
  - <observable criterion, 12+ chars>
  Focused validation:
  - <command or check, 8+ chars>

Everything else the child needs (touchpoints, constraints, prior findings)
goes after those blocks as free text.
'@

# --- mutex: one implementer at a time ----------------------------------------
if (Test-Path -LiteralPath $active -PathType Leaf) {
  $snapshot = @{}
  foreach ($line in Get-Content -LiteralPath $active) {
    if ($line -match '^([A-Z]+)=(.*)$') { $snapshot[$Matches[1]] = $Matches[2] }
  }
  $started = 0
  [void][int64]::TryParse([string]$snapshot['STARTED'], [ref]$started)
  $now = [int64][double]::Parse((Get-Date -UFormat %s))
  if ($started -gt 0 -and ($now - $started) -lt $lockTtlSeconds) {
    $mins = [math]::Floor(($now - $started) / 60)
    $doc  = if ($snapshot['DOC']) { $snapshot['DOC'] } else { 'unknown document' }
    Write-Deny "A zz-implementer run is already active for ``$doc`` (started $mins minute(s) ago). Run exactly one implementer at a time: complete the main-thread feedback checkpoint for the prior return — read the report, ledger and diff, run the focused tests yourself, integrate or course-correct — before dispatching the next piece. If that run died without returning, the lock clears automatically after $([math]::Floor($lockTtlSeconds / 60)) minutes, or you can remove $active."
  }
  Remove-Item -LiteralPath $active -Force -ErrorAction SilentlyContinue
}

# --- prompt contract ----------------------------------------------------------
$doc = ''; $run = ''; $piece = ''
$nDoc = 0; $nRun = 0; $nPiece = 0; $nAc = 0; $nFv = 0; $ac = 0; $fv = 0
$section = ''

foreach ($lineRaw in ($prompt -split "`r?`n")) {
  $line = $lineRaw
  if ($line -match '^[ \t]*[Ii]mplementation document:[ \t]*(.*)$') {
    $nDoc++; $doc = $Matches[1].Trim().Trim('`'); $section = ''; continue
  }
  if ($line -match '^[ \t]*[Cc]onfidence run [Ii][Dd]:[ \t]*(.*)$') {
    $nRun++; $run = $Matches[1].Trim().Trim('`'); $section = ''; continue
  }
  if ($line -match '^[ \t]*[Aa]ssigned piece:[ \t]*(.*)$') {
    $nPiece++; $piece += ' ' + $Matches[1].Trim(); $section = 'piece'; continue
  }
  if ($line -match '^[ \t]*[Aa]cceptance criteria:[ \t]*(.*)$') {
    $nAc++; $section = 'ac'; if ($Matches[1].Trim().Length -ge 12) { $ac++ }; continue
  }
  if ($line -match '^[ \t]*[Ff]ocused validation:[ \t]*(.*)$') {
    $nFv++; $section = 'fv'; if ($Matches[1].Trim().Length -ge 8) { $fv++ }; continue
  }
  if ($section -eq 'piece') { $piece += ' ' + $line.Trim(); continue }
  if ($section -eq 'ac' -or $section -eq 'fv') {
    if ($line -match '^[ \t]*[-*][ \t]+(.*)$') {
      $item = $Matches[1].Trim()
      if ($section -eq 'ac' -and $item.Length -ge 12) { $ac++ }
      if ($section -eq 'fv' -and $item.Length -ge 8) { $fv++ }
    } elseif ($line.Trim() -ne '') { $section = '' }
  }
}

$errors = New-Object System.Collections.Generic.List[string]
if ($nDoc   -ne 1) { $errors.Add("``Implementation document:`` must appear exactly once (found $nDoc).") }
if ($nRun   -ne 1) { $errors.Add("``Confidence run ID:`` must appear exactly once (found $nRun).") }
if ($nPiece -ne 1) { $errors.Add("``Assigned piece:`` must appear exactly once (found $nPiece).") }
if ($nAc    -ne 1) { $errors.Add("``Acceptance criteria:`` must appear exactly once (found $nAc).") }
if ($nFv    -ne 1) { $errors.Add("``Focused validation:`` must appear exactly once (found $nFv).") }
if ($piece.Trim().Length -lt 12) { $errors.Add('The assigned piece must describe one concrete outcome in at least 12 characters.') }
if ($ac -lt 1) { $errors.Add('At least one acceptance criterion is required, as a ``- `` bullet of 12+ characters.') }
if ($fv -lt 1) { $errors.Add('At least one focused validation step is required, as a ``- `` bullet of 8+ characters.') }

if ($run -ne '') {
  if ($run -notmatch '^[A-Za-z0-9._-]+$') { $errors.Add("The confidence run ID may only contain A-Z a-z 0-9 . _ - (got ``$run``).") }
  elseif ($run.Length -lt 8) { $errors.Add("The confidence run ID must be at least 8 characters (got ``$run``).") }
}

# --- document path ------------------------------------------------------------
if ($nDoc -eq 1) {
  if ([System.IO.Path]::IsPathRooted($doc) -or $doc -match '^[A-Za-z]:') {
    $errors.Add("The implementation document path must be repository-relative, not absolute (got ``$doc``).")
  }
  if ($doc -like '*..*')            { $errors.Add("The implementation document path must not contain ``..`` (got ``$doc``).") }
  if ($doc -notmatch '\.md$')       { $errors.Add("The implementation document must be a Markdown ``.md`` file (got ``$doc``).") }
  $docFwd = $doc -replace '\\', '/'
  if (-not $docFwd.StartsWith("$docRoot/")) { $errors.Add("The implementation document must live under ``$docRoot/`` (got ``$doc``).") }
  if ($docFwd.StartsWith("$ledgerRoot/"))   { $errors.Add("The implementation document must not be inside ``$ledgerRoot/`` — that directory is the child's own ledger space.") }

  # Resolve against the payload cwd first, then known fallbacks. A path that
  # exists under any of them is the document the parent meant; denying because
  # one candidate root was wrong would be a false negative on real work.
  $absDoc = Join-Path $cwd $docFwd
  if (-not (Test-Path -LiteralPath $absDoc -PathType Leaf)) {
    $gitRoot = (& git rev-parse --show-toplevel 2>$null)
    foreach ($root in @($env:CLAUDE_PROJECT_DIR, $gitRoot, (Get-Location).Path)) {
      if ([string]::IsNullOrWhiteSpace($root)) { continue }
      $candidate = Join-Path $root $docFwd
      if (Test-Path -LiteralPath $candidate -PathType Leaf) { $absDoc = $candidate; break }
    }
  }
  if (-not (Test-Path -LiteralPath $absDoc -PathType Leaf)) {
    $errors.Add("No file at ``$doc`` (looked for ``$(Join-Path $cwd $docFwd)``). Write the implementation document first — problem context, approved design, invariants, repository touchpoints, stages, acceptance criteria, risks, verification plan — then dispatch against it.")
  } elseif ((Get-Item -LiteralPath $absDoc).Length -eq 0) {
    $errors.Add("``$doc`` is empty. The child treats it as the authoritative design; an empty document guarantees a blocked handoff.")
  }
}

if ($errors.Count -gt 0) {
  $suggested = [guid]::NewGuid().ToString()
  $list = ($errors | ForEach-Object { "- $_" }) -join "`n"
  Write-Deny @"
zz-implementer dispatch rejected — the delegation contract is incomplete:
$list

$contractTemplate

Use this freshly generated confidence run ID for the retry: $suggested
The child must record every confidence checkpoint in its ledger as
``<!-- zz-confidence:${suggested}:<initial|milestone-N|final>:<NN>% -->``
and its reported ``## Confidence`` must equal the minimum marked score, or the
PostToolUse handoff check will reject the return.
"@
}

# --- snapshot for the post-run verifier ---------------------------------------
$docFwd  = $doc -replace '\\', '/'
$docBase = $docFwd.Substring("$docRoot/".Length) -replace '\.md$', ''
$ledger  = "$ledgerRoot/$docBase.ledger.md"

@(
  "STARTED=$([int64][double]::Parse((Get-Date -UFormat %s)))"
  "RUN=$run"
  "DOC=$docFwd"
  "LEDGER=$ledger"
  "CWD=$($absDoc.Substring(0, $absDoc.Length - $docFwd.Length - 1))"
  "DOCHASH=$(Get-FileHashOrDash (Join-Path $cwd $docFwd))"
  "LEDGERHASH=$(Get-FileHashOrDash (Join-Path $cwd $ledger))"
) | Set-Content -LiteralPath $active -Encoding UTF8

exit 0
