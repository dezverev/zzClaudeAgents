#!/usr/bin/env bash
# Preflight gate for zz-implementer dispatches.
#
# Recreates the typed-argument contract that the pi `implementationsubagent`
# tool got from its schema, which the native Agent tool (one free-text prompt)
# cannot express. Wired from .claude/settings.json:
#
#   zz-implementer-gate.sh   <- PreToolUse, matcher "Agent|Task"
#
# Behaviour: BLOCKING for subagent_type == "zz-implementer" only. Everything
# else (including Explore, Plan, general-purpose and the other zz-* roles) is
# untouched — exit 0 with no output = allow.
#
# It enforces, before the child ever starts:
#   - the prompt carries Implementation document / Confidence run ID /
#     Assigned piece / Acceptance criteria / Focused validation
#   - the document is a non-empty .md under docs/artifacts/implementationdocs
#     and is NOT inside ledgers/
#   - only one implementer runs at a time (the pi implementationRunActive mutex)
#
# On success it writes a snapshot (document + ledger hashes, run ID) that
# zz-implementer-verify.sh consumes on PostToolUse to compute the handoff
# verdict. Fails OPEN if jq is unavailable: a missing dependency must not stop
# the user working, so it allows the call and says enforcement was skipped.

set -u

BODY="$(cat 2>/dev/null)"

emit_deny() {
  jq -n --arg r "$1" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  exit 0
}

emit_context() {
  jq -n --arg c "$1" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",additionalContext:$c}}'
  exit 0
}

# --- dependencies -------------------------------------------------------------
if ! command -v jq >/dev/null 2>&1; then
  # No structured parse available. Allow, but say so loudly rather than
  # pretending the contract was checked.
  cat <<'JSON'
{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"zz-implementer preflight gate skipped: `jq` is not installed, so the implementation-document / acceptance-criteria / confidence-run-ID contract was NOT machine-checked for this dispatch. Verify it yourself, or install jq to restore enforcement."}}
JSON
  exit 0
fi

sub="$(printf '%s' "$BODY" | jq -r '.tool_input.subagent_type // empty')"
[ "$sub" = "zz-implementer" ] || exit 0

PROMPT="$(printf '%s' "$BODY" | jq -r '.tool_input.prompt // empty')"
SESSION="$(printf '%s' "$BODY" | jq -r '.session_id // "default"')"
CWD="$(printf '%s' "$BODY" | jq -r '.cwd // empty')"
[ -n "$CWD" ] || CWD="${CLAUDE_PROJECT_DIR:-$PWD}"

DOC_ROOT="docs/artifacts/implementationdocs"
LEDGER_ROOT="$DOC_ROOT/ledgers"

STATE_DIR="${TMPDIR:-/tmp}/claude-zz-implementer/${SESSION}"
mkdir -p "$STATE_DIR" 2>/dev/null || true
ACTIVE="$STATE_DIR/active"
LOCK_TTL_SECONDS=5400

new_run_id() {
  if [ -r /proc/sys/kernel/random/uuid ]; then
    cat /proc/sys/kernel/random/uuid
  elif command -v uuidgen >/dev/null 2>&1; then
    uuidgen
  else
    printf 'run-%s-%s' "$(date +%s)" "$$"
  fi
}

file_hash() {
  [ -f "$1" ] || { printf '%s' "-"; return 0; }
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | cut -d' ' -f1
  else
    # Last resort: size + mtime. Weaker, but still detects the common edits.
    printf 'sm-%s' "$(wc -c <"$1" | tr -d ' ')-$(date -r "$1" +%s 2>/dev/null || printf '0')"
  fi
}

CONTRACT_TEMPLATE=$(cat <<'TPL'
Required zz-implementer prompt shape (each label at the start of its own line):

  Implementation document: docs/artifacts/implementationdocs/<file>.md
  Confidence run ID: <the ID given below>
  Assigned piece: <one coherent, independently vettable outcome>
  Acceptance criteria:
  - <observable criterion, 12+ chars>
  Focused validation:
  - <command or check, 8+ chars>

Everything else the child needs (touchpoints, constraints, prior findings)
goes after those blocks as free text.
TPL
)

# --- mutex: one implementer at a time ----------------------------------------
if [ -f "$ACTIVE" ]; then
  started="$(sed -n 's/^STARTED=//p' "$ACTIVE" | head -n 1)"
  now="$(date +%s)"
  case "$started" in
    ''|*[!0-9]*) started=0 ;;
  esac
  if [ "$started" -gt 0 ] && [ $((now - started)) -lt "$LOCK_TTL_SECONDS" ]; then
    active_doc="$(sed -n 's/^DOC=//p' "$ACTIVE" | head -n 1)"
    emit_deny "A zz-implementer run is already active for \`${active_doc:-unknown document}\` (started $(( (now - started) / 60 )) minute(s) ago). Run exactly one implementer at a time: complete the main-thread feedback checkpoint for the prior return — read the report, ledger and diff, run the focused tests yourself, integrate or course-correct — before dispatching the next piece. If that run died without returning, the lock clears automatically after $((LOCK_TTL_SECONDS / 60)) minutes, or you can remove ${ACTIVE}."
  fi
  rm -f "$ACTIVE" 2>/dev/null || true
fi

# --- prompt contract ----------------------------------------------------------
PARSED="$(printf '%s' "$PROMPT" | awk '
function trim(s) { sub(/^[ \t`]+/, "", s); sub(/[ \t`]+$/, "", s); return s }
BEGIN { sec=""; ndoc=0; nrun=0; npiece=0; nac=0; nfv=0; ac=0; fv=0; piece="" }
{
  raw = $0; sub(/\r$/, "", raw); low = tolower(raw)
  if (match(low, /^[ \t]*implementation document:[ \t]*/)) {
    ndoc++; doc = trim(substr(raw, RLENGTH + 1)); sec = ""; next
  }
  if (match(low, /^[ \t]*confidence run id:[ \t]*/)) {
    nrun++; run = trim(substr(raw, RLENGTH + 1)); sec = ""; next
  }
  if (match(low, /^[ \t]*assigned piece:[ \t]*/)) {
    npiece++; piece = piece " " trim(substr(raw, RLENGTH + 1)); sec = "piece"; next
  }
  if (match(low, /^[ \t]*acceptance criteria:[ \t]*/)) {
    nac++; sec = "ac"; rest = trim(substr(raw, RLENGTH + 1)); if (length(rest) >= 12) ac++; next
  }
  if (match(low, /^[ \t]*focused validation:[ \t]*/)) {
    nfv++; sec = "fv"; rest = trim(substr(raw, RLENGTH + 1)); if (length(rest) >= 8) fv++; next
  }
  if (sec == "piece") { piece = piece " " trim(raw); next }
  if (sec == "ac" || sec == "fv") {
    if (match(raw, /^[ \t]*[-*][ \t]+/)) {
      item = trim(substr(raw, RLENGTH + 1))
      if (sec == "ac" && length(item) >= 12) ac++
      if (sec == "fv" && length(item) >= 8) fv++
    } else if (trim(raw) != "") { sec = "" }
    next
  }
}
END {
  printf "DOC=%s\n", doc
  printf "RUN=%s\n", run
  printf "NDOC=%d\nNRUN=%d\nNPIECE=%d\nNAC=%d\nNFV=%d\nAC=%d\nFV=%d\n", ndoc, nrun, npiece, nac, nfv, ac, fv
  printf "PIECELEN=%d\n", length(trim(piece))
}')"

get() { printf '%s' "$PARSED" | sed -n "s/^$1=//p" | head -n 1; }

DOC="$(get DOC)"
RUN="$(get RUN)"
NDOC="$(get NDOC)"; NRUN="$(get NRUN)"; NPIECE="$(get NPIECE)"
NAC="$(get NAC)"; NFV="$(get NFV)"; AC="$(get AC)"; FV="$(get FV)"
PIECELEN="$(get PIECELEN)"

errors=""
add_error() { errors="${errors}
- $1"; }

[ "$NDOC" = "1" ] || add_error "\`Implementation document:\` must appear exactly once (found ${NDOC})."
[ "$NRUN" = "1" ] || add_error "\`Confidence run ID:\` must appear exactly once (found ${NRUN})."
[ "$NPIECE" = "1" ] || add_error "\`Assigned piece:\` must appear exactly once (found ${NPIECE})."
[ "$NAC" = "1" ] || add_error "\`Acceptance criteria:\` must appear exactly once (found ${NAC})."
[ "$NFV" = "1" ] || add_error "\`Focused validation:\` must appear exactly once (found ${NFV})."
[ "$PIECELEN" -ge 12 ] 2>/dev/null || add_error "The assigned piece must describe one concrete outcome in at least 12 characters."
[ "$AC" -ge 1 ] 2>/dev/null || add_error "At least one acceptance criterion is required, as a \`- \` bullet of 12+ characters."
[ "$FV" -ge 1 ] 2>/dev/null || add_error "At least one focused validation step is required, as a \`- \` bullet of 8+ characters."

case "$RUN" in
  '') : ;;
  *[!A-Za-z0-9._-]*) add_error "The confidence run ID may only contain A-Z a-z 0-9 . _ - (got \`${RUN}\`)." ;;
  *) [ "${#RUN}" -ge 8 ] || add_error "The confidence run ID must be at least 8 characters (got \`${RUN}\`)." ;;
esac

# --- document path ------------------------------------------------------------
if [ "$NDOC" = "1" ]; then
  case "$DOC" in
    /*) add_error "The implementation document path must be repository-relative, not absolute (got \`${DOC}\`)." ;;
    *..*) add_error "The implementation document path must not contain \`..\` (got \`${DOC}\`)." ;;
  esac
  case "$DOC" in
    *.md|*.MD) : ;;
    *) add_error "The implementation document must be a Markdown \`.md\` file (got \`${DOC}\`)." ;;
  esac
  case "$DOC" in
    "$DOC_ROOT"/*) : ;;
    *) add_error "The implementation document must live under \`${DOC_ROOT}/\` (got \`${DOC}\`)." ;;
  esac
  case "$DOC" in
    "$LEDGER_ROOT"/*) add_error "The implementation document must not be inside \`${LEDGER_ROOT}/\` — that directory is the child's own ledger space." ;;
  esac
  # Resolve against the payload cwd first, then known fallbacks. A path that
  # exists under any of them is the document the parent meant; denying because
  # one candidate root was wrong would be a false negative on real work.
  ABS_DOC="$CWD/$DOC"
  if [ ! -f "$ABS_DOC" ]; then
    for root in "${CLAUDE_PROJECT_DIR:-}" "$(git rev-parse --show-toplevel 2>/dev/null || true)" "$PWD"; do
      [ -n "$root" ] || continue
      if [ -f "$root/$DOC" ]; then ABS_DOC="$root/$DOC"; break; fi
    done
  fi
  if [ ! -f "$ABS_DOC" ]; then
    add_error "No file at \`${DOC}\` (looked for \`${CWD}/${DOC}\`). Write the implementation document first — problem context, approved design, invariants, repository touchpoints, stages, acceptance criteria, risks, verification plan — then dispatch against it."
  elif [ ! -s "$ABS_DOC" ]; then
    add_error "\`${DOC}\` is empty. The child treats it as the authoritative design; an empty document guarantees a blocked handoff."
  fi
fi

if [ -n "$errors" ]; then
  SUGGESTED="$(new_run_id)"
  emit_deny "zz-implementer dispatch rejected — the delegation contract is incomplete:
${errors}

${CONTRACT_TEMPLATE}

Use this freshly generated confidence run ID for the retry: ${SUGGESTED}
The child must record every confidence checkpoint in its ledger as
\`<!-- zz-confidence:${SUGGESTED}:<initial|milestone-N|final>:<NN>% -->\`
and its reported \`## Confidence\` must equal the minimum marked score, or the
PostToolUse handoff check will reject the return."
fi

# --- snapshot for the post-run verifier ---------------------------------------
# Ledger path is derived, never supplied: docs/artifacts/implementationdocs/a/b.md
# -> docs/artifacts/implementationdocs/ledgers/a/b.ledger.md
DOC_BASE="${DOC#"$DOC_ROOT"/}"
case "$DOC_BASE" in
  *.md) DOC_BASE="${DOC_BASE%.md}" ;;
  *.MD) DOC_BASE="${DOC_BASE%.MD}" ;;
esac
LEDGER="$LEDGER_ROOT/${DOC_BASE}.ledger.md"

{
  printf 'STARTED=%s\n' "$(date +%s)"
  printf 'RUN=%s\n' "$RUN"
  printf 'DOC=%s\n' "$DOC"
  printf 'LEDGER=%s\n' "$LEDGER"
  printf 'CWD=%s\n' "${ABS_DOC%/$DOC}"
  printf 'DOCHASH=%s\n' "$(file_hash "$CWD/$DOC")"
  printf 'LEDGERHASH=%s\n' "$(file_hash "$CWD/$LEDGER")"
} >"$ACTIVE" 2>/dev/null || true

exit 0
