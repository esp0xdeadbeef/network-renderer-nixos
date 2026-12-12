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
        modelTarget = "c-router-upstream-selector";
        modeledRoutesForDst =
          destination: family: model.routesForDst modelTarget destination family;
        routeInterfaceName =
          route: "10-" + (route.runtimeIfName or route.interface or "");
        # A modeled route is materialized only when it lands on the interface and in
        # the table the canonical record names. Searching a table across every
        # interface cannot tell "core carries this" from "something carries this in
        # the core table", which is how the old assertions passed while `core` had
        # nothing.
        routeIsCarried =
          route:
          let
            renderedRoutes = (networks.${routeInterfaceName route} or { }).routes or [ ];
            normalized = model.normalizeAddress;
          in
          builtins.any
            (rendered:
              normalized (rendered.Destination or null) == normalized (route.dst or null)
              && (rendered.Table or null) == (route.tableId or null)
              && normalized (rendered.Gateway or null)
                == normalized (route.gateway or route.via or null))
            renderedRoutes;
        laneOf = route: (route.facts or { }).lane or { };
        isPolicyLaneRoute =
          route:
          let
            lane = laneOf route;
          in
          (lane.access or null) != null || (lane.kind or null) == "access-uplink";
        routesOnInterface =
          interfaceName: routes:
          builtins.filter
            (route: (route.runtimeIfName or route.interface or null) == interfaceName)
            routes;
        coreCarriesModeled =
          destination: family:
          let
            modeled = routesOnInterface "core" (modeledRoutesForDst destination family);
          in
          modeled != [ ] && builtins.all routeIsCarried modeled;
        # FS-520-HDS-010-SDS-010-SMS-040: a tenant destination is returned by the
        # policy-facing lane that owns its next hop. The model deliberately keeps
        # tenant prefixes off the core-facing interface (only the lane default
        # belongs there), so a correct assertion is that the modeled lane routes
        # render on the lane interface and not on `core`.
        policyLaneCarriesModeled =
          destination: family:
          let
            routes = modeledRoutesForDst destination family;
            modeledLanes = builtins.filter isPolicyLaneRoute routes;
          in
          modeledLanes != [ ]
          && builtins.all routeIsCarried modeledLanes
          && routesOnInterface "core" routes == [ ];
        policyOnlyRoutes = builtins.filter (route: route.policyOnly or false) (
          model.routesFor modelTarget
        );
        coreModeledRouteCount = builtins.length (
          routesOnInterface "core" (model.routesFor modelTarget)
        );
        exampleReturnRouteChecks =
          if label != "example" then
            { }
          else
            {
              policy_lane_returns_sitec_dmz_prefix_v4 =
                policyLaneCarriesModeled "10.90.10.0/24" 4;
              policy_lane_returns_sitec_dmz_prefix_v6 =
                policyLaneCarriesModeled "fd42:dead:cafe:10::/64" 6;
              # The modeled access transit is the /31 (and its /127) the core shares
              # with the downstream selector, carried on-link in the table of the core.
              core_returns_sitec_dmz_access_transit_v4 = coreCarriesModeled "10.80.0.4/31" 4;
              core_returns_sitec_dmz_access_transit_v6 = coreCarriesModeled "fd42:dead:cafe:1000::4/127" 6;
              core_routes_are_non_vacuous = coreModeledRouteCount > 0;
              # Every policy-only route the model publishes is installed in the
              # policy table the model names, never in the main table.
              policy_only_routes_use_modeled_policy_tables =
                policyOnlyRoutes != [ ]
                && builtins.all
                  (route:
                    builtins.isInt (route.tableId or null)
                    && (route.tableId or null) != 254
                    && routeIsCarried route)
                  policyOnlyRoutes;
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
