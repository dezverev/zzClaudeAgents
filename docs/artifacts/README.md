# Workflow artifacts

This is where `zz-implementer` work lives. Both paths are load-bearing — the
hooks resolve them literally, so the layout is a contract, not a convention.

```
docs/artifacts/implementationdocs/
  <name>.md                      the implementation document you write
  ledgers/
    <name>.ledger.md             the ledger the implementer maintains
```

## The implementation document

You write it before the first dispatch, and it is **read-only to the child**.
Front-load it with problem context, the approved design, invariants, repository
touchpoints, stages, acceptance criteria, risks, and the verification plan.

`zz-implementer-gate` denies a dispatch whose document is missing, empty, not
a `.md`, outside this directory, or inside `ledgers/`. `zz-implementer-verify`
re-hashes it after the run: a document that changed during the run fails the
handoff, because the child was not supposed to touch it.

## The ledger

Derived from the document's name and owned by the child, which appends to it
across runs and never truncates prior history. Its path is not something you
pass — it is computed, so `implementationdocs/a/b.md` pairs with
`implementationdocs/ledgers/a/b.ledger.md`.

Each confidence checkpoint carries a machine-readable marker:

```
<!-- zz-confidence:<run-id>:<initial|milestone-N|final>:<NN>% -->
```

`zz-implementer-verify` parses these against the run ID you supplied in the
dispatch: the first must be `initial`, the last `final`, any between them
`milestone-1`, `milestone-2`, … in order, and the reported `## Confidence` must
equal the **minimum** marked score. A ledger that was never written fails the
handoff even when the code is correct — it is the only evidence the run
happened as reported.

## Committing these

Whether they belong in version control is your call. They are a useful record
of why a change looks the way it does, and they are also verbose. Nothing in
the set requires them to be committed; the hooks only care that they exist on
disk during the run.
