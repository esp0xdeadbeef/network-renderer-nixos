#!/usr/bin/env bash
# GAMP-ID: FS-320-HDS-030-SDS-010-SMS-050
# GAMP-SCOPE: software-module-test
#
# FS-320-HDS-030-SDS-010-SMS-050: per-interface policy routing tables carry the
# connected peer routes the canonical bundle publishes, and the renderer does not
# build either the policy table or the connected route itself.
#
# The policy table and route obligations are model facts (FS-310-HDS-040-SDS-010-
# SMS-101 and the canonical route collection). This focused module test binds a
# minimal canonical target to the renderer and proves:
#   - the published /31 and /127 connected peer routes reach the selected table
#     with the model's link scope;
#   - the published policy rule reaches the realized ingress interface;
#   - removing the published route or rule removes the rendered primitive (the
#     renderer does not synthesize the obligation from the interface address);
#   - an unscoped route does not acquire a link scope; and
#   - a rule naming no modelled interface fails closed with a diagnostic naming it.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "${tmp_dir}"' EXIT

case_file="${tmp_dir}/case.nix"
result_json="${tmp_dir}/result.json"
stderr_file="${tmp_dir}/stderr.txt"
negative_stderr="${tmp_dir}/negative.stderr"

cat > "${case_file}" <<'NIX'
let
  repoRoot = builtins.getEnv "REPO_ROOT";
  flake = builtins.getFlake ("path:" + repoRoot);
  lib = flake.inputs.nixpkgs.lib;

  target = "fixture-target";
  requestedIif =
    let value = builtins.getEnv "POLICY_IIF"; in
    if value == "" then "p2p-a" else value;

  iface = {
    sourceKind = "p2p";
    renderedIfName = "p2p-a";
    runtimeIfName = "p2p-a";
    containerInterfaceName = "p2p-a";
    addresses = [ "10.0.0.1/31" "fd00::1/127" ];
    addr4 = "10.0.0.1/31";
    addr6 = "fd00::1/127";
    backingRef = { kind = "p2p"; name = "p2p-a"; };
    explicit = {
      explicitLocalAdapter = false;
      explicitWan = false;
      explicitTransit = true;
    };
  };

  containerModel = {
    unitName = "upstream-selector";
    containerName = "upstream-selector";
    runtimeTarget = {
      inherit target;
      effectiveRuntimeRealization.interfaces = { p2p-a = iface; };
    };
    interfaces = { p2p-a = iface; };
    site = { };
  };

  connectedRoutes = [
    {
      inherit target;
      interface = "p2p-a";
      runtimeIfName = "p2p-a";
      dst = "10.0.0.0/31";
      tableId = 2001;
      family = 4;
      facts = { scope = "link"; };
    }
    {
      inherit target;
      interface = "p2p-a";
      runtimeIfName = "p2p-a";
      dst = "fd00::/127";
      tableId = 2001;
      family = 6;
      facts = { scope = "link"; };
    }
  ];

  policyRules = [
    {
      inherit target;
      priority = 1000;
      table = 2001;
      iif = requestedIif;
      family = 4;
    }
  ];

  unscopedRoutes = [
    {
      inherit target;
      interface = "p2p-a";
      runtimeIfName = "p2p-a";
      dst = "10.9.9.0/31";
      tableId = 2001;
      family = 4;
      facts = { };
    }
  ];

  render = routes: rules: import (repoRoot + "/s88/ControlModule/render/container-networks.nix") {
    inherit lib containerModel;
    canonicalRoutes = routes;
    canonicalPolicyRules = rules;
    canonicalSites = { };
    canonicalForwarding = { };
    uplinks = { };
    wanUplinkName = null;
    forwardingIntent = null;
    firewallRuleset = null;
  };

  base = render connectedRoutes policyRules;
  withoutRoutes = render [ ] policyRules;
  withoutPolicy = render connectedRoutes [ ];
  unscoped = render unscopedRoutes policyRules;

  networkOf = output: output.networks."10-p2p-a" or { };
  routesOf = output: (networkOf output).routes or [ ];
  rulesOf = output: (networkOf output).routingPolicyRules or [ ];

  hasConnectedRoute =
    dst:
    builtins.any
      (route:
        (route.Destination or null) == dst
        && (route.Scope or null) == "link"
        && (route.Table or null) == 2001)
      (routesOf base);

  checks = {
    v4_connected_peer_route_in_policy_table = hasConnectedRoute "10.0.0.0/31";
    v6_connected_peer_route_in_policy_table = hasConnectedRoute "fd00::/127";
    policy_rule_mapped_to_realized_interface =
      builtins.any
        (rule:
          (rule.IncomingInterface or null) == "p2p-a"
          && (rule.Table or null) == 2001
          && (rule.Priority or null) == 1000)
        (rulesOf base);

    no_connected_route_without_canonical_route =
      builtins.all (route: (route.Table or null) != 2001) (routesOf withoutRoutes);
    no_policy_rule_without_canonical_plan = rulesOf withoutPolicy == [ ];
    no_scope_invented_for_unscoped_route =
      builtins.all
        (route:
          (route.Destination or null) != "10.9.9.0/31"
          || (route.Scope or null) != "link")
        (routesOf unscoped);
  };

  failed = builtins.filter (name: checks.${name} != true) (builtins.attrNames checks);
in
{
  ok = failed == [ ];
  inherit checks failed;
  coverage = {
    connectedRouteCount = builtins.length connectedRoutes;
    policyRuleCount = builtins.length policyRules;
    renderedRouteCount = builtins.length (routesOf base);
    renderedPolicyRuleCount = builtins.length (rulesOf base);
  };
}
NIX

nix_eval_json_or_fail \
  "FS-320-HDS-030-SDS-010-SMS-050 canonical policy routes" \
  "${result_json}" \
  "${stderr_file}" \
  env REPO_ROOT="${repo_root}" \
    nix eval \
      --extra-experimental-features 'nix-command flakes' \
      --impure --json \
      --file "${case_file}"

assert_json_checks_ok "FS-320-HDS-030-SDS-010-SMS-050 canonical policy routes" "${result_json}"

# Seeded negative: the rule names an ingress that no modelled interface realizes.
if env REPO_ROOT="${repo_root}" POLICY_IIF="no-such-interface" \
  nix eval \
    --extra-experimental-features 'nix-command flakes' \
    --impure --json \
    --file "${case_file}" >/dev/null 2>"${negative_stderr}"; then
  echo "FAIL FS-320-HDS-030-SDS-010-SMS-050: a policy rule naming no modelled interface rendered instead of failing closed" >&2
  exit 1
fi

grep -q "no-such-interface" "${negative_stderr}" || {
  echo "FAIL FS-320-HDS-030-SDS-010-SMS-050: the unresolved-ingress failure does not name the token it could not resolve" >&2
  sed 's/^/  /' "${negative_stderr}" >&2
  exit 1
}

echo "PASS FS-320-HDS-030-SDS-010-SMS-050: canonical connected peer routes reach their policy table; the renderer does not construct the obligation."
