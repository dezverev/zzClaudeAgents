#!/usr/bin/env bash
# Exercise the zz hooks end to end against a throwaway repo tree.
set -u

HOOKS="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
SESSION="test-$$"
export TMPDIR="$WORK/tmp"
mkdir -p "$TMPDIR" "$WORK/repo/docs/artifacts/implementationdocs/ledgers"
DOC="docs/artifacts/implementationdocs/feature-x.md"
printf '# Feature X\n\nApproved design.\n' >"$WORK/repo/$DOC"
RUNID="11111111-2222-3333-4444-555555555555"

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

guard() { printf '{"agent_id":%s,"tool_name":"Bash","tool_input":{"command":%s}}' "$1" "$(jq -Rn --arg c "$2" '$c')" | run_hook zz-subagent-mutation-guard; }
gate()  { run_hook zz-implementer-gate; }

echo "== mutation guard =="
check_empty "main thread git commit allowed"        "$(guard 'null' 'git commit -m wip')"
check       "subagent git commit denied"    'git commit`'  "$(guard '"a1"' 'git commit -m wip')"
check_empty "subagent git status allowed"           "$(guard '"a1"' 'git status --short')"
check_empty "subagent git diff allowed"             "$(guard '"a1"' 'git -c core.pager=cat diff --stat HEAD')"
check       "chained git push denied"       'git push`'    "$(guard '"a1"' 'cd /tmp && git push origin main')"
check       "npm install denied"            'npm install`' "$(guard '"a1"' 'npm install left-pad')"
check_empty "npm run test allowed"                  "$(guard '"a1"' 'npm run test -- --watch=false')"
check       "pip install denied"            'pip install`' "$(guard '"a1"' 'python -m pip install requests || pip install requests')"
check       "sudo denied"                   'escalate'     "$(guard '"a1"' 'sudo apt-get update')"
check_empty "echo mentioning git allowed"           "$(guard '"a1"' 'echo "run git commit later"')"
check       "env-prefixed git tag denied"   'git tag`'     "$(guard '"a1"' 'GIT_AUTHOR_NAME=x git tag v1')"
check_empty "uv pip list allowed"                   "$(guard '"'"'"a1"'"'"' 'uv pip list')"
check       "uv pip install denied"         'uv pip install`' "$(guard '"'"'"a1"'"'"' 'uv pip install rich')"
check_empty "git -C path log allowed"               "$(guard '"'"'"a1"'"'"' 'git -C /srv/repo log --oneline -5')"
check       "cargo add denied"              'cargo add`'   "$(guard '"'"'"a1"'"'"' 'cargo add serde')"
check_empty "pytest allowed"                        "$(guard '"a1"' 'pytest tests/test_x.py -q')"

echo "== implementer gate =="
mk_payload() { # prompt
  jq -n --arg p "$1" --arg s "$SESSION" --arg c "$WORK/repo" \
    '{session_id:$s,cwd:$c,tool_name:"Agent",tool_input:{subagent_type:"zz-implementer",prompt:$p}}'
}
OTHER="$(jq -n --arg s "$SESSION" '{session_id:$s,tool_name:"Agent",tool_input:{subagent_type:"zz-vetter",prompt:"x"}}' | gate)"
check_empty "non-implementer dispatch untouched" "$OTHER"

BAD="$(mk_payload 'Go implement the auth layer, you know what to do.' | gate)"
check "bare prompt denied"            'delegation contract is incomplete' "$BAD"
check "bare prompt names doc marker"  'Implementation document:'          "$BAD"
check "bare prompt offers a run ID"   'freshly generated confidence run ID' "$BAD"

MISSING_DOC="$(mk_payload "Implementation document: docs/artifacts/implementationdocs/nope.md
Confidence run ID: $RUNID
Assigned piece: Add the token refresh path to the session store.
Acceptance criteria:
- Expired tokens are refreshed once per request
Focused validation:
- pytest tests/test_session.py -q" | gate)"
check "missing document denied" 'No file at' "$MISSING_DOC"

LEDGER_DOC="$(mk_payload "Implementation document: docs/artifacts/implementationdocs/ledgers/feature-x.ledger.md
Confidence run ID: $RUNID
Assigned piece: Add the token refresh path to the session store.
Acceptance criteria:
- Expired tokens are refreshed once per request
Focused validation:
- pytest tests/test_session.py -q" | gate)"
check "ledger-dir document denied" 'must not be inside' "$LEDGER_DOC"

GOOD_PROMPT="Implementation document: $DOC
Confidence run ID: $RUNID
Assigned piece: Add the token refresh path to the session store.
Acceptance criteria:
- Expired tokens are refreshed exactly once per request
Focused validation:
- pytest tests/test_session.py -q

Touchpoints: src/session.py"
OK="$(mk_payload "$GOOD_PROMPT" | gate)"
check_empty "well-formed dispatch allowed" "$OK"
ACTIVE="$TMPDIR/claude-zz-implementer/$SESSION/active"
check "snapshot written" "RUN=$RUNID" "$(cat "$ACTIVE" 2>/dev/null)"
check "ledger path derived" "LEDGER=docs/artifacts/implementationdocs/ledgers/feature-x.ledger.md" "$(cat "$ACTIVE" 2>/dev/null)"

# The document must still resolve when the payload's cwd is wrong but a known
# fallback root is right — a wrong cwd must not deny real work.
BADCWD="$(jq -n --arg p "$GOOD_PROMPT" --arg s "cwdtest-$$" --arg c "/nonexistent/path" \
  '{session_id:$s,cwd:$c,tool_name:"Agent",tool_input:{subagent_type:"zz-implementer",prompt:$p}}' \
  | CLAUDE_PROJECT_DIR="$WORK/repo" run_hook zz-implementer-gate)"
check_empty "wrong cwd still resolves via CLAUDE_PROJECT_DIR" "$BADCWD"

NOWHERE="$(jq -n --arg p "$GOOD_PROMPT" --arg s "cwdtest2-$$" --arg c "/nonexistent/path" \
  '{session_id:$s,cwd:$c,tool_name:"Agent",tool_input:{subagent_type:"zz-implementer",prompt:$p}}' \
  | CLAUDE_PROJECT_DIR="/also/nonexistent" run_hook zz-implementer-gate)"
check "genuinely missing document still denied" 'No file at' "$NOWHERE"
check "denial names the path it checked"        'looked for' "$NOWHERE"

MUTEX="$(mk_payload "$GOOD_PROMPT" | gate)"
check "second concurrent implementer denied" 'already active' "$MUTEX"

echo "== implementer verify =="
verify() { # report ; uses current snapshot
  jq -n --arg s "$SESSION" --arg r "$1" \
    '{session_id:$s,tool_name:"Agent",tool_input:{subagent_type:"zz-implementer"},tool_response:$r}' \
    | run_hook zz-implementer-verify
}
reset_snapshot() {
  mkdir -p "$(dirname "$ACTIVE")"
  mk_payload "$GOOD_PROMPT" | gate >/dev/null
}
write_ledger() { printf '%s\n' "$1" >"$WORK/repo/docs/artifacts/implementationdocs/ledgers/feature-x.ledger.md"; }

GOOD_REPORT='## Status
completed

## Confidence
88%

## Summary
Added the refresh path.

## Validation
- pytest tests/test_session.py -q — 12 passed'

reset_snapshot
write_ledger "# Ledger
<!-- zz-confidence:$RUNID:initial:90% -->
<!-- zz-confidence:$RUNID:final:88% -->"
OUT="$(verify "$GOOD_REPORT")"
check "clean handoff accepted" 'handoffAccepted: true' "$OUT"
check "accepted emits additionalContext" 'additionalContext' "$OUT"

reset_snapshot
write_ledger "# Ledger
<!-- zz-confidence:$RUNID:initial:90% -->
<!-- zz-confidence:$RUNID:final:95% -->"
OUT="$(verify "$GOOD_REPORT")"
check "confidence mismatch blocked" '"decision": "block"' "$OUT"
check "mismatch explained"          'MISMATCH' "$OUT"

# A ledger header naming the run is prose, not a marker: it must not break
# parsing, and the substantive check (reported == minimum) must still surface.
reset_snapshot
write_ledger "# Ledger
Run ID: $RUNID
<!-- zz-confidence:$RUNID:initial:90% -->
<!-- zz-confidence:$RUNID:final:88% -->"
OUT="$(verify "$GOOD_REPORT")"
check "prose mention of the run ID is ignored" 'handoffAccepted: true' "$OUT"

# ...but a marker malformed after the prefix still fails closed.
reset_snapshot
write_ledger "# Ledger
<!-- zz-confidence:$RUNID:initial:90% -->
<!-- zz-confidence:$RUNID:final:88 -->"
OUT="$(verify "$GOOD_REPORT")"
check "marker missing its % still rejected" 'Malformed checkpoint marker' "$OUT"

# A previous run's markers must not be mistaken for this run's.
reset_snapshot
write_ledger "# Ledger
<!-- zz-confidence:99999999-8888-7777-6666-555555555555:initial:50% -->
<!-- zz-confidence:99999999-8888-7777-6666-555555555555:final:50% -->
<!-- zz-confidence:$RUNID:initial:90% -->
<!-- zz-confidence:$RUNID:final:88% -->"
OUT="$(verify "$GOOD_REPORT")"
check "a prior run's markers are ignored" 'handoffAccepted: true' "$OUT"

reset_snapshot
write_ledger "# Ledger (no markers)"
OUT="$(verify "$GOOD_REPORT")"
check "missing markers blocked" 'checkpoint markers were recorded' "$OUT"

reset_snapshot
write_ledger "# Ledger
<!-- zz-confidence:$RUNID:initial:90% -->
<!-- zz-confidence:$RUNID:final:70% -->"
OUT="$(verify '## Status
completed

## Confidence
70%')"
check "completed below threshold blocked" 'completed-below-threshold' "$OUT"

reset_snapshot
write_ledger "# Ledger
<!-- zz-confidence:$RUNID:initial:90% -->
<!-- zz-confidence:$RUNID:final:70% -->"
OUT="$(verify '## Status
blocked

## Confidence
70%

## Low-confidence reason
The design does not say which store owns expiry.

## Clarifications needed
Which module should own token expiry?')"
check "honest blocked return still rejected as handoff" '"decision": "block"' "$OUT"
check "blocked return gets redispatch guidance" 'SAME bounded piece' "$OUT"

reset_snapshot
write_ledger "# Ledger
<!-- zz-confidence:$RUNID:initial:90% -->
<!-- zz-confidence:$RUNID:final:88% -->"
printf '# Feature X\n\nEdited by the child.\n' >"$WORK/repo/$DOC"
OUT="$(verify "$GOOD_REPORT")"
check "document mutation detected" 'implementation document changed' "$OUT"
printf '# Feature X\n\nApproved design.\n' >"$WORK/repo/$DOC"

reset_snapshot
OUT="$(verify 'Here is what I did: I implemented the thing and it works great.')"
check "malformed report blocked" 'status-heading-missing' "$OUT"

reset_snapshot
OUT="$(verify "$GOOD_REPORT")"
check "unwritten ledger detected" 'ledger was not written' "$OUT"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
rm -rf "$WORK"
[ "$fail" -eq 0 ]
