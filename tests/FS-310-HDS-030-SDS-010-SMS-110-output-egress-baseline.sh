#!/usr/bin/env bash
# GAMP-ID: FS-310-HDS-030-SDS-010-SMS-110
# GAMP-SCOPE: construction-test
#
# Host-originated egress leaves through the target's WAN, not only through lo.
#
# A core with a valid default route still had `ping 1.1.1.1` dropped on cobalt:
# the output chain was `policy drop` and accepted only lo and (for PPPoE) ppp0.
# Cobalt's WAN is the realized interface `wan`, so every packet the core itself
# generated was dropped before it reached the provider. The HAT could see the
# address and the default route and still had no egress.
#
# The baseline is:
#   * lo and conntrack first, as before;
#   * the caller's realized WAN interfaces (`wanInterfaceNames`) and ppp0, the
#     platform's PPPoE session;
#   * AFTER the canonical output rules, so a modelled deny still wins. In
#     particular the DNS egress denies must not be bypassed by the baseline.
set -euo pipefail

repo_root="${SMS_TEST_REPO_ROOT:-$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)}"
source "${repo_root}/tests/lib/test-common.sh"

fail() {
  echo "FAIL firewall-output-egress-baseline: $*" >&2
  exit 1
}

result="$(
  REPO_ROOT="${repo_root}" nix eval --impure --json --expr '
    let
      root = builtins.getEnv "REPO_ROOT";
      flake = builtins.getFlake ("path:" + root);
      lib = flake.inputs.nixpkgs.lib;
      render = import (root + "/s88/ControlModule/firewall/emission/render-ruleset.nix") {
        inherit lib;
      };

      denyDns = "oifname \"wan\" udp dport 53 drop comment \"deny-dns-egress\"";
      withWan = render {
        outputEgressInterfaces = [ "wan" ];
        outputRules = [ denyDns ];
      };
      withoutWan = render { };
      withWanAgain = render {
        outputEgressInterfaces = [ "wan" ];
        outputRules = [ denyDns ];
      };

      lines = text: lib.splitString "\n" text;
      indexOf =
        needle: text:
        let
          go = index: remaining:
            if remaining == [ ] then
              null
            else if lib.hasInfix needle (builtins.head remaining) then
              index
            else
              go (index + 1) (builtins.tail remaining);
        in
        go 0 (lines text);
      has = needle: text: lib.hasInfix needle text;
    in
    {
      hasLo = has "oifname \"lo\" accept" withWan;
      hasPpp0 = has "oifname \"ppp0\" accept" withWan;
      hasWan = has "oifname \"wan\" accept" withWan;
      hasWanWithoutCaller = has "oifname \"wan\" accept" withoutWan;
      denyIndex = indexOf "deny-dns-egress" withWan;
      wanIndex = indexOf "oifname \"wan\" accept" withWan;
      # The forward chain must NOT carry the output-only baseline. A blanket
      # accept there is model permission replaced by a platform convenience.
      hasForwardBaseline = has "fw-fwd:base-wan-egress" withWan;
      deterministic = withWan == withWanAgain;
    }
  '
)" || fail "nix eval of the output-egress probe failed"

get() {
  local file
  file="$(mktemp)"
  printf '%s' "${result}" >"${file}"
  _jq -r ".$1" "${file}"
  rm -f "${file}"
}

[[ "$(get hasLo)" == "true" ]] || fail "output chain no longer accepts lo"
[[ "$(get hasPpp0)" == "true" ]] || fail "output chain does not accept the PPPoE session ppp0"
[[ "$(get hasWan)" == "true" ]] || fail "output chain does not accept the caller's realized WAN 'wan'"
[[ "$(get hasWanWithoutCaller)" == "false" ]] \
  || fail "the emitter invented a WAN name when the caller named none"
[[ "$(get hasForwardBaseline)" == "false" ]] \
  || fail "the forward chain carries a blanket WAN baseline, which bypasses canonical forward permission"

deny_index="$(get denyIndex)"
wan_index="$(get wanIndex)"
[[ "${deny_index}" != "null" && "${wan_index}" != "null" ]] \
  || fail "the probe did not render both the canonical deny and the WAN accept"
[[ "${deny_index}" -lt "${wan_index}" ]] \
  || fail "the WAN baseline is before a canonical output deny (index ${wan_index} <= ${deny_index})"

[[ "$(get deterministic)" == "true" ]] || fail "the output ruleset is not deterministic"

# The caller is the rendered target, not this emitter: default.nix must pass the
# target's own WAN names through. A hardcoded `wan` here would be name inference.
grep -q 'outputEgressInterfaces = lib.unique (lib.filter builtins.isString wanIfs);' \
  "${repo_root}/s88/ControlModule/firewall/default.nix" \
  || fail "firewall/default.nix does not pass the rendered target's wanIfs to the emitter"

pass "firewall-output-egress-baseline: lo, ppp0 and the realized WAN are accepted after canonical denies"
