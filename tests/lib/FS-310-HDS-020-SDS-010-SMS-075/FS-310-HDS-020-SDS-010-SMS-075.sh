#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-020-SDS-010-SMS-075
# GAMP-SCOPE: software-module-test
#
# FS-310-HDS-020-SDS-010-SMS-075: the renderer materializes a public-ingress
# tuple from the validated canonical bundle. The retired renderer-local
# firewall/policy builders are not an input and must stay retired; runtime
# facts may bind a public surface but cannot restore authority that the
# canonical site record does not carry.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

fixture="${repo_root}/tests/lib/FS-310-HDS-020-SDS-010-SMS-075/fixture.nix"

# FS-310 (renderer policy boundary): the renderer may not decide which rules
# exist. The old service-nat/render-nat/common builders are throw stubs that
# name the canonical collection; a fixture importing them is testing retired
# construction, not the current renderer.
for retired in \
  "s88/ControlModule/firewall/policy/core/service-nat.nix" \
  "s88/ControlModule/firewall/policy/core/render-nat.nix" \
  "s88/ControlModule/firewall/policy/core/common.nix"; do
  grep -Fq "firewall rules are not built in the renderer" "${repo_root}/${retired}" || {
    echo "FAIL FS-310-HDS-020-SDS-010-SMS-075: retired renderer-local firewall builder came back: ${retired}" >&2
    exit 1
  }
done
pass "FS-310-HDS-020-SDS-010-SMS-075: renderer-local firewall policy construction stays retired"

# Positive: the canonical site authority plus runtime public-address binding
# produces per-tuple DNAT, exact target routing, target-scoped forwarding, and
# stateful return through the production host module. No broad interface-pair
# accept is created for the public surface.
nix_eval_true_or_fail "FS-310-HDS-020-SDS-010-SMS-075 service tuple materialization" \
  env REPO_ROOT="${repo_root}" MODE=service \
    nix eval --impure --expr "(import ${fixture}).ok"
pass "FS-310-HDS-020-SDS-010-SMS-075: canonical service tuple renders udp+tcp DNAT, target route, scoped forward and stateful return"

# Positive: the same authority carried on a runtime forward (the core-ingress
# shape) still renders only after the canonical authority record authorizes the
# target endpoint.
nix_eval_true_or_fail "FS-310-HDS-020-SDS-010-SMS-075 runtime tuple materialization" \
  env REPO_ROOT="${repo_root}" MODE=runtime \
    nix eval --impure --expr "(import ${fixture}).ok"
pass "FS-310-HDS-020-SDS-010-SMS-075: authorized runtime public-ingress tuple renders per-protocol DNAT and scoped forward"

# translationMode = none is an explicit no-translation decision: no DNAT and no
# tuple SNAT, while the target-scoped accept remains.
nix_eval_true_or_fail "FS-310-HDS-020-SDS-010-SMS-075 no-translation decision" \
  env REPO_ROOT="${repo_root}" MODE=none \
    nix eval --impure --expr "(import ${fixture}).ok"
pass "FS-310-HDS-020-SDS-010-SMS-075: translationMode none suppresses DNAT/SNAT for the tuple"

# A runtime public address binds the public surface without putting the address
# literal in the Nix store: the rule names the nft set the host fills at boot.
nix_eval_true_or_fail "FS-310-HDS-020-SDS-010-SMS-075 dynamic public surface" \
  env REPO_ROOT="${repo_root}" MODE=dynamic \
    nix eval --impure --expr "(import ${fixture}).ok"
pass "FS-310-HDS-020-SDS-010-SMS-075: runtime public address materializes through its nft set, not a literal"

# Negative: runtime facts alone cannot create DNAT without canonical authority.
negative_case() {
  local mode="$1"
  local expected="$2"
  local label="$3"
  local stderr_file
  stderr_file="$(mktemp)"
  set +e
  env REPO_ROOT="${repo_root}" MODE="${mode}" \
    nix eval --impure --expr "(import ${fixture}).ruleset" >/dev/null 2>"${stderr_file}"
  local status=$?
  set -e
  if [[ "${status}" -eq 0 ]]; then
    echo "FAIL FS-310-HDS-020-SDS-010-SMS-075: ${label} was accepted" >&2
    rm -f "${stderr_file}"
    exit 1
  fi
  if ! grep -Fq "${expected}" "${stderr_file}"; then
    echo "FAIL FS-310-HDS-020-SDS-010-SMS-075: ${label} lacked the expected diagnostic" >&2
    cat "${stderr_file}" >&2
    rm -f "${stderr_file}"
    exit 1
  fi
  rm -f "${stderr_file}"
  pass "FS-310-HDS-020-SDS-010-SMS-075: ${label} fails closed"
}

negative_case no-authority "RENDERER_LOCAL_POLICY_AUTHORITY" "a runtime forward without canonical authority"
negative_case missing-mode "translationMode" "a canonical tuple without a translation decision"

pass "FS-310-HDS-020-SDS-010-SMS-075: canonical public-ingress materialization verified"
