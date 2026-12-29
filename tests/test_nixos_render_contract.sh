#!/usr/bin/env bash
# FS IDs: FS-150 FS-161 FS-168 FS-169 FS-210 FS-260 FS-310 FS-320 FS-321 FS-322 FS-770 FS-982 FS-992
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
workspace_root="$(cd "${repo_root}/.." && pwd)"
# shellcheck source=../network-labs/tests/lib/model-fixture.sh
source "${repo_root}/../network-labs/tests/lib/model-fixture.sh"

tmp="$(mktemp -d "${TMPDIR:-/var/tmp}/nixos-render-contract.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
bundle="${tmp}/bundle.json"
build_example_bundle "${workspace_root}/network-labs/examples/single-wan-uplink-static-egress" "$bundle"

mapfile -t override_flags < <(network_local_override_flags)

cat > "${tmp}/check.nix" <<'NIX'
lib: let
  repo = builtins.getEnv "RENDER_TEST_REPO";
  bundle = builtins.fromJSON (builtins.readFile (builtins.getEnv "RENDER_TEST_BUNDLE"));
  config = lib.renderer.canonical.hostConfiguration {
    inherit bundle;
    hostName = "lab-host";
  };
  projection = import (repo + "/scripts/nix/render-config-projection.nix") { inherit config; };
  invalidRejected = !(builtins.tryEval (
    builtins.deepSeq (lib.renderer.canonical.hostConfiguration {
      bundle = { kind = "network-control-plane-artifact"; };
      hostName = "lab-host";
    }) true
  )).success;
  containers = projection.containers;
  vethNetworks = builtins.filter (name: builtins.match "40-.*" name != null) projection.networkNames;
in {
  isAttrset = builtins.isAttrs config;
  invalidRejected = invalidRejected;
  warningFree = projection.warnings == [ ];
  hasContainers = 7 == builtins.length projection.containerNames;
  hasNames = builtins.elem "s-router-policy" projection.containerNames && builtins.elem "s-router-core-wan" projection.containerNames;
  hasHostNetdev = builtins.elem "10-br-uplink0" projection.netdevNames;
  hasHostNetworks = builtins.elem "30-br-uplink0" projection.networkNames;
  hasVethAttachments = builtins.length vethNetworks >= 7;
  everyContainerRendered =
    builtins.all (name: let c = containers.${name}; in builtins.elem "00-lo" c.networkNames && builtins.isString c.nft && lib != null && builtins.stringLength c.nft > 100) projection.containerNames;
  everyContainerDropsByDefault = builtins.all (name: builtins.isString containers.${name}.nft && builtins.match ".*policy drop;.*" containers.${name}.nft != null) projection.containerNames;
  everyContainerHasService = builtins.all (name: builtins.length containers.${name}.serviceNames > 0) projection.containerNames;
  hostHasNoNft = projection.nft == null || projection.nft == "";
  containerNftNonEmpty = builtins.all (name: builtins.isString containers.${name}.nft && builtins.stringLength containers.${name}.nft > 1000) projection.containerNames;
}
NIX

result="$(RENDER_TEST_REPO="$repo_root" RENDER_TEST_BUNDLE="$bundle" nix eval --extra-experimental-features 'nix-command flakes' --impure --json --no-write-lock-file "${override_flags[@]}" "path:${repo_root}#libBySystem.x86_64-linux" --apply "$(cat "${tmp}/check.nix")" 2>"${tmp}/eval.err")" || { cat "${tmp}/eval.err" >&2; exit 1; }
python3 - "$result" <<'PY'
import json, sys
r = json.loads(sys.argv[1])
failed = [k for k, v in r.items() if v is not True]
if failed:
    raise SystemExit("FAIL nixos render contract: " + ", ".join(failed) + "\n" + json.dumps(r, indent=2))
print("PASS nixos render contract (direct config attrset, 7 containers, veth attachments, firewall/NAT surfaces, fail-closed)")
PY
