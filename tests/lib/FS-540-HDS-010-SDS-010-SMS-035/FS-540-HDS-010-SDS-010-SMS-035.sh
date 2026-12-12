#!/usr/bin/env bash
# GAMP-ID: FS-540-HDS-010-SDS-010-SMS-035
# GAMP-SCOPE: software-module-test
# Construction test for renderer DNS nft materialization
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

failures=0

fail() {
  echo "FAIL $*" >&2
  failures=$((failures + 1))
}

pass() {
  echo "  ✓ $*"
}

run_nix_expr() {
  local label="$1"
  local expr="$2"
  local stderr_file="$3"

  if env REPO_ROOT="${repo_root}" nix eval \
    --extra-experimental-features 'nix-command flakes' \
    --impure \
    --expr "${expr}" \
    >"${tmp}/stdout" \
    2>"${stderr_file}"; then
    return 0
  else
    return 1
  fi
}

echo "=== SMT: FS-540-HDS-010-SDS-010-SMS-035 renderer DNS nft materialization ==="
echo ""

# ─────────────────────────────────────────────────────────────────────
# Test 1 (AP-1, AP-3): Canonical DNS policy pairs materialize as nft
# rules with relation identity, accept/drop verdicts, protocol and port,
# and the modelled interface pair.
# ─────────────────────────────────────────────────────────────────────
echo "Test 1: Canonical DNS policy pairs → nft rules with relation ID comments"

stderr1="${tmp}/test1.err"

if run_nix_expr "dns-canonical-nft-comments" '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;

    canonicalFirewallRules = {
      target = "dns-test";
      forwardPairs = [
        {
          iifname = "if-tenant-a";
          oifname = "if-resolver";
          action = "accept";
          comment = "allow-tenant-a-dns-to-resolver";
          matches = [
            { proto = "udp"; dports = [ 53 ]; }
            { proto = "tcp"; dports = [ 53 ]; }
          ];
        }
        {
          iifname = "if-tenant-b";
          oifname = "if-resolver";
          action = "drop";
          comment = "deny-tenant-b-dns-direct";
          matches = [
            { proto = "udp"; dports = [ 53 ]; }
            { proto = "tcp"; dports = [ 53 ]; }
          ];
        }
      ];
      inputPairs = [
        {
          iifname = "if-tenant-a";
          action = "accept";
          comment = "allow-tenant-a-dns-listener";
          matches = [ { proto = "udp"; dports = [ 53 ]; } ];
        }
      ];
      natInterfaces4 = [ ];
      nat6Interfaces = [ ];
      runtimeAddressSets = { };
    };

    ruleset = (import (repoRoot + "/s88/ControlModule/firewall/default.nix") { inherit lib; }) {
      cpm = { };
      interfaces = {
        "if-tenant-a" = { renderedIfName = "if-tenant-a"; sourceKind = "tenant"; };
        "if-tenant-b" = { renderedIfName = "if-tenant-b"; sourceKind = "tenant"; };
        "if-resolver" = { renderedIfName = "if-resolver"; sourceKind = "p2p"; };
      };
      runtimeTarget = { };
      unitName = "dns-test";
      canonicalCollections = { inherit canonicalFirewallRules; };
    };

    lines = lib.splitString "\n" ruleset;
    hasLine =
      fragments:
      builtins.any
        (line: builtins.all (fragment: lib.hasInfix fragment line) fragments)
        lines;

    hasAllowComment = hasLine [ "comment \"allow-tenant-a-dns-to-resolver\"" ];
    hasDenyComment = hasLine [ "comment \"deny-tenant-b-dns-direct\"" ];
    hasAcceptAction = hasLine [ "comment \"allow-tenant-a-dns-to-resolver\"" "accept" ];
    hasDenyDrop = hasLine [ "comment \"deny-tenant-b-dns-direct\"" "drop" ];
    hasUdpRule = hasLine [ "comment \"allow-tenant-a-dns-to-resolver\"" "udp dport { 53 }" ];
    hasTcpRule = hasLine [ "comment \"allow-tenant-a-dns-to-resolver\"" "tcp dport { 53 }" ];
    hasCorrectInterfaces =
      hasLine [ "iifname \"if-tenant-a\"" "oifname \"if-resolver\"" "comment \"allow-tenant-a-dns-to-resolver\"" ];
    hasInputRule =
      hasLine [ "iifname \"if-tenant-a\"" "udp dport { 53 }" "accept" "comment \"allow-tenant-a-dns-listener\"" ]
      && !(hasLine [ "comment \"allow-tenant-a-dns-listener\"" "oifname" ]);

    failed = builtins.filter (x: !(x.value)) [
      { name = "hasAllowComment"; value = hasAllowComment; }
      { name = "hasDenyComment"; value = hasDenyComment; }
      { name = "hasAcceptAction"; value = hasAcceptAction; }
      { name = "hasDenyDrop"; value = hasDenyDrop; }
      { name = "hasUdpRule"; value = hasUdpRule; }
      { name = "hasTcpRule"; value = hasTcpRule; }
      { name = "hasCorrectInterfaces"; value = hasCorrectInterfaces; }
      { name = "hasInputRule"; value = hasInputRule; }
    ];
  in
    if failed == [ ] then true
    else throw "DNS nft canonical pair checks failed: ${builtins.toJSON (map (x: x.name) failed)}"
' "${stderr1}"; then
  pass "Test 1: Canonical DNS policy pairs have correct comments, actions, and matches"
else
  fail "Test 1: Canonical DNS policy pairs — stderr follows"
  cat "${stderr1}" >&2
fi

# ─────────────────────────────────────────────────────────────────────
# Test 2 (AP-2): dns-services module produces non-self-referential
# forward-addr when given valid forwarders.
# ─────────────────────────────────────────────────────────────────────
echo ""
echo "Test 2: Non-self-referential forward-addr (AP-2)"

stderr2="${tmp}/test2.err"

if run_nix_expr "dns-non-self-ref-forward" '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;
    pkgs = import flake.inputs.nixpkgs { system = builtins.currentSystem; };

    rendered = import (repoRoot + "/s88/ControlModule/render/containers/dns-services.nix") {
      inherit lib pkgs;
      renderedModel = {
        runtimeTarget = {
          services = {
            dns = {
              listen = [ "10.20.0.1" "fd42:dead:beef:10::1" ];
              forwarders = [ "1.1.1.1" "9.9.9.9" "2606:4700:4700::1111" ];
              allowFrom = [ "10.20.0.0/24" ];
            };
          };
        };
      };
      forwardingIntent = {};
    };

    forwardZone = builtins.head (rendered.services.unbound.settings."forward-zone" or []);
    forwardAddrs = forwardZone."forward-addr" or [];

    # Verify forward-addr does NOT contain any listen addresses (non-self-referential)
    listenAddrs = rendered.services.unbound.settings.server.interface or [];
    hasSelfRef = builtins.any (fa: builtins.elem fa listenAddrs) forwardAddrs;

    # Verify expected forwarders are present (excluding loopback)
    hasValidForwarders =
      builtins.elem "1.1.1.1" forwardAddrs
      && builtins.elem "9.9.9.9" forwardAddrs
      && builtins.elem "2606:4700:4700::1111" forwardAddrs;

    # Verify listen addresses are correct
    hasCorrectListen =
      builtins.elem "10.20.0.1" listenAddrs
      && builtins.elem "fd42:dead:beef:10::1" listenAddrs;

    ok = !hasSelfRef && hasValidForwarders && hasCorrectListen;
  in
    if ok then true
    else throw "unbound forward-addr validation failed: selfRef=${toString hasSelfRef} validFwd=${toString hasValidForwarders} listen=${toString hasCorrectListen}"
' "${stderr2}"; then
  pass "Test 2: Non-self-referential forward-addr correct"
else
  fail "Test 2: Non-self-referential forward-addr — stderr follows"
  cat "${stderr2}" >&2
fi

# ─────────────────────────────────────────────────────────────────────
# Test 3 (N1): Self-referential forwarder → rejection with diagnostic
# ─────────────────────────────────────────────────────────────────────
echo ""
echo "Test 3: Self-referential forwarder rejection (N1)"

stderr3="${tmp}/test3.err"

if run_nix_expr "dns-self-ref-forward" '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;
    pkgs = import flake.inputs.nixpkgs { system = builtins.currentSystem; };

    rendered = import (repoRoot + "/s88/ControlModule/render/containers/dns-services.nix") {
      inherit lib pkgs;
      renderedModel = {
        runtimeTarget = {
          services = {
            dns = {
              listen = [ "10.20.0.1" ];
              forwarders = [ "10.20.0.1" ];  # Self-referential!
              allowFrom = [ "10.20.0.0/24" ];
            };
          };
        };
      };
      forwardingIntent = {};
    };
  in
    builtins.deepSeq rendered false
' "${stderr3}"; then
  fail "Test 3: Self-referential forwarder should have been rejected"
  echo "ERROR: renderer accepted self-referential forwarder" >&2
else
  exit_code=$?
  # Check stderr contains the expected diagnostic
  if grep -qF "self-referential forwarder" "${stderr3}"; then
    pass "Test 3: Self-referential forwarder correctly rejected"
    echo "  diagnostic: $(grep -o 'rejects self-referential forwarder: .*' "${stderr3}" | head -1)"
  else
    fail "Test 3: Rejected but diagnostic message missing or wrong"
    echo "=== stderr ===" >&2
    cat "${stderr3}" >&2
  fi
fi

# ─────────────────────────────────────────────────────────────────────
# Test 4 (N2): No DNS pairs in the canonical rule set → zero DNS nft
# rules, while a non-DNS pair is still materialized unchanged.
# ─────────────────────────────────────────────────────────────────────
echo ""
echo "Test 4: Zero DNS relations → zero nft rules (N2)"

stderr4="${tmp}/test4.err"

if run_nix_expr "dns-zero-relations" '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;

    canonicalFirewallRules = {
      target = "http-only";
      forwardPairs = [
        {
          iifname = "if-tenant-a";
          oifname = "if-web";
          action = "accept";
          comment = "allow-http";
          matches = [ { proto = "tcp"; dports = [ 80 443 ]; } ];
        }
      ];
      inputPairs = [ ];
      natInterfaces4 = [ ];
      nat6Interfaces = [ ];
      runtimeAddressSets = { };
    };

    ruleset = (import (repoRoot + "/s88/ControlModule/firewall/default.nix") { inherit lib; }) {
      cpm = { };
      interfaces = {
        "if-tenant-a" = { renderedIfName = "if-tenant-a"; sourceKind = "tenant"; };
        "if-web" = { renderedIfName = "if-web"; sourceKind = "p2p"; };
      };
      runtimeTarget = { };
      unitName = "http-only";
      canonicalCollections = { inherit canonicalFirewallRules; };
    };

    lines = lib.splitString "\n" ruleset;
    hasLine =
      fragments:
      builtins.any
        (line: builtins.all (fragment: lib.hasInfix fragment line) fragments)
        lines;

    hasDnsRule = hasLine [ "dport { 53 }" ];
    hasHttpRule = hasLine [ "comment \"allow-http\"" "tcp dport { 80, 443 }" ];
  in
    if !hasDnsRule && hasHttpRule then true
    else throw "zero DNS relations check failed: hasDnsRule=${toString hasDnsRule} hasHttpRule=${toString hasHttpRule}"
' "${stderr4}"; then
  pass "Test 4: Zero DNS relations → zero DNS nft rules (non-DNS rules preserved)"
else
  fail "Test 4: Zero DNS relations — stderr follows"
  cat "${stderr4}" >&2
fi

# ─────────────────────────────────────────────────────────────────────
# Test 5 (AP-4): An explicit empty canonical rule set is a modelled
# "no allow" and materializes as a closed ruleset, not as renderer
# defaults or a renderer-built policy table.
# ─────────────────────────────────────────────────────────────────────
echo ""
echo "Test 5: Empty canonical rule set → closed ruleset"

stderr5="${tmp}/test5.err"

if run_nix_expr "dns-empty-canonical" '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;

    canonicalFirewallRules = {
      target = "empty";
      forwardPairs = [ ];
      inputPairs = [ ];
      natInterfaces4 = [ ];
      nat6Interfaces = [ ];
      runtimeAddressSets = { };
    };

    ruleset = (import (repoRoot + "/s88/ControlModule/firewall/default.nix") { inherit lib; }) {
      cpm = { };
      interfaces = {
        "if-tenant-a" = { renderedIfName = "if-tenant-a"; sourceKind = "tenant"; };
      };
      runtimeTarget = { };
      unitName = "empty";
      canonicalCollections = { inherit canonicalFirewallRules; };
    };

    lines = lib.splitString "\n" ruleset;
    hasLine =
      fragments:
      builtins.any
        (line: builtins.all (fragment: lib.hasInfix fragment line) fragments)
        lines;

    hasDnsRule = hasLine [ "dport { 53 }" ];
    hasDnsAllow = hasLine [ "dport { 53 }" "accept" ];
    forwardClosed = lib.hasInfix "chain forward" ruleset && lib.hasInfix "policy drop;" ruleset;
  in
    if !hasDnsRule && !hasDnsAllow && forwardClosed then true
    else throw "empty canonical rule set check failed: hasDnsRule=${toString hasDnsRule} hasDnsAllow=${toString hasDnsAllow} forwardClosed=${toString forwardClosed}"
' "${stderr5}"; then
  pass "Test 5: Empty canonical rule set materializes closed (no DNS allow)"
else
  fail "Test 5: Empty canonical rule set — stderr follows"
  cat "${stderr5}" >&2
fi

# ─────────────────────────────────────────────────────────────────────
# Test 6: Canonical pair order and verdict survive materialization; a
# modelled DNS deny is never widened into an accept.
# ─────────────────────────────────────────────────────────────────────
echo ""
echo "Test 6: Canonical DNS allow/deny order and verdict preserved"

stderr6="${tmp}/test6.err"

if run_nix_expr "dns-deny-ordering" '
let
  repoRoot = builtins.getEnv "REPO_ROOT";
  flake = builtins.getFlake ("path:" + repoRoot);
  lib = flake.inputs.nixpkgs.lib;

  canonicalFirewallRules = {
    target = "dns-ordered";
    forwardPairs = [
      {
        iifname = "if-client";
        oifname = "if-resolver";
        action = "accept";
        comment = "allow-dns";
        matches = [ { proto = "udp"; dports = [ 53 ]; } ];
      }
      {
        iifname = "if-restricted";
        oifname = "if-resolver";
        action = "drop";
        comment = "deny-dns";
        matches = [ { proto = "udp"; dports = [ 53 ]; } ];
      }
    ];
    inputPairs = [ ];
    natInterfaces4 = [ ];
    nat6Interfaces = [ ];
    runtimeAddressSets = { };
  };

  ruleset = (import (repoRoot + "/s88/ControlModule/firewall/default.nix") { inherit lib; }) {
    cpm = { };
    interfaces = {
      "if-client" = { renderedIfName = "if-client"; sourceKind = "tenant"; };
      "if-restricted" = { renderedIfName = "if-restricted"; sourceKind = "tenant"; };
      "if-resolver" = { renderedIfName = "if-resolver"; sourceKind = "p2p"; };
    };
    runtimeTarget = { };
    unitName = "dns-ordered";
    canonicalCollections = { inherit canonicalFirewallRules; };
  };

  lines = lib.splitString "\n" ruleset;
  hasLine =
    fragments:
    builtins.any
      (line: builtins.all (fragment: lib.hasInfix fragment line) fragments)
      lines;
  indexOf =
    needle:
    lib.findFirst
      (index: lib.hasInfix needle (builtins.elemAt lines index))
      null
      (builtins.genList (index: index) (builtins.length lines));

  hasAllow = hasLine [ "comment \"allow-dns\"" "accept" ];
  hasDeny = hasLine [ "comment \"deny-dns\"" "drop" ];
  denyUsesDrop = hasDeny && !(hasLine [ "comment \"deny-dns\"" "accept" ]);
  allowIndex = indexOf "comment \"allow-dns\"";
  denyIndex = indexOf "comment \"deny-dns\"";
  allowBeforeDeny = allowIndex != null && denyIndex != null && allowIndex < denyIndex;
in
  if hasAllow && hasDeny && denyUsesDrop && allowBeforeDeny then true
  else throw "deny ordering failed: hasAllow=${toString hasAllow} hasDeny=${toString hasDeny} denyUsesDrop=${toString denyUsesDrop} allowBeforeDeny=${toString allowBeforeDeny}"
' "${stderr6}"; then
  pass "Test 6: Canonical allow/deny order and verdict preserved"
else
  fail "Test 6: Deny ordering — stderr follows"
  cat "${stderr6}" >&2
fi

# ─────────────────────────────────────────────────────────────────────
# Summary
# ─────────────────────────────────────────────────────────────────────
echo ""
echo "──────────────────────────────────────────"
if (( failures == 0 )); then
  echo "PASS FS-540-HDS-010-SDS-010-SMS-035 renderer DNS nft materialization (all 6 tests)"
  exit 0
else
  echo "FAIL FS-540-HDS-010-SDS-010-SMS-035: ${failures} test(s) failed"
  exit 1
fi
