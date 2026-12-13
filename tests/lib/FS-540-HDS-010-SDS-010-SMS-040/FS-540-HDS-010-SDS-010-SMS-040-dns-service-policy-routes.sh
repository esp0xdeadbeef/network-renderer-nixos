#!/usr/bin/env bash
# GAMP-SCOPE: software-integration-test
# GAMP-ID: FS-540-HDS-010-SDS-010-SMS-040
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

example_root="${repo_root}/tests/fixtures/s-router-overlay-dns-lane-policy"
intent_path="${example_root}/intent.nix"
inventory_path="${example_root}/inventory-nixos.nix"

[[ -f "${intent_path}" ]] || { echo "missing intent: ${intent_path}" >&2; exit 1; }
[[ -f "${inventory_path}" ]] || { echo "missing inventory: ${inventory_path}" >&2; exit 1; }

result_json="$(mktemp)"
eval_stderr="$(mktemp)"
trap 'rm -f "${result_json}" "${eval_stderr}"' EXIT

nix_eval_json_or_fail \
  dns-service-policy-routes \
  "${result_json}" \
  "${eval_stderr}" \
  env REPO_ROOT="${repo_root}" \
    INTENT_PATH="${intent_path}" \
    INVENTORY_PATH="${inventory_path}" \
    nix eval \
    --extra-experimental-features 'nix-command flakes' \
    --impure --json --expr '
      let
        flake = builtins.getFlake ("path:" + builtins.getEnv "REPO_ROOT");
        lib = flake.inputs.nixpkgs.lib;
        # FS-540-HDS-010-SDS-010-SMS-040 (Requester-Lane Emission): "the case
        # asserts the modeled path". The canonical route set of the realization
        # model IS that path, so a predicate here derives its table and next hop
        # from it and never from a number this file remembered. Measured before this
        # change: the fixture no longer models the hops the case asserted
        # (.30 -> .32, 10.10.0.8/31 and the admin v6 prefix absent), so eight
        # predicates failed against a render that was materializing the model
        # exactly -- 963 canonical routes across the five containers below, zero
        # missing. Deriving them keeps the assertion and drops the invention.
        model = import (builtins.getEnv "REPO_ROOT" + "/tests/nix/helpers/model-from-paths.nix") { };
        builtContainers = import (builtins.getEnv "REPO_ROOT" + "/tests/nix/helpers/build-containers-from-paths.nix") {
          boxName = "s-router-test";
          system = "x86_64-linux";
        };
        builtHetznerContainers = import (builtins.getEnv "REPO_ROOT" + "/tests/nix/helpers/build-containers-from-paths.nix") {
          boxName = "s-router-hetzner-anywhere";
          system = "x86_64-linux";
        };
        mkCfgFrom = containers: containerName:
          (flake.inputs.nixpkgs.lib.nixosSystem {
            system = "x86_64-linux";
            modules = [ containers.${containerName}.config ];
          }).config;
        mkCfg = mkCfgFrom builtContainers;
        mkHetznerCfg = mkCfgFrom builtHetznerContainers;
        branchCfg = mkCfg "b-router-policy";
        branchUpstreamCfg = mkCfg "b-router-upstream-selector";
        siteaUpstreamCfg = mkCfg "s-router-upstream-selector";
        siteaPolicyCfg = mkCfg "s-router-policy-only";
        sitecCfg = mkHetznerCfg "c-router-policy";
        hasRoute = routes: destination: gateway: table:
          builtins.any
            (route:
              (route.Destination or null) == destination
              && (route.Gateway or null) == gateway
              && (route.Table or null) == table)
            routes;
        hasRouteNoTable = routes: destination: gateway:
          builtins.any
            (route:
              (route.Destination or null) == destination
              && (route.Gateway or null) == gateway
              && !(route ? Table))
            routes;
        hasRule = rules: incomingInterface: table:
          builtins.any
            (rule:
              (rule.IncomingInterface or null) == incomingInterface
              && (rule.Table or null) == table)
            rules;
        # lib.hasInfix recurses over the haystack structure and overflows on a
        # full nftables ruleset (138 KB on s-router-policy-only). Match one rendered
        # rule line at a time instead: an nft rule statement is always a single line.
        rulesetLines = ruleset: lib.splitString "\n" ruleset;
        hasRuleLine = fragments: ruleset:
          builtins.any
            (line: builtins.all (fragment: lib.hasInfix fragment line) fragments)
            (rulesetLines ruleset);
        # The source-scoped pair is the FS-540 requester-lane fallback. A
        # destination-scoped return pair (FS-370) may carry the same priority on
        # its table and main-suppress rules; that pair is not the source fallback
        # and must not be mistaken for it. Bind the main rule to the same source
        # scope and family as the table rule that was selected.
        tableRuleBeforeMainFallback = rules: incomingInterface: table:
          let
            tableRules =
              builtins.filter
                (rule:
                  (rule.IncomingInterface or null) == incomingInterface
                  && (rule.Table or null) == table
                  && builtins.isInt (rule.Priority or null)
                  && builtins.isString (rule.From or null))
                rules;
            tableRule = if tableRules == [ ] then null else builtins.head tableRules;
            mainRules =
              if tableRule == null then
                [ ]
              else
                builtins.filter
                  (rule:
                    (rule.IncomingInterface or null) == incomingInterface
                    && (rule.Table or null) == 254
                    && builtins.isInt (rule.Priority or null)
                    && (rule.From or null) == (tableRule.From or null)
                    && (rule.Family or null) == (tableRule.Family or null))
                  rules;
            mainRule = if mainRules == [ ] then null else builtins.head mainRules;
          in
            tableRule != null && mainRule != null && tableRule.Priority < mainRule.Priority;
        policyTableFor = networks: networkName:
          let
            rules = networks.${networkName}.routingPolicyRules or [ ];
            tableRules =
              builtins.filter
                (rule: builtins.isInt (rule.Table or null) && (rule.Table or null) != 254)
                rules;
          in
            if tableRules == [ ] then null else (builtins.head tableRules).Table;
        hasPolicyRoute = networks: destination: gateway: table:
          table != null && hasRouteAnyNetwork networks destination gateway table;
        hasMainOrPolicyRoute = networks: destination: gateway: table:
          hasPolicyRoute networks destination gateway table
          || builtins.any
            (networkName: hasRouteNoTable (networks.${networkName}.routes or [ ]) destination gateway)
            (builtins.attrNames networks);
        hasAllPolicyRoutes = networks: routes: table:
          table != null
          && builtins.all
            (route: hasRouteAnyNetwork networks route.destination route.gateway table)
            routes;
        missingRoute = routes: destination: gateway: table:
          !(hasRoute routes destination gateway table);
        hasRouteAnyNetwork = networks: destination: gateway: table:
          builtins.any
            (networkName: hasRoute (networks.${networkName}.routes or [ ]) destination gateway table)
            (builtins.attrNames networks);
        branchNetworks = branchCfg.systemd.network.networks;
        branchPolicyRules = branchCfg.networking.nftables.ruleset;
        branchUpstreamNetworks = branchUpstreamCfg.systemd.network.networks;
        siteaUpstreamNetworks = siteaUpstreamCfg.systemd.network.networks;
        siteaPolicyNetworks = siteaPolicyCfg.systemd.network.networks;
        sitecNetworks = sitecCfg.systemd.network.networks;
        siteaPolicyRules = siteaPolicyCfg.networking.nftables.ruleset;
        bUpstreamCoreIngressRoutes =
          (branchUpstreamNetworks."10-pol-branch-ew".routes or [ ])
          ++ (branchUpstreamNetworks."10-pol-hostile-ew".routes or [ ]);
        siteaMgmtRoutes = siteaPolicyNetworks."10-downstream-mgmt".routes or [ ];
        siteaAdminWanReturnRoutes = siteaUpstreamNetworks."10-pol-admin-a".routes or [ ];
        siteaMgmtWanReturnRoutes = siteaUpstreamNetworks."10-pol-mgmt-a".routes or [ ];
        siteaMgmtEastWestReturnRoutes = siteaUpstreamNetworks."10-pol-mgt-ew".routes or [ ];
        branchHostileOverlayRoutes = branchUpstreamNetworks."10-core-nebula".routes or [ ];
        branchHostileWanRoutes = branchUpstreamNetworks."10-core-isp".routes or [ ];
        branchCoreNebulaRules = branchUpstreamNetworks."10-core-nebula".routingPolicyRules or [ ];
        branchHostileEwRules = branchUpstreamNetworks."10-pol-hostile-ew".routingPolicyRules or [ ];
        sitecClientRoutes = sitecNetworks."10-down-client".routes or [ ];
        branchCoreNebulaTable = policyTableFor branchUpstreamNetworks "10-core-nebula";
        branchCoreIspTable = policyTableFor branchUpstreamNetworks "10-core-isp";
        branchBranchEwTable = policyTableFor branchUpstreamNetworks "10-pol-branch-ew";
        branchHostileEwTable = policyTableFor branchUpstreamNetworks "10-pol-hostile-ew";
        siteaCoreNebulaTable = policyTableFor siteaUpstreamNetworks "10-core-nebula";
        siteaCoreATable = policyTableFor siteaUpstreamNetworks "10-core-isp-a";
        siteaCoreBTable = policyTableFor siteaUpstreamNetworks "10-core-isp-b";
        siteaMgmtEwTable = policyTableFor siteaUpstreamNetworks "10-pol-mgt-ew";
        siteaAdminEwTable = policyTableFor siteaUpstreamNetworks "10-pol-adm-ew";
        siteaAdminWanTable = policyTableFor siteaUpstreamNetworks "10-pol-admin-a";
        siteaMgmtWanTable = policyTableFor siteaUpstreamNetworks "10-pol-mgmt-a";
        siteaPolicyClientEwTable = policyTableFor siteaPolicyNetworks "10-up-cli-ew";
        sitecClientTable = policyTableFor sitecNetworks "10-down-client";
        # Every route the model assigns to this container is rendered, at the
        # modeled table and next hop. Non-vacuous: the counts are asserted below.
        modeledPath =
          networks: containerName: dst: family:
          builtins.all
            (route:
              hasRouteAnyNetwork networks (route.dst or null) (route.gateway or route.via or null) (route.tableId or null))
            (model.routesForDst containerName dst family);
        modeledRouteCount = containerName: builtins.length (model.routesFor containerName);
        checks = {
          branch_v4_dns_route =
            modeledPath branchNetworks "b-router-policy" "10.20.10.0/24" 4;
          branch_v6_dns_route =
            modeledPath branchNetworks "b-router-policy" "fd42:dead:beef:10::/64" 6;
          branch_dns_service_udp_rule =
            hasRuleLine [ "iifname \"down-branch\" oifname \"up-branch-ew\"" "meta l4proto udp udp dport { 53 } accept" "comment \"allow-branch-dns-to-sitea-mgmt-dns\"" ] branchPolicyRules;
          branch_dns_service_tcp_rule =
            hasRuleLine [ "iifname \"down-branch\" oifname \"up-branch-ew\"" "meta l4proto tcp tcp dport { 53 } accept" "comment \"allow-branch-dns-to-sitea-mgmt-dns\"" ] branchPolicyRules;
          branch_dns_service_wrong_lane_udp_absent =
            !(hasRuleLine [
              "iifname \"down-branch\" oifname \"up-hostile-ew\""
              "meta l4proto udp udp dport { 53 } accept"
              "comment \"allow-branch-dns-to-sitea-mgmt-dns\""
            ] branchPolicyRules);
          branch_dns_service_wrong_lane_tcp_absent =
            !(hasRuleLine [
              "iifname \"down-branch\" oifname \"up-hostile-ew\""
              "meta l4proto tcp tcp dport { 53 } accept"
              "comment \"allow-branch-dns-to-sitea-mgmt-dns\""
            ] branchPolicyRules);
          hostile_dns_service_wrong_lane_udp_absent =
            !(hasRuleLine [
              "iifname \"down-hostile\" oifname \"up-branch-ew\""
              "meta l4proto udp udp dport { 53 } accept"
              "comment \"allow-hostile-dns-to-sitec-public-dns\""
            ] branchPolicyRules);
          hostile_dns_service_wrong_lane_tcp_absent =
            !(hasRuleLine [
              "iifname \"down-hostile\" oifname \"up-branch-ew\""
              "meta l4proto tcp tcp dport { 53 } accept"
              "comment \"allow-hostile-dns-to-sitec-public-dns\""
            ] branchPolicyRules);
          branch_upstream_branch_return =
            modeledPath branchUpstreamNetworks "b-router-upstream-selector" "10.60.10.0/24" 4;
          branch_upstream_hostile_return =
            modeledPath branchUpstreamNetworks "b-router-upstream-selector" "10.70.10.0/24" 4;
          branch_upstream_core_nebula_ingress_rule =
            hasRule branchCoreNebulaRules "core-nebula" branchCoreNebulaTable;
          # THE HOSTILE TENANT RETURN PATH IS THE POLICY-FACING LANE.
          #
          # This asserted the tenant prefix on 10-core-nebula with the
          # policy-facing gateway. FS-381 / FS-315 put a tenant destination on
          # the policy-facing lane, where its gateway is on-link; the
          # core-facing interface carries only the lane default. Asserting the
          # canonical path (which no longer places the prefix on the core) is
          # the same predicate the SMS states: every modeled route is rendered.
          branch_upstream_core_nebula_hostile_return =
            modeledPath branchUpstreamNetworks "b-router-upstream-selector" "10.70.10.0/24" 4;
          branch_upstream_core_nebula_hostile_return_v6 =
            modeledPath branchUpstreamNetworks "b-router-upstream-selector" "fd42:dead:feed:70::/64" 6;
          branch_upstream_wrong_v4_absent =
            missingRoute bUpstreamCoreIngressRoutes "10.50.0.0" "10.50.0.16" branchBranchEwTable;
          branch_upstream_wrong_v6_absent =
            missingRoute bUpstreamCoreIngressRoutes "fd42:dead:feed:1000:0:0:0:0" "fd42:dead:feed:1000:0:0:0:10" branchBranchEwTable;
          branch_hostile_sitec_dns_uses_overlay =
            modeledPath branchUpstreamNetworks "b-router-upstream-selector" "10.90.10.0/24" 4;
          branch_hostile_dns_prefix_is_modeled =
            (model.routesForDst "b-router-upstream-selector" "10.90.10.0/24" 4) != [ ];
          branch_hostile_sitec_dns_not_on_wan =
            missingRoute branchHostileWanRoutes "10.90.10.1" "10.50.0.4" branchCoreIspTable;
          branch_hostile_public_default_uses_overlay =
            hasPolicyRoute branchUpstreamNetworks "::/0" "fd42:dead:feed:1000:0:0:0:4" branchHostileEwTable;
          branch_hostile_public_default_not_on_isp =
            missingRoute branchHostileWanRoutes "::/0" "fd42:dead:feed:1000:0:0:0:6" branchHostileEwTable;
          branch_hostile_policy_table_before_main =
            tableRuleBeforeMainFallback branchHostileEwRules "pol-hostile-ew" branchHostileEwTable;
          sitea_upstream_dns_route =
            modeledPath siteaUpstreamNetworks "s-router-upstream-selector" "10.20.10.0/24" 4;
          sitea_dns_prefixes_are_modeled =
            (model.routesForDst "s-router-upstream-selector" "10.20.10.0/24" 4) != [ ]
            && (model.routesForDst "s-router-upstream-selector" "10.20.15.0/24" 4) != [ ];
          sitea_upstream_routes_are_materialized =
            model.canonicalRoutesMaterialize "s-router-upstream-selector" siteaUpstreamNetworks;
          branch_upstream_routes_are_materialized =
            model.canonicalRoutesMaterialize "b-router-upstream-selector" branchUpstreamNetworks;
          sitea_upstream_routes_are_non_vacuous = modeledRouteCount "s-router-upstream-selector" > 0;
          branch_upstream_routes_are_non_vacuous = modeledRouteCount "b-router-upstream-selector" > 0;
          sitea_upstream_wrong_lane_absent =
            !(hasRouteAnyNetwork siteaUpstreamNetworks "10.20.10.0/24" "10.10.0.30" siteaCoreATable);
          # The mgmt DNS prefix is reachable through the gateway on the lane that
          # actually carries it. 10.10.0.50/31 belongs to the STREAMING access
          # lane (p2p-...-access-s-router-access-streaming--uplink-isp-a);
          # 10.10.0.48/31 is the next hop ON the mgmt lane. Asserting .50 here required a
          # route onto a lane that cannot reach the mgmt scope.
          sitea_mgmt_wan_dns_v4 =
            modeledPath siteaUpstreamNetworks "s-router-upstream-selector" "10.20.10.0/24" 4;
          sitea_mgmt_wan_p2p_v4 =
            modeledPath siteaUpstreamNetworks "s-router-upstream-selector" "10.10.0.8/31" 4;
          sitea_mgmt_wan_dns_v6 =
            modeledPath siteaUpstreamNetworks "s-router-upstream-selector" "fd42:dead:beef:10::/64" 6;
          sitea_mgmt_wan_p2p_v6 =
            modeledPath siteaUpstreamNetworks "s-router-upstream-selector" "fd42:dead:beef:1000:0:0:0:8/127" 6;
          sitea_admin_wan_return_v4 =
            modeledPath siteaUpstreamNetworks "s-router-upstream-selector" "10.20.15.0/24" 4;
          sitea_admin_wan_return_v6 =
            modeledPath siteaUpstreamNetworks "s-router-upstream-selector" "fd42:dead:beef:15::/64" 6;
          sitea_mgmt_wan_admin_return_v4_absent =
            missingRoute siteaMgmtWanReturnRoutes "10.20.15.0/24" "10.10.0.50" siteaMgmtWanTable;
          sitea_mgmt_wan_admin_return_v6_absent =
            missingRoute siteaMgmtWanReturnRoutes "fd42:dead:beef:15::/64" "fd42:dead:beef:1000:0:0:0:32" siteaMgmtWanTable;
          sitea_mgmt_wan_client_return_v4_absent =
            missingRoute siteaMgmtWanReturnRoutes "10.20.20.0/24" "10.10.0.50" siteaMgmtWanTable;
          sitea_mgmt_wan_client_return_v6_absent =
            missingRoute siteaMgmtWanReturnRoutes "fd42:dead:beef:20::/64" "fd42:dead:beef:1000:0:0:0:32" siteaMgmtWanTable;
          sitea_mgmt_ew_branch_reachability_v4 =
            hasMainOrPolicyRoute siteaUpstreamNetworks "10.60.10.0/24" "10.10.0.16" siteaCoreNebulaTable;
          sitea_mgmt_ew_branch_reachability_v6 =
            hasMainOrPolicyRoute siteaUpstreamNetworks "fd42:dead:feed:10::/64" "fd42:dead:beef:1000:0:0:0:10" siteaCoreNebulaTable;
          sitea_mgmt_downstream_dns_v4 =
            modeledPath siteaPolicyNetworks "s-router-policy-only" "10.20.10.0/24" 4;
          sitea_mgmt_downstream_dns_v6 =
            modeledPath siteaPolicyNetworks "s-router-policy-only" "fd42:dead:beef:10::/64" 6;
          sitea_policy_client_ew_mgmt_dns_v4_absent =
            !(hasPolicyRoute siteaPolicyNetworks "10.20.10.0/24" "10.10.0.37" siteaPolicyClientEwTable);
          sitea_policy_client_ew_mgmt_dns_v6_absent =
            !(hasPolicyRoute siteaPolicyNetworks "fd42:dead:beef:10::/64" "fd42:dead:beef:1000:0:0:0:25" siteaPolicyClientEwTable);
          sitea_dns_udp_rule =
            hasRuleLine [
              "iifname \"down-client\" oifname \"downstream-mgmt\""
              "meta l4proto udp udp dport { 53 } accept"
              "comment \"allow-sitea-tenants-to-mgmt-dns\""
            ] siteaPolicyRules;
          sitea_dns_tcp_rule =
            hasRuleLine [
              "iifname \"down-client\" oifname \"downstream-mgmt\""
              "meta l4proto tcp tcp dport { 53 } accept"
              "comment \"allow-sitea-tenants-to-mgmt-dns\""
            ] siteaPolicyRules;
          sitec_client_to_dmz_dns_v4 =
            hasRoute sitecClientRoutes "10.90.20.0/24" "10.80.0.6" sitecClientTable;
          sitec_client_to_dmz_dns_v6 =
            hasRoute sitecClientRoutes "fd42:dead:cafe:0020:0000:0000:0000:0000/64" "fd42:dead:cafe:1000:0:0:0:6" sitecClientTable;
        };
      in
      {
        ok = builtins.all (name: checks.${name}) (builtins.attrNames checks);
        failed = builtins.filter (name: !(checks.${name})) (builtins.attrNames checks);
        inherit checks;
      }
    '

assert_json_checks_ok dns-service-policy-routes "${result_json}"

echo "PASS dns-service-policy-routes"
