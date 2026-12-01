#!/usr/bin/env bash
# GAMP-ID: FS-370-HDS-010-SDS-010-SMS-130
# Dispatches the internal cases for the policy-table default on a dynamically
# addressed uplink. Same convention as the sibling SMS-120 dispatcher: every
# case under tests/lib/<id>/ is run in its own process with the repository root
# and the trace id in the environment.
set -euo pipefail

helper_path="$(readlink -f "${BASH_SOURCE[0]}")"
tests_root="$(cd "$(dirname "${helper_path}")/.." && pwd)"
repo_root="$(cd "${tests_root}/.." && pwd)"
invoked_name="$(basename "$0" .sh)"
trace_id="${1:-${invoked_name}}"
[[ "${trace_id}" == FS-*-HDS-*-SDS-*-SMS-* ]] || {
  printf 'usage: %s <trace-id>\n' "$0" >&2
  exit 2
}
case_root="${tests_root}/lib/${trace_id}"

mapfile -t cases < <(find "${case_root}" -maxdepth 1 \( -type f -o -type l \) -name '*.sh' -print | LC_ALL=C sort)
((${#cases[@]} > 0)) || {
  printf 'FAIL %s: no internal test cases found\n' "${trace_id}" >&2
  exit 1
}

for test_case in "${cases[@]}"; do
  SMS_TEST_REPO_ROOT="${repo_root}" SMS_TEST_TRACE_ID="${trace_id}" bash "${test_case}"
done
