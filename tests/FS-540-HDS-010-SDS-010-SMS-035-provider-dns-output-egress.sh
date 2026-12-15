#!/usr/bin/env bash
# GAMP-ID: FS-540-HDS-010-SDS-010-SMS-035
# GAMP-SCOPE: construction-test
#
# A provider-bound forwarder file is the modeled external-resolver binding.
# Its concrete address is a runtime fact, so the output policy must admit the
# addresses loaded from that file through a runtime set, not a pinned literal.
# Strict default DNS egress denial remains after the modeled accept.
set -euo pipefail
repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/direct-test-guard.sh"

out="$(mktemp)"
trap 'rm -f "${out}"' EXIT
cd "${repo_root}"

nix eval --no-write-lock-file --impure --json --expr '
  let
    root = toString ./.;
    flake = builtins.getFlake ("path:" + root);
    pkgs = import flake.inputs.nixpkgs { system = builtins.currentSystem; };
    lib = pkgs.lib;
    mkFacts = dnsFile: {
      listen4 = [ "10.1.1.8" ];
      listen6 = [ "fd42:dead:beef:2900:0:0:0:8" ];
      ingressInterfaceNames = [ ];
      forwarder4 = [ ];
      forwarder6 = [ ];
      registeredUpstreams4 = [ ];
      registeredUpstreams6 = [ ];
      dnsEgressSources4 = [ "10.1.1.8" ];
      dnsEgressSources6 = [ "fd42:dead:beef:2900:0:0:0:8" ];
      dnsServiceForwardEgressRules = [ ];
      dnsEgressPolicy = null;
      strictEgress = true;
      localForwardZones = [ ];
      inherit dnsFile;
    };
    renderNft = dnsFile:
      import (root + "/s88/ControlModule/render/containers/dns-services/nft-rules.nix") {
        inherit lib pkgs;
        facts = mkFacts dnsFile;
      };
    withProvider = renderNft "/run/secrets/isp-dns";
    withoutProvider = renderNft null;
    renderFirewall = import (root + "/s88/ControlModule/firewall/emission/render-ruleset.nix") {
      inherit lib;
    };
    ruleset = renderFirewall {
      runtimeAddressSets = withProvider.runtimeAddressSets or { };
      outputRules = withProvider.outputRules;
    };
    lines = withProvider.outputRules;
    indexOf = needle:
      let
        go = index: rest:
          if rest == [ ] then null
          else if lib.hasInfix needle (builtins.head rest) then index
          else go (index + 1) (builtins.tail rest);
      in go 0 lines;
    rendered = import (root + "/s88/ControlModule/render/containers/dns-services.nix") {
      inherit lib pkgs;
      renderedModel = {
        runtimeTarget.services.dns = {
          listen = [ "10.1.1.8" ];
          allowFrom = [ "10.2.30.0/24" ];
          recursionMode = "forwarding";
          dnsFile = "/run/secrets/isp-dns";
        };
      };
      forwardingIntent = { };
    };
  in {
    providerRules = builtins.filter (r: lib.hasInfix "allow-dns-service-egress-provider" r) withProvider.outputRules;
    withoutProviderRules = builtins.filter (r: lib.hasInfix "allow-dns-service-egress-provider" r) withoutProvider.outputRules;
    providerAcceptIndex = indexOf "allow-dns-service-egress-provider";
    strictDenyIndex = indexOf "deny-dns-service-egress-default";
    sets = withProvider.runtimeAddressSets or { };
    withoutSets = withoutProvider.runtimeAddressSets or { };
    ruleset = ruleset;
    noHardcodedProvider = !(lib.hasInfix "192.0.2.1" (builtins.concatStringsSep "\n" withProvider.outputRules));
    serviceWantsNftables = builtins.elem "nftables.service" (rendered.systemd.services.dns-provider-forwarders.wants or [ ]);
  }
' >"${out}"

python3 - "${out}" "${repo_root}" <<'PY'
import json, pathlib, sys
d = json.load(open(sys.argv[1]))
rules = d["providerRules"]
problems = []
v4_udp = 'ip saddr 10.1.1.8 ip daddr @s88_dns_provider_upstream4 udp dport 53 accept comment "allow-dns-service-egress-provider"'
v4_tcp = 'ip saddr 10.1.1.8 ip daddr @s88_dns_provider_upstream4 tcp dport 53 accept comment "allow-dns-service-egress-provider"'
v6_udp = 'ip6 saddr fd42:dead:beef:2900:0:0:0:8 ip6 daddr @s88_dns_provider_upstream6 udp dport 53 accept comment "allow-dns-service-egress-provider"'
v6_tcp = 'ip6 saddr fd42:dead:beef:2900:0:0:0:8 ip6 daddr @s88_dns_provider_upstream6 tcp dport 53 accept comment "allow-dns-service-egress-provider"'
for rule in (v4_udp, v4_tcp, v6_udp, v6_tcp):
    if rule not in rules:
        problems.append("missing modeled provider accept: " + rule)
if d["withoutProviderRules"]:
    problems.append("provider accepts emitted with no dnsFile: %r" % d["withoutProviderRules"])
if d["providerAcceptIndex"] is None or d["strictDenyIndex"] is None:
    problems.append("missing provider accept or strict default deny")
elif not (d["providerAcceptIndex"] < d["strictDenyIndex"]):
    problems.append("strict default deny precedes modeled provider accept")
if not d["noHardcodedProvider"]:
    problems.append("provider address literal hardcoded in rendered rules")
sets = d["sets"]
if sets.get("s88_dns_provider_upstream4", {}).get("type") != "ipv4_addr":
    problems.append("missing ipv4 provider runtime set declaration")
if sets.get("s88_dns_provider_upstream6", {}).get("type") != "ipv6_addr":
    problems.append("missing ipv6 provider runtime set declaration")
for name in ("s88_dns_provider_upstream4", "s88_dns_provider_upstream6"):
    if name in d["withoutSets"]:
        problems.append("provider set emitted without dnsFile: " + name)
ruleset = d["ruleset"]
for expected in (
    "set s88_dns_provider_upstream4 { type ipv4_addr; }",
    "set s88_dns_provider_upstream6 { type ipv6_addr; }",
    v4_udp,
):
    if expected not in ruleset:
        problems.append("firewall emitter dropped runtime set/rule: " + expected)
if not d["serviceWantsNftables"]:
    problems.append("dns-provider-forwarders does not order after nftables.service")
source = pathlib.Path(sys.argv[2], "s88/ControlModule/render/containers/dns-services.nix").read_text()
for needle in ("s88_dns_provider_upstream4", "s88_dns_provider_upstream6", "flush set inet router"):
    if needle not in source:
        problems.append("provider forwarder materializer does not populate runtime set: " + needle)
if problems:
    print("FAIL provider-dns-output-egress: " + "; ".join(problems), file=sys.stderr)
    raise SystemExit(1)
print("PASS provider-dns-output-egress: provider DNS file runtime sets are explicitly accepted before strict drop")
PY
