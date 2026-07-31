#!/usr/bin/env bash
# Request/report contract for zz-readagent.
#
# The private predecessor of this set enforced this through a typed MCP tool:
# `question` was a required argument, `paths`/`symbols`/`searchTerms`/
# `lineRanges` were typed optionals, and the scope boundary — "not a reasoning,
# review, or implementation-analysis agent" — was restated a dozen times in the
# parent prompt because nothing could enforce it. Native subagents take one free-text
# prompt and parse nothing, so this hook re-imposes both halves:
#
#   zz-readagent-format.sh gate     <- PreToolUse, matcher "Agent|Task"
#   zz-readagent-format.sh verify   <- PostToolUse, matcher "Agent|Task"
#
# gate:   the dispatch must carry a `Question:` line, and must not ask for a
#         judgment (correctness, bugs, review, edit strategy). A scout asked to
#         review is the single failure mode upstream spent the most prose on.
# verify: the report must lead with `## Answer` and must cite at least one
#         concrete path:line. An uncited scout report is worse than no report —
#         it reads as grounded and isn't.
#
# Stateless: PostToolUse carries tool_input, so the question is re-read from the
# original prompt rather than trusted from a state file.
#
# Fails OPEN without jq.

set -u

MODE="${1:-gate}"
BODY="$(cat 2>/dev/null)"

command -v jq >/dev/null 2>&1 || exit 0

sub="$(printf '%s' "$BODY" | jq -r '.tool_input.subagent_type // empty')"
[ "$sub" = "zz-readagent" ] || exit 0

PROMPT="$(printf '%s' "$BODY" | jq -r '.tool_input.prompt // empty')"

case "$MODE" in

  gate)
    deny() {
      jq -n --arg r "$1" \
        '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
      exit 0
    }

    # The question is what the scope check reads. Everything else in the prompt
    # (paths, symbols, prior findings) is context and is deliberately ignored:
    # "the auth module has a bug somewhere" as background must not deny a
    # perfectly good "Question: where is the session token validated?".
    QUESTION="$(printf '%s' "$PROMPT" | awk '
      function trim(s) { sub(/^[ \t`]+/, "", s); sub(/[ \t`]+$/, "", s); return s }
      { raw = $0; sub(/\r$/, "", raw); low = tolower(raw) }
      match(low, /^[ \t*`_>-]*question:[ \t]*/) { print trim(substr(raw, RLENGTH + 1)); found = 1; next }
      found && /^[ \t]*$/ { found = 0 }
      found { print trim($0) }
    ')"

    if [ -z "$(printf '%s' "$QUESTION" | tr -d '[:space:]')" ]; then
      deny "zz-readagent dispatch rejected: no question asked. The scout answers one targeted factual question — name it on its own line:

  Question: <what to find, map, locate, or explain — a where/what/which question>

Then give it the scope you already know, as free text below:

  Paths: src/session.py, src/store/
  Symbols: refresh_token, SessionStore
  Search terms: expiry, ttl
  Line ranges: src/session.py:120-180

Everything except the question is optional — the scout will locate what you leave out, it just costs more reads."
    fi

    QLEN="$(printf '%s' "$QUESTION" | tr -d '[:space:]' | wc -c | tr -d ' ')"
    if [ "$QLEN" -lt 12 ] 2>/dev/null; then
      deny "zz-readagent dispatch rejected: the question is too short to scope a read (\`${QUESTION}\`). Ask something a report can actually answer — what to find, where a behavior lives, which files to read first."
    fi

    # Scope boundary. Matched against the question only, and only on phrasings
    # that are unambiguously asking for a verdict rather than a location.
    VERDICT="$(printf '%s' "$QUESTION" | awk '
      BEGIN { hit = "" }
      hit == "" {
        q = tolower($0)
        gsub(/[^a-z0-9 ]+/, " ", q)
        gsub(/[ ]+/, " ", q)
        q = " " q " "
        if (q ~ / (is|are) (this|that|it|these|those|the) [a-z ]*(correct|right|safe|sound|ok|okay|valid|thread safe|secure) /) hit = "correctness"
        else if (q ~ / (any|are there|find|look for|check for|hunt for|identify) [a-z ]*(bugs?|issues?|problems?|defects?|vulnerabilit|regressions?|races?|leaks?|smells?) /) hit = "bug-hunting"
        # Review verbs only in request position. "audit" and "vet" are common
        # nouns in code ("audit log", "vet table"), so they count only when the
        # question opens with them.
        else if (q ~ /^ (please |can you |could you |would you |i want you to |i need you to )*(review|critique|assess|evaluate|audit|vet) /) hit = "review"
        else if (q ~ / (review|critique|assess|evaluate) (this|that|these|those|the|my|our|it) /) hit = "review"
        else if (q ~ / (should|shall) (i|we|it|this) /) hit = "recommendation"
        else if (q ~ / (how (should|do) (i|we) )[a-z ]*(fix|refactor|redesign|restructure|rewrite|implement|migrate) /) hit = "edit-strategy"
        else if (q ~ / (best way|better way|right way) to /) hit = "edit-strategy"
        else if (q ~ / (why (is|does) (it|this|that) (broken|failing|crashing|wrong)) /) hit = "root-cause"
      }
      END { print hit }
    ')"

    case "$VERDICT" in
      correctness|review)
        deny "zz-readagent dispatch rejected: that asks for a verdict, not a fact. The scout reports what the code *is*, never whether it is right — an agent that reads to judge stops reading to inform, which is why the two roles are split.

For adversarial review, launch three \`zz-vetter\` agents in parallel, one per lens.

If what you actually need is the ground for that review, ask the scout for it instead — reframe as where/what/which:
  Question: where is <behavior> implemented, and what does it do?
  Question: which files does <flow> touch, and in what order?"
        ;;
      bug-hunting)
        deny "zz-readagent dispatch rejected: bug-hunting is not read planning. The scout will not look for defects — it reports structure and locations, and a scout told to find problems will report speculation as findings.

Use \`zz-debugger\` when something is broken and the cause is unclear, or three \`zz-vetter\` lenses for adversarial review. To ground either of them first, ask the scout where the relevant code lives and which files to read."
        ;;
      recommendation|edit-strategy)
        deny "zz-readagent dispatch rejected: that asks the scout to choose an approach. Options and tradeoffs are \`zz-brainstormer\`; turning a chosen approach into a design is \`zz-designplanner\`.

The scout can tell you what the current code does and where — ask it that, then decide yourself:
  Question: how is <behavior> currently implemented, and where?"
        ;;
      root-cause)
        deny "zz-readagent dispatch rejected: that asks why something is broken, which is diagnosis, not inspection. Use \`zz-debugger\` — it can run the reproduction and reason from evidence.

The scout can map the territory first if that would help: ask where the failing path is implemented and which files it touches."
        ;;
    esac
    exit 0
    ;;

  verify)
    # Only reports for a well-formed dispatch are checked; if the gate did not
    # run there is no contract to hold the child to.
    printf '%s' "$PROMPT" | grep -qiE '^[ \t*`_>-]*question:' || exit 0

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
    [ -n "$(printf '%s' "$REPORT" | tr -d '[:space:]')" ] || exit 0

    block() {
      jq -n --arg r "$1" '{decision:"block", reason:$r}'
      exit 0
    }

    # First heading must be `## Answer` — the answer leads, the evidence follows.
    FIRST_HEADING="$(printf '%s' "$REPORT" | awk '
      function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
      { t = trim($0); sub(/\r$/, "", t) }
      t ~ /^##[ \t]+/ {
        sub(/^##[ \t]+/, "", t); sub(/[ \t]+#+$/, "", t)
        gsub(/[ \t]+/, " ", t)
        print tolower(trim(t)); exit
      }')"

    if [ "$FIRST_HEADING" != "answer" ]; then
      block "The scout report does not lead with its answer. Its first heading must be \`## Answer\` (found: $([ -n "$FIRST_HEADING" ] && printf '`## %s`' "$FIRST_HEADING" || printf 'no heading at all')).

The shape exists so you can act on the first paragraph and read the rest only if you need it. Do not treat this report as a grounded answer — redispatch and require the documented shape: \`## Answer\`, then \`## Subsystem map\`, \`## Focused read list\`, \`## Anchors\`."
    fi

    # At least one concrete path:line or path:start-end citation.
    CITATIONS="$(printf '%s' "$REPORT" \
      | grep -coE '[A-Za-z0-9_./-]+\.[A-Za-z0-9]+:[0-9]+(-[0-9]+)?' || true)"

    if [ "${CITATIONS:-0}" -lt 1 ] 2>/dev/null; then
      block "The scout report cites nothing. Not one \`path:line\` or \`path:start-end\` appears in it.

An uncited scout report is the exact failure this role exists to prevent: it reads as grounded, and it is not — you cannot tell which claims came from a file and which from the model's prior. Do not read against these anchors and do not treat the map as verified.

Redispatch and require citations: every claim tied to a repository-relative \`path:line\`, and a \`## Focused read list\` whose entries carry real line ranges."
    fi
    exit 0
    ;;

  *)
    exit 0
    ;;
esac
