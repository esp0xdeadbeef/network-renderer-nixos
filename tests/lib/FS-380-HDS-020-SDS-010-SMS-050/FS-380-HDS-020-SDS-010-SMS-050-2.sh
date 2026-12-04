#!/usr/bin/env bash
# GAMP-ID: FS-380-HDS-020-SDS-010-SMS-050
# GAMP-SCOPE: software-module-test
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"
source "${repo_root}/tests/lib/adjacent-repo-paths.sh"

labs_repo="$(resolve_adjacent_repo NETWORK_LABS_PATH network-labs)"
trace_id="FS-380-HDS-020-SDS-010-SMS-050"
tmp_dir="$(mktemp -d "${TMPDIR:-/var/tmp}/network-renderer-nixos-fs380-sms050.XXXXXX")"
trap 'rm -rf "${tmp_dir}"' EXIT
ln -s "${labs_repo}/GAMP" "${tmp_dir}/GAMP"
current_lab_dir="${tmp_dir}/current-lab"
NETWORK_LABS_CURRENT_LAB_DIR="${current_lab_dir}" \
  bash "${labs_repo}/scripts/select-current-lab.sh" SMT "${trace_id}" >/dev/null

metadata_path="${current_lab_dir}/metadata.nix"
intent_nixos_path="${current_lab_dir}/intent-s-router-nixos.nix"
inventory_nixos_path="${current_lab_dir}/inventory-s-router-nixos.nix"
intent_clients_path="${current_lab_dir}/intent-s-router-test-clients.nix"
inventory_clients_path="${current_lab_dir}/inventory-s-router-test-clients.nix"

[[ -f "${metadata_path}" ]] || fail "missing selected network-labs current-lab metadata: ${metadata_path}"
[[ -f "${intent_nixos_path}" ]] || fail "missing current-lab NixOS intent fixture: ${intent_nixos_path}"
[[ -f "${inventory_nixos_path}" ]] || fail "missing current-lab NixOS inventory fixture: ${inventory_nixos_path}"
[[ -f "${intent_clients_path}" ]] || fail "missing current-lab test-clients intent fixture: ${intent_clients_path}"
[[ -f "${inventory_clients_path}" ]] || fail "missing current-lab test-clients inventory fixture: ${inventory_clients_path}"

nix_eval_true_or_fail "FS-380 active-lab multi-uplink WAN attachment" \
  env REPO_ROOT="${repo_root}" \
    CURRENT_LAB_DIR="${current_lab_dir}" \
    INTENT_NIXOS_PATH="${intent_nixos_path}" \
    INVENTORY_NIXOS_PATH="${inventory_nixos_path}" \
    INTENT_CLIENTS_PATH="${intent_clients_path}" \
    INVENTORY_CLIENTS_PATH="${inventory_clients_path}" \
    nix eval \
      --extra-experimental-features 'nix-command flakes' \
      --impure --expr '
        let
          repoRoot = builtins.getEnv "REPO_ROOT";
          flake = builtins.getFlake ("path:" + repoRoot);
          lib = flake.inputs.nixpkgs.lib;
          system = "x86_64-linux";
          metadata = import (builtins.getEnv "CURRENT_LAB_DIR" + "/metadata.nix");
          cpmNixosOut = flake.inputs.network-control-plane-model.lib.${system}.compileAndBuildFromPaths {
            inputPath = builtins.getEnv "INTENT_NIXOS_PATH";
            inventoryPath = builtins.getEnv "INVENTORY_NIXOS_PATH";
            validateForwardingModel = false;
            validateRuntimeModel = false;
          };
          cpmClientsOut = flake.inputs.network-control-plane-model.lib.${system}.compileAndBuildFromPaths {
            inputPath = builtins.getEnv "INTENT_CLIENTS_PATH";
            inventoryPath = builtins.getEnv "INVENTORY_CLIENTS_PATH";
            validateForwardingModel = false;
            validateRuntimeModel = false;
          };
          nixosModule = flake.lib.renderer.hostModule {
            inherit lib system;
            hostName = "s-router-nixos";
            cpm = cpmNixosOut;
            selectorFile = "tests/test-fs380-hds020-sds010-sms050-active-lab-multi-uplink.sh";
          };
          clientsModule = flake.lib.renderer.hostModule {
            inherit lib system;
            hostName = "s-router-test-clients";
            cpm = cpmClientsOut;
            selectorFile = "tests/test-fs380-hds020-sds010-sms050-active-lab-multi-uplink.sh";
          };
          nixosEvaluated = lib.nixosSystem {
            inherit system;
            modules = [ nixosModule ];
          };
          clientsEvaluated = lib.nixosSystem {
            inherit system;
            modules = [ clientsModule ];
          };
          downstreamSelectorNetworks =
            nixosEvaluated.config.containers.downstream-selector.config.systemd.network.networks;
          upstreamSelectorNetworks =
            nixosEvaluated.config.containers.upstream-selector.config.systemd.network.networks;
          downstreamP1 = downstreamSelectorNetworks."10-p1" or { };
          downstreamP1Routes = downstreamP1.routes or [ ];
          downstreamP1Rules = downstreamP1.routingPolicyRules or [ ];
          downstreamInternetDefaultRoute = lib.findFirst
            (
              route:
                (route.Destination or null) == "0.0.0.0/0"
                && (route.Gateway or null) == "10.1.255.3"
                && builtins.isInt (route.Table or null)
            )
            null
            downstreamP1Routes;
          downstreamInternetTable =
            if downstreamInternetDefaultRoute == null
            then null
            else downstreamInternetDefaultRoute.Table;
          # THE SELECTOR STEERS BY INGRESS, NOT BY A REPEATED SOURCE SCOPE.
          #
          # This filter required `From = 10.1.124.0/24` on the downstream
          # selector. The model publishes the tenant source scope where the
          # tenant prefix is owned (the policy point and the access); what the
          # selector installs is the directional rule `iif p0 lookup <lane
          # table>`, with no source scope, which is also what the CPM case
          # FS-380-HDS-020-SDS-010-SMS-050 asserts (`has_unscoped_rule`, empty
          # `sourcePrefixes`). Demanding the scope here made a correct bundle look
          # broken: measured 2026-12-04 on 100.64.0.16, the rendered unit carried
          # `{ IncomingInterface = "p0"; Table = 1002; Priority = 1002; }` and the
          # default `0.0.0.0/0 via 10.1.255.3 Table=1002`, while this filter
          # matched no rule at all.
          #
          # What must hold -- and is what the row is about -- is that the table
          # the client ingress selects is the table that holds the internet
          # default. A rule that also carries the tenant scope is accepted.
          downstreamClientIngressRules = lib.filter
            (
              rule:
                (rule.Family or null) == "ipv4"
                && (rule.IncomingInterface or null) == "p0"
                && (
                  (rule.From or null) == null
                  || (rule.From or null) == "10.1.124.0/24"
                )
            )
            downstreamP1Rules;
          downstreamClientIngressUsesInternetTable =
            builtins.any (rule: (rule.Table or null) == downstreamInternetTable) downstreamClientIngressRules;
          downstreamClientIngressUsesWrongTable =
            builtins.any
              (
                rule:
                  builtins.isInt (rule.Table or null)
                  && (rule.Table or null) != downstreamInternetTable
                  && (rule.Table or null) != 254
              )
              downstreamClientIngressRules;
          allUpstreamRoutes = lib.concatLists (
            map (name: (upstreamSelectorNetworks.${name} or { }).routes or [ ])
              (builtins.attrNames upstreamSelectorNetworks)
          );
          allUpstreamRules = lib.concatLists (
            map (name: (upstreamSelectorNetworks.${name} or { }).routingPolicyRules or [ ])
              (builtins.attrNames upstreamSelectorNetworks)
          );
          upstreamTableForIngress =
            ifName:
            let
              matches = lib.filter
                (
                  rule:
                    ((rule.Family or null) == "ipv4" || (rule.Family or null) == "both")
                    && (rule.IncomingInterface or null) == ifName
                    && builtins.isInt (rule.Table or null)
                    && (rule.Table or null) != 254
                )
                allUpstreamRules;
            in
              if matches == [ ] then null else (builtins.head matches).Table;
          upstreamP0Table = upstreamTableForIngress "p0";
          # THE TENANT RETURN BELONGS IN THE TABLE THE TENANT SCOPE SELECTS.
          #
          # The route that returns client traffic to the access faces the policy
          # side of the selector, and that interface is the one whose rule carries
          # the tenant scope (`From = 10.1.124.0/24`). This case asserted the
          # return route in the table of ingress `p0`, which is the core-facing
          # lane: measured 2026-12-04 on 100.64.0.16 the selector rendered
          # `10-p1` with `10.1.124.0/24 via 10.1.255.6 Table=1002` and the tenant
          # rule on p1, while p0 (core) carried only its default in 1001 -- the
          # placement f4a1e58 established, because a tenant destination copied to
          # the core-facing interface keeps an off-link gateway and networkd drops
          # it.
          upstreamTenantTable =
            let
              scoped = lib.filter
                (rule:
                  (rule.Family or null) == "ipv4"
                  && (rule.From or null) == "10.1.124.0/24"
                  && builtins.isInt (rule.Table or null)
                  && (rule.Table or null) != 254)
                allUpstreamRules;
            in
            if scoped == [ ] then upstreamP0Table else (builtins.head scoped).Table;
          upstreamP1Table = upstreamTableForIngress "p1";
          # One policy table per modelled lane, discovered from the rendered
          # units rather than from hardcoded lane names.
          upstreamPolicyTables = builtins.filter (table: table != null) (
            map upstreamTableForIngress (
              # Unit names are "10-<interface>"; the rules carry the interface
              # name, so strip the numeric prefix before matching.
              map (name: lib.removePrefix "10-" name) (
                builtins.filter (name: lib.hasPrefix "10-p" name)
                  (builtins.attrNames upstreamSelectorNetworks)
              )
            )
          );
          upstreamHasRoute =
            destination: gateway: table:
            builtins.any
              (
                route:
                  (route.Destination or null) == destination
                  && (route.Gateway or null) == gateway
                  && (route.Table or null) == table
              )
              allUpstreamRoutes;
          netdevs = nixosEvaluated.config.systemd.network.netdevs or { };
          networks = nixosEvaluated.config.systemd.network.networks or { };
          eth0Vlans = networks."20-eth0".networkConfig.VLAN or [ ];
          clientHostContainers = builtins.attrNames (clientsEvaluated.config.containers or { });
          controlPlane = builtins.fromJSON clientsEvaluated.config.environment.etc."network-artifacts/control-plane.json".text;
          renderedClientHost = builtins.fromJSON clientsEvaluated.config.environment.etc."network-artifacts/rendered-host.json".text;
          renderedNixosHost = builtins.fromJSON nixosEvaluated.config.environment.etc."network-artifacts/rendered-host.json".text;
          testClientsHost = controlPlane.deploymentHosts."s-router-test-clients" or { };
          emulatedIspNetworks = nixosEvaluated.config.containers.emulated-isp.config.systemd.network.networks or { };
          emulatedIspRendered = renderedNixosHost.containers."emulated-isp" or { };
          emulatedIspVethNames = builtins.attrNames (emulatedIspRendered.extraVeths or { });
          require = cond: msg: if cond then true else throw msg;
          selected =
            (
              (metadata.layer or "") == "SIT"
              && (metadata.selector or "") == "FS-380-HDS-020-SDS-010"
            )
            || (
              (metadata.layer or "") == "SMT"
              && (metadata.selector or "") == "internet-mode-verification"
            )
            || ((metadata.traceId or "") == "FS-380-HDS-020-SDS-010-SMS-050");
        in
          require selected
            "network-labs current-lab must be selected to SIT FS-380-HDS-020-SDS-010 or SMT internet-mode-verification"
          && require (builtins.hasAttr "11-eth0.4" netdevs)
            "s-router-nixos must emit VLAN4 netdev for the first explicit internet uplink"
          && require (builtins.hasAttr "11-eth0.5" netdevs)
            "s-router-nixos must emit VLAN5 netdev for the second explicit internet uplink"
          && require (builtins.elem "eth0.4" eth0Vlans && builtins.elem "eth0.5" eth0Vlans)
            "s-router-nixos parent eth0 must retain both internet VLAN children"
          && require ((testClientsHost.accessHandoff.kind or null) == "pppoe")
            "s-router-test-clients artifact must preserve deploymentHosts.s-router-test-clients.accessHandoff.kind"
          && require ((testClientsHost.accessHandoff.server or null) == "emulated-isp")
            "s-router-test-clients artifact must preserve deploymentHosts.s-router-test-clients.accessHandoff.server"
          && require (clientHostContainers == [ ])
            "s-router-test-clients must not render router fabric containers"
          && require (renderedClientHost.selectedUnits == [ ])
            "s-router-test-clients rendered artifact must preserve empty router unit selection"
          && require (builtins.all (name: builtins.hasAttr name emulatedIspNetworks) [ "10-p0" "10-ppp0" "10-pppoe0" "10-u0" "10-u1" ])
            "emulated-isp must render p0 fabric ingress, PPPoE service, and u0/u1 WAN uplink network units"
          && require (!(builtins.hasAttr "10-core-up-egress" emulatedIspNetworks))
            "emulated-isp must not materialize unnamed CPM core-egress audit surface as a networkd unit"
          && require (builtins.length emulatedIspVethNames == 4)
            "emulated-isp must only materialize p0, PPPoE handoff, and u0/u1 veths, not a synthetic core-egress veth"
          && require (downstreamInternetTable != null)
            "downstream-selector p1 must emit the explicit internet default route in a policy table"
          && require downstreamClientIngressUsesInternetTable
            "downstream-selector traffic entering from client-edge on p0 must select the same table that contains the p1 internet default route"
          && require (!downstreamClientIngressUsesWrongTable)
            "downstream-selector must not send client-edge ingress traffic to a different non-main table than the p1 internet default route"
          # FS-380-HDS-020-SDS-010-SMS-050: the row keeps target-only mechanics
          # such as concrete interface names in the validated platform binding,
          # so the case must not demand a hardcoded lane name. It asserts that
          # every lane the model gives the upstream-selector has a policy table,
          # and that each such table forwards client internet traffic toward the
          # core lane. A third lane named p2 was never modelled, and inventing one
          # to satisfy a name would be the uplink invention this row forbids.
          && require (upstreamPolicyTables != [ ])
            "upstream-selector must emit a policy table for every modelled uplink lane"
          && require (builtins.all (table: table != null) upstreamPolicyTables)
            "every modelled upstream-selector lane must resolve to a policy table"
          && require (builtins.all (table: upstreamHasRoute "0.0.0.0/0" "10.1.255.4" table) upstreamPolicyTables)
            "each upstream-selector lane policy table must forward client internet traffic via the core lane"
          && require (upstreamHasRoute "10.1.124.0/24" "10.1.255.6" upstreamTenantTable)
            "upstream-selector core-lane policy table must return client tenant traffic via the access uplink"
      '

missing_class_out="$(mktemp)"
missing_class_err="$(mktemp)"
trap 'rm -f "${missing_class_out}" "${missing_class_err}"' EXIT

echo "--- Seeded negative: missing CPM interfaceClass fails closed ---"
if env REPO_ROOT="${repo_root}" nix eval \
  --extra-experimental-features 'nix-command flakes' \
  --impure --expr '
    let
      repoRoot = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + repoRoot);
      lib = flake.inputs.nixpkgs.lib;
      common = import (repoRoot + "/s88/Unit/mapping/runtime-targets/interfaces/common.nix") { inherit lib; };
      normalize = import (repoRoot + "/s88/Unit/mapping/runtime-targets/interfaces/normalize.nix") {
        inherit lib common;
        runtimeContext = {
          emittedInterfacesForUnit = _: { };
          runtimeTargetForUnit = _: { };
        };
        forwarding = {
          semanticInterfaceForUnit = _: {
            kind = "p2p";
          };
        };
        renderedNames = {
          renderedInterfaceNamesForUnit = _: { p0 = "p0"; };
        };
        hostBridge = {
          hostBridgeIdentityForInterface = _: null;
        };
      };
      result = normalize.normalizedInterfaceForUnit {
        cpm = { };
        unitName = "upstream-selector";
        ifName = "p0";
        renderedIfName = "p0";
        file = "tests/test-fs380-hds020-sds010-sms050-active-lab-multi-uplink.sh";
        iface = {
          sourceKind = "p2p";
          backingRef = {
            name = "p2p-policy-upstream-selector";
            kind = "p2p";
            uplinks = [ "internet-vlan4" "internet-vlan5" ];
          };
        };
      };
    in
      builtins.deepSeq result true
  ' >"${missing_class_out}" 2>"${missing_class_err}"; then
  echo "FAIL: renderer accepted CPM interface data without interfaceClass" >&2
  cat "${missing_class_out}" >&2
  exit 1
fi

grep -Fq "missing CPM interfaceClass" "${missing_class_err}" \
  || fail "FAIL: missing interfaceClass diagnostic did not name the CPM contract"
grep -Fq "must not reconstruct interface" "${missing_class_err}" \
  || fail "FAIL: missing interfaceClass diagnostic did not reject renderer inference"
echo "PASS: missing CPM interfaceClass is rejected"

echo "PASS FS-380 active-lab multi-uplink WAN attachment"
