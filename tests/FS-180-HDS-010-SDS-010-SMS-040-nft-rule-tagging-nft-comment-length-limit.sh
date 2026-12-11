#!/usr/bin/env bash
# GAMP-ID: FS-180-HDS-010-SDS-010-SMS-040
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() {
  echo "FAIL nft-comment-length-limit: $*" >&2
  exit 1
}

long_comment='core-transit-mesh--link::esp0xdeadbeef.site-a::p2p-nixos-core-testnet-routed-isp-nixos-upstream-selector--pppoe-session::esp0xdeadbeef-site-a-nixos-core-testnet-routed-isp::ppp1'
(( ${#long_comment} > 128 )) || fail "fixture comment is not longer than nft limit"

rules="$(
  REPO_ROOT="${repo_root}" LONG_COMMENT="${long_comment}" nix eval --impure --raw --expr '
    let
      repoRoot = builtins.getEnv "REPO_ROOT";
      longComment = builtins.getEnv "LONG_COMMENT";
      flake = builtins.getFlake ("path:" + repoRoot);
      lib = flake.inputs.nixpkgs.lib;
      render = import (repoRoot + "/s88/ControlModule/firewall/default.nix") { inherit lib; };
    in
      render {
        cpm = { };
        interfaces = {
          ens21 = {
            renderedIfName = "ens21";
            containerInterfaceName = "ens21";
            sourceKind = "p2p";
          };
          ppp1 = {
            renderedIfName = "ppp1";
            containerInterfaceName = "ppp1";
            sourceKind = "wan";
          };
        };
        runtimeTarget = { target = "fixture-target"; };
        unitName = "fixture";
        canonicalCollections = {
          canonicalFirewallRules = {
            target = "fixture-target";
            forwardPairs = [
              {
                iifname = "ens21";
                oifname = "ppp1";
                action = "accept";
                comment = longComment;
              }
            ];
            inputPairs = [
              {
                iifname = "ens21";
                action = "accept";
                comment = longComment;
              }
            ];
            natInterfaces4 = [ ];
            nat6Interfaces = [ ];
            runtimeAddressSets = { };
          };
        };
      }
  '
)"


if grep -F -- "${long_comment}" <<<"${rules}" >/dev/null; then
  fail "rendered nft rules still contain the overlong source comment"
fi

comment_count=0
while IFS= read -r token; do
  value="${token#comment \"}"
  value="${value%\"}"
  comment_count=$((comment_count + 1))
  if (( ${#value} > 128 )); then
    fail "rendered nft comment exceeds 128 chars (${#value}): ${value}"
  fi
done < <(grep -o 'comment "[^"]*"' <<<"${rules}")

(( comment_count >= 2 )) || fail "expected comments from both nft emitters"

echo "PASS nft-comment-length-limit"
