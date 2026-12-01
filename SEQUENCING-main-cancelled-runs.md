# SEQUENCING: `main` cannot reach a green run while two writers push to it

Status: OPEN, filed 2026-12-01. This is a sequencing blocker, not a defect in the
renderer and not an effort report.

## What is observed

`main` advances faster than the `tests-matrix.yml` run for any one commit can
finish. Every run started in this window was cancelled by the next push before its
test shards executed:

| run | commit | conclusion |
|---|---|---|
| 46727930537 | `d578c7b8` asdf | cancelled |
| 46730369475 | `99cacaa4` common->util rename | cancelled |
| 46733871182 | `eebbcc58` lane/table/eth0 | cancelled |
| 46735817271 | `7949e27d` docs(agents) | cancelled |
| 46739997721 | `0ae6fc20` feat(FS-267) | queued, never started |

The cancellation message is:

    X Canceling since a higher priority waiting request for Tests (matrix)-refs/heads/main exists
    X no run transcript at /home/runner/work/_temp/run.log; the offline assertion cannot be made

so the shards report failure without a transcript. That is a superseded run, not a
test result.

## Why this is a blocker for the AGENTS.md exit rule

AGENTS.md requires quoting a run id and its conclusion and forbids reporting work
complete while the newest run on `main` is red. With every run cancelled before it
executes, there is no run id that proves green or red for any commit, including
the ones already pushed. Claiming green from a cancelled run would be a false
attestation; the offline-evidence gate in the same workflow exists precisely to
catch that.

## What is verified instead

Locally, on a clean checkout, at `eebbcc58` and again at HEAD:

    nix flake check --no-build -L --show-trace            -> all checks passed
    FS-540-HDS-010-SDS-010-SMS-020.sh  -> 2 PASS  0 FAIL
    FS-540-HDS-010-SDS-010-SMS-040.sh  -> 3 PASS  0 FAIL
    FS-540-HDS-010-SDS-010-SMS-042.sh  -> 2 PASS  0 FAIL
    FS-540-HDS-010-SDS-010-SMS-045.sh  -> 3 PASS  0 FAIL
    FS-520-HDS-010-SDS-010-SMS-040-upstream-selector-core-main-routes.sh -> 1 PASS 0 FAIL
    FS-982-HDS-010-SDS-010-SMS-010.sh  -> 9 PASS  0 FAIL

That is evidence about the tree, not about `main`'s CI.

## What unblocks it

One writer. Either the second process stops pushing to `main` long enough for one
`tests-matrix.yml` run to complete, or the work moves to a branch and `main` is
updated once, from a single verified run. Pushing again to "get a green run" cannot
succeed while a competing push cancels it, which is why this is filed rather than
retried.
