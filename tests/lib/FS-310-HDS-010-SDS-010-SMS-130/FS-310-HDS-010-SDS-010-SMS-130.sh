#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-010-SDS-010-SMS-130
# GAMP-SCOPE: software-module-test
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

result_json="$(mktemp)"
eval_stderr="$(mktemp)"
retired_out="$(mktemp)"
retired_err="$(mktemp)"
trap 'rm -f "${result_json}" "${eval_stderr}" "${retired_out}" "${retired_err}"' EXIT

nix_eval_json_or_fail \
  access-any-forwarding-route-selectability \
  "${result_json}" \
  "${eval_stderr}" \
  env REPO_ROOT="${repo_root}" \
    nix eval \
    --extra-experimental-features 'nix-command flakes' \
    --impure --json --expr '
      let
        repoRoot = builtins.getEnv "REPO_ROOT";
        flake = builtins.getFlake ("path:" + repoRoot);
        lib = flake.inputs.nixpkgs.lib;
        forwardingRules = [
          {
            action = "accept";
            fromInterface = "lan2";
            toInterface = "access-vlan2";
            trafficType = "any";
          }
          {
            action = "accept";
            fromInterface = "lan2";
            toInterface = "site-dns";
            trafficType = "dns";
          }
          {
            action = "accept";
            fromInterface = "lan2";
            toInterface = "site-dns-scoped";
            trafficType = "dns";
            sourcePrefixes = [ "10.10.0.0/24" ];
          }
        ];
        forwardingRuleSet = import (repoRoot + "/s88/ControlModule/render/container-networks/policy-routing/forwarding-rules.nix") {
          inherit lib;
          containerModel = {
            runtimeTarget.forwardingIntent.rules = forwardingRules;
          };
        };
      in
      {
        any_route_selectable =
          forwardingRuleSet.hasAcceptForwardingRuleForRoute "lan2" "access-vlan2" {
            dst = "0.0.0.0/0";
            via4 = "10.10.0.1";
          };
        dns_without_source_scope_route_selectable =
          forwardingRuleSet.hasAcceptForwardingRuleForRoute "lan2" "site-dns" {
            dst = "10.19.0.10/32";
            via4 = "10.10.0.1";
          };
        dns_with_source_scope_route_selectable =
          forwardingRuleSet.hasAcceptForwardingRuleForRoute "lan2" "site-dns-scoped" {
            dst = "10.19.0.10/32";
            via4 = "10.10.0.1";
          };
      }
    '

if ! jq -e '
  .any_route_selectable == true
  and .dns_without_source_scope_route_selectable == false
  and .dns_with_source_scope_route_selectable == true
' "${result_json}" >/dev/null; then
  echo "FAIL: trafficType=any access handoff route selectability regressed" >&2
  cat "${result_json}" >&2
  exit 1
fi

# The renderer used to derive source-interface scope from forwarding rules.
# That derivation is policy and now belongs to the canonical plan; the old
# module must stay retired rather than silently reappearing as a second writer.
if env REPO_ROOT="${repo_root}" nix eval \
  --extra-experimental-features 'nix-command flakes' \
  --impure --expr '
    let
      repoRoot = builtins.getEnv "REPO_ROOT";
      retired = import (repoRoot + "/s88/ControlModule/render/container-networks/policy-routing/source-interfaces.nix");
    in
      retired
  ' >"${retired_out}" 2>"${retired_err}"; then
  echo "FAIL: the retired renderer-local source-interface builder still evaluates" >&2
  exit 1
fi

if ! grep -q 'canonicalPolicyRules' "${retired_err}"; then
  echo "FAIL: retired source-interface builder did not point at canonicalPolicyRules" >&2
  cat "${retired_err}" >&2
  exit 1
fi

echo "PASS access-any-forwarding-route-selectability"
