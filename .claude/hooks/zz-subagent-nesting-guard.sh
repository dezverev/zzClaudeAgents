#!/usr/bin/env bash
# Restrict what a zz-* subagent may spawn: the scout, and nothing else.
#
# Upstream expressed this with per-plug tool lists. `implementationsubagent`
# shipped `readsubagent` + `debuggersubagent` in DEFAULT_TOOLS and named
# `implementationsubagent`, `vettingagents`, `design-loop`, `brainstormer`,
# `designplanner` in EXCLUDED_CHILD_TOOLS — so a child could scout but never
# recurse, never review itself, and never restart the design.
#
# Native frontmatter cannot say that. Per the subagent docs: "In a subagent
# definition, listing `Agent` in `tools` lets that subagent spawn subagents of
# its own while the depth limit allows it, but any type list inside the
# parentheses is ignored." So `Agent` is all-or-nothing, and
# `permissions.deny: ["Agent(zz-implementer)"]` is settings-level — it would
# block the parent too. This hook supplies the missing allowlist:
#
#   zz-subagent-nesting-guard.sh   <- PreToolUse, matcher "Agent|Task"
#
# Behaviour: a dispatch issued from INSIDE a subagent (payload carries
# agent_id) is denied unless it targets zz-readagent. The parent's own
# dispatches carry no agent_id and are untouched, so the main thread keeps the
# full set. Fails OPEN without jq.
#
# Note: this rests on the same assumption as zz-subagent-mutation-guard — that
# a tool call made from inside a subagent carries `agent_id`. If a future
# harness version stops populating it for Agent calls, the guard no-ops and
# nesting falls back to being bounded only by CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH.

set -u

BODY="$(cat 2>/dev/null)"

command -v jq >/dev/null 2>&1 || exit 0

# Present only for tool calls made from inside a subagent.
AGENT="$(printf '%s' "$BODY" | jq -r '.agent_id // empty')"
[ -n "$AGENT" ] || exit 0

TARGET="$(printf '%s' "$BODY" | jq -r '.tool_input.subagent_type // empty')"
[ -n "$TARGET" ] || exit 0

# The one delegation a zz-* role is allowed to make.
[ "$TARGET" = "zz-readagent" ] && exit 0

case "$TARGET" in
  zz-implementer)
    REASON="a nested \`zz-implementer\`. Implementation is dispatched by the parent, one bounded piece at a time, with a fresh confidence run ID and a main-thread checkpoint between pieces. A child that spawns its own implementer bypasses every one of those — the parent would never see the piece, the diff, or the handoff verdict."
    ;;
  zz-vetter)
    REASON="a \`zz-vetter\`. Adversarial review belongs to the parent, which launches all three lenses together and compares them. A child that vets its own work is grading its own paper, and a single lens dispatched from down here is the partial-vetting failure the lens hook exists to prevent."
    ;;
  zz-brainstormer|zz-designplanner)
    REASON="a \`${TARGET}\`. Choosing an approach and designing it are the parent's decisions, made before you were dispatched. If the approach you were given turns out to be wrong, say so and return — do not reopen the design from inside the work."
    ;;
  zz-debugger)
    REASON="a \`zz-debugger\`. Diagnosis is the parent's call: it decides whether to accept a root cause and apply a fix. Report the failure and what you observed, and let it decide."
    ;;
  *)
    REASON="\`${TARGET}\`. A zz-* subagent may delegate to \`zz-readagent\` and nothing else — the roles are sequenced by the parent, and a child that spawns its own workers moves work out of the parent's sight."
    ;;
esac

jq -n --arg r "Denied by the zz subagent nesting guard: you tried to spawn ${REASON}

You may dispatch \`zz-readagent\` for read planning and factual file questions. Anything else, do with your own tools — or stop and report what you need, and let the parent dispatch it." \
  '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
exit 0
