#!/usr/bin/env bash
# Install into a throwaway repo, verify, uninstall, verify nothing is left.
#
# The claim under test is "cleanly": a user's own settings, hooks and CLAUDE.md
# must survive both directions untouched.
set -u

SRC="$(cd "$(dirname "$0")/../../.." && pwd)"
IMPL="${ZZ_INSTALL_IMPL:-sh}"
PWSH="${ZZ_PWSH:-pwsh}"

run_install()   { if [ "$IMPL" = "ps1" ]; then "$PWSH" -NoProfile -File "$SRC/install.ps1"   "$@" 2>&1; else "$SRC/install.sh"   "$@" 2>&1; fi; }
run_uninstall() { if [ "$IMPL" = "ps1" ]; then "$PWSH" -NoProfile -File "$SRC/uninstall.ps1" "$@" 2>&1; else "$SRC/uninstall.sh" "$@" 2>&1; fi; }

pass=0; fail=0
ok()   { printf '  ok   %s\n' "$1"; pass=$((pass+1)); }
bad()  { printf '  FAIL %s\n       %s\n' "$1" "${2:-}"; fail=$((fail+1)); }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "want [$3] got [$2]"; fi; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
T="$WORK/target"
mkdir -p "$T/.claude/hooks"

# A target that already has content of its own, all of which must survive.
cat > "$T/CLAUDE.md" <<'EOF'
# My project

My own guidance that must survive both install and uninstall.
EOF
cat > "$T/.claude/settings.json" <<'EOF'
{
  "permissions": { "allow": ["Bash(npm test)"] },
  "hooks": {
    "PreToolUse": [
      { "matcher": "Bash", "hooks": [{ "type": "command", "command": "my-own-hook.sh" }] }
    ]
  }
}
EOF
cp "$T/CLAUDE.md" "$WORK/CLAUDE.md.orig"   # byte-exact reference

echo "== install =="
OUT="$(run_install "$T")"
[ $? -eq 0 ] || bad "installer exit status" "$OUT"

check "six agents installed" "$(ls "$T/.claude/agents/" 2>/dev/null | grep -c '^zz-.*\.md$')" "6"
check "seven sh hooks installed" "$(ls "$T/.claude/hooks/" 2>/dev/null | grep -c '^zz-.*\.sh$')" "7"
check "seven ps1 hooks installed" "$(ls "$T/.claude/hooks/" 2>/dev/null | grep -c '^zz-.*\.ps1$')" "7"
check "tests not installed by default" "$(ls "$T/.claude/hooks/tests" 2>/dev/null | wc -l | tr -d ' ')" "0"
if [ -x "$T/.claude/hooks/zz-implementer-gate.sh" ]; then ok "sh hooks are executable"; else bad "sh hooks are executable"; fi
check "uninstaller shipped into target" "$([ -f "$T/.claude/zz-uninstall.sh" ] && echo yes || echo no)" "yes"
check "ps1 uninstaller shipped too" "$([ -f "$T/.claude/zz-uninstall.ps1" ] && echo yes || echo no)" "yes"
if [ -x "$T/.claude/zz-uninstall.sh" ]; then ok "shipped uninstaller is executable"; else bad "shipped uninstaller is executable"; fi
check "manifest written" "$([ -f "$T/.claude/zz-agents-manifest.json" ] && echo yes || echo no)" "yes"
check "manifest is valid json" "$(jq -e . "$T/.claude/zz-agents-manifest.json" >/dev/null 2>&1 && echo yes || echo no)" "yes"

check "our own permission survived" \
  "$(jq -r '.permissions.allow[0]' "$T/.claude/settings.json")" "Bash(npm test)"
check "our own hook survived" \
  "$(jq -r '[.hooks.PreToolUse[].hooks[].command] | map(select(. == "my-own-hook.sh")) | length' "$T/.claude/settings.json")" "1"
check "zz hooks wired" \
  "$(jq -r '[.hooks | to_entries[] | .value[].hooks[].command] | map(select(test("/zz-"))) | length' "$T/.claude/settings.json")" "11"
check "our Bash matcher was merged into, not duplicated" \
  "$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Bash")] | length' "$T/.claude/settings.json")" "1"
check "contract block added" "$(grep -c 'zz-claude-subagents:start' "$T/CLAUDE.md")" "1"
check "our CLAUDE.md text survived" "$(grep -c 'My own guidance' "$T/CLAUDE.md")" "1"

echo "== re-install is idempotent =="
run_install "$T" >/dev/null
check "still 11 zz hook entries (no duplication)" \
  "$(jq -r '[.hooks | to_entries[] | .value[].hooks[].command] | map(select(test("/zz-"))) | length' "$T/.claude/settings.json")" "11"
check "still one contract block" "$(grep -c 'zz-claude-subagents:start' "$T/CLAUDE.md")" "1"
check "our own hook still there" \
  "$(jq -r '[.hooks.PreToolUse[].hooks[].command] | map(select(. == "my-own-hook.sh")) | length' "$T/.claude/settings.json")" "1"

echo "== modified file is protected =="
echo "# my edit" >> "$T/.claude/agents/zz-vetter.md"
OUT="$(run_uninstall "$T")"
check "modified agent kept" "$([ -f "$T/.claude/agents/zz-vetter.md" ] && echo yes || echo no)" "yes"
case "$OUT" in *KEPT*) ok "uninstaller reported it as kept" ;; *) bad "uninstaller reported it as kept" "$OUT" ;; esac
check "manifest kept while a file is unaccounted for" \
  "$([ -f "$T/.claude/zz-agents-manifest.json" ] && echo yes || echo no)" "yes"

echo "== uninstall --force is clean (via the SHIPPED uninstaller) =="
if [ "$IMPL" = "ps1" ]; then
  OUT="$("$PWSH" -NoProfile -File "$T/.claude/zz-uninstall.ps1" "$T" -Force 2>&1)"
else
  OUT="$("$T/.claude/zz-uninstall.sh" "$T" --force 2>&1)"
fi
[ $? -eq 0 ] || bad "uninstaller exit status" "$OUT"

check "no zz agents left" "$(ls "$T/.claude/agents" 2>/dev/null | grep -c '^zz-' || true)" "0"
check "no zz hooks left" "$(ls "$T/.claude/hooks" 2>/dev/null | grep -c '^zz-' || true)" "0"
check "manifest gone" "$([ -f "$T/.claude/zz-agents-manifest.json" ] && echo yes || echo no)" "no"
check "shipped uninstaller removed itself" "$([ -f "$T/.claude/zz-uninstall.sh" ] && echo yes || echo no)" "no"
check "our own permission still intact" \
  "$(jq -r '.permissions.allow[0]' "$T/.claude/settings.json")" "Bash(npm test)"
check "our own hook still intact" \
  "$(jq -r '[.hooks.PreToolUse[].hooks[].command] | map(select(. == "my-own-hook.sh")) | length' "$T/.claude/settings.json")" "1"
check "no zz hook entries remain" \
  "$(jq -r '[.hooks // {} | to_entries[] | .value[].hooks[].command] | map(select(test("/zz-"))) | length' "$T/.claude/settings.json")" "0"
check "contract block gone" "$(grep -c 'zz-claude-subagents' "$T/CLAUDE.md" || true)" "0"
if cmp -s "$T/CLAUDE.md" "$WORK/CLAUDE.md.orig"; then ok "CLAUDE.md restored byte-for-byte"
else bad "CLAUDE.md restored byte-for-byte" "$(diff "$WORK/CLAUDE.md.orig" "$T/CLAUDE.md" | head -5)"; fi

echo "== uninstall from a clean target is a clear no-op =="
CLEAN="$WORK/clean"; mkdir -p "$CLEAN"
OUT="$(run_uninstall "$CLEAN" 2>&1)"; rc=$?
if [ "$rc" -ne 0 ]; then ok "exits non-zero when nothing is installed"; else bad "exits non-zero when nothing is installed" "rc=$rc"; fi
case "$OUT" in *"does not appear to be installed"*) ok "says so plainly" ;; *) bad "says so plainly" "$OUT" ;; esac

echo "== install into a bare directory =="
BARE="$WORK/bare"; mkdir -p "$BARE"
run_install "$BARE" >/dev/null 2>&1
check "settings.json created" "$([ -f "$BARE/.claude/settings.json" ] && echo yes || echo no)" "yes"
check "CLAUDE.md created" "$(grep -c 'zz-claude-subagents:start' "$BARE/CLAUDE.md")" "1"
run_uninstall "$BARE" >/dev/null 2>&1
check "bare target left with no .claude" "$([ -d "$BARE/.claude" ] && echo yes || echo no)" "no"
check "bare target left with no CLAUDE.md" "$([ -f "$BARE/CLAUDE.md" ] && echo yes || echo no)" "no"

echo "== dry runs write nothing =="
DRY="$WORK/dry"; mkdir -p "$DRY"
run_install "$DRY" --dry-run >/dev/null 2>&1
check "dry-run install created nothing" "$(ls -A "$DRY" | wc -l | tr -d ' ')" "0"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
