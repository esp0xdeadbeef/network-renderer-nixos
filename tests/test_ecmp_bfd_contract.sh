#!/usr/bin/env bash
# FS IDs: FS-169 FS-310 FS-315 FS-481 FS-483
# Multi-exit ECMP/liveness regression: canonical multipath defaults are owned by
# FRR/bfdd, not duplicated into networkd; BFD peers and BFD-gated static routes
# are rendered at the selector, policy ECMP defaults are FRR-owned without BFD,
# and the multipath sysctls are set.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
workspace_root="$(cd "${repo_root}/.." && pwd)"
# shellcheck source=../network-labs/tests/lib/model-fixture.sh
source "${repo_root}/../network-labs/tests/lib/model-fixture.sh"

tmp="$(mktemp -d "${TMPDIR:-/var/tmp}/ecmp-bfd-contract.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
dual_example="${workspace_root}/network-labs/examples/dual-wan"
example="${tmp}/example"
mkdir -p "$example"
cp "${dual_example}/inventory-nixos.nix" "${example}/inventory-nixos.nix"
cat > "${example}/intent.nix" <<NIX
let
  base = (import ${dual_example}/intent.nix).esp0xdeadbeef.site-a;
  withBehaviors = name:
    base.topology.nodes.\${name} // {
      behaviors = [ "liveness" "equal-cost-multipath" ];
    };
in
{
  esp0xdeadbeef.site-a = base // {
    communicationContract = base.communicationContract // {
      trafficTypes = base.communicationContract.trafficTypes ++ [
        {
          name = "bfd";
          match = [ { proto = "udp"; dports = [ 3784 ]; family = "any"; } ];
        }
      ];
    };
    topology = base.topology // {
      nodes = base.topology.nodes // {
        s-router-access-adm = withBehaviors "s-router-access-adm";
        s-router-access-mgmt = withBehaviors "s-router-access-mgmt";
      };
    };
  };
}
NIX
bundle="${tmp}/bundle.json"
build_example_bundle "$example" "$bundle"

mapfile -t override_flags < <(network_local_override_flags)
cat > "${tmp}/check.nix" <<'NIX'
lib: let
  repo = builtins.getEnv "ECMP_TEST_REPO";
  bundle = builtins.fromJSON (builtins.readFile (builtins.getEnv "ECMP_TEST_BUNDLE"));
  config = lib.renderer.canonical.hostConfiguration {
    inherit bundle;
    hostName = "lab-host";
  };
  hasInfix = needle: text:
    let
      escaped = builtins.replaceStrings
        [ "." "+" "*" "?" "(" ")" "[" "]" "{" "}" "^" "$" "|" "\\" ]
        [ "\\." "\\+" "\\*" "\\?" "\\(" "\\)" "\\[" "\\]" "\\{" "\\}" "\\^" "\\$" "\\|" "\\\\" ]
        needle;
    in
    builtins.length (builtins.split escaped text) > 1;
  hasPrefix = prefix: text:
    builtins.substring 0 (builtins.stringLength prefix) text == prefix;
  linesOf = text:
    if builtins.isString text
    then builtins.filter builtins.isString (builtins.split "\n" text)
    else [ ];
  lineMatches = needle: text:
    builtins.filter (line: hasInfix needle line) (linesOf text);
  containers = config.containers or { };
  names = builtins.attrNames containers;
  selName = builtins.head (builtins.filter (name: hasInfix "-upstream-selector" name) names);
  policyName = builtins.head (builtins.filter (name: hasInfix "-policy" name) names);
  sel = containers.${selName}.config;
  policy = containers.${policyName}.config;
  selFrr = sel.services.frr.config or "";
  policyFrr = policy.services.frr.config or "";
  selFrrPostStart = sel.systemd.services.frr.postStart or "";
  policyFrrPostStart = policy.systemd.services.frr.postStart or "";
  selNetworks = sel.systemd.network.networks or { };
  policyNetworks = policy.systemd.network.networks or { };
  allRoutes = networks:
    builtins.concatLists (builtins.map (net: net.routes or [ ]) (builtins.attrValues networks));
  defaults = routes:
    builtins.filter (route: (route.Destination or null) == "0.0.0.0/0" || (route.Destination or null) == "::/0") routes;
  selLivenessRoutes = lineMatches " bfd" selFrr;
  selPeerLines = builtins.filter (line: hasPrefix "peer " line) (linesOf selFrr);
  policyDefaultLines = builtins.filter (line: hasInfix "route 0.0.0.0/0" line) (linesOf policyFrr);
  policyPeerLines = builtins.filter (line: hasPrefix "peer " line) (linesOf policyFrr);
  selDefaultsInNetworkd = defaults (allRoutes selNetworks);
  policyDefaultsInNetworkd = defaults (allRoutes policyNetworks);
  selUnmanaged = sel.networking.networkmanager.unmanaged or [ ];
  networkRuntimeName = key:
    let m = builtins.match "10-(.*)" key; in if m == null then key else builtins.head m;
  selNetworkdNonLoopback = builtins.map networkRuntimeName (
    builtins.filter (key: key != "00-lo") (builtins.attrNames selNetworks)
  );
  selP2pUnmanaged = builtins.all (
    name: builtins.elem "interface-name:${name}" selUnmanaged
  ) selNetworkdNonLoopback;
  canonicalRoutes = bundle.canonical.canonicalRoutes or [ ];
  policyEcmpRoutes = builtins.filter (
    r:
    hasInfix "-s-router-policy" (r.target or "")
    && builtins.isAttrs (r.facts.multipath or null)
  ) canonicalRoutes;
  policyEcmpTables = builtins.attrNames (
    builtins.listToAttrs (map (r: { name = builtins.toString (r.tableId or 0); value = true; }) policyEcmpRoutes)
  );
  policyNetworkdDefaultsInEcmpTable = builtins.filter (
    route: builtins.elem (builtins.toString (route.Table or 0)) policyEcmpTables
  ) policyDefaultsInNetworkd;
  frrPostStartWaitsAndReapplies = script:
    hasInfix "/run/frr/$daemon.vty" script
    && hasInfix "for daemon in mgmtd zebra staticd bfdd" script
    && hasInfix "/bin/vtysh -b" script
    && hasInfix "show bfd peers brief" script;
in {
  selectorContainer = selName == "s-router-upstream-selector";
  policyContainer = policyName == "s-router-policy";
  selectorBfdPeers = builtins.length selPeerLines >= 2 && hasInfix "profile fast" selFrr;
  selectorFrrConfigReconcile =
    frrPostStartWaitsAndReapplies selFrrPostStart
    && hasInfix "expected_peer_count=2" selFrrPostStart;
  policyFrrConfigReconcile =
    frrPostStartWaitsAndReapplies policyFrrPostStart
    && hasInfix "expected_peer_count=0" policyFrrPostStart;
  selectorBfdStaticRoutes =
    builtins.length selLivenessRoutes >= 2
    && builtins.any (line: hasInfix "table " line) selLivenessRoutes;
  selectorNetworkdDoesNotOwnBfdDefaults = selDefaultsInNetworkd == [ ];
  multipathSysctls =
    (sel.boot.kernel.sysctl."net.ipv4.fib_multipath_hash_policy" or null) == 1
    && (sel.boot.kernel.sysctl."net.ipv4.fib_multipath_use_neigh" or null) == 1
    && (sel.boot.kernel.sysctl."net.ipv6.fib_multipath_hash_policy" or null) == 1;
  policyFrrOwnsEcmp =
    builtins.length policyEcmpTables >= 2
    && builtins.length policyDefaultLines >= 2
    && builtins.all (
      table: builtins.any (line: hasInfix "table ${table}" line) policyDefaultLines
    ) policyEcmpTables;
  policyEcmpNotBfdGated = policyPeerLines == [ ] && !(builtins.any (line: hasInfix " bfd" line) policyDefaultLines);
  policyNetworkdDoesNotOwnEcmp = policyNetworkdDefaultsInEcmpTable == [ ];
  selectorP2pInterfacesUnmanaged = selP2pUnmanaged && selNetworkdNonLoopback != [ ];
  selectorArpIsolation =
    let
      arpService = sel.systemd.services.s88-arp-isolation or { };
      arpScript = arpService.script or "";
    in
    selNetworkdNonLoopback != [ ]
    && hasInfix "/proc/sys/net/ipv4/conf/" arpScript
    && hasInfix "arp_ignore" arpScript
    && hasInfix "arp_announce" arpScript
    && builtins.all (name: hasInfix name arpScript) selNetworkdNonLoopback;
}
NIX

result="$(ECMP_TEST_REPO="$repo_root" ECMP_TEST_BUNDLE="$bundle" nix eval --extra-experimental-features 'nix-command flakes' --impure --json --no-write-lock-file "${override_flags[@]}" "path:${repo_root}#libBySystem.x86_64-linux" --apply "$(cat "${tmp}/check.nix")" 2>"${tmp}/eval.err")" || { cat "${tmp}/eval.err" >&2; exit 1; }
python3 - "$result" <<'PY'
import json, sys
r = json.loads(sys.argv[1])
failed = [k for k, v in r.items() if v is not True]
if failed:
    raise SystemExit("FAIL ecmp/bfd contract: " + ", ".join(failed) + "\n" + json.dumps(r, indent=2))
print("PASS ecmp/bfd contract (FRR BFD peers + gated static routes, networkd does not duplicate, FRR policy ECMP, multipath sysctls)")
PY
