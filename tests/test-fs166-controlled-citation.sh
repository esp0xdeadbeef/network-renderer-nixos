#!/usr/bin/env bash
# GAMP-SCOPE: repository guard; not SMT acceptance evidence
#
# FS-166 Layer-Entry Scenario Contract, final bullet:
#
#   "A repository-local renderer test may consume a canonical fixture bundle
#    validated against the pinned network-realization-schema contract plus a
#    validated platform binding. Such a test may produce focused renderer
#    construction or regression evidence for bundle consumption, target
#    limitations, provenance, consumption coverage, and rendered output
#    coverage. It shall not be cited as controlled SMT, SIT, HAT, or SAT
#    evidence unless the test case is invoked through the complete controlled
#    repository-hop flow."
#
# FS-166-HDS-010-SDS-010-SMS-903 resolves the controlled case as
# `tests/<full-trace-id>.sh` in the validation-scheme repository
# (network-labs/network-codex-agent). This repository has no controlled
# repository-hop flow, so no file here may carry that controlled trace ID.
#
# A repository-local renderer test proves renderer functionality, not controlled
# end-to-end evidence (README.md, "Test Boundary"). The access radvd/SLAAC cases
# are such tests; they stay under their `test-*` guard names and must not be
# renamed to a controlled FS-166 chain.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${repo_root}"

failed=0

# 1. A file carrying a controlled FS-166 trace ID is a controlled case, and
#    controlled cases are not repository-local renderer tests.
mapfile -t trace_named < <(
  find tests -maxdepth 1 \( -type f -o -type l \) -name 'FS-166-*' -printf '%f\n' \
    | LC_ALL=C sort
)
if (( ${#trace_named[@]} > 0 )); then
  echo "FAIL fs166-controlled-citation: renderer-local test(s) cite a controlled FS-166 trace ID:" >&2
  printf '  %s\n' "${trace_named[@]}" >&2
  echo "  FS-166: these are repository-local renderer tests, not controlled repository-hop evidence." >&2
  echo "  Controlled FS-166 cases resolve as tests/<full-trace-id>.sh in network-labs/network-codex-agent." >&2
  failed=1
fi

# 2. The same rule holds for the header, so a rename alone cannot hide the
#    citation. `# GAMP-ID:` is the authoritative test identity.
mapfile -t trace_headed < <(
  grep -rlE '^# GAMP-ID: FS-166-HDS-010-SDS-010-SMS-[0-9]+' tests --include='*.sh' --include='*.py' 2>/dev/null \
    | LC_ALL=C sort || true
)
if (( ${#trace_headed[@]} > 0 )); then
  echo "FAIL fs166-controlled-citation: renderer-local test header(s) cite a controlled FS-166 trace ID:" >&2
  printf '  %s\n' "${trace_headed[@]}" >&2
  failed=1
fi

# 3. Removing the false trace ID must not remove the renderer test. The same
#    cases keep asserting the same behaviour under their guard names; the PPPoE
#    case already carries its real owning row, FS-800-HDS-010-SDS-020-SMS-020.
for guard_case in \
  tests/test-access-radvd-pipeline-render.sh \
  tests/test-access-slaac-pipeline-render.sh \
  tests/lib/shared/test-provider-access-pppoe-runtime-render.sh; do
  if [[ ! -f "${guard_case}" ]]; then
    echo "FAIL fs166-controlled-citation: repository-local renderer case '${guard_case}' is missing" >&2
    failed=1
  fi
done
if ! grep -qE '^# GAMP-ID: FS-800-HDS-010-SDS-020-SMS-020$' \
  tests/lib/shared/test-provider-access-pppoe-runtime-render.sh; then
  echo "FAIL fs166-controlled-citation: the PPPoE renderer case lost its FS-800 owning row" >&2
  failed=1
fi

if (( failed )); then
  exit 1
fi

echo "PASS fs166-controlled-citation: no repository-local renderer test cites a controlled FS-166 trace ID"
