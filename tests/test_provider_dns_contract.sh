#!/usr/bin/env bash
# FS IDs: FS-525 FS-540 FS-550 (site FS-030/FS-050/FS-140 provider DNS source)
# Provider DNS follows the configured model mode: static dnsFile or dynamic
# peer-advertised DHCP/PPPoE DNS; dynamic peer mode must materialize the
# configured dnsFile and refresh unbound; missing sources fail closed.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

tmp="$(mktemp -d "${TMPDIR:-/var/tmp}/provider-dns-contract.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

cat > "${tmp}/check.nix" <<'NIX'
let
  repo = builtins.getEnv "PROVIDER_DNS_TEST_REPO";
  flake = builtins.getFlake ("path:" + repo);
  lib = flake.inputs.nixpkgs.lib;
  providerDns = import (repo + "/s88/ControlModule/render/containers/module/provider-dns.nix");
  peerDns = import (repo + "/s88/ControlModule/render/containers/module/pppoe/client-peer-dns.nix");
  noClientId = import (repo + "/s88/ControlModule/render/containers/module/no-clientid-dhcp.nix");

  fakePkgs = {
    coreutils = "/fake/coreutils";
    systemd = "/fake/systemd";
    busybox = "/fake/busybox";
    dhcpcd = "/fake/dhcpcd";
    iproute2 = "/fake/iproute2";
    writeShellScript = _name: text: text;
  };

  model = {
    services = {
      dns.dnsFile = "/run/secrets/isp-dns";
      pppoe.client.usePeerDns = true;
    };
    interfaces = { wan.sourceKind = "wan"; };
  };
  staticModel = {
    services = {
      dns.dnsFile = "/run/secrets/isp-dns";
      pppoe.client.usePeerDns = false;
    };
    interfaces = { wan.sourceKind = "wan"; };
  };
  dhcpDynamicModel = {
    services = { dns.dnsFile = "/run/secrets/isp-dns"; };
    interfaces = { wan.sourceKind = "wan"; };
  };
  dhcpDynamicUplinks = {
    upstream-core = {
      mode = "vlan";
      ipv4 = { method = "dhcp"; dhcpClient = "udhcpc"; usePeerDns = true; };
    };
  };
  dhcpStaticUplinks = {
    upstream-core = {
      mode = "vlan";
      ipv4 = { method = "dhcp"; dhcpClient = "udhcpc"; };
    };
  };
  dhcpUnsupportedUplinks = {
    upstream-core = {
      mode = "vlan";
      ipv4 = { method = "dhcp"; dhcpClient = "systemd"; usePeerDns = true; };
    };
  };
  missingDynamicModel = {
    services = { pppoe.client.usePeerDns = true; };
    interfaces = { wan.sourceKind = "wan"; };
  };

  pppoeDynamic = providerDns {
    inherit lib;
    renderedModel = model;
    uplinks = { };
    wanUplinkName = null;
  };
  cobaltStatic = providerDns {
    inherit lib;
    renderedModel = staticModel;
    uplinks = dhcpStaticUplinks;
    wanUplinkName = "upstream-core";
  };
  dhcpDynamic = providerDns {
    inherit lib;
    renderedModel = dhcpDynamicModel;
    uplinks = dhcpDynamicUplinks;
    wanUplinkName = "upstream-core";
  };
  dhcpMissing = providerDns {
    inherit lib;
    renderedModel = missingDynamicModel;
    uplinks = { };
    wanUplinkName = null;
  };
  dhcpUnsupported = providerDns {
    inherit lib;
    renderedModel = dhcpDynamicModel;
    uplinks = dhcpUnsupportedUplinks;
    wanUplinkName = "upstream-core";
  };

  pppoeFresh = peerDns {
    inherit lib;
    pkgs = fakePkgs;
    peerName = "s88-pppoe-client-wan";
    scriptSuffix = "wan";
    usePeerDns = true;
    dnsFile = "/run/secrets/isp-dns";
  };
  pppoeStatic = peerDns {
    inherit lib;
    pkgs = fakePkgs;
    peerName = "s88-pppoe-client-wan";
    scriptSuffix = "wan";
    usePeerDns = false;
    dnsFile = null;
  };

  dhcpDynamicService = (noClientId {
    inherit lib;
    pkgs = fakePkgs;
    renderedModel = dhcpDynamicModel;
    uplinks = dhcpDynamicUplinks;
    wanUplinkName = "upstream-core";
  }).config.content.systemd.services.s88-udhcpc-wan;
  dhcpStaticService = (noClientId {
    inherit lib;
    pkgs = fakePkgs;
    renderedModel = {
      services = { dns.dnsFile = "/run/secrets/isp-dns"; };
      interfaces = { wan.sourceKind = "wan"; };
    };
    uplinks = dhcpStaticUplinks;
    wanUplinkName = "upstream-core";
  }).config.content.systemd.services.s88-udhcpc-wan;

  dnsServices = builtins.readFile (repo + "/s88/ControlModule/render/containers/dns-services.nix");
  has = needle: text: lib.hasInfix needle text;
in {
  pppoeDynamicMode = pppoeDynamic.mode == "dynamic" && pppoeDynamic.pppoeDynamic && pppoeDynamic.validationErrors == [ ];
  cobaltStaticMode = cobaltStatic.mode == "static" && !cobaltStatic.dynamic && cobaltStatic.validationErrors == [ ];
  dhcpDynamicMode = dhcpDynamic.mode == "dynamic" && dhcpDynamic.dhcpDynamic && dhcpDynamic.validationErrors == [ ];
  missingDynamicFailsClosed =
    dhcpMissing.mode == "missing" && dhcpMissing.validationErrors != [ ];
  unsupportedDhcpFailsClosed =
    dhcpUnsupported.dhcpDynamic && dhcpUnsupported.validationErrors != [ ];
  pppoeWritesConfiguredDnsFile =
    has "target=/run/secrets/isp-dns" pppoeFresh.ipUpBlock
    && has "usepeerdns" pppoeFresh.options
    && has "restart dns-provider-forwarders.service" pppoeFresh.ipUpBlock;
  pppoeStaticDoesNotWriteDnsFile =
    !(has "target=/run/secrets/isp-dns" pppoeStatic.ipUpBlock)
    && !(has "usepeerdns" pppoeStatic.options);
  dhcpDynamicWritesConfiguredDnsFile =
    has "-O dns" dhcpDynamicService.serviceConfig.ExecStart
    && has "target=/run/secrets/isp-dns" dhcpDynamicService.serviceConfig.ExecStart
    && has "restart dns-provider-forwarders.service" dhcpDynamicService.serviceConfig.ExecStart;
  dhcpStaticDoesNotWriteDnsFile =
    !(has "target=/run/secrets/isp-dns" dhcpStaticService.serviceConfig.ExecStart);
  rendererRefreshesUnbound =
    has "providerDns.dynamic" dnsServices
    && has "ExecStartPost" dnsServices
    && has "unbound-control" dnsServices
    && has "reload" dnsServices
    && has "chmod 0644" dnsServices;
}
NIX

result="$(PROVIDER_DNS_TEST_REPO="$repo_root" nix eval --extra-experimental-features 'nix-command flakes' --impure --json --no-write-lock-file --file "${tmp}/check.nix")"
python3 - "$result" <<'PY'
import json, sys
r = json.loads(sys.argv[1])
failed = [k for k, v in r.items() if v is not True]
if failed:
    raise SystemExit("FAIL provider DNS contract: " + ", ".join(failed) + "\n" + json.dumps(r, indent=2))
print("PASS provider DNS contract (FS-525/FS-540/FS-550 static vs dynamic DHCP/PPPoE source, bounded refresh, fail closed)")
PY
