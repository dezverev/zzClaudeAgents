# Structural enforcement of the "no subagent mutates git or the machine" rule
# (PowerShell port).
#
# Behaviour mirrors zz-subagent-mutation-guard.sh exactly; see that file for the
# rationale. Wired from .claude/settings.json as a PreToolUse hook with matcher
# "Bash" on Windows installs.

$ErrorActionPreference = 'Stop'

$raw = [Console]::In.ReadToEnd()
if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
try { $body = $raw | ConvertFrom-Json } catch { exit 0 }

# agent_id is present only for tool calls made from inside a subagent.
if ([string]::IsNullOrWhiteSpace([string]$body.agent_id)) { exit 0 }
$cmd = [string]$body.tool_input.command
if ([string]::IsNullOrWhiteSpace($cmd)) { exit 0 }

$gitReadOnly = @(
  'status','diff','log','show','blame','rev-parse','ls-files','ls-tree','ls-remote',
  'cat-file','describe','shortlog','grep','for-each-ref','symbolic-ref','rev-list',
  'name-rev','count-objects','var','help','version','check-ignore','whatchanged','bisect'
)
$mutating = @{
  npm         = 'install i add remove rm uninstall un update upgrade link unlink publish ci dedupe'
  pnpm        = 'install i add remove rm uninstall un update upgrade link unlink publish ci dedupe'
  yarn        = 'install i add remove rm uninstall un update upgrade link unlink publish ci dedupe'
  bun         = 'install i add remove rm uninstall un update upgrade link unlink publish ci dedupe'
  pip         = 'install uninstall download'
  pip3        = 'install uninstall download'
  pipx        = 'install uninstall download'
  uv          = 'add remove sync venv tool install'
  poetry      = 'add remove install update lock'
  cargo       = 'add remove install uninstall publish update'
  go          = 'install get'
  gem         = 'install uninstall update'
  apt         = 'install remove purge upgrade update uninstall'
  'apt-get'   = 'install remove purge upgrade update uninstall'
  dnf         = 'install remove purge upgrade update uninstall'
  yum         = 'install remove purge upgrade update uninstall'
  zypper      = 'install remove purge upgrade update uninstall'
  apk         = 'install remove purge upgrade update uninstall'
  pacman      = 'install remove purge upgrade update uninstall -S -R -Sy -Syu'
  brew        = 'install remove purge upgrade update uninstall'
  conda       = 'install remove create update env'
  mamba       = 'install remove create update env'
  micromamba  = 'install remove create update env'
  nvm         = 'install use default global toolchain uninstall'
  rustup      = 'install use default global toolchain uninstall'
  pyenv       = 'install use default global toolchain uninstall'
  rbenv       = 'install use default global toolchain uninstall'
  asdf        = 'install use default global toolchain uninstall'
  fnm         = 'install use default global toolchain uninstall'
}
$wrappers   = @('env','command','nohup','time','xargs')
$separators = @('&&','||','|',';','(','{','&','!')

$hit = ''
foreach ($line in ($cmd -split "`r?`n")) {
  if ($hit -ne '') { break }
  $tokens = $line -split '[ \t]+' | Where-Object { $_ -ne '' }
  $cmdPos = $true
  for ($i = 0; $i -lt $tokens.Count; $i++) {
    $t = $tokens[$i]
    if ($separators -contains $t) { $cmdPos = $true; continue }
    if (-not $cmdPos) { continue }
    if ($t -match '^[A-Za-z_][A-Za-z0-9_]*=') { continue }
    if ($t -eq 'sudo' -or $t -eq 'doas') { $hit = "``$t`` — a subagent must never escalate privileges."; break }
    if ($wrappers -contains $t) { continue }

    $prog = ($t -split '[/\\]')[-1]
    $cmdPos = $false
    $subCmd = ''; $subCmd2 = ''
    # Flags that take a separate value (git -c core.pager=cat, git -C path) must
    # consume that value too, or it gets mistaken for the subcommand.
    $valueFlags = @('-c','-C','--git-dir','--work-tree','--namespace','--exec-path','--config-env','-m','--prefix','--cwd','--dir')
    $nArgs = 0; $skipNext = $false
    for ($j = $i + 1; $j -lt $tokens.Count; $j++) {
      $a = $tokens[$j]
      if ($separators -contains $a) { break }
      if ($skipNext) { $skipNext = $false; continue }
      if ($a.StartsWith('-')) {
        if ($valueFlags -contains $a) { $skipNext = $true }
        continue
      }
      $nArgs++
      if ($nArgs -eq 1) { $subCmd = $a } elseif ($nArgs -eq 2) { $subCmd2 = $a; break }
    }

    # `python -m pip install x` is a pip invocation wearing a disguise.
    if (($prog -in @('python','python3','py')) -and $subCmd -eq 'pip') {
      $prog = 'pip'; $subCmd = $subCmd2; $subCmd2 = ''
    }
    # `uv pip install` mutates; `uv pip list` does not.
    if ($prog -eq 'uv' -and $subCmd -eq 'pip') {
      if ($subCmd2 -in @('install','uninstall','sync')) {
        $hit = "``uv pip $subCmd2`` — a subagent must never install, remove or switch packages, toolchains or interpreters. Adding a dependency is a design decision: it belongs to the parent and the design document, not to an implementation run."
        break
      }
      continue
    }

    if ($prog -eq 'git') {
      if ($subCmd -eq '') { continue }
      if ($gitReadOnly -notcontains $subCmd) {
        $hit = "``git $subCmd`` — git is read-only for subagents. All commits, pushes, merges, rebases, branch changes, resets, stashes and tag operations belong to the parent agent, and only when the user asks."
        break
      }
      continue
    }

    if ($mutating.ContainsKey($prog) -and $subCmd -ne '') {
      if (($mutating[$prog] -split ' ') -contains $subCmd) {
        $hit = "``$prog $subCmd`` — a subagent must never install, remove or switch packages, toolchains or interpreters. Adding a dependency is a design decision: it belongs to the parent and the design document, not to an implementation run."
        break
      }
    }
  }
}

if ($hit -eq '') { exit 0 }

@{ hookSpecificOutput = @{
    hookEventName            = 'PreToolUse'
    permissionDecision       = 'deny'
    permissionDecisionReason = "Denied by the zz subagent mutation guard: $hit`n`nIf the assigned work genuinely requires this, do not work around it: stop, report it under ``## Escalations`` (and ``blocked`` if the piece cannot be completed without it), and let the parent decide."
} } | ConvertTo-Json -Depth 6 -Compress
exit 0
