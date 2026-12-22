#!/usr/bin/env bash
# FS IDs: FS-310 FS-315 FS-481
# A policy table may hold several equal-cost/weighted default routes on
# different egress carriers. systemd-networkd must receive every modeled
# carrier route; deduplicating by (destination, table) alone drops one carrier
# and pins the tenant to a single exit.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
workspace_root="$(cd "${repo_root}/.." && pwd)"
# shellcheck source=../network-labs/tests/lib/model-fixture.sh
source "${repo_root}/../network-labs/tests/lib/model-fixture.sh"

tmp="$(mktemp -d "${TMPDIR:-/var/tmp}/policy-carrier-contract.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
dual_example="${workspace_root}/network-labs/examples/dual-wan"
example="${tmp}/example"
mkdir -p "$example"
cp "${dual_example}/inventory-nixos.nix" "${example}/inventory-nixos.nix"
cp "${dual_example}/intent.nix" "${example}/intent.nix"
bundle="${tmp}/bundle.json"
build_example_bundle "$example" "$bundle"

mapfile -t override_flags < <(network_local_override_flags)
cat > "${tmp}/check.nix" <<'NIX'
lib: let
  bundle = builtins.fromJSON (builtins.readFile (builtins.getEnv "POLICY_TEST_BUNDLE"));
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
  containers = config.containers or { };
  policyName = builtins.head (builtins.filter (name: hasInfix "-policy" name) (builtins.attrNames containers));
  policy = containers.${policyName}.config;
  networks = policy.systemd.network.networks or { };
  allNetworkRoutes = builtins.concatLists (
    builtins.map (net: net.routes or [ ]) (builtins.attrValues networks)
  );
  policyDefaults = builtins.filter (
    r:
    hasInfix "-policy" (r.target or "")
    && (r.dst or null) == "0.0.0.0/0"
    && (((r.facts or { }).intent or { }).source or null) == "policy-ingress-default"
  ) (bundle.canonical.canonicalRoutes or [ ]);
  routePresent = route: builtins.any (
    n: (n.Destination or null) == route.dst
      && (n.Table or null) == (route.tableId or null)
      && (n.Gateway or null) == (route.gateway or null)
  ) allNetworkRoutes;
  tablesWithMultipleCarriers = builtins.filter (
    table:
    builtins.length (
      builtins.filter (
        r: builtins.toString (r.tableId or null) == table && (r.gateway or null) != null
      ) policyDefaults
    ) >= 2
  ) (
    builtins.attrNames (builtins.listToAttrs (
      map (r: { name = builtins.toString (r.tableId or 0); value = true; }) policyDefaults
    ))
  );
in {
  hasMultiCarrierPolicyTable = tablesWithMultipleCarriers != [ ];
  everyPolicyDefaultCarrierPreserved = builtins.length policyDefaults >= 2 && builtins.all routePresent policyDefaults;
}
NIX
result="$(POLICY_TEST_BUNDLE="$bundle" nix eval --extra-experimental-features 'nix-command flakes' --impure --json --no-write-lock-file "${override_flags[@]}" "path:${repo_root}#libBySystem.x86_64-linux" --apply "$(cat "${tmp}/check.nix")" 2>"${tmp}/err")" || { cat "${tmp}/err" >&2; exit 1; }
python3 - "$result" <<'PY'
import json, sys
r = json.loads(sys.argv[1])
failed = [k for k, v in r.items() if v is not True]
if failed:
    raise SystemExit("FAIL policy carrier contract: " + ", ".join(failed) + "\n" + json.dumps(r, indent=2))
print("PASS policy carrier contract (all multi-carrier policy defaults preserved in networkd)")
PY
