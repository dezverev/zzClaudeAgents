#!/usr/bin/env bash
# Three-lens completeness for zz-vetter dispatches.
#
# Pi's `vettingagents` tool fanned out to three child agents in ONE call
# (vettingagents.ts: Promise.all over VETTING_LENSES), so a partial vetting was
# structurally impossible. Native subagents make that three separate parent-side
# Agent calls, which can silently become one. This hook restores the guarantee
# from the outside: every zz-vetter dispatch must name exactly one lens, no lens
# may be dispatched twice in a turn, and the turn cannot end with some lenses run
# and others missing.
#
# Wired from .claude/settings.json three ways:
#
#   zz-vetter-lens.sh gate    <- PreToolUse, matcher "Agent|Task"
#   zz-vetter-lens.sh reset   <- UserPromptSubmit (starts a fresh turn)
#   zz-vetter-lens.sh stop    <- Stop (completeness check)
#
# Behaviour: BLOCKING in `gate` (deny) and `stop` (decision block). The stop
# nudge fires at most once per distinct incomplete lens set, and never when the
# harness reports stop_hook_active — the parent keeps the final say, and a
# refusal to launch the rest cannot trap the session in a loop.
#
# Fails OPEN without jq.

set -u

MODE="${1:-gate}"
BODY="$(cat 2>/dev/null)"

command -v jq >/dev/null 2>&1 || exit 0

LENSES="research-grounding feasibility-live-tree consistency-severity"

SESSION="$(printf '%s' "$BODY" | jq -r '.session_id // "default"')"
STATE_DIR="${TMPDIR:-/tmp}/claude-zz-vetter/${SESSION}"
LENS_FILE="$STATE_DIR/turn-lenses"
NUDGE_FILE="$STATE_DIR/turn-nudged"

case "$MODE" in
  reset)
    rm -f "$LENS_FILE" "$NUDGE_FILE" 2>/dev/null || true
    exit 0
    ;;

  gate)
    sub="$(printf '%s' "$BODY" | jq -r '.tool_input.subagent_type // empty')"
    [ "$sub" = "zz-vetter" ] || exit 0

    PROMPT="$(printf '%s' "$BODY" | jq -r '.tool_input.prompt // empty')"

    # Only explicit `Lens:` lines count. Lens names mentioned in prose (e.g.
    # "do not defer to feasibility-live-tree") must not be read as a selection.
    FOUND="$(printf '%s' "$PROMPT" | awk '
      function trim(s) { sub(/^[ \t`]+/, "", s); sub(/[ \t`.]+$/, "", s); return s }
      { raw = $0; sub(/\r$/, "", raw); low = tolower(raw) }
      match(low, /^[ \t]*lens:[ \t]*/) { print tolower(trim(substr(raw, RLENGTH + 1))) }
    ')"
    COUNT="$(printf '%s' "$FOUND" | grep -c . || true)"

    deny() {
      jq -n --arg r "$1" \
        '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
      exit 0
    }

    if [ "$COUNT" -eq 0 ]; then
      deny "zz-vetter dispatch rejected: no lens named. Every vetter runs exactly one lens, and the value of the set is three independent reports on the same artifact — so name it on its own line:

  Lens: research-grounding      — are the claims grounded in real evidence?
  Lens: feasibility-live-tree   — does it actually work against the current tree?
  Lens: consistency-severity    — is it internally consistent, and is severity honest?

Launch all three in parallel in a single message, each with the same artifact paths, the specific claim to verify, relevant symbols and search terms, and known concerns."
    fi

    if [ "$COUNT" -gt 1 ]; then
      deny "zz-vetter dispatch rejected: $COUNT \`Lens:\` lines in one prompt. One vetter runs one lens — a single agent covering several lenses is exactly the merged perspective the three-way split exists to prevent. Split this into separate dispatches, one lens each, launched in parallel."
    fi

    LENS="$(printf '%s' "$FOUND" | head -n 1)"
    case " $LENSES " in
      *" $LENS "*) : ;;
      *) deny "zz-vetter dispatch rejected: \`${LENS}\` is not a lens. Use exactly one of: research-grounding, feasibility-live-tree, consistency-severity." ;;
    esac

    mkdir -p "$STATE_DIR" 2>/dev/null || true
    if [ -f "$LENS_FILE" ] && grep -qxF "$LENS" "$LENS_FILE" 2>/dev/null; then
      remaining=""
      for l in $LENSES; do
        grep -qxF "$l" "$LENS_FILE" 2>/dev/null || remaining="${remaining} ${l}"
      done
      if [ -n "$remaining" ]; then
        deny "zz-vetter dispatch rejected: the \`${LENS}\` lens already ran this turn. Duplicating a lens buys no independence — it re-asks the same question. Dispatch the lens(es) still missing instead:${remaining}"
      fi
      deny "zz-vetter dispatch rejected: the \`${LENS}\` lens already ran this turn, and all three lenses are complete. Read the three reports and act on their blockers rather than re-running one."
    fi
    printf '%s\n' "$LENS" >>"$LENS_FILE" 2>/dev/null || true
    exit 0
    ;;

  stop)
    [ -f "$LENS_FILE" ] || exit 0

    # The harness sets this while the model is already continuing because of a
    # stop hook. Never nudge again in that state.
    active="$(printf '%s' "$BODY" | jq -r '.stop_hook_active // false')"
    [ "$active" = "true" ] && exit 0

    ran=""
    missing=""
    for l in $LENSES; do
      if grep -qxF "$l" "$LENS_FILE" 2>/dev/null; then
        ran="${ran} ${l}"
      else
        missing="${missing} ${l}"
      fi
    done

    [ -n "$ran" ] || exit 0        # no vetting this turn — nothing to complete
    [ -n "$missing" ] || exit 0    # all three ran

    # One nudge per distinct incomplete set: if the parent stops again with the
    # same gap, it has made its decision.
    signature="$(printf '%s' "$missing" | tr -d ' ')"
    if [ -f "$NUDGE_FILE" ] && grep -qxF "$signature" "$NUDGE_FILE" 2>/dev/null; then
      exit 0
    fi
    mkdir -p "$STATE_DIR" 2>/dev/null || true
    printf '%s\n' "$signature" >>"$NUDGE_FILE" 2>/dev/null || true

    jq -n --arg r "Incomplete vetting: you ran${ran} but not${missing}.

The three lenses are deliberately blind to each other, and the signal is in comparing independent reports — a repeated concern across two lenses is higher-confidence than any single verdict, and one lens alone cannot tell you which kind of finding you are looking at. Launch the missing lens(es) now, in parallel in a single message, with the same artifact paths, the specific claim to verify, relevant symbols and search terms, and known concerns.

If you deliberately want a single-lens check here, say so plainly and stop again — this will not ask twice." \
      '{decision:"block", reason:$r}'
    exit 0
    ;;

  *)
    exit 0
    ;;
esac
