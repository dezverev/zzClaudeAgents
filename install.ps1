# Install the zz-* subagent set into a target repository (PowerShell port).
#
#   .\install.ps1 [-Target <path>] [-WithTests] [-DryRun] [-Force]
#
# Behaviour mirrors install.sh exactly; see that file for the rationale.
# Installs the six agents, the seven hooks (both .sh and .ps1), the hook wiring
# merged into any existing .claude/settings.json, and the parent contract block
# in CLAUDE.md — then records what it owns in .claude/zz-agents-manifest.json.
#
# Unlike install.sh this needs no jq: PowerShell parses JSON natively.

[CmdletBinding()]
param(
  [Parameter(Position = 0)] [string] $Target = (Get-Location).Path,
  [switch] $WithTests,
  [switch] $DryRun,
  [switch] $Force
)

$ErrorActionPreference = 'Stop'

$SourceDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ZzPattern = '/\.claude/hooks/zz-'
$MarkStart = '<!-- zz-claude-subagents:start -->'
$MarkEnd   = '<!-- zz-claude-subagents:end -->'
$ManifestRel = '.claude/zz-agents-manifest.json'

function Say  ([string]$m) { Write-Host $m }
function Step ([string]$m) { Write-Host "  $m" }
function Die  ([string]$m) { Write-Error $m; exit 1 }

if (-not (Test-Path -LiteralPath (Join-Path $SourceDir '.claude/agents'))) {
  Die "run this from a clone of the zzClaudeAgents repo (no .claude/agents next to install.ps1)"
}
if (-not (Test-Path -LiteralPath $Target -PathType Container)) { Die "target directory does not exist: $Target" }
$Target = (Resolve-Path -LiteralPath $Target).Path
if ($Target -eq $SourceDir) { Die "target is the source repo itself; nothing to do" }

Say "Installing the zz-* subagent set"
Say "  from: $SourceDir"
Say "  into: $Target"
if ($DryRun) { Say "  (dry run — nothing will be written)" }
Say ""

# ---------------------------------------------------------------- files ------
$files = @()
foreach ($pat in @('.claude/agents/zz-*.md', '.claude/hooks/zz-*.sh', '.claude/hooks/zz-*.ps1')) {
  $dir = Split-Path -Parent $pat
  $leaf = Split-Path -Leaf $pat
  $found = Get-ChildItem -LiteralPath (Join-Path $SourceDir $dir) -Filter $leaf -File -ErrorAction SilentlyContinue
  foreach ($f in $found) { $files += "$dir/$($f.Name)" }
}
if ($WithTests) {
  $found = Get-ChildItem -LiteralPath (Join-Path $SourceDir '.claude/hooks/tests') -Filter '*.sh' -File -ErrorAction SilentlyContinue
  foreach ($f in $found) { $files += ".claude/hooks/tests/$($f.Name)" }
}
# Last, so uninstall deletes them after everything they are responsible for.
$files += '.claude/zz-uninstall.sh'
$files += '.claude/zz-uninstall.ps1'

if ($files.Count -eq 0) { Die "no zz-* files found under $SourceDir/.claude" }

# Destination paths and source paths are the same, except the uninstallers,
# which ship into the target's .claude/ so removal never needs the network.
function Get-SourcePath ([string]$dst) {
  switch ($dst) {
    '.claude/zz-uninstall.sh'  { return 'uninstall.sh' }
    '.claude/zz-uninstall.ps1' { return 'uninstall.ps1' }
    default { return $dst }
  }
}

Say "Files ($($files.Count)):"
$conflicts = 0
foreach ($f in $files) {
  $src = Join-Path $SourceDir (Get-SourcePath $f)
  $dst = Join-Path $Target $f
  if (Test-Path -LiteralPath $dst -PathType Leaf) {
    $same = (Get-FileHash -LiteralPath $src).Hash -eq (Get-FileHash -LiteralPath $dst).Hash
    if ($same) { Step "unchanged  $f" }
    elseif ($Force) { Step "overwrite  $f  (differs; -Force)" }
    else { Step "CONFLICT   $f  (exists and differs — re-run with -Force to replace)"; $conflicts++ }
  } else { Step "install    $f" }
}
if ($conflicts -gt 0 -and -not $Force) {
  Say ""
  Die "$conflicts file(s) already exist and differ. Re-run with -Force to replace them."
}

if (-not $DryRun) {
  foreach ($f in $files) {
    $dst = Join-Path $Target $f
    $dir = Split-Path -Parent $dst
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    Copy-Item -LiteralPath (Join-Path $SourceDir (Get-SourcePath $f)) -Destination $dst -Force
    if ($f -like '*.sh' -and $IsLinux -or $f -like '*.sh' -and $IsMacOS) { & chmod +x $dst 2>$null }
  }
}

# ------------------------------------------------------------- settings ------
Say ""
Say "Wiring .claude/settings.json:"

function Get-Matcher ($group) {
  if ($group.PSObject.Properties['matcher']) { return [string]$group.matcher }
  return $null
}

function Remove-ZzWiring ($settings) {
  if (-not $settings.PSObject.Properties['hooks']) { return $settings }
  $kept = [ordered]@{}
  foreach ($ev in $settings.hooks.PSObject.Properties) {
    $groups = @()
    foreach ($g in @($ev.Value)) {
      $entries = @(@($g.hooks) | Where-Object { [string]$_.command -notmatch $ZzPattern })
      if ($entries.Count -gt 0) { $g.hooks = [object[]]$entries; $groups += $g }
    }
    if ($groups.Count -gt 0) { $kept[$ev.Name] = [object[]]$groups }
  }
  if ($kept.Count -eq 0) { $settings.PSObject.Properties.Remove('hooks') }
  else { $settings.hooks = [PSCustomObject]$kept }
  return $settings
}

$srcSettings = Get-Content -LiteralPath (Join-Path $SourceDir '.claude/settings.json') -Raw | ConvertFrom-Json
$targetSettingsPath = Join-Path $Target '.claude/settings.json'

if (Test-Path -LiteralPath $targetSettingsPath -PathType Leaf) {
  try { $settings = Get-Content -LiteralPath $targetSettingsPath -Raw | ConvertFrom-Json }
  catch { Die ".claude/settings.json in the target is not valid JSON; fix or move it first" }
  $existing = @(if ($settings.PSObject.Properties['hooks']) {
    $settings.hooks.PSObject.Properties | ForEach-Object { @($_.Value) } | ForEach-Object { @($_.hooks) } |
      Where-Object { [string]$_.command -notmatch $ZzPattern }
  })
  Step "merging into existing settings.json (keeping $($existing.Count) non-zz hook entries)"
} else {
  $settings = [PSCustomObject]@{}
  Step "creating settings.json"
}

$settings = Remove-ZzWiring $settings
if (-not $settings.PSObject.Properties['hooks']) {
  $settings | Add-Member -NotePropertyName hooks -NotePropertyValue ([PSCustomObject]@{})
}

foreach ($ev in $srcSettings.hooks.PSObject.Properties) {
  $current = @()
  if ($settings.hooks.PSObject.Properties[$ev.Name]) { $current = @($settings.hooks.($ev.Name)) }
  foreach ($g in @($ev.Value)) {
    $match = $current | Where-Object { (Get-Matcher $_) -eq (Get-Matcher $g) } | Select-Object -First 1
    if ($null -ne $match) { $match.hooks = [object[]](@($match.hooks) + @($g.hooks)) }
    else { $current += $g }
  }
  if ($settings.hooks.PSObject.Properties[$ev.Name]) { $settings.hooks.($ev.Name) = [object[]]$current }
  else { $settings.hooks | Add-Member -NotePropertyName $ev.Name -NotePropertyValue ([object[]]$current) }
}

$added = @($settings.hooks.PSObject.Properties | ForEach-Object { @($_.Value) } | ForEach-Object { @($_.hooks) } |
  Where-Object { [string]$_.command -match $ZzPattern }).Count
Step "$added zz hook entries wired"

if (-not $DryRun) {
  $dir = Join-Path $Target '.claude'
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  ($settings | ConvertTo-Json -Depth 20) + "`n" | Set-Content -LiteralPath $targetSettingsPath -NoNewline -Encoding UTF8
}

# ------------------------------------------------------------- CLAUDE.md -----
Say ""
Say "Parent contract in CLAUDE.md:"
$srcLines = Get-Content -LiteralPath (Join-Path $SourceDir 'CLAUDE.md')
$blockLines = @(); $inBlock = $false
foreach ($line in $srcLines) {
  if ($line -match [regex]::Escape($MarkStart)) { $inBlock = $true }
  if ($inBlock) { $blockLines += $line }
  if ($line -match [regex]::Escape($MarkEnd)) { $inBlock = $false }
}
if ($blockLines.Count -eq 0) { Die "could not find the $MarkStart block in $SourceDir/CLAUDE.md" }

$claudeMd = Join-Path $Target 'CLAUDE.md'
$existingLines = @()
if (Test-Path -LiteralPath $claudeMd -PathType Leaf) {
  $existingLines = @(Get-Content -LiteralPath $claudeMd)
  if ($existingLines -match [regex]::Escape($MarkStart)) { Step "replacing the existing zz-claude-subagents block" }
  else { Step "appending the zz-claude-subagents block to your CLAUDE.md" }
} else { Step "creating CLAUDE.md with the zz-claude-subagents block" }

if (-not $DryRun) {
  # One code path: drop any existing block, then append a fresh one.
  $out = @(); $skip = $false
  foreach ($line in $existingLines) {
    if ($line -match [regex]::Escape($MarkStart)) { $skip = $true; continue }
    if ($skip) { if ($line -match [regex]::Escape($MarkEnd)) { $skip = $false }; continue }
    $out += $line
  }
  while ($out.Count -gt 0 -and [string]::IsNullOrWhiteSpace($out[-1])) { $out = $out[0..($out.Count - 2)] }
  if ($out.Count -gt 0) { $out += '' }
  $out += $blockLines
  ($out -join "`n") + "`n" | Set-Content -LiteralPath $claudeMd -NoNewline -Encoding UTF8
}

# -------------------------------------------------------------- manifest -----
if (-not $DryRun) {
  Push-Location $SourceDir
  $commit = (& git rev-parse --short HEAD 2>$null); if (-not $commit) { $commit = 'unknown' }
  Pop-Location
  $hashes = [ordered]@{}
  foreach ($f in $files) { $hashes[$f] = (Get-FileHash -LiteralPath (Join-Path $Target $f)).Hash.ToLower() }
  $manifest = [ordered]@{
    installer      = 'zz-claude-subagents'
    schemaVersion  = 1
    sourceCommit   = "$commit"
    installedAt    = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    claudeMdBlock  = 'zz-claude-subagents'
    settingsMarker = '/.claude/hooks/zz-'
    files          = $hashes
  }
  ($manifest | ConvertTo-Json -Depth 10) + "`n" |
    Set-Content -LiteralPath (Join-Path $Target $ManifestRel) -NoNewline -Encoding UTF8
}

Say ""
if ($DryRun) {
  Say "Dry run complete. Nothing was written."
} else {
  Say "Installed. Manifest: $ManifestRel"
  Say ""
  Say "Verify with /agents in Claude Code, or:"
  Say "  Get-ChildItem $Target/.claude/agents/zz-*.md"
  Say "Remove with (no network or clone needed):"
  Say "  .claude\zz-uninstall.ps1"
}
