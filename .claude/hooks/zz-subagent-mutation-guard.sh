#!/usr/bin/env bash
# Structural enforcement of the "no subagent mutates git or the machine" rule.
#
# CLAUDE.md states it as prose ("No subagent performs git mutations... never
# install packages") and the zz-* role files repeat it. This makes it real: a
# Bash call issued from inside ANY subagent (payload carries agent_id) is denied
# when it performs a git mutation or changes machine/environment state. The main
# thread is untouched — the parent owns git and the parent is not a subagent.
#
# Wired from .claude/settings.json:
#
#   zz-subagent-mutation-guard.sh   <- PreToolUse, matcher "Bash"
#
# Behaviour: BLOCKING for the denied verbs only. Read-only git (status, diff,
# log, show, rev-parse, blame, ...) is explicitly allowed, as are all other
# commands. Fails OPEN without jq.

set -u

BODY="$(cat 2>/dev/null)"

command -v jq >/dev/null 2>&1 || exit 0

# agent_id is present only for tool calls made from inside a subagent.
AGENT="$(printf '%s' "$BODY" | jq -r '.agent_id // empty')"
[ -n "$AGENT" ] || exit 0

CMD="$(printf '%s' "$BODY" | jq -r '.tool_input.command // empty')"
[ -n "$CMD" ] || exit 0

VERDICT="$(printf '%s' "$CMD" | awk '
function base(p,   n, a) { n = split(p, a, "/"); return a[n] }
BEGIN { hit = "" }
hit == "" {
  # Each physical line starts in command position; separators reset it below.
  cmdpos = 1; prog = ""
  n = split($0, tok, /[ \t]+/)
  for (i = 1; i <= n; i++) {
    t = tok[i]
    if (t == "") continue
    # Segment separators put us back in command position.
    if (t == "&&" || t == "||" || t == "|" || t == ";" || t == "(" || t == "{" || t == "&" || t == "!") {
      cmdpos = 1; prog = ""; continue
    }
    if (cmdpos) {
      # Skip env assignments and privilege/exec wrappers.
      if (t ~ /^[A-Za-z_][A-Za-z0-9_]*=/) continue
      if (t == "sudo" || t == "doas") {
        hit = "sudo|`" t "` — a subagent must never escalate privileges."
        break
      }
      if (t == "env" || t == "command" || t == "nohup" || t == "time" || t == "xargs") continue
      prog = base(t); cmdpos = 0; sub_ = ""; sub2 = ""
      # Collect the first two non-flag arguments. Flags that take a separate
      # value (git -c core.pager=cat, git -C path) must consume that value too,
      # or it gets mistaken for the subcommand.
      nargs = 0; skipnext = 0
      for (j = i + 1; j <= n; j++) {
        a = tok[j]
        if (a == "") continue
        if (a == "&&" || a == "||" || a == "|" || a == ";") break
        if (skipnext) { skipnext = 0; continue }
        if (substr(a, 1, 1) == "-") {
          if (a == "-c" || a == "-C" || a == "--git-dir" || a == "--work-tree" \
              || a == "--namespace" || a == "--exec-path" || a == "--config-env" \
              || a == "-m" || a == "--prefix" || a == "--cwd" || a == "--dir") skipnext = 1
          continue
        }
        nargs++
        if (nargs == 1) sub_ = a
        else if (nargs == 2) { sub2 = a; break }
      }

      # `python -m pip install x` is a pip invocation wearing a disguise.
      if ((prog == "python" || prog == "python3" || prog == "py") && sub_ == "pip") {
        prog = "pip"; sub_ = sub2; sub2 = ""
      }
      # `uv pip install` mutates; `uv pip list` does not.
      if (prog == "uv" && sub_ == "pip") {
        if (sub2 == "install" || sub2 == "uninstall" || sub2 == "sync") {
          hit = "env|`uv pip " sub2 "` — a subagent must never install, remove or switch packages, toolchains or interpreters. Adding a dependency is a design decision: it belongs to the parent and the design document, not to an implementation run."
          break
        }
        continue
      }

      if (prog == "git") {
        ro = "status diff log show blame rev-parse ls-files ls-tree ls-remote cat-file describe shortlog grep for-each-ref symbolic-ref rev-list name-rev count-objects var help version check-ignore whatchanged bisect"
        if (sub_ == "") continue
        if (index(" " ro " ", " " sub_ " ") == 0) {
          hit = "git|`git " sub_ "` — git is read-only for subagents. All commits, pushes, merges, rebases, branch changes, resets, stashes and tag operations belong to the parent agent, and only when the user asks."
          break
        }
        continue
      }

      mut = ""
      if (prog == "npm" || prog == "pnpm" || prog == "yarn" || prog == "bun")
        mut = "install i add remove rm uninstall un update upgrade link unlink publish ci dedupe"
      else if (prog == "pip" || prog == "pip3" || prog == "pipx")
        mut = "install uninstall download"
      else if (prog == "uv")
        mut = "add remove sync venv tool install"
      else if (prog == "poetry")
        mut = "add remove install update lock"
      else if (prog == "cargo")
        mut = "add remove install uninstall publish update"
      else if (prog == "go")
        mut = "install get"
      else if (prog == "gem")
        mut = "install uninstall update"
      else if (prog == "apt" || prog == "apt-get" || prog == "dnf" || prog == "yum" || prog == "zypper" || prog == "apk" || prog == "pacman" || prog == "brew")
        mut = "install remove purge upgrade update uninstall -S -R -Sy -Syu"
      else if (prog == "conda" || prog == "mamba" || prog == "micromamba")
        mut = "install remove create update env"
      else if (prog == "nvm" || prog == "rustup" || prog == "pyenv" || prog == "rbenv" || prog == "asdf" || prog == "fnm")
        mut = "install use default global toolchain uninstall"

      if (mut != "" && sub_ != "" && index(" " mut " ", " " sub_ " ") > 0) {
        hit = "env|`" prog " " sub_ "` — a subagent must never install, remove or switch packages, toolchains or interpreters. Adding a dependency is a design decision: it belongs to the parent and the design document, not to an implementation run."
        break
      }
      continue
    }
  }
}
END { print hit }
')"

[ -n "$VERDICT" ] || exit 0

REASON="$(printf '%s' "$VERDICT" | cut -d'|' -f2-)"

jq -n --arg r "Denied by the zz subagent mutation guard: ${REASON}

If the assigned work genuinely requires this, do not work around it: stop, report it under \`## Escalations\` (and \`blocked\` if the piece cannot be completed without it), and let the parent decide." \
  '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
exit 0
