# Install the zz-* subagent set into the current repository, from GitHub.
#
# Run this from the root of the repo you want the set installed into:
#
#   gh api -H "Accept: application/vnd.github.raw" `
#     repos/dezverev/zzClaudeAgents/contents/install-remote.ps1 | Invoke-Expression
#
# To pass options, set them first — a piped script takes no arguments:
#
#   $env:ZZ_ARGS = '-DryRun'
#   gh api ... | Invoke-Expression
#
# The repository is private, so fetching needs credentials: the `gh` CLI, a
# GH_TOKEN/GITHUB_TOKEN in the environment, or configured git credentials.
#
# Environment overrides: ZZ_REPO, ZZ_REF, ZZ_TARGET, ZZ_ARGS.
#
# Nothing is left behind: the clone goes to a temp directory removed on exit.
# Uninstalling later needs neither this script nor the network — install drops
# .claude\zz-uninstall.ps1 into your repo.

$ErrorActionPreference = 'Stop'

$repo   = if ($env:ZZ_REPO)   { $env:ZZ_REPO }   else { 'dezverev/zzClaudeAgents' }
$ref    = if ($env:ZZ_REF)    { $env:ZZ_REF }    else { 'main' }
$target = if ($env:ZZ_TARGET) { $env:ZZ_TARGET } else { (Get-Location).Path }

function Die ([string]$m) { Write-Host "error: $m" -ForegroundColor Red; exit 1 }

if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Die "git is required" }
if (-not (Test-Path -LiteralPath $target -PathType Container)) { Die "target directory does not exist: $target" }

# Refuse to install into the source repo itself.
if ((Test-Path -LiteralPath (Join-Path $target 'install-remote.ps1')) -and
    (Test-Path -LiteralPath (Join-Path $target '.claude/agents'))) {
  Die "this looks like a clone of $repo itself; run .\install.ps1 <target> instead"
}

$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("zz-install-" + [guid]::NewGuid().ToString('N').Substring(0, 12))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null

try {
  Write-Host "Fetching $repo@$ref"
  $src = Join-Path $tmp 'src'
  $cloned = $false

  $gh = Get-Command gh -ErrorAction SilentlyContinue
  if ($gh) {
    & gh auth status *> $null
    if ($LASTEXITCODE -eq 0) {
      & gh repo clone $repo $src -- --depth 1 --branch $ref --quiet *> $null
      if ($LASTEXITCODE -eq 0) { $cloned = $true }
    }
  }

  if (-not $cloned) {
    $token = if ($env:GH_TOKEN) { $env:GH_TOKEN } elseif ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN } else { $null }
    if ($token) {
      & git clone --depth 1 --branch $ref --quiet "https://x-access-token:$token@github.com/$repo.git" $src *> $null
      if ($LASTEXITCODE -ne 0) { Die "clone failed with the token in GH_TOKEN/GITHUB_TOKEN" }
    } else {
      & git clone --depth 1 --branch $ref --quiet "https://github.com/$repo.git" $src *> $null
      if ($LASTEXITCODE -ne 0) {
        Die @"
could not clone $repo.

It is a private repository, so you need one of:
  - the GitHub CLI, authenticated:   gh auth login
  - a token in the environment:      `$env:GH_TOKEN = 'ghp_...'
  - git credentials already set up for github.com
"@
      }
    }
  }

  $installer = Join-Path $src 'install.ps1'
  if (-not (Test-Path -LiteralPath $installer)) { Die "clone of $repo@$ref has no install.ps1" }

  Write-Host ""
  $extra = @()
  if ($env:ZZ_ARGS) { $extra = $env:ZZ_ARGS -split '\s+' | Where-Object { $_ } }
  & $installer $target @extra
  exit $LASTEXITCODE
}
finally {
  Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
