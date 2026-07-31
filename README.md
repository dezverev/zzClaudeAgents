# zzClaudeAgents

Distribution repo for the `zz-*` native Claude Code subagent set: a
minimum-complete agentic workflow expressed as six subagents plus a parent-side
contract.

This copy is **self-contained** — no MCP servers, no local-model dependency,
nothing to install but files. Every agent grounds itself with the built-in
`Read`/`Grep`/`Glob` tools. Seven optional hooks turn the riskiest parts of the
parent contract from advice into enforcement; they need only `jq` and fail open
without it.

## What ships

| Role | File | Model | Writes files |
|---|---|---|---|
| Scouting | `.claude/agents/zz-readagent.md` | sonnet | no |
| Options | `.claude/agents/zz-brainstormer.md` | sonnet | no |
| Design | `.claude/agents/zz-designplanner.md` | opus | no |
| Diagnosis | `.claude/agents/zz-debugger.md` | sonnet | no |
| Execution | `.claude/agents/zz-implementer.md` | opus | **yes** |
| Challenge | `.claude/agents/zz-vetter.md` | sonnet | no |

Plus the parent-side rules in [CLAUDE.md](CLAUDE.md), delimited by
`<!-- zz-claude-subagents:start -->` / `<!-- zz-claude-subagents:end -->`. The
agent files alone are not the system — the parent contract is what makes the
handoffs, the one-piece-at-a-time rule, and the three-lens vetting call hold.

And seven enforcement hooks:

| Hook | Event | Enforces |
|---|---|---|
| `.claude/hooks/zz-readagent-format.{sh,ps1}` | `PreToolUse` + `PostToolUse` on `Agent`/`Task` | The scout contract — one `Question:` per dispatch, no requests for a verdict, and a returned report that leads with `## Answer` and cites `path:line` |
| `.claude/hooks/zz-implementer-gate.{sh,ps1}` | `PreToolUse` on `Agent`/`Task` | The `zz-implementer` dispatch contract — labelled blocks, a real implementation document, one implementer at a time |
| `.claude/hooks/zz-implementer-verify.{sh,ps1}` | `PostToolUse` on `Agent`/`Task` | The handoff — status/confidence contract, ledger confidence markers, document unchanged, ledger written |
| `.claude/hooks/zz-designplanner-solution.{sh,ps1}` | `PreToolUse` + `PostToolUse` on `Agent`/`Task` | One selected solution per design — named on dispatch, echoed unchanged in the returned plan |
| `.claude/hooks/zz-vetter-lens.{sh,ps1}` | `PreToolUse` on `Agent`/`Task`, `UserPromptSubmit`, `Stop` | Three-lens vetting — one lens per dispatch, no duplicates, no turn ending on a partial set |
| `.claude/hooks/zz-subagent-mutation-guard.{sh,ps1}` | `PreToolUse` on `Bash` | No git mutations and no package/toolchain installs from inside any subagent |
| `.claude/hooks/zz-subagent-nesting-guard.{sh,ps1}` | `PreToolUse` on `Agent`/`Task` | A subagent may dispatch `zz-readagent` and nothing else |

Their tests live in `.claude/hooks/tests/` and run with `bash <file>` — no
harness needed. The same suites exercise the PowerShell ports:

```sh
ZZ_HOOK_IMPL=ps1 bash .claude/hooks/tests/test-zz-hooks.sh   # needs pwsh on PATH
```

They check shape, never judgment: the parent's own checkpoint after each return
is unchanged. Claude's built-in `Explore` agent is deliberately left enabled.

## Install into another repo

Copy the agents, the hooks, and merge the guidance block:

```sh
cp -r /path/to/zzClaudeAgents/.claude/agents/zz-*.md <target-repo>/.claude/agents/
cp -r /path/to/zzClaudeAgents/.claude/hooks/zz-*.{sh,ps1} <target-repo>/.claude/hooks/
chmod +x <target-repo>/.claude/hooks/zz-*.sh
```

Then merge the `hooks` section of this repo's `.claude/settings.json` into the
target's — it references the scripts through `${CLAUDE_PROJECT_DIR}`, so no paths
change — and paste the `zz-claude-subagents` block from this repo's `CLAUDE.md`
into the target repo's `CLAUDE.md`, markers included, so a future installer can
find and replace it.

The hooks are optional: skip them and the set still works exactly as documented,
with the contract enforced by the parent model alone. Keeping them without the
`CLAUDE.md` block is the one combination to avoid — the gate would reject every
dispatch a parent that has not read the contract makes.

Agents can also be installed user-wide by copying them to `~/.claude/agents/`
instead, in which case they are available in every project — but the parent
contract still has to live in a `CLAUDE.md` the session reads.

Verify with `/agents` in Claude Code, or by asking the session which subagents
are available.

## Changing model tiers

Claude Code fixes a subagent's model in its frontmatter `model:` field. To move a
role to a different tier, edit that field in the agent file. There is no runtime
override.

## Licence

MIT. See [LICENSE](LICENSE).

Not affiliated with or endorsed by Anthropic; it just follows Claude Code's
subagent and hook conventions.

## Relation to upstream

Ported from the `zz-claude-subagents` set in `zzHostWebsite` — a private
predecessor repo, referenced here for provenance rather than as something you
can go and read — which wires its
`readsubagent` grounding role as a skill backed by a local-model (Qwen) MCP
server. Here that role is `zz-readagent` — a native Claude subagent on sonnet
with the same contract and no server to install. Claude's built-in `Explore`
agent stays enabled: upstream blocks it because `readsubagent` replaces it, but
`zz-readagent` is a narrower, cited, judgment-refusing scout rather than a
general fan-out search, so the two are worth having side by side. See
[docs/claude-native-subagents.md](docs/claude-native-subagents.md) for what that
changes.
