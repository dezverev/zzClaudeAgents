#!/usr/bin/env bash
# Exercise the zz-designplanner single-selected-solution hook.
set -u

HOOKS="$(cd "$(dirname "$0")/.." && pwd)"
run_hook() { # basename [args...]
  base="$1"; shift
  out="$("$HOOKS/$base.sh" "$@")"
  [ -z "$(printf '%s' "$out" | tr -d '[:space:]')" ] && return 0
  # Normalize to pretty JSON so expectations match.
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

gate() { # subagent_type prompt
  jq -n --arg t "$1" --arg p "$2" \
    '{tool_name:"Agent",tool_input:{subagent_type:$t,prompt:$p}}' | run_hook zz-designplanner-solution gate
}
verify() { # prompt report
  jq -n --arg p "$1" --arg r "$2" \
    '{tool_name:"Agent",tool_input:{subagent_type:"zz-designplanner",prompt:$p},tool_response:$r}' \
    | run_hook zz-designplanner-solution verify
}

SEL='Selected solution: Event-sourced session store with a projection cache'
PROMPT="$SEL

Design the staged rollout. Touchpoints: src/session.py, src/store/."

echo "== gate =="
check_empty "non-planner dispatch untouched" "$(gate 'zz-brainstormer' 'What are the options?')"
check "no solution named denied"        'no selected solution named' "$(gate 'zz-designplanner' 'Design the session store rework.')"
check "no solution points to brainstormer" 'zz-brainstormer'         "$(gate 'zz-designplanner' 'Design the session store rework.')"
check "two solutions denied"            '2 solutions named' "$(gate 'zz-designplanner' 'Selected solution: Event-sourced session store
Selected solution: Write-through cache in front of Postgres
Design whichever is better.')"
check "two solutions are listed back"   'Write-through cache in front of Postgres' "$(gate 'zz-designplanner' 'Selected solution: Event-sourced session store
Selected solution: Write-through cache in front of Postgres
Design whichever is better.')"
check "stub title denied"               'too short to identify' "$(gate 'zz-designplanner' 'Selected solution: A')"
check_empty "one solution accepted"     "$(gate 'zz-designplanner' "$PROMPT")"
check_empty "bold decoration accepted"  "$(gate 'zz-designplanner' '**Selected solution:** Event-sourced session store with projections')"
check_empty "rejected alternatives in context do not count" \
  "$(gate 'zz-designplanner' "$SEL

Rejected: a write-through cache in front of Postgres (too much invalidation surface).")"

echo "== verify =="
GOOD='## Summary
A staged move to an event-sourced store.

**Selected solution:** Event-sourced session store with a projection cache

## Objective
...'
check_empty "matching echo passes" "$(verify "$PROMPT" "$GOOD")"

CASED='## Summary
**selected solution:** `Event-sourced Session Store with a Projection Cache`.

## Objective
...'
check_empty "case, backticks and trailing period tolerated" "$(verify "$PROMPT" "$CASED")"

DRIFTED='## Summary
On reflection a simpler approach wins.

**Selected solution:** Write-through cache in front of Postgres

## Objective
...'
OUT="$(verify "$PROMPT" "$DRIFTED")"
check "drifted plan blocked"        '"decision": "block"' "$OUT"
check "drift shows both titles"     'Write-through cache in front of Postgres' "$OUT"
check "drift shows dispatched one"  'Event-sourced session store with a projection cache' "$OUT"

SILENT='## Summary
Here is the staged design.

## Objective
...'
OUT="$(verify "$PROMPT" "$SILENT")"
check "missing echo blocked" 'does not state which solution' "$OUT"

BLOCKED='## Blocked

## Questions
- Which of the two approaches did you select?'
check_empty "planner blocked shape is not treated as drift" "$(verify "$PROMPT" "$BLOCKED")"

OOS='## Out of scope
The selected architecture still holds; this is a localized change the parent can
make directly.'
check_empty "planner out-of-scope shape is not treated as drift" "$(verify "$PROMPT" "$OOS")"

OOS_LOWER='## out of scope
Too granular for an architecture design.'
check_empty "out-of-scope heading matched case-insensitively" "$(verify "$PROMPT" "$OOS_LOWER")"

MENTION='## Summary
This design is not out of scope at all.

## Objective
...'
check "out-of-scope in prose still requires the echo" 'does not state which solution' "$(verify "$PROMPT" "$MENTION")"

check_empty "verify without a dispatched title is a no-op" "$(verify 'Design the thing.' "$DRIFTED")"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
