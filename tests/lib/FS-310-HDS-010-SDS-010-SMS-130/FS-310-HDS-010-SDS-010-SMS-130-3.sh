#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-010-SDS-010-SMS-130
# GAMP-SCOPE: software-module-test
#
# FS-310: the renderer materializes explicit policy decisions carried by the
# validated canonical bundle. It does not choose a routing table, a rule
# priority, or a rule's ingress/placement on its own, and it does not keep a
# second policy builder alive when the canonical plan is missing.
#
# The policy plan is `canonicalPolicyRules` published by the control-plane model
# and projected by the realization model. The renderer's former builders are
# retired `throw` stubs; this case pins that the surviving mapper consumes the
# plan (positive) and fails closed without it (negative).
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"

echo "--- FS-310-HDS-010-SDS-010-SMS-130: NixOS no policy-route invention ---"

policy_dir="${repo_root}/s88/ControlModule/render/container-networks/policy-routing"

echo "--- Source scan: no local table/priority arithmetic ---"
if rg -n '2000 \+|9000 \+ tableId|10000 \+ tableId|Priority = tableId' "${policy_dir}"; then
  echo "FAIL: NixOS policy routing still derives table IDs or rule priorities locally" >&2
  exit 1
fi
echo "PASS: no local route-table or rule-priority derivation remains"

# FS-310-HDS-020-SDS-010-SMS-060, second sentence: "The renderer shall not ...
# derive occurrence from interface topology". The scan above covers table and
# priority arithmetic; it does NOT cover the other way the same clause is
# broken, which is where a route is PLACED.
#
# Measured 2026-11-23: `routeOutputInterface` moves a route from the interface
# that declares it to whichever interface has the route's gateway as its p2p
# peer address (core peers 10.80.0.4, policy-dmz-wan peers 10.80.0.18, and the
# model's 10.90.10.0/24 on core has gateway 10.80.0.18 -- so core kept nothing).
# That is deriving occurrence from interface topology, by name, and it passed
# this test.
#
# The guard is deliberately narrow: it matches the peer-address match itself,
# not the word "topology", so ordinary comments and renames do not trip it.
echo "--- Source scan: no route placement by peer-address match ---"
if rg -n 'interfacePeerForFamily[^\n]*==[^\n]*gateway' \
     "${policy_dir}/route-helpers.nix" 2>/dev/null; then
  echo "FAIL: a route's interface is being chosen by matching its gateway against a peer address" >&2
  echo "      That is 'derive occurrence from interface topology' (FS-310-HDS-020-SDS-010-SMS-060)." >&2
  echo "      A route belongs on the interface its canonical record names." >&2
  exit 1
fi
echo "PASS: no route is placed by matching its gateway against an interface peer address"

positive_json="$(mktemp)"
missing_out="$(mktemp)"
missing_err="$(mktemp)"
malformed_out="$(mktemp)"
malformed_err="$(mktemp)"
retired_out="$(mktemp)"
retired_err="$(mktemp)"
trap 'rm -f "${positive_json}" "${missing_out}" "${missing_err}" "${malformed_out}" "${malformed_err}" "${retired_out}" "${retired_err}"' EXIT

echo "--- Positive: explicit canonical policy plan is materialized ---"
env REPO_ROOT="${repo_root}" nix eval \
  --extra-experimental-features 'nix-command flakes' \
  --impure --json --expr '
    let
      repoRoot = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + repoRoot);
      lib = flake.inputs.nixpkgs.lib;
      render = import (repoRoot + "/s88/ControlModule/render/container-networks/policy-routing.nix") {
        inherit lib;
        containerModel = {
          unitName = "sms-130-construction";
          canonicalPolicyRules = [
            {
              priority = 5001;
              table = 2200;
              iif = "tenant0";
            }
            {
              priority = 5003;
              table = 254;
              iif = "tenant0";
            }
          ];
        };
        interfaces = {
          tenant = {
            renderedIfName = "tenant0";
            policyRoutingAllocation = {
              source = "control-plane-model";
              allocation = "sms-130-construction";
              tableId = 2200;
              priority = 5000;
              tableRulePriority = 5001;
              dynamicRulePriority = 5002;
              mainSuppressPriority = 5003;
            };
          };
        };
        interfaceNames = [ "tenant" ];
        renderedInterfaceNames = { tenant = "tenant0"; };
        interfaceKeyForRenderedName = name: if name == "tenant0" then "tenant" else null;
      };
    in
      render.policyRoutingByInterface.rules.tenant
  ' >"${positive_json}"

if ! jq -e '
  length == 2
  and .[0].Priority == 5001
  and .[0].Table == 2200
  and .[0].IncomingInterface == "tenant0"
  and .[1].Priority == 5003
  and .[1].Table == 254
  and .[1].IncomingInterface == "tenant0"
' "${positive_json}" >/dev/null; then
  echo "FAIL: explicit canonicalPolicyRules values were not materialized" >&2
  cat "${positive_json}" >&2
  exit 1
fi
echo "PASS: explicit canonical table and priority values are materialized"

echo "--- Seeded negative: missing canonical plan with policy scope fails closed ---"
if env REPO_ROOT="${repo_root}" nix eval \
  --extra-experimental-features 'nix-command flakes' \
  --impure --expr '
    let
      repoRoot = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + repoRoot);
      lib = flake.inputs.nixpkgs.lib;
      render = import (repoRoot + "/s88/ControlModule/render/container-networks/policy-routing.nix") {
        inherit lib;
        containerModel = {
          unitName = "sms-130-construction";
        };
        interfaces = {
          tenant = {
            renderedIfName = "tenant0";
            policyRoutingAllocation = {
              source = "control-plane-model";
              tableId = 2200;
            };
          };
        };
        interfaceNames = [ "tenant" ];
        renderedInterfaceNames = { tenant = "tenant0"; };
        interfaceKeyForRenderedName = name: if name == "tenant0" then "tenant" else null;
      };
    in
      (builtins.head render.policyRoutingByInterface.rules.tenant).Priority
  ' >"${missing_out}" 2>"${missing_err}"; then
  echo "FAIL: renderer accepted policy scope without a canonical policy plan" >&2
  cat "${missing_out}" >&2
  exit 1
fi

if ! grep -q 'canonicalPolicyRules' "${missing_err}"; then
  echo "FAIL: missing-plan diagnostic did not name canonicalPolicyRules" >&2
  cat "${missing_err}" >&2
  exit 1
fi
echo "PASS: missing canonical policy plan is rejected"

echo "--- Seeded negative: canonical rule without integer priority/table fails closed ---"
if env REPO_ROOT="${repo_root}" nix eval \
  --extra-experimental-features 'nix-command flakes' \
  --impure --expr '
    let
      repoRoot = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + repoRoot);
      lib = flake.inputs.nixpkgs.lib;
      render = import (repoRoot + "/s88/ControlModule/render/container-networks/policy-routing.nix") {
        inherit lib;
        containerModel = {
          unitName = "sms-130-construction";
          canonicalPolicyRules = [
            {
              priority = 5001;
              iif = "tenant0";
            }
          ];
        };
        interfaces = {
          tenant = {
            renderedIfName = "tenant0";
            policyRoutingAllocation = {
              source = "control-plane-model";
              tableId = 2200;
            };
          };
        };
        interfaceNames = [ "tenant" ];
        renderedInterfaceNames = { tenant = "tenant0"; };
        interfaceKeyForRenderedName = name: if name == "tenant0" then "tenant" else null;
      };
    in
      (builtins.head render.policyRoutingByInterface.rules.tenant).Priority
  ' >"${malformed_out}" 2>"${malformed_err}"; then
  echo "FAIL: renderer accepted a canonical policy rule without an integer table" >&2
  cat "${malformed_out}" >&2
  exit 1
fi

if ! grep -q 'canonicalPolicyRules' "${malformed_err}"; then
  echo "FAIL: malformed-plan diagnostic did not name canonicalPolicyRules" >&2
  cat "${malformed_err}" >&2
  exit 1
fi
echo "PASS: malformed canonical policy rule is rejected"

echo "--- Retired builder: policy is not constructed in the renderer ---"
if env REPO_ROOT="${repo_root}" nix eval \
  --extra-experimental-features 'nix-command flakes' \
  --impure --expr '
    let
      repoRoot = builtins.getEnv "REPO_ROOT";
      retired = import (repoRoot + "/s88/ControlModule/render/container-networks/policy-routing/aggregate.nix");
    in
      retired
  ' >"${retired_out}" 2>"${retired_err}"; then
  echo "FAIL: the retired renderer-local policy builder still evaluates" >&2
  exit 1
fi

if ! grep -q 'canonicalPolicyRules' "${retired_err}"; then
  echo "FAIL: retired-builder diagnostic did not point at canonicalPolicyRules" >&2
  cat "${retired_err}" >&2
  exit 1
fi
echo "PASS: renderer-local policy construction stays retired"

echo "PASS FS-310-HDS-010-SDS-010-SMS-130 NixOS no policy-route invention"
