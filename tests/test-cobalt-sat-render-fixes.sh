#!/usr/bin/env bash
# GAMP-ID: SMT-RENDER-COBALT-SAT-FIXES-001
# GAMP-SCOPE: software-module-test
#
# Focused renderer regressions found while bringing up the cobalt-new SAT:
#   * provider-contract overlay egress interfaces are admitted by the output
#     firewall from canonicalOverlays (WireGuard outer UDP + tunnel payload);
#   * DNS runtime-origin egress materializer tolerates an absent provider
#     interface and recreates a link-scope tunnel default, and its unit orders
#     after the provider interface;
#   * provider route units accept a link-scope default and are oneshot/not
#     wantedBy multi-user;
#   * canonical policy routes (not the legacy map) feed static provider routes;
#   * core lane health gates on carrier/LOWER_UP, not a peer ICMP echo the peer
#     core's modeled input firewall rightly drops.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${repo_root}/tests/lib/test-common.sh"

output_json="$(mktemp)"
stderr_file="$(mktemp)"
trap 'rm -f "${output_json}" "${stderr_file}"' EXIT

nix_eval_json_or_fail \
  cobalt-sat-render-fixes \
  "${output_json}" \
  "${stderr_file}" \
  env REPO_ROOT="${repo_root}" \
  nix eval --no-write-lock-file --impure --json --expr '
let
  repo = builtins.getEnv "REPO_ROOT";
  flake = builtins.getFlake ("path:" + repo);
  lib = flake.inputs.nixpkgs.lib;
  stubPkg = name: "/STUB-${name}";
  pkgs = {
    coreutils = stubPkg "coreutils";
    dnsutils = stubPkg "dnsutils";
    gawk = stubPkg "gawk";
    gnugrep = stubPkg "gnugrep";
    gnused = stubPkg "gnused";
    iproute2 = stubPkg "iproute2";
    iputils = stubPkg "iputils";
    nftables = stubPkg "nftables";
    systemd = stubPkg "systemd";
    procps = stubPkg "procps";
    unbound = stubPkg "unbound";
    writeShellScript = _name: text: builtins.seq (builtins.stringLength text) "/STUB-script";
    writeShellScriptBin = name: _text: { outPath = "/STUB-${name}"; };
    writeShellApplication = _args: { outPath = "/STUB-app"; };
    writeText = name: _text: { outPath = "/STUB-${name}"; };
  };

  # --- provider overlay output egress from canonicalOverlays ---
  renderFirewall = targetName:
    import (repo + "/s88/ControlModule/render/containers/firewall.nix") {
      inherit lib;
      cpm = { data = { }; };
      canonicalSites = {
        byEnterprise.ent.site = {
          communicationContract = { relations = [ ]; services = [ ]; };
          ownership = { };
        };
      };
      canonicalOverlays = {
        byOverlay.onyx = {
          terminateOn = [ "core-vpn-onyx" ];
          providerContract.interfaces = { wan = "iot-srv"; lan = "up-sel"; vpn = "overlay-onyx"; };
        };
      };
      runtimeTargetName = targetName;
      canonicalFirewallRules = {
        forwardPairs = [ ];
        inputPairs = [ ];
        runtimeAddressSets = { };
      };
      renderedModel = {
        runtimeTarget = {
          enterprise = "ent";
          site = "site";
          logicalNode = { name = targetName; };
          interfaces = {
            overlay-onyx = {
              sourceKind = "overlay";
              renderedIfName = "overlay-onyx";
              containerInterfaceName = "overlay-onyx";
              roles = { };
            };
            iot-srv = {
              sourceKind = "tenant";
              renderedIfName = "iot-srv";
              containerInterfaceName = "iot-srv";
              roles = { };
            };
          };
        };
        wanInterfaceNames = [ ];
        lanInterfaceNames = [ ];
      };
    };
  fwOn = renderFirewall "core-vpn-onyx";
  fwOther = renderFirewall "core";
  firewallOk =
    lib.hasInfix "oifname \"overlay-onyx\" accept" fwOn.ruleset
    && lib.hasInfix "oifname \"iot-srv\" accept" fwOn.ruleset
    && !(lib.hasInfix "oifname \"overlay-onyx\" accept" fwOther.ruleset)
    && !(lib.hasInfix "oifname \"iot-srv\" accept" fwOther.ruleset);

  # --- DNS materializer absent interface + link-scope default + ordering ---
  dnsRendered = import (repo + "/s88/ControlModule/render/containers/dns-services.nix") {
    inherit lib pkgs;
    forwardingIntent = { normalizedExplicitForwardPairs = [ ]; };
    renderedModel = {
      interfaces = {
        "10-overlay-onyx" = {
          sourceKind = "overlay";
          renderedIfName = "overlay-onyx";
          runtimeIfName = "overlay-onyx";
          policyRoutingAllocation = { source = "control-plane-model"; tableId = 1003; tableRulePriority = 1003; };
        };
      };
      runtimeTarget = {
        services.dns = {
          listen = [ "10.1.1.10" ];
          allowFrom = [ "10.2.31.0/24" ];
          dnsFile = "/run/secrets/onyx-dns";
          recursionMode = "forwarding";
          strictEgress = true;
        };
        runtimeOriginEgress = {
          enabled = true;
          source = "dns-service";
          policyRoutingRequired = true;
          uplinks = [ "onyx" ];
          policyRouting = {
            source = "control-plane-model";
            selectedUplink = "onyx";
            selectedInterface = "10-overlay-onyx";
            runtimeIfName = "overlay-onyx";
            tableId = 1003;
            rulePriority = 1003;
            firewallMark = 1003;
            defaultRoutes = [
              { family = "ipv4"; destination = "0.0.0.0/0"; via = null; dev = "overlay-onyx"; }
              { family = "ipv6"; destination = "::/0"; via = null; dev = "overlay-onyx"; }
            ];
          };
        };
      };
    };
  };
  dnsSource = builtins.readFile (repo + "/s88/ControlModule/render/containers/dns-services.nix");
  dnsService = dnsRendered.systemd.services.dns-egress-routing;
  dnsOk =
    lib.hasInfix "route show default dev" dnsSource
    && lib.hasInfix "scope link table" dnsSource
    && lib.hasInfix "2>/dev/null || true" dnsSource
    && lib.elem "s88-provider-interface-overlay-onyx.service" (dnsService.after or [ ])
    && lib.hasInfix "overlay-onyx" dnsService.serviceConfig.ExecStart
    && lib.hasInfix "ipv4 0.0.0.0/0" dnsService.serviceConfig.ExecStart
    && lib.hasInfix "ipv6 ::/0" dnsService.serviceConfig.ExecStart;

  # --- static-provider-routes: link-scope default accepted, oneshot, no wantedBy ---
  staticProviderRoutesModule = import (repo + "/s88/ControlModule/render/containers/module/static-provider-routes.nix");
  routeServices = (staticProviderRoutesModule {
    inherit lib pkgs;
    staticProviderRoutes = [
      {
        name = "provider-route-overlay-onyx-0";
        interfaceName = "overlay-onyx";
        destination = "0.0.0.0/0";
        gateway = null;
        scope = "link";
        table = 1003;
        metric = null;
      }
    ];
  }).config.systemd.services;
  routeService = routeServices."s88-provider-route-overlay-onyx-0";
  staticRoutesOk =
    (routeService.serviceConfig.Type or null) == "oneshot"
    && (routeService.serviceConfig.RemainAfterExit or false) == true
    && ((routeService.wantedBy or [ ]) == [ ])
    && lib.hasInfix "scope" (builtins.readFile ((repo) + "/s88/ControlModule/render/containers/module/static-provider-routes.nix"));
  rejectedGatewayless = builtins.tryEval (builtins.deepSeq (staticProviderRoutesModule {
    inherit lib pkgs;
    staticProviderRoutes = [
      {
        name = "provider-route-bad-0";
        interfaceName = "overlay-bad";
        destination = "0.0.0.0/0";
        gateway = null;
        scope = null;
        table = 1003;
        metric = null;
      }
    ];
  }).config.systemd.services true);
  staticNegativeOk = !rejectedGatewayless.success;

  # --- interface-units: canonicalPolicyRoutesByInterface feeds staticProviderRoutes ---
  interfaceUnits = import (repo + "/s88/ControlModule/render/container-networks/interface-units.nix") {
    inherit lib;
    containerModel = { };
    canonicalPolicyRoutesByInterface = {
      overlay-onyx = [
        { Destination = "0.0.0.0/0"; Scope = "link"; Table = 1003; }
        { Destination = "::/0"; Scope = "link"; Table = 1003; }
      ];
      overlay-bad = [ { Destination = "0.0.0.0/0"; Scope = null; Table = 1004; } ];
    };
    laneRuleDestinationsByInterface = { };
    canonicalTenantLaneTableByInterface = { };
    canonicalTenantLaneFamilyTableByInterface = { };
    modelledTenantPrefixes = [ ];
    relationEgressInterfaces = [ ];
    interfaces = {
      overlay-onyx = {
        sourceKind = "overlay";
        runtimeIfName = "overlay-onyx";
        renderedIfName = "overlay-onyx";
        containerInterfaceName = "overlay-onyx";
      };
      overlay-bad = {
        sourceKind = "overlay";
        runtimeIfName = "overlay-bad";
        renderedIfName = "overlay-bad";
        containerInterfaceName = "overlay-bad";
      };
    };
    interfaceNames = [ "overlay-onyx" "overlay-bad" ];
    renderedInterfaceNames = { overlay-onyx = "overlay-onyx"; overlay-bad = "overlay-bad"; };
    networkManagerInterfaces = [ ];
    keepInterfaceRoutesInMain = false;
    isUpstreamSelectorCoreInterface = _: false;
    isAccessGateway = false;
    advertisedOnlinkRoutesByInterface = { };
    policyRoutingByInterface = { routes = { }; rules = { }; };
    modeledScopedDestinationsByLane = { };
    mkRoute = route: route;
    isExternalValidationDelegatedPrefixRoute = _: false;
    delegatedPrefixSourceForRoute = _: null;
    mkDynamicWanNetworkConfig = _: { };
    mkDynamicWanDhcpV4Config = _: { };
    mkDynamicWanIpv6AcceptRAConfig = _: { };
    needsIpv6AcceptRA = _: false;
    isDynamicallyAddressed = _: false;
    util.interfaceNameFor = interfaces: name: (interfaces.${name}.runtimeIfName or name);
    skipInterfaceNames = [ ];
  };
  providerRoutes = interfaceUnits.staticProviderRoutes;
  interfaceUnitsOk =
    builtins.length providerRoutes == 2
    && builtins.all (route: route.interfaceName == "overlay-onyx" && route.scope == "link" && route.table == 1003) providerRoutes
    && !(builtins.any (route: route.interfaceName == "overlay-bad") providerRoutes);

  # --- upstream lane health probes carrier/LOWER_UP, not peer ICMP echo ---
  laneHealth = import (repo + "/s88/ControlModule/render/containers/module/upstream-lane-health.nix") {
    inherit lib pkgs;
    coreLaneInterfaces = [ "core-facing" ];
    renderedInterfaceNames = { core-facing = "core-facing"; };
  };
  laneHealthConfig = if laneHealth.config ? _type then laneHealth.config.content else laneHealth.config;
  healthScript = laneHealthConfig.systemd.services."s88-lane-health-core-facing".script;
  laneHealthOk =
    lib.hasInfix "LOWER_UP" healthScript
    && lib.hasInfix "grep -q" healthScript
    && !(lib.hasInfix "ping -c1" healthScript);
in {
  ok = firewallOk && dnsOk && staticRoutesOk && staticNegativeOk && interfaceUnitsOk && laneHealthOk;
  failed = builtins.filter (name: !(builtins.getAttr name {
    firewall = firewallOk;
    dns = dnsOk;
    staticRoutes = staticRoutesOk;
    staticNegative = staticNegativeOk;
    interfaceUnits = interfaceUnitsOk;
    laneHealth = laneHealthOk;
  })) [ "firewall" "dns" "staticRoutes" "staticNegative" "interfaceUnits" "laneHealth" ];
  checks = {
    inherit firewallOk dnsOk staticRoutesOk staticNegativeOk interfaceUnitsOk laneHealthOk;
  };
}
'

assert_json_checks_ok cobalt-sat-render-fixes "${output_json}"
pass "cobalt-sat-render-fixes: provider egress firewall, DNS materializer/order, link-scope provider routes, canonical policy route source, carrier lane health"
