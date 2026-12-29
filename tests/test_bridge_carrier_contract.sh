#!/usr/bin/env bash
# FS IDs: FS-110 FS-169 FS-992
# Every rendered host bridge must have its own always-up dummy member. Without
# it a bridge (and its VLAN children) goes NO-CARRIER/LOWERLAYERDOWN whenever no
# physical member has carrier, taking boot/container readiness down with it.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
workspace_root="$(cd "${repo_root}/.." && pwd)"
# shellcheck source=../network-labs/tests/lib/model-fixture.sh
source "${repo_root}/../network-labs/tests/lib/model-fixture.sh"

tmp="$(mktemp -d "${TMPDIR:-/var/tmp}/bridge-carrier-contract.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
bundle="${tmp}/bundle.json"
build_example_bundle "${workspace_root}/network-labs/examples/single-wan-uplink-static-egress" "$bundle"

mapfile -t override_flags < <(network_local_override_flags)

cat > "${tmp}/check.nix" <<'NIX'
lib: let
  bundle = builtins.fromJSON (builtins.readFile (builtins.getEnv "BRIDGE_TEST_BUNDLE"));
  config = lib.renderer.canonical.hostConfiguration {
    inherit bundle;
    hostName = "lab-host";
  };
  netdevs = config.systemd.network.netdevs or { };
  networks = config.systemd.network.networks or { };
  kindOf = nd: (nd.netdevConfig or { }).Kind or null;
  nameOf = key: (netdevs.${key}.netdevConfig or { }).Name or key;
  bridgeKeys = builtins.filter (key: kindOf netdevs.${key} == "bridge") (builtins.attrNames netdevs);
  bridgeNames = map nameOf bridgeKeys;
  dummyKeys = builtins.filter (key: kindOf netdevs.${key} == "dummy") (builtins.attrNames netdevs);
  dummyEntries = map (key: {
    key = key;
    name = nameOf key;
    networks = builtins.filter (
      nKey:
      ((networks.${nKey}.matchConfig or { }).Name or null) == nameOf key
    ) (builtins.attrNames networks);
  }) dummyKeys;
  dummyForBridge = bridgeName:
    builtins.filter (
      entry:
      builtins.any (
        nKey: ((networks.${nKey}.networkConfig or { }).Bridge or null) == bridgeName
      ) entry.networks
    ) dummyEntries;
  validMember = bridgeName:
    let
      members = dummyForBridge bridgeName;
    in
    builtins.length members == 1
    && builtins.length (
      builtins.filter (
        entry:
        let
          nws = map (nKey: networks.${nKey}) entry.networks;
        in
        builtins.stringLength entry.name <= 15
        && builtins.length nws == 1
        && (((builtins.head nws).linkConfig or { }).ActivationPolicy or null) == "always-up"
        && (((builtins.head nws).networkConfig or { }).ConfigureWithoutCarrier or null) == true
      ) members
    ) == 1;
  dummyNames = map (entry: entry.name) dummyEntries;
  uniqueDummyNames = builtins.length dummyNames == builtins.length (
    builtins.attrNames (builtins.listToAttrs (map (name: { inherit name; value = true; }) dummyNames))
  );
  everyBridgeMember = builtins.all validMember bridgeNames;
  bridgeNetworksConfigured = builtins.all (
    bridgeName:
    let
      matches = builtins.filter (
        key: ((networks.${key}.matchConfig or { }).Name or null) == bridgeName
      ) (builtins.attrNames networks);
    in
    builtins.length matches >= 1
    && builtins.all (
      key:
      ((networks.${key}.linkConfig or { }).ActivationPolicy or null) == "always-up"
      && ((networks.${key}.networkConfig or { }).ConfigureWithoutCarrier or null) == true
    ) matches
  ) bridgeNames;
in {
  hasBridges = builtins.length bridgeNames > 0;
  dummyCountMatchesBridges = builtins.length dummyKeys == builtins.length bridgeNames;
  uniqueDummyNames = uniqueDummyNames;
  everyBridgeHasAlwaysUpMember = everyBridgeMember;
  bridgeNetworksConfigured = bridgeNetworksConfigured;
}
NIX

result="$(BRIDGE_TEST_BUNDLE="$bundle" nix eval --extra-experimental-features 'nix-command flakes' --impure --json --no-write-lock-file "${override_flags[@]}" "path:${repo_root}#libBySystem.x86_64-linux" --apply "$(cat "${tmp}/check.nix")" 2>"${tmp}/eval.err")" || { cat "${tmp}/eval.err" >&2; exit 1; }
python3 - "$result" <<'PY'
import json, sys
r = json.loads(sys.argv[1])
failed = [k for k, v in r.items() if v is not True]
if failed:
    raise SystemExit("FAIL bridge carrier contract: " + ", ".join(failed) + "\n" + json.dumps(r, indent=2))
print("PASS bridge carrier contract (every rendered host bridge has a unique <=15-char always-up dummy member and carrier-independent network config)")
PY
