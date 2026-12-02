# BLOCKED: the FS trace row this lane may not write

Status: BLOCKED — one user decision, prepared and reproducible.
Owner of the blocker: the user (owner of `GAMP/FS/README.md`).

## What this lane delivered before stopping

| repo | commit | what |
| --- | --- | --- |
| `network-renderer-nixos` | `5afa4e22` | `tests/FS-310-HDS-010-SDS-010-SMS-120-s88-name-resolution.sh` — one coherent check over every name-resolving site of `s88/`; flake check `name-resolution` |
| `network-renderer-nixos` | `ce6aa37d` | deletes the allowlist: a finding is fixed, never waived |
| `network-renderer-nixos` | `a9ff19f1` | every finding quotes the SMS clause it violates, verified against the SMS file |
| `network-renderer-nixos` | `2d37d444` | `BOUNDARY.md` — Consumes / Must never consume / Must never emit or derive / Fails closed |
| `network-codex-agent` | `a2f5d15f` | SMT row `FS-310-HDS-010-SDS-010-SMS-120` as N/A pending implementation, naming the command, recording the RED state |

Verified: `nix build .#checks.x86_64-linux.name-resolution` fires all seven
seeded predicates, then reports 62 findings, each citing
`FS-310-HDS-010-SDS-010-SMS-120` and `GAMP/FS/README.md §FS-310`. There is no
allowlist, no `--allow`, no inline escape: a finding is fixed at the site.

## The blocker

Goal step 3 (Traceability) requires a row on the owning FS entry in
`GAMP/FS/README.md`. That file is a user-owned layer, and
`network-codex-agent` enforces it mechanically:

```
==============================================================================
  USER-OWNED SPEC LAYER CHANGE DETECTED - USER REVIEW REQUIRED
==============================================================================
GAMP/URS/** and GAMP/FS/** are user-owned layers. This commit stages changes to:

  GAMP/FS/README.md
...
Commit blocked: waiting for user review of URS/FS changes.
```

Reproduce:

```
cd ~/github/network-codex-agent
python3 - <<'PY'   # adds the trace row under "### FS-310 Renderer Policy Boundary"
...
PY
git add GAMP/FS/README.md && git commit -m 'test'
# -> "Commit blocked: waiting for user review of URS/FS changes."
```

The only override is `PI_URS_FS_REVIEWED=1` plus a stated reason, i.e. the agent
signing its own approval of the user's layer. The goal forbids exactly that:

> "FS │ GAMP/FS/README.md │ user │ out of scope — only add traceability rows;
> raise URS_FS_CHANGE_REQUIRED for anything else"

So the row is **prepared and staged, not committed** (33-line diff, in the
`network-codex-agent` working tree and at `/tmp/urs-fs-proposed.patch`). It adds
no FS requirement text — it points at `FS-310`, `FS-310-HDS-010`,
`FS-310-HDS-010-SDS-010`, `FS-310-HDS-010-SDS-010-SMS-120`, `BOUNDARY.md`, the
three tests, and the SMT row, all of which already exist.

## Why this gates the rest of the goal

Every remaining deliverable is a trace row on an FS clause:

- `BOUNDARY.md` per `network-*` repo needs an owning FS item;
- an HDS/SDS/SMS set needs a number that does not exist yet;
- a `tests/FS-…-SMS-<nnn>.sh` may only exist if its SMS row exists ("no orphan
  tests"), and SMS rows hang off FS items.

For this repository the FS-310 chain is fully allocated and its SMS-120 text
already states the clause the new test quotes verbatim — which is why this one
deliverable needed no FS edit. The others do, and each is a user decision.

## Smallest unblock

Approve the prepared diff, or run it yourself:

```
cd ~/github/network-codex-agent
git apply /tmp/urs-fs-proposed.patch
git commit -m 'docs(FS-310): trace row for the renderer name-resolution boundary'
```

After that the lane continues mechanically: one `BOUNDARY.md` + one test per
repo, each citing an existing FS clause, with the SMT N/A row and flake check
pattern established here.
