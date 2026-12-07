#!/usr/bin/env bash
# GAMP-ID: FS-170-HDS-010-SDS-010-SMS-020
#
# Modeled deny preservation at the canonical renderer boundary.
#
# FS-170-HDS-010-SDS-010-SMS-020 requires each modeled deny relation, after its
# endpoints resolve, to reach the canonical renderer input as an explicit deny
# record with relation ID, priority, traffic type, endpoint metadata and concrete
# source/destination surfaces intact. FS-170-HDS-010-SDS-010-SMS-030 requires
# non-equivalent records not to be collapsed.
#
# The renderer no longer constructs policy or firewall rules
# (FS-310-HDS-040-SDS-010-SMS-101); the nftables parity this case used to assert
# belongs to FS-310/FS-315 and cannot run until the canonical firewall rule set
# is published. This case keeps the FS-170 predicate: the CPM's resolved denies
# survive realization and the validated renderer view with their full identity,
# and the renderer consumes no deny the CPM did not model.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${repo_root}/tests/lib/test-common.sh"

example_root="${repo_root}/tests/fixtures/s-router-overlay-dns-lane-policy"
tmp_dir="$(mktemp -d)"
result_json="${tmp_dir}/result.json"
eval_stderr="${tmp_dir}/eval.stderr"
trap 'rm -rf "${tmp_dir}"' EXIT

build_cpm_json \
  "${example_root}/intent.nix" \
  "${example_root}/inventory-nixos.nix" \
  "${tmp_dir}/cpm.json"

nix_eval_json_or_fail \
  policy-canonical-deny-preservation \
  "${result_json}" \
  "${eval_stderr}" \
  env REPO_ROOT="${repo_root}" \
    CPM_PATH="${tmp_dir}/cpm.json" \
    nix eval \
      --extra-experimental-features 'nix-command flakes' \
      --impure --json \
      --file "${repo_root}/tests/nix/policy-forward-default-paths.nix"

if [[ "$(_jq -r '.ok' "${result_json}")" != "true" ]]; then
  echo "FAIL policy-canonical-deny-preservation: failed checks" >&2
  _jq -r '.failed[]' "${result_json}" >&2
  echo "full check state:" >&2
  _jq -S . "${result_json}" >&2
  exit 1
fi

modeled_denies="$(_jq -r '.coverage.modeledDenyCount' "${result_json}")"
canonical_denies="$(_jq -r '.coverage.canonicalDenyCount' "${result_json}")"
renderer_input_denies="$(_jq -r '.coverage.viewDenyCount' "${result_json}")"

echo "PASS policy-canonical-deny-preservation: modeledDenies=${modeled_denies} canonicalDenies=${canonical_denies} rendererInputDenies=${renderer_input_denies}"
