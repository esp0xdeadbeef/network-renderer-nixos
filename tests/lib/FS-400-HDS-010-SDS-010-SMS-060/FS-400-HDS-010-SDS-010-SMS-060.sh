#!/usr/bin/env bash
set -euo pipefail
# GAMP-ID: FS-400-HDS-010-SDS-010-SMS-060
# LAB-SMT-ID: LAB-SMT-019
# LAB-SMT-SCOPE: examples-only; see network-labs/tests/SMT.md

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

example_root="$(flake_input_path network-labs)/examples/single-wan"
intent_path="${example_root}/intent.nix"
inventory_path="${example_root}/inventory-clab.nix"

result_json="$(mktemp)"
eval_stderr="$(mktemp)"
rules_file="$(mktemp)"
trap 'rm -f "${result_json}" "${eval_stderr}" "${rules_file}"' EXIT

nix_eval_json_or_fail \
  core-ipv6-nat-rendering \
  "${result_json}" \
  "${eval_stderr}" \
  env REPO_ROOT="${repo_root}" \
    INTENT_PATH="${intent_path}" \
    INVENTORY_PATH="${inventory_path}" \
    CPM_INPUT_PATH="${NETWORK_INPUT_PATH_NETWORK_CONTROL_PLANE_MODEL:-}" \
    nix eval \
    --extra-experimental-features 'nix-command flakes' \
    --impure --json --expr '
      let
        flake = builtins.getFlake ("path:" + builtins.getEnv "REPO_ROOT");
        lib = flake.inputs.nixpkgs.lib;
        system = "x86_64-linux";
        cpmInputPath = builtins.getEnv "CPM_INPUT_PATH";
        cpmInput =
          if cpmInputPath != "" then
            builtins.getFlake ("path:" + cpmInputPath)
          else
            flake.inputs.network-control-plane-model;
        rendererApi = import ./s88/Enterprise/default.nix {
          inherit lib;
          repoRoot = ./.;
          flakeInputs = flake.inputs // { network-control-plane-model = cpmInput; };
        };
        hostBuild = import (builtins.getEnv "REPO_ROOT" + "/tests/nix/helpers/build-host-from-paths.nix") {
          selector = "lab-host";
          inherit system;
        };
        builtContainers = import (builtins.getEnv "REPO_ROOT" + "/tests/nix/helpers/build-containers-from-paths.nix") {
          boxName = "lab-host";
          inherit system;
        };
        cfg = (lib.nixosSystem {
          inherit system;
          modules = [ builtContainers."s-router-core-wan".config ];
        }).config;
      in {
        rules = cfg.networking.nftables.ruleset;
        coreNatIntent =
          hostBuild.controlPlaneOut.control_plane_model.data.esp0xdeadbeef."site-a"
            .runtimeTargets."esp0xdeadbeef-site-a-s-router-core-wan".natIntent;
      }
    '

_jq -r '.rules' "${result_json}" >"${rules_file}"

if ! rg -q 'table ip nat' "${rules_file}" || ! rg -q 'oifname "[^"]+" ip saddr .*10\.20\.10\.0/24.*masquerade' "${rules_file}"; then
  echo "FAIL core-ipv6-nat-rendering: expected source-scoped IPv4 NAT on the inventory-derived rendered WAN interface" >&2
  rg 'table ip|table ip6|postrouting|masquerade' "${rules_file}" >&2 || true
  exit 1
fi

nat6_expected="$(_jq -r '.coreNatIntent.families.ipv6 // false' "${result_json}")"
if [[ "${nat6_expected}" == "true" ]]; then
  if ! rg -q 'table ip6 nat' "${rules_file}" || ! rg -q 'oifname "[^"]+"( ip6 saddr .*)? masquerade' "${rules_file}"; then
    echo "FAIL core-ipv6-nat-rendering: expected IPv6 NAT on the inventory-derived rendered WAN interface when CPM natIntent.families.ipv6 is true" >&2
    rg 'table ip|table ip6|postrouting|masquerade' "${rules_file}" >&2 || true
    exit 1
  fi
else
  if rg -q 'oifname "[^"]+" ip6 saddr .*masquerade|oifname "[^"]+" masquerade' "${rules_file}"; then
    echo "FAIL core-ipv6-nat-rendering: CPM disabled IPv6 NAT but renderer emitted WAN masquerade" >&2
    rg 'table ip|table ip6|postrouting|masquerade' "${rules_file}" >&2 || true
    exit 1
  fi
fi

scoped_rules="$(
  nix eval --raw --extra-experimental-features 'nix-command flakes' --impure --expr '
    let
      flake = builtins.getFlake ("path:" + toString ./.);
      renderRuleset = import ./s88/ControlModule/firewall/emission/render-ruleset.nix {
        lib = flake.inputs.nixpkgs.lib;
      };
    in
      renderRuleset {
        nat6Interfaces = [ "eth0" ];
        nat6SourcePrefixes = [ "fd42:dead:feed:10::/64" ];
      }
  '
)"

scoped_v4_rules="$(
  nix eval --raw --extra-experimental-features 'nix-command flakes' --impure --expr '
    let
      flake = builtins.getFlake ("path:" + toString ./.);
      renderRuleset = import ./s88/ControlModule/firewall/emission/render-ruleset.nix {
        lib = flake.inputs.nixpkgs.lib;
      };
    in
      renderRuleset {
        natInterfaces = [ "eth0" ];
        nat4SourcePrefixes = [ "10.20.10.0/24" ];
      }
  '
)"

if ! grep -Fq 'oifname "eth0" ip saddr 10.20.10.0/24 masquerade' <<<"${scoped_v4_rules}"; then
  echo "FAIL core-ipv6-nat-rendering: explicit IPv4 NAT source prefixes must scope NAT44" >&2
  printf "%s\n" "${scoped_v4_rules}" >&2
  exit 1
fi

if grep -Fq 'oifname "eth0" masquerade' <<<"${scoped_v4_rules}"; then
  echo "FAIL core-ipv6-nat-rendering: source-scoped NAT44 must not also emit unscoped masquerade" >&2
  printf "%s\n" "${scoped_v4_rules}" >&2
  exit 1
fi

if ! grep -Fq 'oifname "eth0" ip6 saddr fd42:dead:feed:10::/64 masquerade' <<<"${scoped_rules}"; then
  echo "FAIL core-ipv6-nat-rendering: explicit IPv6 NAT source prefixes must scope NAT66" >&2
  printf "%s\n" "${scoped_rules}" >&2
  exit 1
fi

if grep -Fq 'oifname "eth0" masquerade' <<<"${scoped_rules}"; then
  echo "FAIL core-ipv6-nat-rendering: source-scoped NAT66 must not also emit unscoped masquerade" >&2
  rg 'table ip|table ip6|postrouting|masquerade' "${rules_file}" >&2 || true
  exit 1
fi

canonical_rules="$(
  REPO_ROOT="${repo_root}" nix eval --impure --raw --expr '
    let
      repoRoot = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + repoRoot);
      lib = flake.inputs.nixpkgs.lib;
      interfaces = {
        wan = {
          renderedIfName = "isp-a";
          containerInterfaceName = "isp-a";
          sourceKind = "wan";
        };
        tenant = {
          renderedIfName = "tenant-client";
          containerInterfaceName = "tenant-client";
          sourceKind = "tenant";
        };
      };
      canonicalFirewallRules = {
        forwardPairs = [ ];
        inputPairs = [ ];
        natInterfaces4 = [ ];
        nat6Interfaces = [ "wan" ];
        nat6SourcePrefixes = [ "fd42:dead:beef:20::/64" ];
        runtimeAddressSets = { };
      };
    in
    (import (repoRoot + "/s88/ControlModule/firewall/default.nix") { inherit lib; }) {
      cpm = { };
      inherit interfaces;
      runtimeTarget = { };
      unitName = "s-router-core-wan";
      canonicalCollections = { inherit canonicalFirewallRules; };
    }
  '
)"

if ! grep -Fq 'oifname "isp-a" ip6 saddr fd42:dead:beef:20::/64 masquerade' <<<"${canonical_rules}"; then
  echo "FAIL core-ipv6-nat-rendering: family-specific NAT66 intent must render source-scoped IPv6 masquerade from canonicalFirewallRules" >&2
  printf '%s\n' "${canonical_rules}" >&2
  exit 1
fi

if grep -Fq 'oifname "isp-a" masquerade' <<<"${canonical_rules}"; then
  echo "FAIL core-ipv6-nat-rendering: source-scoped NAT66 must not also emit unscoped masquerade" >&2
  printf '%s\n' "${canonical_rules}" >&2
  exit 1
fi

disabled_rules="$(
  REPO_ROOT="${repo_root}" nix eval --impure --raw --expr '
    let
      repoRoot = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + repoRoot);
      lib = flake.inputs.nixpkgs.lib;
      interfaces = {
        wan = {
          renderedIfName = "isp-a";
          containerInterfaceName = "isp-a";
          sourceKind = "wan";
        };
      };
      canonicalFirewallRules = {
        forwardPairs = [ ];
        inputPairs = [ ];
        natInterfaces4 = [ ];
        nat6Interfaces = [ ];
        nat6SourcePrefixes = [ ];
        runtimeAddressSets = { };
      };
    in
    (import (repoRoot + "/s88/ControlModule/firewall/default.nix") { inherit lib; }) {
      cpm = { };
      inherit interfaces;
      runtimeTarget = { };
      unitName = "s-router-core-wan";
      canonicalCollections = { inherit canonicalFirewallRules; };
    }
  '
)"

if grep -qE 'table ip6 nat|ip6 .*masquerade' <<<"${disabled_rules}"; then
  echo "FAIL core-ipv6-nat-rendering: CPM disabled IPv6 NAT but renderer emitted WAN masquerade" >&2
  printf '%s\n' "${disabled_rules}" >&2
  exit 1
fi

pass "core-ipv6-nat-rendering"
