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

Run this **from the root of the repo you want it in**. It fetches from GitHub,
installs, and cleans up after itself:

```sh
gh api -H "Accept: application/vnd.github.raw" \
  repos/dezverev/zzClaudeAgents/contents/install-remote.sh | sh
```

```powershell
gh api -H "Accept: application/vnd.github.raw" `
  repos/dezverev/zzClaudeAgents/contents/install-remote.ps1 | Invoke-Expression
```

The repo is **private**, so the fetch needs credentials — `gh auth login` is the
simplest. Without `gh`, export a token and use curl instead:

```sh
curl -fsSL -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github.raw" \
  https://api.github.com/repos/dezverev/zzClaudeAgents/contents/install-remote.sh | sh
```

Pass options through the pipe with `sh -s --`, or via `ZZ_ARGS` in PowerShell:

```sh
... | sh -s -- --dry-run
... | sh -s -- --force --with-tests
```

Other knobs, as environment variables: `ZZ_REF` (branch or tag, default `main`),
`ZZ_TARGET` (destination, default the current directory), `ZZ_REPO`.

Already have a clone? Skip the bootstrap and run the installer directly:

```sh
./install.sh /path/to/your-repo
```

### What it installs

Four things: the six agents, the seven hooks (both `.sh` and `.ps1`), the hook
wiring merged into `.claude/settings.json`, and the parent contract between the
`zz-claude-subagents` markers in `CLAUDE.md`. Your own settings, hooks and
`CLAUDE.md` content are preserved — the settings merge is by hook matcher, so an
existing `Bash` matcher gains our entry rather than being replaced.

| Flag | Effect |
|---|---|
| `--dry-run` / `-DryRun` | Print every change; write nothing |
| `--force` / `-Force` | Overwrite target files that differ from this source |
| `--with-tests` / `-WithTests` | Also install `.claude/hooks/tests/` |

Re-running upgrades in place: the installer strips its own previous wiring
before merging, so nothing duplicates.

### Uninstall

Install drops the uninstaller into your repo, so removal needs no network and no
clone. From the same repo root:

```sh
.claude/zz-uninstall.sh          # --force to remove files you have edited
```

```powershell
.\.claude\zz-uninstall.ps1
```

Install records what it owns in `.claude/zz-agents-manifest.json`, including
each file's hash. Uninstall removes exactly those files, strips only the `zz`
hook entries from `settings.json`, and deletes only the marked `CLAUDE.md`
block — everything else is left alone, and directories are removed only when
empty. **A file you have edited since install is reported and kept**, not
deleted, unless you pass `--force`. The uninstaller reads the manifest and the
`zz-` naming convention only, so it works long after you delete the clone.

If some files were kept because you edited them, the uninstaller and manifest
are kept too, so `--force` can still finish the job later.

`.claude/hooks/tests/test-install-roundtrip.sh` proves the round trip against a
throwaway repo that has its own hooks and `CLAUDE.md`: 38 checks, including that
`CLAUDE.md` comes back byte-for-byte, that the user's own hook survives both
directions, and that the shipped uninstaller removes itself last. Run it against
the PowerShell scripts with `ZZ_INSTALL_IMPL=ps1`.

`install.sh` needs `jq` to edit `settings.json` safely and says so if it is
missing; `install.ps1` parses JSON natively and needs nothing.

Agents can also be installed user-wide by copying them to `~/.claude/agents/`
instead, in which case they are available in every project — but the parent
contract still has to live in a `CLAUDE.md` the session reads.

Verify with `/agents` in Claude Code, or by asking the session which subagents
are available.

## Changing model tiers

Claude Code fixes a subagent's model in its frontmatter `model:` field. To move a
role to a different tier, edit that field in the agent file. There is no runtime
override.

## Relation to upstream

Ported from the `zz-claude-subagents` set in `zzHostWebsite`, which wires its
`readsubagent` grounding role as a skill backed by a local-model (Qwen) MCP
server. Here that role is `zz-readagent` — a native Claude subagent on sonnet
with the same contract and no server to install. Claude's built-in `Explore`
agent stays enabled: upstream blocks it because `readsubagent` replaces it, but
`zz-readagent` is a narrower, cited, judgment-refusing scout rather than a
general fan-out search, so the two are worth having side by side. See
[docs/claude-native-subagents.md](docs/claude-native-subagents.md) for what that
changes.
