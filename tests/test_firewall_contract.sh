#!/usr/bin/env bash
# FS IDs: FS-169 FS-170 FS-181 FS-210 FS-230 FS-300 FS-310 FS-420
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

tmp="$(mktemp -d "${TMPDIR:-/var/tmp}/firewall-contract.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

cat > "${tmp}/check.nix" <<'NIX'
let
  repo = builtins.getEnv "FIREWALL_TEST_REPO";
  flake = builtins.getFlake ("path:" + repo);
  lib = flake.inputs.nixpkgs.lib;
  emitter = import (repo + "/s88/ControlModule/firewall/emission/render-ruleset.nix") { inherit lib; };
  firewall = import (repo + "/s88/ControlModule/firewall/default.nix") { inherit lib; };

  interfaces = {
    lan = { renderedIfName = "lan0"; runtimeIfName = "lan0"; };
    wan = { renderedIfName = "wan0"; runtimeIfName = "wan0"; runtimeAdapter = "ppp0"; };
    clients = { renderedIfName = "clie"; runtimeIfName = "clients"; };
    unlock = { renderedIfName = "unlk"; runtimeIfName = "unlock"; };
  };
  rules = {
    forwardPairs = [
      { id = "allow-clients-wan"; iifname = "clients"; oifname = "wan"; action = "accept"; comment = "allow-clients-wan"; matches = [ { proto = "tcp"; dports = [ 443 ]; } ]; }
      { id = "deny-clients-lan"; iifname = "clients"; oifname = "lan"; action = "drop"; comment = "deny-clients-lan"; }
    ];
    inputPairs = [
      { id = "allow-dns-clients"; iifname = "clients"; action = "accept"; matches = [ { proto = "udp"; dports = [ 53 ]; } ]; }
    ];
    natInterfaces4 = [ "wan" ];
    nat4SourcePrefixes = [ "10.2.30.0/24" ];
    nat6Interfaces = [ "wan" ];
    nat6SourcePrefixes = [ "fd42:dead:beef:230::/64" ];
    runtimeAddressSets = { wan-v4 = { type = "ipv4_addr"; flags = [ "dynamic" ]; }; };
    inputRules = [ ];
    forwardRules = [ ];
    outputRules = [ ];
  };

  emitterInput = {
    forwardPairs = [
      { id = "allow-clients-wan"; iifname = "clie"; oifname = "wan0"; action = "accept"; comment = "allow-clients-wan"; matches = [ { proto = "tcp"; dports = [ 443 ]; } ]; }
      { id = "deny-clients-lan"; iifname = "clie"; oifname = "lan0"; action = "drop"; comment = "deny-clients-lan"; }
      { id = "allow-clients-to-tang"; iifname = "clie"; oifname = "unlk"; action = "accept"; comment = "allow-clients-to-tang"; matches = [ { proto = "tcp"; dports = [ 7500 ]; } { proto = "icmp"; } ]; }
    ];
    inputPairs = [
      { id = "allow-dns-clients"; iifname = "clie"; action = "accept"; matches = [ { proto = "udp"; dports = [ 53 ]; } ]; }
    ];
    natInterfaces = [ "wan0" ];
    nat4SourcePrefixes = [ "10.2.30.0/24" ];
    nat6Interfaces = [ "wan0" ];
    nat6SourcePrefixes = [ "fd42:dead:beef:230::/64" ];
    runtimeAddressSets = { wan-v4 = { type = "ipv4_addr"; flags = [ "dynamic" ]; }; };
    emit = "both";
    outputEgressInterfaces = [ "wan0" ];
    outputRules = [ ''oifname "wan0" ip daddr 192.0.2.1 drop comment "deny-model-output"'' ];
  };
  both = emitter emitterInput;
  rendered = firewall {
    canonicalCollections.canonicalFirewallRules = rules;
    inherit interfaces;
    wanIfs = [ "wan0" ];
    policyModulePath = "policy";
  };
  renderedWithExtra = firewall {
    canonicalCollections.canonicalFirewallRules = rules;
    inherit interfaces;
    wanIfs = [ "wan0" ];
    policyModulePath = "policy";
    extraInputRules = [ "iifname \"lan0\" udp dport 53 accept" ];
    extraRuntimeAddressSets = { extra-set = { type = "ipv6_addr"; }; };
  };
  missingFailed = !(builtins.tryEval (firewall {
    canonicalCollections = { };
    inherit interfaces;
    wanIfs = [ "wan0" ];
    policyModulePath = "policy";
  })).success;
  unresolvedFailed = !(builtins.tryEval (firewall {
    canonicalCollections.canonicalFirewallRules = rules // {
      forwardPairs = [ { iifname = "does-not-exist"; oifname = "wan"; action = "accept"; } ];
    };
    inherit interfaces;
    wanIfs = [ "wan0" ];
    policyModulePath = "policy";
  })).success;

  linesOf = text: lib.splitString "\n" text;
  renderedLines = linesOf both.ruleset;
  verdictLines = lib.filter (line: !(lib.hasInfix "policy " line) && (lib.hasInfix " accept" line || lib.hasInfix " drop" line || lib.hasInfix " masquerade" line)) renderedLines;
  has = needle: lib.hasInfix needle both.ruleset;
in {
  renderedHasClientsWan = has ''iifname "clie" oifname "wan0"'' && has "tcp dport { 443 }" && has "allow-clients-wan" && has "accept";
  renderedHasDeny = has ''iifname "clie" oifname "lan0"'' && has "deny-clients-lan" && has "drop";
  renderedHasInput = has ''iifname "clie" meta l4proto udp udp dport { 53 } accept'' && !(has ''iifname "clie" oifname "wan0" meta l4proto udp'');
  renderedHasTangForward = has ''iifname "clie" oifname "unlk" meta l4proto tcp tcp dport { 7500 } accept'' && has "allow-clients-to-tang"
    && has ''iifname "clie" oifname "unlk" ip protocol icmp accept'';
  outputBaseline =
    let ids = chain: map (entry: entry.id) (lib.filter (entry: entry.chain == chain) both.manifest);
    in {
      baselineLo = builtins.elem "base-lo-accept" (ids "fw-out");
      baselinePpp0 = builtins.elem "base-wan-egress-ppp0" (ids "fw-out");
      realizedWan = builtins.elem "base-wan-egress-wan0" (ids "fw-out");
      noForwardWanBaseline = !(lib.any (id: lib.hasPrefix "base-wan-egress" id) (ids "fw-fwd"));
    };
  outDenyBeforeWan =
    (builtins.any (entry: entry.chain == "fw-out" && entry.id != "base-wan-egress-wan0" && lib.hasPrefix "out-raw-" entry.id) both.manifest)
    && (builtins.head (builtins.filter (entry: entry.chain == "fw-out" && lib.hasPrefix "out-raw-" entry.id) both.manifest)).ruleNumber
       < (builtins.head (builtins.filter (entry: entry.chain == "fw-out" && entry.id == "base-wan-egress-wan0") both.manifest)).ruleNumber;
  outputAlwaysLoAndPpp0 = lib.hasInfix ''oifname "lo" accept'' renderedWithExtra
    && lib.hasInfix ''oifname "ppp0" accept'' renderedWithExtra
    && lib.hasInfix ''oifname "wan0" accept'' renderedWithExtra;
  emittedTypeString = builtins.isString rendered;
  extraRuleApplied = lib.hasInfix "udp dport 53" renderedWithExtra && lib.hasInfix "set extra-set" renderedWithExtra;
  natHasBothFamilies = has ''oifname "wan0" ip saddr 10.2.30.0/24 masquerade'' && has ''oifname "wan0" ip6 saddr fd42:dead:beef:230::/64 masquerade'';
  runtimeSetRendered = has "set wan-v4" && has "type ipv4_addr" && has "flags dynamic";
  outputEgressRule = has ''oifname "wan0" accept'';
  noInventedAllow = !(has ''iifname "lan0"'');
  missingFailsClosed = missingFailed;
  unresolvedFailsClosed = unresolvedFailed;
  manifestCount = builtins.length both.manifest;
  manifestMatchesRendered = builtins.length both.manifest == builtins.length (lib.filter (line: lib.hasInfix "comment \"" line) renderedLines);
  ordinalsContiguous =
    let
      byChain = lib.groupBy (entry: entry.chain) both.manifest;
      checkChain = entries: lib.range 1 (builtins.length entries) == map (entry: entry.ruleNumber) entries;
    in builtins.all checkChain (builtins.attrValues byChain);
  allVerdictRulesTagged = builtins.all (line: lib.hasInfix "comment \"" line) verdictLines;
  ruleOrderPreserved =
    let flat = builtins.replaceStrings [ "\n" ] [ " " ] both.ruleset;
    in builtins.match ".*allow-clients-wan.*deny-clients-lan.*" flat != null;
}
NIX

result="$(FIREWALL_TEST_REPO="$repo_root" nix eval --extra-experimental-features 'nix-command flakes' --impure --json --no-write-lock-file --file "${tmp}/check.nix")"
python3 - "$result" <<'PY'
import json, sys
raw = json.loads(sys.argv[1])
r = {}
for key, value in raw.items():
    if isinstance(value, dict):
        r.update(value)
    else:
        r[key] = value
failed = [k for k, v in r.items() if k != "manifestCount" and v is not True]
if failed:
    raise SystemExit("FAIL firewall contract: " + ", ".join(failed) + "\n" + json.dumps(r, indent=2))
print(f"PASS firewall contract (manifest rules={r['manifestCount']}, order/markings/NAT/fail-closed)")
PY
