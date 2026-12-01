#!/usr/bin/env bash
# GAMP-ID: FS-520-HDS-010-SDS-010-SMS-040
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${repo_root}/tests/lib/test-common.sh"

result_json="$(mktemp)"
eval_stderr="$(mktemp)"
trap 'rm -f "${result_json}" "${eval_stderr}"' EXIT


run_case() {
  local label="$1"
  local box_name="$2"
  local container_name="$3"
  local intent_path="$4"
  local inventory_path="$5"

  [[ -f "${intent_path}" ]] || { echo "missing intent: ${intent_path}" >&2; exit 1; }
  [[ -f "${inventory_path}" ]] || { echo "missing inventory: ${inventory_path}" >&2; exit 1; }

  nix_eval_json_or_fail \
    "upstream-selector-core-main-routes:${label}" \
    "${result_json}" \
    "${eval_stderr}" \
    env REPO_ROOT="${repo_root}" \
      CASE_LABEL="${label}" \
      BOX_NAME="${box_name}" \
      CONTAINER_NAME="${container_name}" \
      INTENT_PATH="${intent_path}" \
      INVENTORY_PATH="${inventory_path}" \
      nix eval \
      --extra-experimental-features 'nix-command flakes' \
      --impure --json --expr '
      let
        flake = builtins.getFlake ("path:" + builtins.getEnv "REPO_ROOT");
        lib = flake.inputs.nixpkgs.lib;
        # FS-520-HDS-010-SDS-010-SMS-040: the requirement is that policy routes stay
        # out of the main table (asserted below); the `core_returns_*` predicates are
        # there to prove the return legs still reach the policy table of the core itself. They
        # used to name four next hops by hand, and three of the four then failed on
        # nothing but how the address was spelled (`fd42:...:0010:0000:...` in the
        # render, `fd42:...:10::` in the model) or on a transit prefix the fixture no
        # longer models. Derive the modeled leg instead.
        model = import (builtins.getEnv "REPO_ROOT" + "/tests/nix/helpers/model-from-paths.nix") { };
        label = builtins.getEnv "CASE_LABEL";
        builtContainers = import (builtins.getEnv "REPO_ROOT" + "/tests/nix/helpers/build-containers-from-paths.nix") {
          boxName = builtins.getEnv "BOX_NAME";
          system = "x86_64-linux";
        };
        cfg = (lib.nixosSystem {
          system = "x86_64-linux";
          modules = [ builtContainers.${builtins.getEnv "CONTAINER_NAME"}.config ];
        }).config;
        networks = cfg.systemd.network.networks;
        coreNetworks = lib.filterAttrs (name: _: lib.hasPrefix "10-core-" name) networks;
        networkForInterface = renderedName: networks."10-${renderedName}" or { };
        tableForInterface =
          renderedName:
          let
            rules = (networkForInterface renderedName).routingPolicyRules or [ ];
            policyRules = builtins.filter (rule: (rule.Table or 254) != 254) rules;
          in
          if policyRules == [ ] then null else (builtins.head policyRules).Table;
        # Routes in `table` carried by the NAMED interface, not by any
        # interface. The previous form searched every network, so it answered
        # "does something carry this in the core table" -- which passed while
        # `core` itself carried nothing, because `routeOutputInterface` moves a
        # route to whichever interface has its gateway as the p2p peer address.
        # A test that cannot fail on the condition it exists to detect is worse
        # than no test.
        routesForInterface =
          renderedName: table:
          if table == null then
            [ ]
          else
            builtins.filter (route: (route.Table or null) == table)
              ((networkForInterface renderedName).routes or [ ]);
        isMainTable =
          route:
          !(route ? Table) || route.Table == 254;
        isDefault =
          route:
          (route.Destination or null) == "0.0.0.0/0"
          || (route.Destination or null) == "::/0"
          || (route.Destination or null) == "0000:0000:0000:0000:0000:0000:0000:0000/0";
        badPolicyLaneDefault =
          networkName: route:
          lib.hasPrefix "10-pol-" networkName
          && isMainTable route
          && isDefault route;
        badPolicyLaneDefaults = lib.concatLists (
          lib.mapAttrsToList
            (networkName: network:
              map
                (route: { inherit networkName route; })
                (builtins.filter (badPolicyLaneDefault networkName) (network.routes or [ ])))
            networks
        );
        hasDefaultVia =
          renderedName: gateway:
          builtins.any
            (route: isDefault route && (route.Gateway or null) == gateway)
            (routesForInterface renderedName (tableForInterface renderedName));
        hasRoute = 
          renderedName: destination:
          builtins.any
            (route: (route.Destination or null) == destination)
            (routesForInterface renderedName (tableForInterface renderedName));
        hasRouteVia =
          renderedName: destination: gateway:
          builtins.any
            (route:
              model.normalizeAddress (route.Destination or null) == model.normalizeAddress destination
              && model.normalizeAddress (route.Gateway or null) == model.normalizeAddress gateway)
            (routesForInterface renderedName (tableForInterface renderedName));
        # The modeled return leg for this container, restricted to the table the
        # `core` interface itself carries -- the property the original predicates
        # existed to prove.
        coreCarriesModeled =
          destination: family:
          let
            modeled = builtins.filter
              (route: (route.tableId or null) == tableForInterface "core")
              (model.routesForDst "c-router-upstream-selector" destination family);
          in
          modeled != [ ]
          && builtins.all
            (route: hasRouteVia "core" (route.dst or null) (route.gateway or route.via or null))
            modeled;
        coreModeledRouteCount = builtins.length (
          builtins.filter
            (route: (route.tableId or null) == tableForInterface "core")
            (model.routesFor "c-router-upstream-selector")
        );
        exampleReturnRouteChecks =
          if label != "example" then
            { }
          else
            {
              core_returns_sitec_dmz_prefix_v4 = coreCarriesModeled "10.90.10.0/24" 4;
              # The modeled access transit is the /31 (and its /127) the core shares
              # with the downstream selector, carried on-link in the table of the core.
              core_returns_sitec_dmz_access_transit_v4 = coreCarriesModeled "10.80.0.4/31" 4;
              core_returns_sitec_dmz_prefix_v6 = coreCarriesModeled "fd42:dead:cafe:10::/64" 6;
              core_returns_sitec_dmz_access_transit_v6 = coreCarriesModeled "fd42:dead:cafe:1000::4/127" 6;
              core_routes_are_non_vacuous = coreModeledRouteCount > 0;
            };
        checks = {
          at_least_one_core_interface_rendered = coreNetworks != { };
          policy_lane_main_defaults_absent =
            badPolicyLaneDefaults == [ ];
        } // exampleReturnRouteChecks;
      in
      {
        ok = builtins.all (name: checks.${name}) (builtins.attrNames checks);
        failed = builtins.filter (name: !(checks.${name})) (builtins.attrNames checks);
        inherit checks badPolicyLaneDefaults;
        debug = {
          polAdminBTable = tableForInterface "pol-admin-b";
          polAdminBRoutes = routesForInterface "pol-admin-b" (tableForInterface "pol-admin-b");
          polMgmtBTable = tableForInterface "pol-mgmt-b";
          polMgmtBRoutes = routesForInterface "pol-mgmt-b" (tableForInterface "pol-mgmt-b");
        };
      }
    '

  assert_json_checks_ok "upstream-selector-core-main-routes:${label}" "${result_json}"
}

run_case \
  example \
  s-router-hetzner-anywhere \
  c-router-upstream-selector \
  "${repo_root}/tests/fixtures/s-router-overlay-dns-lane-policy/intent.nix" \
  "${repo_root}/tests/fixtures/s-router-overlay-dns-lane-policy/inventory-nixos.nix"

echo "PASS upstream-selector-core-main-routes"
