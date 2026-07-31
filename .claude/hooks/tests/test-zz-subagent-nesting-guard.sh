#!/usr/bin/env bash
# Exercise the zz-* subagent nesting allowlist.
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

nest() { # agent_id(json) subagent_type
  jq -n --argjson a "$1" --arg t "$2" \
    '{agent_id:$a,tool_name:"Agent",tool_input:{subagent_type:$t,prompt:"..."}}' \
    | run_hook zz-subagent-nesting-guard
}

echo "== the parent keeps everything =="
check_empty "parent may dispatch the implementer" "$(nest 'null' 'zz-implementer')"
check_empty "parent may dispatch a vetter"        "$(nest 'null' 'zz-vetter')"
check_empty "parent may dispatch the scout"       "$(nest 'null' 'zz-readagent')"
check_empty "parent may dispatch a built-in"      "$(nest 'null' 'Explore')"

echo "== a subagent may scout, and only scout =="
check_empty "child may dispatch the scout" "$(nest '"a1"' 'zz-readagent')"
check "child may not nest an implementer" 'nested `zz-implementer`'  "$(nest '"a1"' 'zz-implementer')"
check "implementer denial explains the checkpoint" 'never see the piece' "$(nest '"a1"' 'zz-implementer')"
check "child may not vet"                 'grading its own paper'     "$(nest '"a1"' 'zz-vetter')"
check "child may not brainstorm"          'reopen the design'         "$(nest '"a1"' 'zz-brainstormer')"
check "child may not design"              'reopen the design'         "$(nest '"a1"' 'zz-designplanner')"
check "child may not spawn a debugger"    "Diagnosis is the parent's call" "$(nest '"a1"' 'zz-debugger')"
check "child may not spawn a built-in"    'and nothing else'          "$(nest '"a1"' 'Explore')"
check "child may not spawn general-purpose" 'and nothing else'        "$(nest '"a1"' 'general-purpose')"
check "denial names the one allowed target" 'zz-readagent'            "$(nest '"a1"' 'zz-vetter')"

echo "== degenerate payloads =="
check_empty "no subagent_type is a no-op" \
  "$(jq -n '{agent_id:"a1",tool_name:"Agent",tool_input:{prompt:"..."}}' | run_hook zz-subagent-nesting-guard)"
check_empty "empty body is a no-op" "$(printf '' | run_hook zz-subagent-nesting-guard)"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
