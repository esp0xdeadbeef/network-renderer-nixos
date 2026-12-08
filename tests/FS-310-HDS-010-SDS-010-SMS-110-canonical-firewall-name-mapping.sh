#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-010-SDS-010-SMS-110
# GAMP-SCOPE: construction-test
#
# THE CANONICAL FIREWALL SLICE NAMES THE INTERFACE; THE EMITTER SPELLS THE
# NAME THE TARGET REALIZED.
#
# `canonicalFirewallRules` states its pairs in the model's vocabulary: the
# `iifname`/`oifname` of a forward pair and the masquerade surfaces of a NAT
# record are the model's runtime names (`runtimeIfName` / `renderedIfName`).
# The name the target carries may differ, because FS-320 lets the renderer emit
# a deterministic valid runtime name when the platform cannot carry the desired
# one. The neon site measures the case: the tenant surface wants `clients`, a
# radvd grammar keyword, so the container realizes `clie`.
#
# Measured defect before this mapping existed (s-router-neon-new,
# `containers.access-clients.config.networking.nftables.ruleset`):
#
#   iifname "clients" oifname "access-clients" ... accept
#     comment "selector-handoff-forward--access-clients--..."
#
# The interface is named `clie`, so that rule never matched and the tenant's
# fabric path was silently dropped -- the eval was green while the rendered
# network was wrong. The forwarding-intent pair lookup always translated these
# names; the canonical slice reaches the emitter as data and bypassed it.
#
# Evidence boundary: construction. Module evaluation only, no build.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
out="$(mktemp)"
trap 'rm -f "${out}"' EXIT

fail() {
  echo "FAIL FS-310-HDS-010-SDS-010-SMS-110-canonical-firewall-name-mapping: $*" >&2
  exit 1
}

REPO_ROOT="${repo_root}" nix eval --impure --raw --expr '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;
    interfaces = {
      "tenant-neon-clients" = {
        renderedIfName = "clients";
        containerInterfaceName = "clie";
        sourceKind = "tenant";
      };
      "p2p-access-clients-downstream-selector" = {
        renderedIfName = "access-clients";
        containerInterfaceName = "access-clients";
        sourceKind = "p2p";
      };
    };
  in
  (import (repoRoot + "/s88/ControlModule/firewall/default.nix") { inherit lib; }) {
    cpm = { };
    inherit interfaces;
    runtimeTarget = { };
    unitName = "access-clients";
    canonicalCollections = {
      canonicalFirewallRules = {
        target = "esp0xdeadbeef-neon-access-clients";
        forwardPairs = [
          {
            iifname = "clients";
            oifname = "access-clients";
            action = "accept";
            comment = "selector-handoff-forward";
          }
        ];
        inputPairs = [
          {
            iifname = "clients";
            action = "accept";
            comment = "allow-clients-dns";
          }
        ];
        natInterfaces4 = [ "clients" ];
        nat6Interfaces = [ ];
        runtimeAddressSets = { };
      };
    };
  }
' >"${out}" || fail "could not evaluate the canonical firewall slice"

ruleset="$(cat "${out}")"

grep -qF 'iifname "clie" oifname "access-clients" accept comment "selector-handoff-forward"' <<<"${ruleset}" ||
  fail "the forward pair does not name the realized ingress 'clie'"
grep -qF 'iifname "clie" accept comment "allow-clients-dns"' <<<"${ruleset}" ||
  fail "the input pair does not name the realized ingress 'clie'"
grep -qF 'oifname "clie" masquerade' <<<"${ruleset}" ||
  fail "the NAT masquerade surface does not name the realized egress 'clie'"

# The model's desired name must not survive anywhere in the emitted text: a rule
# naming an interface the target does not have is a rule that never matches.
if grep -qE 'iifname "clients"|oifname "clients"' <<<"${ruleset}"; then
  echo "  rendered ruleset:" >&2
  sed 's/^/    /' <<<"${ruleset}" >&2
  fail "the emitted ruleset still names the unrealized interface 'clients'"
fi

# An interface the target does not have stays a diagnostic, not an emitted rule.
negative_out="$(mktemp)"
trap 'rm -f "${out}" "${negative_out}"' EXIT
if REPO_ROOT="${repo_root}" nix eval --impure --raw --expr '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;
    interfaces = {
      "tenant-neon-clients" = {
        renderedIfName = "clients";
        containerInterfaceName = "clie";
        sourceKind = "tenant";
      };
    };
  in
  (import (repoRoot + "/s88/ControlModule/firewall/default.nix") { inherit lib; }) {
    cpm = { };
    inherit interfaces;
    runtimeTarget = { };
    unitName = "access-clients";
    canonicalCollections = {
      canonicalFirewallRules = {
        forwardPairs = [
          { iifname = "eth9"; oifname = "clie"; action = "accept"; }
        ];
        inputPairs = [ ];
        natInterfaces4 = [ ];
        nat6Interfaces = [ ];
        runtimeAddressSets = { };
      };
    };
  }
' >"${negative_out}" 2>&1; then
  echo "  nested eval output: $(cat "${negative_out}")" >&2
  fail "a pair naming an interface the target does not have rendered instead of failing closed"
fi
grep -q "eth9" "${negative_out}" ||
  fail "the unresolved-interface failure does not name the token it could not resolve"

echo "PASS FS-310-HDS-010-SDS-010-SMS-110-canonical-firewall-name-mapping"
