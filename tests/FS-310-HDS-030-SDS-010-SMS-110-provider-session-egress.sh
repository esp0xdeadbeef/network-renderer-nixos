#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-030-SDS-010-SMS-110
# GAMP-SCOPE: construction-test
#
# A PPPoE WAN is realized by a provider session, not by the L2 handoff port.
#
# The canonical firewall slice names the logical WAN (`wan`): the model states
# translation on the selected exit, and FS-420 says the concrete translated
# address/prefix and the platform interface are realization facts. On neon the
# CPM publishes the provider-session interface beside the handoff:
#
#   ppp0  sourceKind pppoe-session  runtimeAdapter ppp0  service pppoe
#   wan   sourceKind wan            runtimeAdapter ppp0  service pppoe
#
# The forwarding session is `ppp0`, so a NAT surface or a forward pair's egress
# that is emitted as `wan` matches no packet. Measured on the neon HAT: the
# core's own ping left through ppp0 and passed, while every tenant packet was
# forwarded to ppp0 with its private source address and no masquerade -- the
# tenant's default route and the core's default route were both correct, and
# `ping 1.1.1.1` from the tenant was still 100% loss.
#
# The renderer already owns name resolution: it spells the interface the target
# realized (`clients` -> `clie`). This case extends that rule to the runtime
# adapter the CPM publishes for a provider session, without inferring a name
# from `sourceKind` or from the interface name.
#
# Evidence boundary: construction. Module evaluation only, no build.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

fail() {
  echo "FAIL FS-310-HDS-030-SDS-010-SMS-110-provider-session-egress: $*" >&2
  exit 1
}

out="$(mktemp)"
trap 'rm -f "${out}"' EXIT

REPO_ROOT="${repo_root}" nix eval --no-write-lock-file --impure --json --expr '
  let
    repoRoot = builtins.getEnv "REPO_ROOT";
    flake = builtins.getFlake ("path:" + repoRoot);
    lib = flake.inputs.nixpkgs.lib;

    # The neon core as the CPM publishes it: the L2 handoff is `wan`, the
    # provider session is `ppp0`, and `wan.runtimeAdapter` names that session.
    pppoeInterfaces = {
      "p2p-core-upstream-selector" = {
        renderedIfName = "ens3";
        sourceKind = "p2p";
        runtimeAdapter = null;
      };
      ppp0 = {
        renderedIfName = "ppp0";
        runtimeIfName = "ppp0";
        runtimeAdapter = "ppp0";
        adapterClass = "provider-session";
        sourceKind = "pppoe-session";
        service = "pppoe";
      };
      wan = {
        renderedIfName = "wan";
        runtimeIfName = "wan";
        runtimeAdapter = "ppp0";
        adapterClass = "provider-session";
        sourceKind = "wan";
        service = "pppoe";
      };
    };

    # A DHCP handoff has no session adapter: the CPM publishes
    # `runtimeAdapter = null`, so `wan` is the realized egress and must stay.
    dhcpInterfaces = {
      p2p-core-upstream-selector = {
        renderedIfName = "ens3";
        sourceKind = "p2p";
      };
      wan = {
        renderedIfName = "wan";
        runtimeAdapter = null;
        adapterClass = "wan-uplink";
        sourceKind = "wan";
      };
    };

    canonical = {
      forwardPairs = [
        {
          iifname = "ens3";
          oifname = "wan";
          action = "accept";
          comment = "allow-tenant-public-egress";
          sourcePrefixes = [ { family = 4; prefix = "10.3.30.0/24"; } ];
        }
      ];
      inputPairs = [
        {
          iifname = "wan";
          action = "accept";
          comment = "allow-wan-dns";
        }
      ];
      natInterfaces4 = [ "wan" ];
      nat4SourcePrefixes = [ "10.3.30.0/24" ];
      nat6Interfaces = [ ];
      nat6SourcePrefixes = [ ];
      runtimeAddressSets = { };
    };

    render = interfaces: (import (repoRoot + "/s88/ControlModule/firewall/default.nix") { inherit lib; }) {
      cpm = { };
      inherit interfaces;
      runtimeTarget = { };
      unitName = "core";
      canonicalCollections.canonicalFirewallRules = canonical;
    };
  in
  {
    pppoe = render pppoeInterfaces;
    pppoeAgain = render pppoeInterfaces;
    dhcp = render dhcpInterfaces;
  }
' >"${out}" || fail "nix eval of the provider-session egress probe failed"

get() {
  _jq -r ".$1" "${out}"
}

pppoe="$(get pppoe)"
dhcp="$(get dhcp)"

grep -qF 'iifname "ens3" oifname "ppp0" ip saddr 10.3.30.0/24 accept comment "allow-tenant-public-egress"' <<<"${pppoe}" \
  || fail "the tenant egress pair does not name the realized PPPoE session ppp0"
grep -qF 'iifname "ppp0" accept comment "allow-wan-dns"' <<<"${pppoe}" \
  || fail "the WAN input pair does not name the realized PPPoE session ppp0"
grep -qE 'oifname "ppp0" ip saddr .*10\.3\.30\.0/24.* masquerade' <<<"${pppoe}" \
  || fail "the NAT masquerade surface does not name the realized PPPoE session ppp0"

# The unrealized L2 handoff name must not survive in a rule that claims to be
# the WAN path. A rule naming `wan` matches no packet on this target while
# every eval and every unit remains healthy.
if grep -qE 'iifname "wan"|oifname "wan"|oifname "wan".*masquerade' <<<"${pppoe}"; then
  echo "  rendered PPPoE ruleset:" >&2
  sed 's/^/    /' <<<"${pppoe}" >&2
  fail "the emitted ruleset still names the unrealized L2 handoff 'wan' for WAN policy"
fi

# A DHCP WAN has no session adapter and must keep its realized name.
grep -qF 'iifname "ens3" oifname "wan" ip saddr 10.3.30.0/24 accept comment "allow-tenant-public-egress"' <<<"${dhcp}" \
  || fail "a WAN with no provider session lost its realized interface name 'wan'"
grep -qE 'oifname "wan" ip saddr .*10\.3\.30\.0/24.* masquerade' <<<"${dhcp}" \
  || fail "a WAN with no provider session lost its NAT masquerade surface 'wan'"

[[ "$(get pppoeAgain)" == "$(get pppoe)" ]] \
  || fail "the provider-session ruleset is not deterministic across evaluations"

pass "firewall-provider-session-egress: WAN policy names the target's runtime adapter, not the L2 handoff"
