#!/usr/bin/env bash
# Handoff verification for zz-implementer returns.
#
# Port of the checks pi's implementationsubagent performed in-process after the
# child returned (implementationsubagent.ts): parse the report's ## Status /
# ## Confidence contract, re-read the implementation document and ledger,
# recompute documentUnchanged / ledgerUpdated, validate the phased confidence
# markers for this run's ID, and derive handoffAccepted from all of it.
#
# Wired from .claude/settings.json:
#
#   zz-implementer-verify.sh   <- PostToolUse, matcher "Agent|Task"
#
# Behaviour: for subagent_type == "zz-implementer" only. On an accepted handoff
# it injects a `## Handoff verification` block as additionalContext. On a
# rejected one it returns decision "block" with the same block plus the required
# next move, so the parent cannot advance to the next piece on an unverified
# claim. It always clears the run lock written by zz-implementer-gate.sh.

set -u

BODY="$(cat 2>/dev/null)"

command -v jq >/dev/null 2>&1 || exit 0

sub="$(printf '%s' "$BODY" | jq -r '.tool_input.subagent_type // empty')"
[ "$sub" = "zz-implementer" ] || exit 0

SESSION="$(printf '%s' "$BODY" | jq -r '.session_id // "default"')"
STATE_DIR="${TMPDIR:-/tmp}/claude-zz-implementer/${SESSION}"
ACTIVE="$STATE_DIR/active"

# No snapshot means the gate did not run (jq missing at dispatch time, or the
# call predates the hook). Nothing trustworthy to compare against.
[ -f "$ACTIVE" ] || exit 0

snap() { sed -n "s/^$1=//p" "$ACTIVE" | head -n 1; }
RUN="$(snap RUN)"
DOC="$(snap DOC)"
LEDGER="$(snap LEDGER)"
CWD="$(snap CWD)"
DOCHASH_BEFORE="$(snap DOCHASH)"
LEDGERHASH_BEFORE="$(snap LEDGERHASH)"
rm -f "$ACTIVE" 2>/dev/null || true

[ -n "$RUN" ] && [ -n "$DOC" ] || exit 0
[ -n "$CWD" ] || CWD="${CLAUDE_PROJECT_DIR:-$PWD}"

file_hash() {
  [ -f "$1" ] || { printf '%s' "-"; return 0; }
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    printf 'sm-%s' "$(wc -c <"$1" | tr -d ' ')-$(date -r "$1" +%s 2>/dev/null || printf '0')"
  fi
}

# --- the child's report -------------------------------------------------------
# tool_response may be a bare string or a content-block array depending on the
# harness version; accept both, and fall back to the whole value as text.
REPORT="$(printf '%s' "$BODY" | jq -r '
  .tool_response as $r
  | if ($r | type) == "string" then $r
    elif ($r | type) == "array" then [ $r[] | select(type=="object") | .text // empty ] | join("\n")
    elif ($r | type) == "object" then
      ( $r.content // empty ) as $c
      | if ($c | type) == "string" then $c
        elif ($c | type) == "array" then [ $c[] | select(type=="object") | .text // empty ] | join("\n")
        else ($r.output // $r.text // "") end
    else "" end
')"

REPORT_PARSE="$(printf '%s' "$REPORT" | awk '
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
function heading(s,   t) {
  t = trim(s)
  if (t !~ /^##[ \t]+/) return ""
  sub(/^##[ \t]+/, "", t); sub(/[ \t]+#+$/, "", t)
  gsub(/[ \t]+/, " ", t)
  return tolower(trim(t))
}
BEGIN { state = "await-status"; status = ""; conf = -1; cur = ""; reason = 0; clar = 0; err = "" }
{
  raw = $0; sub(/\r$/, "", raw); t = trim(raw); h = heading(raw)

  if (state == "await-status") {
    if (t == "") next
    if (h != "status") { err = "status-heading-missing|The report must begin with a `## Status` heading."; exit }
    state = "await-status-value"; next
  }
  if (state == "await-status-value") {
    if (t == "") next
    if (t != "completed" && t != "needs-decomposition" && t != "blocked") {
      err = "status-value-invalid|`## Status` must be followed by exactly one of: completed, needs-decomposition, blocked (got \"" t "\")."; exit
    }
    status = t; state = "await-confidence"; next
  }
  if (state == "await-confidence") {
    if (t == "") next
    if (h != "confidence") { err = "confidence-not-after-status|`## Confidence` must immediately follow the Status value (found \"" t "\")."; exit }
    state = "await-confidence-value"; next
  }
  if (state == "await-confidence-value") {
    if (t == "") next
    if (t !~ /^(0|[1-9][0-9]?|100)%$/) {
      err = "confidence-value-format|`## Confidence` must be one integer percentage from 0% through 100% (got \"" t "\")."; exit
    }
    sub(/%$/, "", t); conf = t + 0; state = "body"; next
  }
  if (state == "body") {
    if (h != "") { cur = h; next }
    if (t == "") next
    if (cur == "low-confidence reason") reason++
    if (cur == "clarifications needed") clar++
  }
}
END {
  if (err != "") { print "ERR|" err; exit }
  if (status == "") { print "ERR|status-heading-missing|The report must begin with a `## Status` heading."; exit }
  if (conf < 0) { print "ERR|confidence-heading-missing|The report must contain a `## Confidence` heading with an integer percentage."; exit }
  if (conf < 80 && status == "completed") {
    print "ERR|completed-below-threshold|Status `completed` is not permitted below 80% confidence."; exit
  }
  if (conf < 80 && reason == 0) {
    print "ERR|low-confidence-reason-missing|Confidence below 80% requires a non-empty `## Low-confidence reason` section."; exit
  }
  if (conf < 80 && clar == 0) {
    print "ERR|clarifications-missing|Confidence below 80% requires a non-empty `## Clarifications needed` section."; exit
  }
  printf "OK|%s|%d\n", status, conf
}')"

REPORT_OK=0
PIECE_STATUS="missing or invalid"
REPORT_CONF=""
REPORT_ERR=""
case "$REPORT_PARSE" in
  OK\|*)
    REPORT_OK=1
    PIECE_STATUS="$(printf '%s' "$REPORT_PARSE" | cut -d'|' -f2)"
    REPORT_CONF="$(printf '%s' "$REPORT_PARSE" | cut -d'|' -f3)"
    ;;
  ERR\|*)
    code="$(printf '%s' "$REPORT_PARSE" | cut -d'|' -f2)"
    msg="$(printf '%s' "$REPORT_PARSE" | cut -d'|' -f3-)"
    REPORT_ERR="[${code}] ${msg}"
    ;;
  *)
    REPORT_ERR="[empty-report] No parseable Markdown report was returned."
    ;;
esac

# --- ledger confidence markers ------------------------------------------------
ABS_LEDGER="$CWD/$LEDGER"
LEDGER_PARSE="ERR|no-ledger|Ledger not found at ${LEDGER}."
if [ -f "$ABS_LEDGER" ]; then
  LEDGER_PARSE="$(awk -v run="$RUN" '
  function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
  BEGIN {
    prefix = "<!-- zz-confidence:" run ":"
    suffix = "% -->"
    n = 0; bad = ""
  }
  # Select on the marker prefix for THIS run, not on the run ID anywhere in the
  # line. Prose that names the run (a ledger header, say) is not a marker and
  # must not break parsing — and selecting by prefix still leaves a marker that
  # is malformed *after* the prefix to fail closed below. Markers from another
  # run carry a different id and are correctly skipped.
  index(trim($0), prefix) == 1 {
    line = trim($0); sub(/\r$/, "", line)
    if (substr(line, length(line) - length(suffix) + 1) != suffix) { bad = "Malformed checkpoint marker (must end with `% -->`): " line; exit }
    mid = substr(line, length(prefix) + 1, length(line) - length(prefix) - length(suffix))
    p = index(mid, ":")
    if (p == 0) { bad = "Malformed checkpoint marker (expected <phase>:<score>): " line; exit }
    phase = substr(mid, 1, p - 1); score = substr(mid, p + 1)
    if (score !~ /^(0|[1-9][0-9]?|100)$/) { bad = "Checkpoint score must be an integer 0-100: " line; exit }
    if (phase != "initial" && phase != "final" && phase !~ /^milestone-[1-9][0-9]*$/) {
      bad = "Checkpoint phase must be initial, milestone-N, or final: " line; exit
    }
    n++; phases[n] = phase; scores[n] = score + 0
  }
  END {
    if (bad != "") { print "ERR|marker-malformed|" bad; exit }
    if (n == 0) { print "ERR|markers-missing|No `<!-- zz-confidence:" run ":<phase>:<NN>% -->` checkpoint markers were recorded for this run."; exit }
    if (n < 2) { print "ERR|markers-incomplete|At least an `initial` and a `final` checkpoint marker are required (found " n ")."; exit }
    if (phases[1] != "initial") { print "ERR|markers-order|The first checkpoint marker for this run must be `initial` (found `" phases[1] "`)."; exit }
    if (phases[n] != "final") { print "ERR|markers-order|The last checkpoint marker for this run must be `final` (found `" phases[n] "`)."; exit }
    for (i = 2; i < n; i++) {
      want = "milestone-" (i - 1)
      if (phases[i] != want) { print "ERR|markers-order|Checkpoint " i " must be `" want "` (found `" phases[i] "`)."; exit }
    }
    min = scores[1]; firstlow = 0
    for (i = 1; i <= n; i++) {
      if (scores[i] < min) min = scores[i]
      if (firstlow == 0 && scores[i] < 80) firstlow = i
    }
    if (firstlow > 0 && firstlow < n) {
      if (firstlow != n - 1) { print "ERR|markers-continued-below-threshold|Confidence dropped below 80% at checkpoint " firstlow " of " n "; the run must stop and return at that point, so only a `final` marker may follow."; exit }
      if (scores[n] > scores[firstlow]) { print "ERR|markers-recovered-score|The `final` score (" scores[n] "%) is higher than the sub-threshold checkpoint that should have ended the run (" scores[firstlow] "%)."; exit }
    }
    printf "OK|%d|%d\n", min, n
  }' "$ABS_LEDGER")"
fi

LEDGER_MIN=""
LEDGER_COUNT=0
LEDGER_ERR=""
case "$LEDGER_PARSE" in
  OK\|*)
    LEDGER_MIN="$(printf '%s' "$LEDGER_PARSE" | cut -d'|' -f2)"
    LEDGER_COUNT="$(printf '%s' "$LEDGER_PARSE" | cut -d'|' -f3)"
    ;;
  *)
    LEDGER_ERR="$(printf '%s' "$LEDGER_PARSE" | cut -d'|' -f3-)"
    ;;
esac

# --- state comparison ---------------------------------------------------------
DOCHASH_AFTER="$(file_hash "$CWD/$DOC")"
LEDGERHASH_AFTER="$(file_hash "$ABS_LEDGER")"

DOC_UNCHANGED=false
[ "$DOCHASH_AFTER" = "$DOCHASH_BEFORE" ] && [ "$DOCHASH_AFTER" != "-" ] && DOC_UNCHANGED=true

LEDGER_UPDATED=false
[ "$LEDGERHASH_AFTER" != "-" ] && [ "$LEDGERHASH_AFTER" != "$LEDGERHASH_BEFORE" ] && LEDGER_UPDATED=true

CONF_EVIDENCE=false
if [ "$REPORT_OK" = "1" ] && [ -n "$LEDGER_MIN" ] && [ "$REPORT_CONF" = "$LEDGER_MIN" ]; then
  CONF_EVIDENCE=true
fi

CONF_GATE=false
if [ "$CONF_EVIDENCE" = "true" ] && [ "$LEDGER_MIN" -ge 80 ] 2>/dev/null; then
  CONF_GATE=true
fi

ACCEPTED=false
if [ "$REPORT_OK" = "1" ] && [ "$PIECE_STATUS" = "completed" ] \
  && [ "$CONF_EVIDENCE" = "true" ] && [ "$CONF_GATE" = "true" ] \
  && [ "$DOC_UNCHANGED" = "true" ] && [ "$LEDGER_UPDATED" = "true" ]; then
  ACCEPTED=true
fi

# --- verdict ------------------------------------------------------------------
line_status="- Piece status: ${PIECE_STATUS}${REPORT_ERR:+ — report contract violated: ${REPORT_ERR}}"
if [ "$CONF_EVIDENCE" = "true" ]; then
  line_conf="- Confidence evidence: report ${REPORT_CONF}%; ${LEDGER_COUNT} ledger checkpoint(s); ledger minimum ${LEDGER_MIN}% — matched; $([ "$CONF_GATE" = "true" ] && printf 'threshold passed' || printf 'BELOW the 80%% threshold')"
elif [ -n "$LEDGER_ERR" ]; then
  line_conf="- Confidence evidence: NOT PROVEN — ${LEDGER_ERR}"
elif [ -n "$LEDGER_MIN" ]; then
  line_conf="- Confidence evidence: MISMATCH — report says ${REPORT_CONF:-?}%, ledger minimum across ${LEDGER_COUNT} checkpoint(s) is ${LEDGER_MIN}%. The reported figure must equal the minimum observed, not a later recovered score."
else
  line_conf="- Confidence evidence: NOT PROVEN — the report did not parse, so it cannot be reconciled with the ledger."
fi
if [ "$DOC_UNCHANGED" = "true" ]; then
  line_doc="- Implementation document unchanged: ${DOC}"
else
  line_doc="- WARNING: the implementation document changed or became unreadable during the run: ${DOC}. It is read-only for the child; review the diff before trusting this handoff."
fi
if [ "$LEDGER_UPDATED" = "true" ]; then
  line_ledger="- Ledger updated: ${LEDGER}"
else
  line_ledger="- WARNING: the ledger was not written: ${LEDGER}"
fi

VERDICT="## Handoff verification (zz-implementer, run ${RUN})

${line_status}
${line_conf}
${line_doc}
${line_ledger}
- handoffAccepted: ${ACCEPTED}"

if [ "$ACCEPTED" = "true" ]; then
  jq -n --arg c "${VERDICT}

The mechanical gate passed. It does not replace your checkpoint: read the report, ledger and diff, run the focused validation yourself, and review or vet before choosing the next piece." \
    '{hookSpecificOutput:{hookEventName:"PostToolUse",additionalContext:$c}}'
  exit 0
fi

case "$PIECE_STATUS" in
  needs-decomposition) NEXT="Split the piece into smaller independently vettable outcomes and dispatch the first one. Never redispatch the unchanged assignment." ;;
  blocked) NEXT="Do not accept or advance this piece. Resolve the stated clarifications, make the approved direction explicit, then dispatch a fresh implementer for the SAME bounded piece." ;;
  *) NEXT="Treat this as a failed handoff (equivalent to blocked). Fix the cause named above — a report-contract violation needs an exact protocol correction on redispatch; a confidence, scope or ledger failure needs the underlying cause resolved first." ;;
esac

jq -n --arg r "${VERDICT}

This handoff is REJECTED — do not treat the piece as done and do not move to the next one. ${NEXT}" \
  '{decision:"block", reason:$r}'
exit 0
