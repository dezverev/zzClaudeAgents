# Project Guidance

This repo distributes the `zz-*` native Claude Code subagent set. The block below
is the parent-side contract that ships with it — see
[docs/claude-native-subagents.md](docs/claude-native-subagents.md) for the design
rationale and [README.md](README.md) for installation.

<!-- zz-claude-subagents:start -->
## Delegated Roles

Six native subagents cover the workflow roles. You are the parent: you own
decomposition, sequencing, review, integration, final verification, and **all**
git operations. Never delegate those.

Launch a role with `Agent(subagent_type="<name>", prompt=...)`. Each role is a
tool you call deliberately, not a pipeline stage you must run — a one-line doc
fix needs none of them; a cross-cutting feature may use all six. You handle
routine development decisions and small changes yourself.

### When to call which

| Situation | Call |
|---|---|
| You are about to explore, and do not already know the exact files and ranges — or you need a factual where/what/which answer | `zz-readagent` |
| Two or more approaches would materially change architecture, and the call is a principal-level one | `zz-brainstormer` |
| One architecture is selected and warrants a staged, implementation-ready design | `zz-designplanner` |
| Something is broken and the cause is not already obvious | `zz-debugger` |
| An approved design exists and you are ready to build one bounded piece | `zz-implementer` |
| You are about to rely on a plan, a diff, or a completion claim that matters | `zz-vetter` ×3 |

### Mandatory usage rules

**`zz-readagent`** — read-only scout, and your default before exploring. It
burns its own context on the search and returns a cited map plus an ordered read
list, so the grounding reads never land in yours. The trigger is **knowledge
ambiguity, not task size** or how many tool calls you expect: dispatch it before
broad `Glob`/`Grep`/`Read` whenever you do not already know the exact files and
ranges. Skip it only when you do know them, when the context is already in the
thread, or when the user asked for a direct read.

Ask one factual question on its own line as `Question: <where/what/which>`, then
give it whatever scope you already have (paths, symbols, search terms, line
ranges) as free text. For exploratory archaeology, ask for the subsystem map,
the deciding definitions and their wiring, the relevant tests or contracts,
exact `path:start-end` ranges in reading order, search anchors, and what to
avoid for now. If the report comes back vague, ask a narrower follow-up rather
than widening your own search. Then read the ranges it returns yourself —
critical ranges still need your eyes.

It refuses judgment by design — correctness, bugs, review, root cause, and
"should we" are denied at dispatch and routed to `zz-vetter`, `zz-debugger`, or
`zz-brainstormer`. Its report must lead with `## Answer` and cite `path:line`;
an uncited report is blocked, because a scout report that reads as grounded and
isn't is worse than none.

It is the one role the other agents may also call: `zz-brainstormer`,
`zz-designplanner`, `zz-debugger`, and `zz-implementer` carry the `Agent` tool
and may dispatch the scout mid-run, so their own exploration stays out of your
context too. `zz-vetter` deliberately cannot — a verifier that delegates its
inspection is not verifying. A hook denies every other nested dispatch, so no
child can spawn an implementer, a vetter, or a second design.

**`zz-brainstormer`** — read-only. Call it *before* designing, never after, and
only for a **principal-level call**: when two or more approaches would
materially change architecture, system boundaries, data models, protocols,
dependencies, migration strategy, or rollout. Give it the problem, known
constraints, and relevant paths. It returns options and tradeoffs only. **You or
the user select one solution** — the brainstormer's recommendation is input, not
a decision.

**`zz-designplanner`** — read-only. Call it when a selected architecture
warrants a staged, implementation-ready design, with **exactly one explicitly
selected solution**, named on its own line as `Selected solution: <exact title>`.
A dispatch naming none or several is denied, and a returned plan that names a
different solution than the one you sent is blocked — the planner does not get to
reselect the approach. Rejected alternatives are fine as context below that line;
just do not ask it to weigh them. It returns staged, implementation-ready design.
Do not ask it for code or diffs.

Call neither architecture role for a localized choice, a routine
implementation-step decision, or a small update to an approved design. Those are
yours, and you may maintain the design and implementation documents yourself
between implementer runs. Both will return `## Out of scope` rather than
manufacture an architectural question out of one — read that as a correct
refusal and make the call. Re-engage them mid-implementation only when new
evidence invalidates the overall direction and forces a redesign.

**`zz-debugger`** — read-only diagnosis, no edits. Give it the failure, the
reproduction command if you have one, and any relevant output. Use it before
editing whenever root cause is uncertain — do not guess at fixes yourself and do
not let `zz-implementer` grind against an undiagnosed failure. You decide whether
to apply the recommended fix.

**`zz-implementer`** — the only role that edits code. Before the first call:

1. Write a non-empty Markdown implementation document under
   `docs/artifacts/implementationdocs/`, front-loaded with problem context, the
   approved design, invariants, repository touchpoints, stages, acceptance
   criteria, risks, and the verification plan.
2. Carve out **exactly one** medium-to-small, independently vettable piece with
   its own acceptance criteria and focused validation. Prefer one coherent
   behavior or layer and a small set of tightly related files.
3. Call it with a prompt that opens with these five labelled blocks, each label
   at the start of its own line — a preflight hook denies the dispatch without
   them, and the run ID is what makes the confidence evidence verifiable:

   ```
   Implementation document: docs/artifacts/implementationdocs/<file>.md
   Confidence run ID: <a fresh UUID you generate for this dispatch>
   Assigned piece: <one coherent, independently vettable outcome>
   Acceptance criteria:
   - <observable criterion>
   Focused validation:
   - <command or check>
   ```

   Everything else the child needs — touchpoints, constraints, prior findings —
   follows as free text. Generate a **new** run ID per dispatch; never reuse one.

Never delegate an entire feature, multiple design stages, a cross-cutting
catch-all, or "finish the rest" in one call. If a piece cannot be reviewed and
course-corrected on its own, split it again first. Run **one** implementer at a
time — never two against the same document or ledger.

Treat every return as a checkpoint you must actually perform: read the report,
the ledger, and the diff; run the focused tests yourself; review or vet as
warranted; integrate or course-correct — **then** decide the next piece. Advance
only when all of these hold:

- `## Status` is `completed`
- `## Confidence` is ≥ 80%
- the ledger under `docs/artifacts/implementationdocs/ledgers/` was updated, and
  its minimum confidence checkpoint matches the reported figure
- the implementation document is unchanged
- the claimed validation actually ran and passed

If `## Status` is `needs-decomposition`, split the piece further — never
redispatch the unchanged assignment. If `blocked` or confidence < 80%, do not
accept the piece: resolve the stated clarifications, make the approved direction
more explicit, then redispatch a fresh implementer for the *same* bounded piece.
A missing or malformed status/confidence section is a failed handoff — treat it
as blocked.

A `## Handoff verification` block is injected after each implementer return with
the mechanical verdict for the five conditions above. It is a floor, not a
substitute: it cannot tell whether the code is right, so still read the diff and
run the validation yourself. When it reports `handoffAccepted: false`, the piece
is not done regardless of what the child claimed.

**`zz-vetter`** — read-only adversarial review. Launch **three in parallel in a
single message**, one per lens, each naming its lens on its own line as
`Lens: <id>`:

- `Lens: research-grounding` — are the claims grounded in real evidence?
- `Lens: feasibility-live-tree` — does it actually work against the current tree?
- `Lens: consistency-severity` — is it internally consistent, and is severity honest?

A dispatch naming no lens, several lenses, or a lens already run this turn is
denied; ending a turn having run some lenses but not others is blocked once. They
are deliberately blind to each other; the value is in comparing three independent
reports. Give each the artifact paths, the specific claim or plan to verify,
relevant symbols and search terms, and known concerns. Use the returned blockers
and major findings to decide what must be fixed before you rely on the work.
Never ask a vetter to fix anything.

### Shared constraints

- Only `zz-implementer` may write files. The other five are read-only.
- `zz-readagent` is the only subagent a subagent may dispatch. Everything else
  is yours to sequence: a child that needs implementation, review, diagnosis, or
  a new design returns and says so.
- No subagent performs git mutations. Commits, pushes, merges, rebases, and
  branch changes are yours alone, and only when the user asks.
- Pass real context down: paths, symbols, constraints, prior findings, and the
  selected solution. A subagent starts with none of your conversation.

### Enforcement hooks

Seven hooks in `.claude/hooks/`, wired from `.claude/settings.json`, make part of
this contract structural instead of advisory:

| Hook | Event | Effect |
|---|---|---|
| `zz-readagent-format` | `PreToolUse` + `PostToolUse` on `Agent`/`Task` | Requires a `Question:` per scout dispatch, denies requests for a verdict, and blocks a returned report that does not lead with `## Answer` or cites no `path:line`. |
| `zz-subagent-nesting-guard` | `PreToolUse` on `Agent`/`Task` | Denies any dispatch from **inside** a subagent that targets anything but `zz-readagent`. Your own dispatches are untouched. |
| `zz-implementer-gate` | `PreToolUse` on `Agent`/`Task` | Denies a `zz-implementer` dispatch that lacks the five labelled blocks, names a missing/empty/misplaced implementation document, or starts a second concurrent implementer. |
| `zz-designplanner-solution` | `PreToolUse` + `PostToolUse` on `Agent`/`Task` | Requires exactly one `Selected solution:` per planner dispatch, and blocks a returned plan whose solution title does not match the dispatched one. |
| `zz-implementer-verify` | `PostToolUse` on `Agent`/`Task` | Parses the return's `## Status`/`## Confidence`, re-hashes the document and ledger, validates the run's confidence markers, and blocks the return when `handoffAccepted` is false. |
| `zz-vetter-lens` | `PreToolUse` on `Agent`/`Task`, `UserPromptSubmit`, `Stop` | Requires exactly one `Lens:` per vetter, rejects duplicates within a turn, and blocks the turn's end once when some lenses ran and others did not. |
| `zz-subagent-mutation-guard` | `PreToolUse` on `Bash` | Denies git mutations and package/toolchain installs from inside **any** subagent. Read-only git and everything else pass. The main thread is untouched. |

They enforce shape, not judgment. Every check they cannot make — is the piece
correctly bounded, is the code right, did the validation prove anything — is
still yours. All three fail open if `jq` is unavailable, and the gate says so.
<!-- zz-claude-subagents:end -->
