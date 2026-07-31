# Workflow artifacts

Real output from one end-to-end run of the `zz-*` set, kept as a worked example
of the shapes the hooks enforce.

`implementationdocs/fps-scene-voxel-walkaround.md` is a parent-authored
implementation document; `implementationdocs/ledgers/` holds the ledger three
`zz-implementer` runs appended to, including the `zz-confidence` markers that
`zz-implementer-verify` reconciles against each reported `## Confidence`.

The fixture they describe — a three.js voxel walk-around scene under
`sandbox/` — is deliberately **not** tracked. These files are here for the
process they document, not the code they built.

That run found three real defects: a wrong command in the implementation
document (caught by an implementer, which reported it rather than editing a
read-only document), a missing vendored dependency (escalated, not worked
around), and a test that claimed more coverage than it had (caught by the
research-grounding vetter).
