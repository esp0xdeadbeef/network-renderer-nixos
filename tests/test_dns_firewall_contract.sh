#!/usr/bin/env bash
# FS IDs: FS-540 FS-310 FS-170 (site FS-050/FS-100 Tang DNS/payload)
# The access-node resolver's output firewall must admit the model-published
# local-namespace authority (e.g. unlock.home.arpa -> unlock resolver), and the
# DNS forward chain must materialize modeled tenant forwarding without opening
# an unmodeled forwarder or direct public DNS fallback.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

tmp="$(mktemp -d "${TMPDIR:-/var/tmp}/dns-firewall-contract.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

cat > "${tmp}/check.nix" <<'NIX'
let
  repo = builtins.getEnv "DNS_FIREWALL_TEST_REPO";
  flake = builtins.getFlake ("path:" + repo);
  lib = flake.inputs.nixpkgs.lib;
  nftRules = import (repo + "/s88/ControlModule/render/containers/dns-services/nft-rules.nix");
  facts = {
    listen4 = [ "10.2.30.1" ];
    listen6 = [ "fd42:dead:beef:230::1" ];
    ingressInterfaceNames = [ "clients" ];
    forwarder4 = [ "10.1.1.8" ];
    forwarder6 = [ "fd42:dead:beef:2900::8" ];
    registeredUpstreams4 = [ ];
    registeredUpstreams6 = [ ];
    dnsEgressSources4 = [ "10.2.30.1" "10.2.30.100" ];
    dnsEgressSources6 = [ "fd42:dead:beef:230::1" ];
    dnsServiceForwardEgressRules = [
      {
        inInterface = "clients";
        outInterface = "clients";
        source = { prefix = "10.2.30.0/24"; family = 4; };
      }
      {
        inInterface = "clients";
        outInterface = "clients";
        source = { prefix = "fd42:dead:beef:230::/64"; family = 6; };
      }
    ];
    dnsEgressPolicy = null;
    strictEgress = false;
    localForwardZones = [
      {
        name = "unlock.home.arpa.";
        relationId = "allow-clients-to-unlock-dns";
        forwardTo = [ "10.2.90.1" "fd42:dead:beef:2900::1" ];
      }
    ];
  };
  rules = nftRules { inherit lib facts; pkgs = { }; };
  joined = lines: lib.concatStringsSep "\n" lines;
  outText = joined rules.outputRules;
  fwdText = joined rules.forwardRules;
  has = needle: text: lib.hasInfix needle text;
in {
  localNamespaceEgressV4 =
    has "ip saddr 10.2.30.1 ip daddr 10.2.90.1 udp dport 53 accept" outText
    && has "ip saddr 10.2.30.1 ip daddr 10.2.90.1 tcp dport 53 accept" outText;
  localNamespaceEgressV6 =
    has "ip6 saddr fd42:dead:beef:230::1 ip6 daddr fd42:dead:beef:2900::1 udp dport 53 accept" outText
    && has "ip6 saddr fd42:dead:beef:230::1 ip6 daddr fd42:dead:beef:2900::1 tcp dport 53 accept" outText;
  rootForwarderEgress =
    has "ip saddr 10.2.30.1 ip daddr 10.1.1.8 udp dport 53 accept" outText;
  noUnmodeledForwarder =
    !(has "203.0.113.53" outText);
  modeledTenantDnsForward =
    has ''iifname "clients" oifname "clients" ip saddr 10.2.30.0/24 udp dport 53 accept'' fwdText
    && has ''iifname "clients" oifname "clients" ip6 saddr fd42:dead:beef:230::/64 tcp dport 53 accept'' fwdText
    && has "allow-dns-service-forward-egress" fwdText;
  directDnsEgressStillDenied =
    has ''iifname "clients" udp dport 53 drop comment "deny-direct-dns-egress"'' fwdText;
}
NIX

result="$(DNS_FIREWALL_TEST_REPO="$repo_root" nix eval --extra-experimental-features 'nix-command flakes' --impure --json --no-write-lock-file --file "${tmp}/check.nix")"
python3 - "$result" <<'PY'
import json, sys
r = json.loads(sys.argv[1])
failed = [k for k, v in r.items() if v is not True]
if failed:
    raise SystemExit("FAIL DNS firewall contract: " + ", ".join(failed) + "\n" + json.dumps(r, indent=2))
print("PASS DNS firewall contract (FS-540/FS-310/FS-170 local-namespace Tang DNS egress, modeled forwarding, no unmodeled fallback)")
PY
