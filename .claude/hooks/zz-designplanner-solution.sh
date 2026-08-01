#!/usr/bin/env bash
# Single-selected-solution contract for zz-designplanner.
#
# Pi's designplanner tool took a `selectedSolution` object as a typed argument
# and rejected the returned plan when its `selectedSolutionTitle` did not equal
# that object's title (designplanner.ts:187-188) — the child physically could not
# be handed two options, and could not quietly design a third. The Agent tool
# takes free text, so this hook re-imposes both halves:
#
#   zz-designplanner-solution.sh gate     <- PreToolUse, matcher "Agent|Task"
#   zz-designplanner-solution.sh verify   <- PostToolUse, matcher "Agent|Task"
#
# gate:   exactly one `Selected solution:` line in the prompt, or the dispatch
#         is denied. Choosing between approaches is the parent's job (or the
#         user's), informed by zz-brainstormer — never the planner's.
# verify: the returned plan's `Selected solution:` must name the same solution
#         it was given. A plan that drifted to a different approach is blocked.
#
# Stateless by design: PostToolUse carries tool_input, so the expected title is
# recomputed from the original prompt rather than trusted from a state file.
# That also keeps it correct if two planners ever run concurrently.
#
# Fails OPEN without jq.

set -u

MODE="${1:-gate}"
BODY="$(cat 2>/dev/null)"

command -v jq >/dev/null 2>&1 || exit 0

sub="$(printf '%s' "$BODY" | jq -r '.tool_input.subagent_type // empty')"
[ "$sub" = "zz-designplanner" ] || exit 0

PROMPT="$(printf '%s' "$BODY" | jq -r '.tool_input.prompt // empty')"

# Pull every `Selected solution:` line, tolerating bold/heading decoration:
#   Selected solution: X | **Selected solution:** X | - Selected solution: X
extract_titles() {
  awk '
    function trim(s) { sub(/^[ \t*`_>#-]+/, "", s); sub(/[ \t*`_.]+$/, "", s); return s }
    { raw = $0; sub(/\r$/, "", raw); low = tolower(raw) }
    match(low, /^[ \t*`_>#-]*selected solution:?\**:?[ \t]*/) {
      v = trim(substr(raw, RLENGTH + 1))
      if (v != "") print v
    }
  '
}

normalize() {
  printf '%s' "$1" \
    | tr '[:upper:]' '[:lower:]' \
    | tr -d '`"'"'"'*_' \
    | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//; s/[.]\+$//'
}

case "$MODE" in

  gate)
    TITLES="$(printf '%s' "$PROMPT" | extract_titles)"
    COUNT="$(printf '%s' "$TITLES" | grep -c . || true)"

    deny() {
      jq -n --arg r "$1" \
        '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
      exit 0
    }

    if [ "$COUNT" -eq 0 ]; then
      deny "zz-designplanner dispatch rejected: no selected solution named. The planner turns exactly ONE already-chosen approach into a staged design — it will not choose for you, and asking it to is how a comparison quietly becomes a decision nobody made. Name the choice on its own line:

  Selected solution: <exact title of the one approach to design>

If the choice is not made yet, that is a different call: run \`zz-brainstormer\` for materially distinct options and tradeoffs, then you or the user pick one. Rejected alternatives can still be included as context below that line — just do not ask the planner to weigh them."
    fi

    if [ "$COUNT" -gt 1 ]; then
      LIST="$(printf '%s' "$TITLES" | sed 's/^/  - /')"
      deny "zz-designplanner dispatch rejected: $COUNT solutions named, but the planner designs exactly one:

${LIST}

Select one yourself (or ask the user) and dispatch with that single \`Selected solution:\` line. If you want the tradeoffs compared first, that is \`zz-brainstormer\`, not the planner."
    fi

    TITLE="$(printf '%s' "$TITLES" | head -n 1)"
    if [ "${#TITLE}" -lt 8 ]; then
      deny "zz-designplanner dispatch rejected: the selected solution title \`${TITLE}\` is too short to identify an approach. Give the solution's full title — the planner must echo it back, and the parent must be able to tell which approach the returned design belongs to."
    fi
    exit 0
    ;;

  verify)
    EXPECTED="$(printf '%s' "$PROMPT" | extract_titles | head -n 1)"
    [ -n "$EXPECTED" ] || exit 0   # gate did not run or was bypassed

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
    [ -n "$REPORT" ] || exit 0

    # A planner that legitimately refused is not a drifted plan — leave it for
    # the parent to read. Two documented refusals: `## Blocked` (it cannot
    # proceed) and `## Out of scope` (the request was too granular to warrant an
    # architecture design at all). Neither carries a `**Selected solution:**`
    # line, and neither should be treated as drift.
    if printf '%s' "$REPORT" | grep -qiE '^[ \t]*##[ \t]+(blocked|out of scope)[ \t]*$'; then
      exit 0
    fi

    ACTUAL="$(printf '%s' "$REPORT" | extract_titles | head -n 1)"

    if [ -z "$ACTUAL" ]; then
      jq -n --arg r "The returned design does not state which solution it designs. Its \`## Summary\` must carry \`**Selected solution:** <exact title>\`, echoing the dispatched title verbatim:

  dispatched: ${EXPECTED}

Without that line you cannot tell whether this plan belongs to the approach you selected. Do not implement against it — redispatch the planner with the same single \`Selected solution:\` line and require the echo." \
        '{decision:"block", reason:$r}'
      exit 0
    fi

    if [ "$(normalize "$ACTUAL")" != "$(normalize "$EXPECTED")" ]; then
      jq -n --arg r "The returned design names a different solution than the one dispatched:

  dispatched: ${EXPECTED}
  returned:   ${ACTUAL}

The planner does not get to reselect the approach — that decision is yours or the user's. Either it drifted to a different solution, or the titles disagree in a way that will mislead every later reader of this design. Do not implement against it: read the plan, decide which title is correct, and redispatch with one unambiguous \`Selected solution:\` line. If you genuinely want the other approach, that is a new selection to make deliberately, not a side effect of a planning call." \
        '{decision:"block", reason:$r}'
      exit 0
    fi
    exit 0
    ;;

  *)
    exit 0
    ;;
esac
