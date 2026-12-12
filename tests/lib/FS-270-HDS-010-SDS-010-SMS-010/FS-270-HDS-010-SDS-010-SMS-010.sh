#!/usr/bin/env bash
# GAMP-ID: FS-270-HDS-010-SDS-010-SMS-010
# GAMP-SCOPE: software-module-test
#
# Renderer-side faithful, fail-closed realization of the model's core-transit
# authority. FS-310-HDS-040-SDS-010-SMS-101 makes the firewall rule set a
# canonical collection; the renderer maps it and must not rebuild it from the
# topology roles.
#
#   P1 (faithful): a canonical rule set that admits only the dedicated pair
#      realizes exactly those pairs. No rendered forward pair touches ppp0 or
#      pairs ens3 with ppp0, even though the interface topology (roles: lan
#      ens21/ens22, wan ens3/ppp0) still knows both surfaces.
#   P2 (fail-closed, all-denied core): the same canonical entry with
#      forwardPairs == [ ] realizes ZERO lan-to-wan forward pairs. The legacy
#      role-derived core-lan-to-wan fallback must not be invented.
#   SN1 (fail-closed, missing collection): the same node without a canonical
#      firewall collection still carries firewall intent, so the renderer must
#      refuse to emit a role-derived pair and name the FS-310 diagnostic.
#
# This is renderer SMT construction evidence for the realization boundary
# only; it does not re-own the CPM classification defect and does not claim
# SIT/HAT/SAT runtime acceptance.

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

nix_eval_true_or_fail "FS-270-HDS-010-SDS-010-SMS-010 renderer core-transit authority realization" \
  env REPO_ROOT="${repo_root}" \
    nix eval \
      --extra-experimental-features 'nix-command flakes' \
      --impure --expr '
        let
          repoRoot = builtins.getEnv "REPO_ROOT";
          flake = builtins.getFlake ("path:" + repoRoot);
          lib = flake.inputs.nixpkgs.lib;

          interfaces = {
            ens21 = { runtimeIfName = "ens21"; renderedIfName = "ens21"; };
            ens22 = { runtimeIfName = "ens22"; renderedIfName = "ens22"; };
            ens3 = { runtimeIfName = "ens3"; renderedIfName = "ens3"; };
            ppp0 = { runtimeIfName = "ppp0"; renderedIfName = "ppp0"; };
          };

          render = canonicalFirewallRules:
            (import (repoRoot + "/s88/ControlModule/firewall/default.nix") { inherit lib; }) {
              cpm = { };
              inherit interfaces;
              runtimeTarget = { };
              unitName = "core";
              canonicalCollections = { inherit canonicalFirewallRules; };
            };

          # The modeled authority admits the dedicated pair; the external
          # ppp0 surface is not in the collection at all.
          correctedRules = {
            target = "core";
            forwardPairs = [
              {
                iifname = "ens21";
                oifname = "ens22";
                action = "accept";
                comment = "core-transit-mesh--link::a--link::b";
              }
              {
                iifname = "ens22";
                oifname = "ens21";
                action = "accept";
                comment = "core-transit-mesh--link::b--link::a";
              }
            ];
            inputPairs = [ ];
            natInterfaces4 = [ ];
            nat6Interfaces = [ ];
            runtimeAddressSets = { };
          };

          corrected = render correctedRules;
          allDenied = render (correctedRules // { forwardPairs = [ ]; });

          lines = ruleset: lib.splitString "\n" ruleset;
          pairLines = ruleset: builtins.filter
            (line:
              lib.hasInfix "iifname" line
              && lib.hasInfix "oifname" line
              && lib.hasInfix "accept" line)
            (lines ruleset);
          noDeniedSurface = ruleset: !(builtins.any
            (line: lib.hasInfix "ppp0" line || lib.hasInfix "ens3" line)
            (lines ruleset));

          checks = {
            # P1: exactly the model-authorized pairs are realized.
            correctedRealizesExactlyCpmPairs =
              builtins.length (pairLines corrected) == 2
              && builtins.any
                (line: lib.hasInfix "iifname \"ens21\" oifname \"ens22\"" line)
                (pairLines corrected)
              && builtins.any
                (line: lib.hasInfix "iifname \"ens22\" oifname \"ens21\"" line)
                (pairLines corrected);
            # P1: the denied external surface is never realized.
            correctedNeverTouchesDeniedSurface = noDeniedSurface corrected;
            correctedKeepsCpmRelationIdentity =
              builtins.any
                (line: lib.hasInfix "core-transit-mesh--link::a--link::b" line)
                (lines corrected)
              && builtins.any
                (line: lib.hasInfix "core-transit-mesh--link::b--link::a" line)
                (lines corrected);
            # P2: all transit denied -> zero pairs, no role fallback.
            allDeniedRealizesZeroPairs = pairLines allDenied == [ ];
            allDeniedDoesNotTouchDeniedSurface = noDeniedSurface allDenied;
          };
          failed = builtins.filter (name: !checks.${name}) (builtins.attrNames checks);
        in
        if failed == [ ] then
          true
        else
          builtins.trace ("failed checks: " + builtins.concatStringsSep ", " failed) false
      '

tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
if env REPO_ROOT="${repo_root}" nix eval \
  --extra-experimental-features 'nix-command flakes' \
  --impure --expr '
    let
      repoRoot = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + repoRoot);
      lib = flake.inputs.nixpkgs.lib;
    in
    builtins.deepSeq ((import (repoRoot + "/s88/ControlModule/firewall/default.nix") { inherit lib; }) {
      cpm = { };
      interfaces = { };
      runtimeTarget = { };
      unitName = "core";
      policyModulePath = "core";
      wanIfs = [ "ens3" "ppp0" ];
      lanIfs = [ "ens21" "ens22" ];
      canonicalCollections = { };
    }) true
  ' >"${tmp}/missing.out" 2>"${tmp}/missing.err"; then
  fail "FAIL FS-270-HDS-010-SDS-010-SMS-010: a target with firewall intent but no canonicalFirewallRules rendered instead of failing closed"
fi

grep -F 'FS-310-HDS-010-SDS-010-SMS-110' "${tmp}/missing.err" >/dev/null \
  || fail "FAIL FS-270-HDS-010-SDS-010-SMS-010: the missing canonical firewall collection did not name the FS-310 fail-closed diagnostic"

echo "PASS FS-270-HDS-010-SDS-010-SMS-010: renderer faithfully realizes canonical core-transit authority and fails closed without it"
