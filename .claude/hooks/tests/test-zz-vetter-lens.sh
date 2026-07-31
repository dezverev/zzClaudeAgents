#!/usr/bin/env bash
# Exercise the zz-vetter three-lens hook across a full turn lifecycle.
set -u

HOOKS="$(cd "$(dirname "$0")/.." && pwd)"
# Which implementation to exercise: sh (default) or ps1.
IMPL="${ZZ_HOOK_IMPL:-sh}"
PWSH="${ZZ_PWSH:-pwsh}"
run_hook() { # basename [args...]
  base="$1"; shift
  if [ "$IMPL" = "ps1" ]; then
    out="$("$PWSH" -NoProfile -File "$HOOKS/$base.ps1" "$@" 2>&1)"
  else
    out="$("$HOOKS/$base.sh" "$@")"
  fi
  [ -z "$(printf '%s' "$out" | tr -d '[:space:]')" ] && return 0
  # Normalize both implementations to pretty JSON so expectations match.
  printf '%s' "$out" | jq . 2>/dev/null || printf '%s' "$out"
}

WORK="$(mktemp -d)"
export TMPDIR="$WORK"
SESSION="test-$$"

pass=0; fail=0
check() { # name expected_substr actual
  if printf '%s' "$3" | grep -qF -- "$2"; then
    printf '  ok   %s\n' "$1"; pass=$((pass+1))
  else
    printf '  FAIL %s\n    wanted substring: %s\n    got: %s\n' "$1" "$2" "$3"; fail=$((fail+1))
  fi
}
check_empty() {
  if [ -z "$(printf '%s' "$2" | tr -d '[:space:]')" ]; then
    printf '  ok   %s\n' "$1"; pass=$((pass+1))
  else
    printf '  FAIL %s (expected no output)\n    got: %s\n' "$1" "$2"; fail=$((fail+1))
  fi
}

gate() { # subagent_type prompt
  jq -n --arg s "$SESSION" --arg t "$1" --arg p "$2" \
    '{session_id:$s,tool_name:"Agent",tool_input:{subagent_type:$t,prompt:$p}}' | run_hook zz-vetter-lens gate
}
stop() { # stop_hook_active
  jq -n --arg s "$SESSION" --argjson a "$1" \
    '{session_id:$s,stop_hook_active:$a}' | run_hook zz-vetter-lens stop
}
reset() { jq -n --arg s "$SESSION" '{session_id:$s}' | run_hook zz-vetter-lens reset; }

echo "== lens gate =="
reset
check_empty "non-vetter dispatch untouched" "$(gate 'zz-debugger' 'find the bug')"
check "unnamed lens denied"     'no lens named'     "$(gate 'zz-vetter' 'Vet the plan at docs/plan.md')"
check "unnamed lens lists all"  'consistency-severity' "$(gate 'zz-vetter' 'Vet the plan at docs/plan.md')"
check "bogus lens denied"       'is not a lens'     "$(gate 'zz-vetter' 'Lens: vibes-check
Vet the plan.')"
check "two lens lines denied"   '2 `Lens:` lines'   "$(gate 'zz-vetter' 'Lens: research-grounding
Lens: consistency-severity
Vet the plan.')"
check_empty "lens named in prose does not count as selection" \
  "$(gate 'zz-vetter' 'Lens: research-grounding
Work independently; do not defer to feasibility-live-tree or consistency-severity.')"

echo "== duplicate suppression =="
reset
check_empty "first lens accepted" "$(gate 'zz-vetter' 'Lens: research-grounding
Vet docs/plan.md')"
check "duplicate lens denied"          'already ran this turn' "$(gate 'zz-vetter' 'Lens: research-grounding
Vet docs/plan.md again')"
check "duplicate names what is missing" 'feasibility-live-tree' "$(gate 'zz-vetter' 'Lens: research-grounding
Vet docs/plan.md again')"

echo "== stop completeness =="
reset
check_empty "no vetting this turn is fine" "$(stop false)"

reset
gate 'zz-vetter' 'Lens: research-grounding
Vet docs/plan.md' >/dev/null
OUT="$(stop false)"
check "one lens blocks at stop"   '"decision": "block"'    "$OUT"
check "block names what ran"      'research-grounding'     "$OUT"
check "block names what is missing" 'feasibility-live-tree' "$OUT"
check_empty "same gap does not nudge twice" "$(stop false)"

reset
gate 'zz-vetter' 'Lens: research-grounding
x' >/dev/null
gate 'zz-vetter' 'Lens: feasibility-live-tree
x' >/dev/null
OUT="$(stop false)"
check "two lenses still blocks" 'consistency-severity' "$OUT"
gate 'zz-vetter' 'Lens: consistency-severity
x' >/dev/null
check_empty "all three lenses pass at stop" "$(stop false)"
check "fourth dispatch of a done set denied" 'all three lenses are complete' \
  "$(gate 'zz-vetter' 'Lens: consistency-severity
x')"

reset
gate 'zz-vetter' 'Lens: research-grounding
x' >/dev/null
check_empty "stop_hook_active never nudges" "$(stop true)"

echo "== turn isolation =="
reset
gate 'zz-vetter' 'Lens: research-grounding
x' >/dev/null
reset
check_empty "reset clears the turn" "$(stop false)"
check_empty "same lens allowed in a new turn" "$(gate 'zz-vetter' 'Lens: research-grounding
x')"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
rm -rf "$WORK"
[ "$fail" -eq 0 ]
