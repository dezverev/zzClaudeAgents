# zzClaudeAgents

Six focused native Claude Code subagents, a parent delegation contract, and
seven enforcement hooks. Nothing to install but files — no MCP server, no local
model service. The hooks are POSIX shell and need only `jq`; they fail open
without it.

## Included agents

| Agent | Purpose | Model | Writes files |
|---|---|---|---|
| `zz-readagent` | Focused repository research | sonnet | no |
| `zz-brainstormer` | Solution options and tradeoffs | sonnet | no |
| `zz-designplanner` | Implementation-ready designs | opus | no |
| `zz-debugger` | Evidence-based diagnosis | sonnet | no |
| `zz-implementer` | One bounded implementation piece | opus | **yes** |
| `zz-vetter` | Independent adversarial review | sonnet | no |

Honestly I am still not sure if the brainstormer/designplanner is worth it in this port of the Pi system.

In my Pi setup its a quick toggle to enable/disable them for simpler tasks. I am conflicted how much they help vs how much time they take/scope they bloat sometimes.

Agent files live in `.claude/agents/`. The parent contract lives in
[CLAUDE.md](CLAUDE.md), delimited by `<!-- zz-claude-subagents:start -->` /
`<!-- zz-claude-subagents:end -->`. The agent files alone are not the system —
the parent contract is what makes the handoffs, the one-piece-at-a-time rule,
and the three-lens vetting hold.

The hooks in `.claude/hooks/`, wired from `.claude/settings.json`, enforce the
scout contract, the implementer dispatch and handoff contracts, one selected
solution per design, three-lens vetting, no git mutations or installs from
inside a subagent, and no subagent nesting beyond `zz-readagent`.

Claude Code fixes a subagent's model in its frontmatter `model:` field; edit
that field to move a role to another tier. There is no runtime override.

## Requirements

- Claude Code with subagents and hooks enabled
- `jq` for the hooks (optional — without it they fail open silently)
- On Windows, [Git for Windows](https://git-scm.com/download/win) — Claude Code
  runs hook commands under Git Bash when it is installed, and the hooks are
  shell scripts. There are no PowerShell ports.

## Install

The lazy way: give Claude this link and tell it to do it.

> Install the zz-\* subagent set from https://github.com/dezverev/zzClaudeAgents
> into this repository, following that repo's README.

Read the rest of this section first if you would rather know what it is about to
change — it copies files into `.claude/` and edits `.claude/settings.json` and
`CLAUDE.md`.

### By hand

Copy the agents and hooks into your repository:

```sh
cp -r /path/to/zzClaudeAgents/.claude/agents/zz-*.md <target-repo>/.claude/agents/
cp -r /path/to/zzClaudeAgents/.claude/hooks/zz-*.sh <target-repo>/.claude/hooks/
chmod +x <target-repo>/.claude/hooks/zz-*.sh
```

Then merge the `hooks` section of `.claude/settings.json` into the target's — it
references scripts through `${CLAUDE_PROJECT_DIR}`, so no paths change — and
paste the `zz-claude-subagents` block from `CLAUDE.md` into the target repo's
`CLAUDE.md`, markers included. Agents can instead go in `~/.claude/agents/` to
be available in every project, but the parent contract still has to live in a
`CLAUDE.md` the session reads.

The hooks are optional; the set works with the contract enforced by the parent
model alone. Keeping the hooks *without* the `CLAUDE.md` block is the one
combination to avoid — the gate would reject every dispatch.

Verify with `/agents` in Claude Code.

## Test

```sh
for t in .claude/hooks/tests/test-*.sh; do bash "$t"; done
```

## Workflow rules

- The parent owns decomposition, sequencing, integration, final verification,
  and all git operations.
- Use `zz-brainstormer` before design when multiple approaches have meaningful
  tradeoffs, then explicitly select one.
- Use `zz-designplanner` for non-trivial selected approaches.
- Give `zz-implementer` one bounded piece from an implementation document under
  `docs/artifacts/implementationdocs/`.
- Review important artifacts with three independent `zz-vetter` lenses:
  research grounding, live-tree feasibility, and consistency/severity.

The hooks check shape, never judgment: they reject malformed dispatches, changed
implementation documents, missing or inconsistent status and confidence,
overlapping implementer runs, and nested dispatches. They enforce workflow
structure; they do not replace the parent's own review of each return, and they
are not a security boundary against hostile processes running as the same user.

## Licence

MIT. See [LICENSE](LICENSE). Not affiliated with or endorsed by Anthropic; it
just follows Claude Code's subagent and hook conventions.

See [docs/claude-native-subagents.md](docs/claude-native-subagents.md) for the
design and full enforcement model.
