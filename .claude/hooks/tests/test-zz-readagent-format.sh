#!/usr/bin/env bash
# Exercise the zz-readagent request/report contract hook.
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

gate() { # subagent_type prompt
  jq -n --arg t "$1" --arg p "$2" \
    '{tool_name:"Agent",tool_input:{subagent_type:$t,prompt:$p}}' | run_hook zz-readagent-format gate
}
verify() { # prompt report
  jq -n --arg p "$1" --arg r "$2" \
    '{tool_name:"Agent",tool_input:{subagent_type:"zz-readagent",prompt:$p},tool_response:$r}' \
    | run_hook zz-readagent-format verify
}

GOOD_Q='Question: where is the session refresh token validated, and which files does that flow touch?

Paths: src/session.py, src/store/
Symbols: refresh_token, SessionStore'

echo "== gate: shape =="
check_empty "non-readagent dispatch untouched" "$(gate 'zz-debugger' 'Question: why is it broken?')"
check "no question denied"            'no question asked' "$(gate 'zz-readagent' 'Have a look at the session store and tell me about it.')"
check "no question shows the template" 'Question: <what to find' "$(gate 'zz-readagent' 'Have a look around.')"
check "stub question denied"          'too short to scope' "$(gate 'zz-readagent' 'Question: where?')"
check_empty "well-formed question accepted" "$(gate 'zz-readagent' "$GOOD_Q")"
check_empty "bare question with no scope accepted" \
  "$(gate 'zz-readagent' 'Question: which modules import the session store?')"

echo "== gate: scope boundary =="
check "correctness question denied"   'verdict, not a fact' "$(gate 'zz-readagent' 'Question: is this token refresh implementation correct?')"
check "correctness points at vetter"  'zz-vetter'           "$(gate 'zz-readagent' 'Question: is this token refresh implementation correct?')"
check "thread-safety question denied" 'verdict, not a fact' "$(gate 'zz-readagent' 'Question: is the SessionStore cache thread safe?')"
check "bug hunt denied"               'bug-hunting is not read planning' "$(gate 'zz-readagent' 'Question: are there any bugs in the session expiry path?')"
check "bug hunt points at debugger"   'zz-debugger'         "$(gate 'zz-readagent' 'Question: find any race conditions in the session store.')"
check "review request denied"         'verdict, not a fact' "$(gate 'zz-readagent' 'Question: review the session store and summarize it.')"
check "should-we question denied"     'choose an approach'  "$(gate 'zz-readagent' 'Question: should we cache the session lookup?')"
check "edit strategy denied"          'choose an approach'  "$(gate 'zz-readagent' 'Question: what is the best way to refactor the session store?')"
check "root cause denied"             'diagnosis, not inspection' "$(gate 'zz-readagent' 'Question: why is this failing on the second request?')"

echo "== gate: no false positives on factual questions =="
check_empty "where-is question accepted"   "$(gate 'zz-readagent' 'Question: where is the retry policy defined for outbound webhooks?')"
check_empty "what-does question accepted"  "$(gate 'zz-readagent' 'Question: what does the reconcile loop do when a lease expires?')"
check_empty "which-files question accepted" "$(gate 'zz-readagent' 'Question: which files implement the audit log writer?')"
check_empty "audit log question accepted"   "$(gate 'zz-readagent' 'Question: where is the audit log written, and which table does it use?')"
check_empty "evaluate as domain verb accepted" "$(gate 'zz-readagent' 'Question: which module evaluates the pricing rules at checkout?')"
check       "please-review denied"         'verdict, not a fact' "$(gate 'zz-readagent' 'Question: please review the session store for me.')"
check       "can-you-audit denied"         'verdict, not a fact' "$(gate 'zz-readagent' 'Question: can you audit the auth flow?')"
check_empty "how-does question accepted"   "$(gate 'zz-readagent' 'Question: how does the scheduler decide which worker gets a task?')"
check_empty "config question accepted"     "$(gate 'zz-readagent' 'Question: what settings control the connection pool size, and where are they read?')"
check_empty "bug mentioned as context only, not in the question" \
  "$(gate 'zz-readagent' "Question: where is the session token validated?

Context: we are chasing a bug where expired tokens are accepted, and a review flagged this area. Do not investigate that — just map the code.")"

echo "== verify: report contract =="
GOOD_REPORT='## Answer
Refresh happens in the session store, not the request middleware.

## Subsystem map
- src/session.py:120-180 owns expiry checks

## Focused read list
- src/session.py:120-180 — the refresh path itself

## Anchors
- refresh_token, SessionStore.touch'

check_empty "well-formed report accepted" "$(verify "$GOOD_Q" "$GOOD_REPORT")"
check_empty "verify skipped when gate did not run" "$(verify 'just look at the code' "$GOOD_REPORT")"

OUT="$(verify "$GOOD_Q" 'Here is what I found. The session store handles refresh in session.py around line 120.')"
check "prose report blocked"        '"decision": "block"' "$OUT"
check "prose report names the shape" 'must be `## Answer`' "$OUT"

OUT="$(verify "$GOOD_Q" '## Summary
Refresh happens in the session store.

## Answer
Later heading.

## Focused read list
- src/session.py:120-180 — the refresh path')"
check "wrong leading heading blocked" 'found: `## summary`' "$OUT"

OUT="$(verify "$GOOD_Q" '## Answer
Refresh happens in the session store, in the touch method.

## Subsystem map
- The session module owns expiry checks
- The middleware only reads the result

## Focused read list
- the session module — where refresh happens

## Anchors
- refresh_token')"
check "uncited report blocked"      'cites nothing' "$OUT"
check "uncited report explains why" 'reads as grounded, and it is not' "$OUT"

check_empty "range citation counts" "$(verify "$GOOD_Q" '## Answer
See below.

## Focused read list
- src/store/session.py:44-96 — the refresh path')"
check_empty "single-line citation counts" "$(verify "$GOOD_Q" '## Answer
See below.

## Anchors
- defined at src/session.py:120')"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
