#!/usr/bin/env bash
# GAMP-ID: RTM-GUARD-NIXOS-FS-310-HDS-010-SDS-010-SMS-130-FORWARDING-SYSCTL-SINGLE-WRITER-EXPLICIT-FORWARDING-SUPPRESSES-RELATION-FALLBACK-001
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${repo_root}/tests/lib/test-common.sh"

example_root="${repo_root}/tests/fixtures/s-router-overlay-dns-lane-policy"

nix_eval_true_or_fail "explicit-forwarding-suppresses-relation-fallback" env REPO_ROOT="${repo_root}" \
INTENT_PATH="${example_root}/intent.nix" \
INVENTORY_PATH="${example_root}/inventory-nixos.nix" \
  nix eval \
    --extra-experimental-features 'nix-command flakes' \
    --impure --expr '
      let
        flake = builtins.getFlake ("path:" + builtins.getEnv "REPO_ROOT");
        system = "x86_64-linux";
        builtB = import (builtins.getEnv "REPO_ROOT" + "/tests/nix/build-containers-from-paths.nix") {
          boxName = "s-router-test";
          inherit system;
        };
        builtC = import (builtins.getEnv "REPO_ROOT" + "/tests/nix/build-containers-from-paths.nix") {
          boxName = "s-router-hetzner-anywhere";
          inherit system;
        };
        evalContainer = container:
          (flake.inputs.nixpkgs.lib.nixosSystem {
            inherit system;
            modules = [ container.config ];
          }).config;
        has = flake.inputs.nixpkgs.lib.hasInfix;
        branchRules = (evalContainer builtB."b-router-upstream-selector").networking.nftables.ruleset;
        hetznerRules = (evalContainer builtC."c-router-upstream-selector").networking.nftables.ruleset;
      in
        has "iifname \"core-isp\" oifname \"policy-branch\" ct state established,related accept" branchRules
        && has "iifname \"core-nebula\" oifname \"pol-branch-ew\" ip saddr" branchRules
        && has "iifname \"core\" oifname \"pol-client-wan\" ct state established,related accept" hetznerRules
        && has "iifname \"core-nebula\" oifname \"pol-client-ew\" ip saddr" hetznerRules
        && !(has "iifname \"core-nebula\" oifname \"policy-branch\" accept" branchRules)
        && !(has "iifname \"core-nebula\" oifname \"pol-client-wan\" accept" hetznerRules)
    '

echo "PASS explicit-forwarding-suppresses-relation-fallback"
