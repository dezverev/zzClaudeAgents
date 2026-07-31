# Restrict what a zz-* subagent may spawn: the scout, and nothing else
# (PowerShell port).
#
# Behaviour mirrors zz-subagent-nesting-guard.sh exactly; see that file for the
# rationale. Wired from .claude/settings.json as a PreToolUse hook with matcher
# "Agent|Task" on Windows installs.

$ErrorActionPreference = 'Stop'

$raw = [Console]::In.ReadToEnd()
if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
try { $body = $raw | ConvertFrom-Json } catch { exit 0 }

# Present only for tool calls made from inside a subagent.
if ([string]::IsNullOrWhiteSpace([string]$body.agent_id)) { exit 0 }

$target = [string]$body.tool_input.subagent_type
if ([string]::IsNullOrWhiteSpace($target)) { exit 0 }

# The one delegation a zz-* role is allowed to make.
if ($target -eq 'zz-readagent') { exit 0 }

$reason = switch ($target) {
  'zz-implementer' {
    'a nested `zz-implementer`. Implementation is dispatched by the parent, one bounded piece at a time, with a fresh confidence run ID and a main-thread checkpoint between pieces. A child that spawns its own implementer bypasses every one of those — the parent would never see the piece, the diff, or the handoff verdict.'
  }
  'zz-vetter' {
    'a `zz-vetter`. Adversarial review belongs to the parent, which launches all three lenses together and compares them. A child that vets its own work is grading its own paper, and a single lens dispatched from down here is the partial-vetting failure the lens hook exists to prevent.'
  }
  { $_ -in @('zz-brainstormer', 'zz-designplanner') } {
    "a ``$target``. Choosing an approach and designing it are the parent's decisions, made before you were dispatched. If the approach you were given turns out to be wrong, say so and return — do not reopen the design from inside the work."
  }
  'zz-debugger' {
    "a ``zz-debugger``. Diagnosis is the parent's call: it decides whether to accept a root cause and apply a fix. Report the failure and what you observed, and let it decide."
  }
  default {
    "``$target``. A zz-* subagent may delegate to ``zz-readagent`` and nothing else — the roles are sequenced by the parent, and a child that spawns its own workers moves work out of the parent's sight."
  }
}

@{ hookSpecificOutput = @{
    hookEventName            = 'PreToolUse'
    permissionDecision       = 'deny'
    permissionDecisionReason = @"
Denied by the zz subagent nesting guard: you tried to spawn $reason

You may dispatch ``zz-readagent`` for read planning and factual file questions. Anything else, do with your own tools — or stop and report what you need, and let the parent dispatch it.
"@
} } | ConvertTo-Json -Depth 6 -Compress
exit 0
